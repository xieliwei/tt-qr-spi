![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# SPI QR Code Generator

Tiny Tapeout project (GF180MCU, 1x1 tile). Text sent over SPI is encoded on chip as a
version 1 QR code and displayed over VGA (TinyVGA Pmod), with programmable colours and
a two-voice square-wave synth on `uio[7]`.

- [Project documentation](docs/info.md)

## Simulation

```sh
cd test
pip install -r requirements.txt
make -B
```

Frames are written to `test/output/`.

## Resources

- [Tiny Tapeout](https://tinytapeout.com)
- [FAQ](https://tinytapeout.com/faq/)
- [Build your design locally](https://www.tinytapeout.com/guides/local-hardening/)
