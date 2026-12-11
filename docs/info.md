## How it works

Text sent over SPI is encoded as a QR code (version 3, 29 x 29 modules, ECC level L,
byte mode, mask 0, up to 40 characters) and shown on a 640x480 VGA display
(25.175 MHz clock, 60 Hz refresh). Each module is 12 x 12 pixels, with a 4-module quiet
zone. The dark, light and background colours are programmable.

25.175 MHz is the VGA pixel clock and the clock used in simulation. Scan-out
shifts a cached 29-bit row that already contains the function pattern, the mask
and the data bit. Building one row walks the symbol twice per module (classify,
then paint) and then paints column 6, about 1,700 clocks. The beam spends 9,600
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

Two completed GDS runs have been timed at 39.722 ns. Commit `cbb845a`
(run 48715252787) uses the default clock buffers: max_ss setup −8.109 ns
(arrival 50.82 ns, required 42.71 ns, TNS −259.60 ns, 59 paths), nom_ss −6.363 ns,
min_ss −5.053 ns, nom_tt +16.66 ns. Hold is met; the smallest hold slack there
is +0.112 ns. The worst path is `enc.state[1]` through the text-byte mux to
`enc.msh[5]`.

Commit `f16c929` (run 48757482922) places, and precheck and the gate-level test
passed, but the clock tree is only `clkbuf_2`. max_ss setup is −23.010 ns
(arrival 67.81 ns, required 44.80 ns, TNS −602.96 ns, 126 paths), nom_ss −19.325 ns,
min_ss −16.245 ns, nom_tt +10.48 ns. Hold still meets; the smallest hold slack
is +0.030 ns. That worst path starts at `enc.bidx[0]` and ends at `enc.msh[6]`.
The byte select is five groups of eight, not a 40-deep chain, and the clock
buffers are the default ones from the −8.109 ns run. The Reed-Solomon
clock-gate enable is a flip-flop. One voice remains. Slack for this combination
has not been measured yet.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
