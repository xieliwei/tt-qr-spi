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

Commit `cbb845a`, run 48715252787, at 39.722 ns: max_ss setup −8.109 ns
(arrival 50.82 ns, required 42.71 ns, TNS −259.60 ns, 59 paths), nom_ss −6.363 ns,
min_ss −5.053 ns, nom_tt +16.66 ns. Hold met, smallest hold slack +0.112 ns.
The worst path is `enc.state[1]` through the text-byte mux to `enc.msh[5]`.
The next family is `enc.state[2]` through the shared pattern decoder into
`enc.row_fill`.

Commit `acf6694`, run 48761874474, is the scan-out change. Precheck and the
gate-level test passed. Utilisation 88.8% (4,105 cells). At the same 39.722 ns
period: max_ss −7.171 ns (TNS −220.07 ns, 54 paths), nom_ss −5.623 ns,
min_ss −4.340 ns, nom_tt +16.80 ns. Hold met, smallest hold slack +0.131 ns.
The worst max_ss path is `enc.rst_n` through a chain of delay cells into
`spi.first` (fanout about 223). `enc.len[0]` is −4.764 ns and `enc.state[1]`
is −1.086 ns. Giving the latches their own reset flop made the gate-level
test see X on the VGA pins and moved max_ss to −12.379 ns, so the latches
stay on `rst_s`. A same-cycle copy of that flop was merged, or the gate-level
test saw X around 16.8 ms, and was removed.

Commit `88fd3d7`, run 48786595143, qualifies `spi.first` from `spi.u_rst_first`.
That flop's D is `rst_s` and it is its own module, so Yosys did not fold it
into `rst_q`. The text latches stay on `rst_s`/`rst_q`. Precheck and the
gate-level test passed. At 39.722 ns: max_ss −6.914 ns (TNS −261.17 ns),
nom_ss −5.349 ns, min_ss −4.069 ns, nom_tt +17.12 ns. Hold met, smallest
max_ss hold slack +1.186 ns. The worst path is still `enc.rst_n` through
delay cells, now into the voice counter `synth.sq[0]` (fanout about 222).
`enc.bidx[0]` is about −6.2 ns. Capping hold-buffer insertion (`0c1844a`,
run 48787591366) moved max_ss to −10.299 ns and the gate-level test saw X
on the VGA pins, so that build is not kept. One voice. The clock stays
25.175 MHz. A 29×29 latch picture is about 16,800 sites and the core has
about 5,500 free, so it does not fit.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
