## How it works

Text sent over SPI is encoded as a QR code (version 3, 29 x 29 modules, ECC level L,
byte mode, mask 0, up to 40 characters) and shown on a 640x480 VGA display
(25.175 MHz clock, 60 Hz refresh). Each module is 12 x 12 pixels, with a 4-module quiet
zone. The dark, light and background colours are programmable.

The characters are stored in a latch RAM. Mode, length, terminator and pad bits are
generated on read. Function patterns, the mask and the codeword bit index come from
the beam position, three clocks ahead of the pixel. The 15 Reed-Solomon EC codewords
are computed during vertical blanking after each text write, so a new code is shown
from the next frame.

After reset the display shows `tinytapeout.com`. Hold `rst_n` low for at least
10 clocks with `clk` running. FSMs, counters, SPI, colours, text RAM and audio
return to a defined idle; the pixel pipeline fills from the reset counters
within a few clocks.

Four square-wave voices are mixed and output on `uio[7]` as a 1-bit sigma-delta
stream. Voice frequency is `f = 7 * f_clk / (1600 * (P + 1))` Hz for an 11-bit
period register P (`≈ 220281 / (2 * (P + 1))` at 25.175 MHz); P = 0 turns the
voice off.

## SPI protocol

Mode 0, MSB first, SCK up to clk/4. `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI.
The first byte after CS_n falls is the command.

| Command | Data |
|---------|------|
| `0x00` | Colour registers, auto-increment: dark, light, background. Bits [5:0] = RRGGBB. |
| `0x08` | Voice periods, auto-increment: `0x08+2v` = P[10:8], `0x09+2v` = P[7:0], v = 0 to 3. |
| `0x80` | Text, up to 40 bytes. Extra bytes are ignored. |

Defaults: dark `000000`, light `111111`, background `000110`, voices off.

Examples:

- `80 48 45 4C 4C 4F`: text "HELLO"
- `00 30 0F 00`: red on cyan, black background
- `08 00 F9 00 A6 00 D1 01 18`: A4, E5, C5, G4 (P = 249, 166, 209, 280)

## How to test

Connect a TinyVGA Pmod to the outputs and a monitor. Drive the SPI pins from the
RP2040 on the demo board, send a text and scan the screen with a phone.

The cocotb testbench (`test/`) sends text and colours, captures VGA frames, compares
every module with the reference model `test/qr_model.py` and decodes each frame with
zxing-cpp. The audio test measures the voice frequencies on `uio[7]`.

## Physical / timing (GDS commit `401519f`, run 48839614908)

- Footprint: Tiny Tapeout 1×2, die 346.64 × 325.36 µm, core 107,931 µm², utilisation 86.6% (3,873 cells excluding fill).
- Constraint: 39.722 ns (25.175 MHz). Setup and hold are met at all 9 corners, with no violating paths.
- Setup slack: max_ss +6.16 ns, nom_ss +7.13 ns, min_ss +7.92 ns (125 °C, 3.0 V); nom_tt +23.14 ns.
- Hold slack: smallest +0.17 ns (min_ff, −40 °C, 3.6 V).
- Critical path on max_ss: a text RAM latch through the codeword-bit mux into the bit register (arrival 36.43 ns, required 42.59 ns).
- Sign-off timing uses `src/signoff.sdc`, which declares the write strobe of the 382 latches (text, colours, voice periods) as a clock, so their write and read paths are timed. Place and route use the default constraints, so the layout is unchanged.
- DRC, LVS and antenna clean. Precheck and the gate-level test passed.
- Buffer repair is not allowed to use the delay cells (`dly*`). With them, the same netlist missed slow-corner setup by several nanoseconds.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
