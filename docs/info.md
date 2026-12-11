## How it works

Text sent over SPI is encoded as a QR code (version 3, 29 x 29 modules, ECC level L,
byte mode, mask 0, up to 40 characters) and shown on a 640x480 VGA display
(25.175 MHz clock, 60 Hz refresh). Each module is 12 x 12 pixels, with a 4-module quiet
zone. The dark, light and background colours are programmable.

25.175 MHz is the VGA pixel clock and the clock used in simulation. Post-route
STA at a 39.722 ns period meets setup on the typical and fast corners. The three
slow corners miss setup. Worst is max_ss at 125 °C and 3.0 V, slack −8.11 ns,
TNS −259.60 ns, 59 paths. A slow part at 25.175 MHz can show a wrong module.
Hold is met at all nine corners. The smallest hold slack is +0.11 ns.

Text is stored in a latch RAM. One byte at a time is loaded into an 8-bit shifter;
the bit sent to the display is that shifter's top flip-flop. The 15 Reed-Solomon
EC codewords are computed during vertical blanking after each text write, so a
new code is shown from the next frame.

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

## Physical / timing (GDS commit `9e5923c`, run 48665070245)

- Footprint: Tiny Tapeout 1×2, die 346.64 × 325.36 µm, core 107,931 µm², utilisation 90.9% (4,222 cells excluding fill).
- STA constraint: 39.722 ns (25.175 MHz), which is the VGA clock. Hold met at all 9 corners. The smallest hold slack is +0.11 ns. DRC, LVS and antenna clean. Precheck and gate-level tests passed.
- Setup: typical and fast corners meet the constraint (nom_tt slack +16.66 ns). All three slow corners miss. Worst is max_ss at 125 °C and 3.0 V, slack −8.11 ns, TNS −259.60 ns, 59 paths. A slow part at 25.175 MHz can show a wrong QR module.
- The worst max_ss path starts at `enc.state[1]` (one-hot Reed–Solomon state), through the codeword-index mux and the 40-byte priority load, and ends at `enc.msh[5]`. Arrival 50.82 ns, required 42.71 ns.
- A full-message shift register did not fit (global placement 104%). The placed netlist keeps the text in latches, shifts one byte, and uses one voice. Adding another pipeline register on that decoder path is the step that previously failed clock-tree legalization by one cell, at this same 90.9% utilisation. Slew repair is off (`PL_RESIZER_MAX_SLEW_MARGIN` 0) because those buffers had no sites. One clock gate remains, on the Reed–Solomon update.

Pin map: `ui[0]` CS_n, `ui[1]` SCK, `ui[2]` MOSI; `uo[7:0]` TinyVGA (HSYNC, RGB, VSYNC); `uio[7]` audio out.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Tiny Tapeout Audio Pmod, or an RC low-pass filter on `uio[7]`
