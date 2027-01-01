#!/usr/bin/env python3
"""Make docs/panel-1834.png, the picture of the ND operator panel with the LCD.

The pixels come from the test bench term_panel_1834_tb (its +PPM= option), so
the picture is drawn by rtl/term_panel_1834.v itself. The test bench writes the
six palette indexes in colours of its own; this script swaps them for the
colours the Nexys 4 DDR top level gives the same indexes, read out of
fpga/nexys4ddr/nd120_nexys4ddr_top.v, and enlarges the picture two times.

Run it through the Makefile:  make picture-panel-1834
"""
import re
import sys

from PIL import Image

# palette index -> the colour the test bench writes for it (term_panel_1834_tb.v)
TB_COLOURS = {
    2: (0x20, 0x24, 0x28),
    3: (0xE8, 0xE8, 0xE8),
    4: (0xA8, 0xB8, 0x70),
    5: (0x28, 0x30, 0x10),
    6: (0xFF, 0x40, 0x30),
    7: (0x58, 0x5C, 0x60),
}


def board_palette(top_file):
    """The 12-bit colours of indexes 2..7 in the board's top level, as 8-bit RGB."""
    found = {}
    with open(top_file, encoding="utf-8") as f:
        for line in f:
            m = re.search(r"3'd([2-7]):\s*s_rgb\s*=\s*12'h([0-9A-Fa-f]{3})", line)
            if m:
                found[int(m.group(1))] = tuple(int(d, 16) * 17 for d in m.group(2))
    missing = [i for i in TB_COLOURS if i not in found]
    if missing:
        sys.exit("palette index %s not found in %s" % (missing, top_file))
    return found


def main():
    if len(sys.argv) != 4:
        sys.exit("usage: panel_1834_picture.py <in.ppm> <board top .v> <out.png>")
    ppm, top_file, out = sys.argv[1:]
    palette = board_palette(top_file)
    swap = {TB_COLOURS[i]: palette[i] for i in TB_COLOURS}
    swap[(0, 0, 0)] = (0, 0, 0)

    im = Image.open(ppm).convert("RGB")
    px = im.load()
    for y in range(im.height):
        for x in range(im.width):
            c = px[x, y]
            if c not in swap:
                sys.exit("pixel %d,%d has colour %s the test bench does not write" % (x, y, c))
            px[x, y] = swap[c]
    im.resize((im.width * 2, im.height * 2), Image.NEAREST).save(out)
    print("wrote %s (%d x %d)" % (out, im.width * 2, im.height * 2))


if __name__ == "__main__":
    main()
