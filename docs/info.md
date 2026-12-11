## How it works

Text sent over SPI is encoded as a QR code (version 3, 29 x 29 modules, ECC level L,
byte mode, mask 0, up to 40 characters) and shown on a 640x480 VGA display
(25.175 MHz clock, 60 Hz refresh). Each module is 12 x 12 pixels, with a 4-module quiet
zone. The dark, light and background colours are programmable.

25.175 MHz is the VGA pixel clock and the clock used in simulation. Scan-out
shifts a cached 29-bit row that already contains the function pattern, the mask
and the data bit. Building one row walks the symbol twice per module (classify,
then paint) and then paints column 6, about 1,200 clocks. The beam spends 9,600
clocks on each module row.

Text is stored in a latch RAM. A counter flop selects the byte that loads the
shifter. Reed-Solomon runs in vertical blank after a text commit. Placement then
walks one module at a time on its own pattern decoder. A new code is shown from
the next frame.

After reset the display shows `tinytapeout.com`. Hold `rst_n` low for at least
10 clocks with `clk` running. FSMs, counters, SPI, colours, text RAM and audio
return to a defined idle; the pixel pipeline fills from the reset counters
within a few clocks.

One square-wave voice goes to `uio[7]`. A two-voice mix still left detailed placement 21 cells short, so there is no mixer. Frequency is `f = 7 * f_clk / (1600 * (P + 1))` Hz for an 11-bit
period register P (`≈ 220281 / (2 * (P + 1))` at 25.175 MHz); P = 0 turns the
voice off.

## SPI protocol

Mode 0, MSB first, SCK up to clk/4. `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI.
The first byte after CS_n falls is the command.

| Command | Data |
|---------|------|
| `0x00` | Colour registers, auto-increment: dark, light, background. Bits [5:0] = RRGGBB. |
| `0x08` | Voice period: `0x08` = P[10:8], `0x09` = P[7:0]. |
| `0x80` | Text, up to 40 bytes. Extra bytes are ignored. |

Defaults: dark `000000`, light `111111`, background `000110`, voices off.

Examples:

- `80 48 45 4C 4C 4F`: text "HELLO"
- `00 30 0F 00`: red on cyan, black background
- `08 00 F9`: A4 (P = 249)

## How to test

Connect a TinyVGA Pmod to the outputs and a monitor. Drive the SPI pins from the
RP2040 on the demo board, send a text and scan the screen with a phone.

The cocotb testbench (`test/`) sends text and colours, captures VGA frames, compares
every module with the reference model `test/qr_model.py` and decodes each frame with
zxing-cpp. The audio test measures the voice frequencies on `uio[7]`.

## Physical / timing

Commit `391bd37`, run 48762353031, at 39.722 ns: max_ss −7.878 ns (arrival
50.71 ns, required 42.83 ns, TNS −255.84 ns, 65 paths), nom_ss −6.171 ns,
min_ss −4.758 ns, nom_tt +16.51 ns. Hold met, smallest hold slack +0.159 ns.
Precheck and the gate-level test passed. The worst path is `enc.rst_n` through
delay cells into `spi.first` (−7.878 ns, 42 paths). `enc.len[0]` into `enc.bidx`
is −5.783 ns. `enc.state[1]` into `enc.ec_shift` is −2.450 ns.

Commit `690df17`, run 48768589355, copied reset for SPI and the control
flops. It placed. max_ss −9.420 ns (TNS −148.84 ns, 33 paths), nom_ss −6.554 ns,
min_ss −4.464 ns, nom_tt +16.57 ns. Hold met, smallest hold slack +0.111 ns.
The worst path is `enc.bidx[1]` into `enc.msh[1]`. `enc.state[0]` into
`enc.row_fill` is −7.224 ns. The gate-level test saw X. Adding two more reset
flops (`1390646`) missed clock-tree legalization by 4 cells and was reverted.
Commit `0269e13`, run 48772984887: max_ss −3.647 ns, nom_ss −1.681 ns,
min_ss −0.010 ns, hold +0.078 ns. Precheck passed. The gate-level test saw X
on `uo_out` at the first frame sample. `dark_q` had no reset, and the row
write uses it whenever `walk_ph` is set. `func_q`, `hsync_d` and `vsync_d`
reset to 0 here. That did not clear the gate-level X. `hvsync_gen.vpos[0]`
was still X after reset: synthesis had folded the reset into the bit-0 toggle,
so the flop never became 0. `vact` went X on the first vertical compare, then
`uo_out[5]`, `uo_out[3]` and `uo_out[2]` at the first captured pixel. Reset is
now an AND in front of `vpos`. Commit `479f87a` measured max_ss −1.461 ns,
nom_ss −0.237 ns, min_ss +0.782 ns, hold +0.206 ns. Commit `c12e5a3`, run
48879589258, clears the gate-level X. Its GDS is worse: max_ss −10.921 ns,
nom_ss −8.692 ns, min_ss −6.813 ns, hold +0.077 ns. One voice. The clock stays
25.175 MHz. Setup at 25.175 MHz is still not closed.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
