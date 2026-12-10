## How it works

Text sent over SPI is encoded as a QR code (version 1, ECC level L, byte mode, mask 0,
up to 17 characters) and shown on a 640x480 VGA display (25 MHz clock, 59.5 Hz refresh). Each module is 16x16 pixels,
with a 4-module quiet zone. The dark, light and background colours are programmable.

The characters are stored in a latch RAM. Mode, length, terminator and pad bits are
generated on read. The 7 Reed-Solomon EC codewords are computed during vertical
blanking after each text write, so a new code is shown from the next frame.

After reset the display shows `tinytapeout.com`.

Two square-wave voices are mixed and output on `uio[7]` as a 1-bit sigma-delta
stream. With the 25 MHz clock, voice frequency is `f = 218750 / (2 * (P + 1))` Hz
for an 11-bit period register P; P = 0 turns the voice off.

## SPI protocol

Mode 0, MSB first, SCK up to clk/4. `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI.
The first byte after CS_n falls is the command.

| Command | Data |
|---------|------|
| `0x00` | Colour registers, auto-increment: dark, light, background. Bits [5:0] = RRGGBB. |
| `0x08` | Voice periods, auto-increment: `0x08+2v` = P[10:8], `0x09+2v` = P[7:0]. |
| `0x80` | Text, up to 17 bytes. Extra bytes are ignored. |

Defaults: dark `000000`, light `111111`, background `000110`, voices off.

Examples:

- `80 48 45 4C 4C 4F`: text "HELLO"
- `00 30 0F 00`: red on cyan, black background
- `08 00 F8 00 A5`: A4 (P = 248) and E5 (P = 165)

## How to test

Connect a TinyVGA Pmod to the outputs and a monitor. Drive the SPI pins from the
RP2040 on the demo board, send a text and scan the screen with a phone.

The cocotb testbench (`test/`) sends text and colours, captures VGA frames, compares
every module with the reference model `test/qr_model.py` and decodes each frame with
zxing-cpp. The audio test measures the voice frequencies on `uio[7]`.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
