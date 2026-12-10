## How it works

Text sent over SPI is encoded as a QR code (version 3, 29 x 29 modules, ECC level L,
byte mode, mask 0, up to 40 characters) and shown on a 640x480 VGA display
(25.175 MHz clock, 60 Hz refresh). Each module is 12 x 12 pixels, with a 4-module quiet
zone. The dark, light and background colours are programmable.

The characters are stored in a latch RAM. Mode, length, terminator and pad bits are
generated on read. The 15 Reed-Solomon EC codewords are computed during vertical
blanking after each text write, so a new code is shown from the next frame.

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

## Physical / timing (GDS commit `631055c`, run 48611875081)

- Footprint: Tiny Tapeout 1×2, die 346.64 × 325.36 µm, core 107,931 µm², utilisation 90.9% (3,905 cells excluding fill). Placement density target 80%.
- Constraint: 39.722 ns (25.175 MHz). Hold met at all 9 corners (worst slack +0.16 ns). DRC, LVS and antenna clean.
- Setup vs 25.175 MHz: typical and fast corners met (nom_tt WNS +7.00 ns, fmax 30.6 MHz). All three slow corners missed. Worst is max_ss WNS −29.86 ns, TNS −37.29 ns, 10 paths, fmax 14.4 MHz.
- Critical path on max_ss: `enc.k[0]` through the codeword-bit mux into the bit register (arrival 72.63 ns, required 42.77 ns). The same path was −19.45 ns on the previous place. Audio is on `clk` with a tick enable. One clock gate remains, on the Reed–Solomon update.
- 25.175 MHz is the VGA clock. It is not a slow-corner timing closure. Rate the slow corner at 14.4 MHz.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
