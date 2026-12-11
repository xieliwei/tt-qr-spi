## How it works

Text sent over SPI is encoded as a QR code (version 3, 29 x 29 modules, ECC level L,
byte mode, mask 0, up to 40 characters) and shown on a 640x480 VGA display
(25.175 MHz clock, 60 Hz refresh). Each module is 12 x 12 pixels, with a 4-module quiet
zone. The dark, light and background colours are programmable.

25.175 MHz is the VGA pixel clock and the clock used in simulation. Video is
about 60 Hz, so the encoder may use on the order of a frame (about 420,000 clocks)
and still refresh once per frame. Scan-out does not do that work. It shifts a
cached 29-bit row that already contains the function pattern, the mask and the
data bit. Building one row takes about 2,400 clocks, and the beam spends 9,600
clocks on each module row.

Text is stored in a latch RAM. Reed-Solomon runs in vertical blank after a text
commit. Placement then walks one module at a time: classify the coordinate,
paint the module on the next clock, and write the row. A new code is shown from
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

The last completed GDS is commit `cbb845a`, run 48715252787. That netlist places
on a 1×2 tile (die 346.64 × 325.36 µm, core 107,931 µm², utilisation 90.9%).
Hold is met at all nine corners. The smallest hold slack is +0.11 ns. At a
39.722 ns period the typical and fast corners meet setup (nom_tt slack +16.66 ns).
The three slow corners miss. Worst is max_ss at 125 °C and 3.0 V:

- max_ss_125C_3v00 setup slack −8.109 ns (arrival 50.82 ns, required 42.71 ns, TNS −259.60 ns, 59 paths)
- nom_ss_125C_3v00 setup slack −6.363 ns
- min_ss_125C_3v00 setup slack −5.053 ns

The worst max_ss path starts at `enc.state[1]` and ends at `enc.msh[5]`. The
next family starts at `enc.state[2]`, goes through `enc.mod_func`, and ends in
`enc.row_fill`. This netlist takes both off the scan-out clock. The text byte
is registered in `byte_q` before the shifter, and the pattern bit, its colour
and the mask are registered before they are written into the row. A wide byte
mux missed detailed placement by 22 cells, so the select stays the small loop.
A full 29×29 latch matrix does not fit beside the text RAM: that GDS had 4,457
sites free, and 841 latches are about 16,800 sites. One voice remains.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
