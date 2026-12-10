# SPDX-License-Identifier: Apache-2.0

import os
import itertools

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles
from PIL import Image

import qr_model

try:
    import zxingcpp
except ImportError:
    zxingcpp = None

H_DISPLAY, H_FRONT, H_SYNC, H_BACK = 640, 16, 96, 48
V_DISPLAY, V_FRONT, V_SYNC, V_BACK = 480, 10, 2, 33
H_SYNC_START = H_DISPLAY + H_FRONT
H_SYNC_END = H_SYNC_START + H_SYNC
H_TOTAL = H_SYNC_END + H_BACK
V_TOTAL = V_DISPLAY + V_FRONT + V_SYNC + V_BACK
FRAME = H_TOTAL * V_TOTAL

QR_X0, QR_Y0, MODULE = 146, 66, 12
# uo_out is this many clocks behind the VGA counters (render column
# register, plus the codeword index and byte registers).
PIPE = 3

CLK_HZ = 25_175_000
TICK_HZ = CLK_HZ * 7 / 800
VOICES = 4

# uo_out = {hsync, B[0], G[0], R[0], vsync, B[1], G[1], R[1]}
PALETTE = [bytes(3)] * 256
for r1, r0, g1, g0, b1, b0 in itertools.product(range(2), repeat=6):
    idx = b0 << 6 | g0 << 5 | r0 << 4 | b1 << 2 | g1 << 1 | r1
    for sync in (0x00, 0x08, 0x80, 0x88):
        PALETTE[idx | sync] = bytes((170 * r1 + 85 * r0, 170 * g1 + 85 * g0, 170 * b1 + 85 * b0))


def rgb6(c):
    return (85 * (c >> 4 & 3), 85 * (c >> 2 & 3), 85 * (c & 3))


class Tb:
    def __init__(self, dut):
        self.dut = dut
        self.cycle = 0

    async def tick(self, n=1):
        await ClockCycles(self.dut.clk, n)
        self.cycle += n

    async def reset(self):
        dut = self.dut
        cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())
        dut.ena.value = 1
        dut.ui_in.value = 0b001
        dut.uio_in.value = 0
        dut.rst_n.value = 0
        await ClockCycles(dut.clk, 10)
        dut.rst_n.value = 1
        await ClockCycles(dut.clk, 6)
        self.cycle = 0

    def _pins(self, cs_n, sck, mosi):
        self.dut.ui_in.value = cs_n | (sck << 1) | (mosi << 2)

    async def spi(self, data, half=4):
        self._pins(0, 0, 0)
        await self.tick(half)
        for b in data:
            for i in range(7, -1, -1):
                bit = (b >> i) & 1
                self._pins(0, 0, bit)
                await self.tick(half)
                self._pins(0, 1, bit)
                await self.tick(half)
        self._pins(0, 0, 0)
        await self.tick(half)
        self._pins(1, 0, 0)
        await self.tick(half)

    async def next_frame(self):
        await self.tick((FRAME - self.cycle % FRAME) % FRAME)

    async def capture_frame(self):
        await self.next_frame()
        dut = self.dut
        fb = bytearray(H_DISPLAY * V_DISPLAY * 3)
        for y in range(V_TOTAL):
            for x in range(H_TOTAL):
                src = y * H_TOTAL + x - PIPE
                src %= FRAME
                sx, sy = src % H_TOTAL, src // H_TOTAL
                exp_vs = 0 if V_DISPLAY + V_FRONT <= sy < V_DISPLAY + V_FRONT + V_SYNC else 1
                v = int(dut.uo_out.value)
                assert (v >> 7) & 1 == (0 if H_SYNC_START <= sx < H_SYNC_END else 1), f"hsync ({x},{y})"
                assert (v >> 3) & 1 == exp_vs, f"vsync ({x},{y})"
                if x < H_DISPLAY and y < V_DISPLAY:
                    o = 3 * (y * H_DISPLAY + x)
                    fb[o:o + 3] = PALETTE[v]
                await ClockCycles(dut.clk, 1)
        self.cycle += FRAME
        return Image.frombytes("RGB", (H_DISPLAY, V_DISPLAY), bytes(fb))

    def audio(self):
        return (int(self.dut.uio_out.value) >> 7) & 1


def check_frame(dut, img, text, dark, light, bg, name):
    os.makedirs("output", exist_ok=True)
    img.save(f"output/{name}.png")
    m = qr_model.matrix(text)
    want = {1: rgb6(dark), 0: rgb6(light)}
    bad = []
    for r in range(qr_model.SIZE):
        for c in range(qr_model.SIZE):
            for dy, dx in ((1, 1), (6, 6), (10, 10)):
                px = img.getpixel((QR_X0 + PIPE + MODULE * c + dx, QR_Y0 + MODULE * r + dy))
                if px != want[m[r][c]]:
                    bad.append((r, c))
                    break
    assert not bad, f"{name}: {len(bad)} modules differ, first {bad[:8]}"
    assert img.getpixel((QR_X0 + PIPE - 4 * MODULE, QR_Y0 - 4 * MODULE)) == rgb6(light)
    assert img.getpixel((QR_X0 + PIPE - 4 * MODULE - 1, QR_Y0)) == rgb6(bg)
    assert img.getpixel((QR_X0 + PIPE, QR_Y0 - 4 * MODULE - 1)) == rgb6(bg)
    if zxingcpp is not None:
        res = zxingcpp.read_barcodes(img)
        assert [x.text for x in res] == [text.decode()], f"{name}: decoded {[x.text for x in res]}"
        dut._log.info(f"{name}: {res[0].text!r}")


@cocotb.test()
async def test_qr(dut):
    tb = Tb(dut)
    await tb.reset()

    # frame 0 has no EC yet
    await tb.tick(1)
    img = await tb.capture_frame()
    check_frame(dut, img, b"tinytapeout.com", 0b000000, 0b111111, 0b000110, "frame_default")

    dark, light, bg = 0b000010, 0b111100, 0b010001
    await tb.spi(bytes([0x00, dark, light, bg]))
    text = b"Hello, QR!"
    await tb.spi(bytes([0x80]) + text)
    img = await tb.capture_frame()
    check_frame(dut, img, text, dark, light, bg, "frame_hello")

    dark, light, bg = 0b110000, 0b001111, 0b000000
    await tb.spi(bytes([0x00, dark, light, bg]), half=2)
    text = b"https://github.com/xieliwei/tt-qr-spi/42"
    assert len(text) == 40
    await tb.spi(bytes([0x80]) + text + b"XYZ", half=2)
    img = await tb.capture_frame()
    check_frame(dut, img, text, dark, light, bg, "frame_max")

    # write ending just before vblank
    await tb.next_frame()
    await tb.tick(H_TOTAL * V_DISPLAY - 8 * 8 * 2 * 2 - 40)
    text = b"Z"
    await tb.spi(bytes([0x80]) + text, half=2)
    img = await tb.capture_frame()
    check_frame(dut, img, text, dark, light, bg, "frame_short")


async def audio_levels(tb, n, block=64):
    levels = []
    for _ in range(n // block):
        ones = 0
        for _ in range(block):
            ones += tb.audio()
            await ClockCycles(tb.dut.clk, 1)
        levels.append(ones / block)
    return levels


def half_period(levels, block=64):
    hi = [lv > 0.5 / max(VOICES, 1) for lv in levels]
    edges = [i for i in range(1, len(hi)) if hi[i] != hi[i - 1]]
    assert len(edges) >= 4, "no square wave on uio[7]"
    return (edges[-1] - edges[0]) * block / (len(edges) - 1)


@cocotb.test()
async def test_audio(dut):
    tb = Tb(dut)
    await tb.reset()
    if VOICES == 0:
        assert int(dut.uio_oe.value) == 0
        assert int(dut.uio_out.value) == 0
        return
    assert int(dut.uio_oe.value) == 0x80

    for _ in range(2000):
        assert tb.audio() == 0
        await ClockCycles(dut.clk, 1)

    for v, p in enumerate([10, 25, 40, 55][:VOICES]):
        regs = [0, 0] * VOICES
        regs[2 * v:2 * v + 2] = [p >> 8, p & 0xFF]
        await tb.spi(bytes([0x08] + regs))
        await tb.tick(2000)
        f = CLK_HZ / (2 * half_period(await audio_levels(tb, 120_000)))
        f_want = TICK_HZ / (2 * (p + 1))
        dut._log.info(f"voice {v}: P={p} {f:.1f} Hz, expected {f_want:.1f} Hz")
        assert abs(f / f_want - 1) < 0.01

    if VOICES > 1:
        await tb.spi(bytes([0x08] + [0, 10, 0, 25, 0, 40, 0, 55][:2 * VOICES]))
        n = 200_000
        ones = 0
        for _ in range(n):
            ones += tb.audio()
            await ClockCycles(dut.clk, 1)
        dut._log.info(f"mix density {ones / n:.4f}")
        assert abs(ones / n - 0.5) < 0.02

    await tb.spi(bytes([0x08] + [0, 0] * VOICES))
    await tb.tick(2000)
    for _ in range(20_000):
        assert tb.audio() == 0
        await ClockCycles(dut.clk, 1)
