# SPDX-License-Identifier: Apache-2.0
"""Build datasheet.html from datasheet_src.html.

Fills in the note table and derived audio figures, and embeds the
simulated frame. Run from this directory: python build.py
"""

import base64
import math
import pathlib

HERE = pathlib.Path(__file__).parent

F_CLK = 25_175_000
TICK = F_CLK * 7 / 800

NOTES = [("A2", 110.00), ("C3", 130.81), ("A3", 220.00), ("C4", 261.63), ("E4", 329.63),
         ("G4", 392.00), ("A4", 440.00), ("C5", 523.25), ("E5", 659.26), ("A5", 880.00),
         ("C6", 1046.50), ("A6", 1760.00)]


def note_rows():
    rows = []
    for name, f in NOTES:
        p = round(TICK / (2 * f) - 1)
        fa = TICK / (2 * (p + 1))
        cents = 1200 * math.log2(fa / f)
        rows.append(f"<tr><td>{name}</td><td class=n>{f:.2f}</td><td class=n>{p}</td>"
                    f"<td class=n><code>0x{p >> 8:02X} 0x{p & 0xFF:02X}</code></td>"
                    f"<td class=n>{fa:.2f}</td><td class=n>{cents:+.1f}</td></tr>")
    return "\n".join(rows)


def main():
    png = base64.b64encode((HERE / "frame_default.png").read_bytes()).decode()
    html = (HERE / "datasheet_src.html").read_text()
    html = (html.replace("@@PNG@@", png)
                .replace("@@NOTES@@", note_rows())
                .replace("@@TICK@@", f"{TICK:,.0f}")
                .replace("@@FMIN@@", f"{TICK / (2 * 2048):.1f}")
                .replace("@@FMAX@@", f"{TICK / 4 / 1000:.2f}"))
    (HERE / "datasheet.html").write_text(html)


if __name__ == "__main__":
    main()
