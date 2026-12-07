#!/usr/bin/env python3
"""Turn the TDV 2200/9 S attribute PROM U55 into rtl/tdv_attr_prom.v.

    python3 tdv2200_u55_from_retrocore.py "<path to>/Tdv2215Roms.cs"

THE SOURCE. U55 (961127, an 82S131 512 x 4 PROM) is the same chip on the
TDV 2215 and the TDV 2200/9 S (RetroCore tdv2200-9s-hardware-facts.md, the
ROM dump MD5 list: "both the same as the TDV 2215's chips"). RetroCore keeps
the dump as the byte array `U55` in the TDV 2215 package's Tdv2215Roms.cs;
this script reads that array, checks it is 512 entries and that its MD5 is
the one the facts file gives (da55c95b991b2360f144ed4d3f61df85), and writes
the table as Verilog. The generated file is committed so the RTL builds
without RetroCore at hand. Do not hand-edit rtl/tdv_attr_prom.v.
It also writes font/tdv_u55.hex (512 lines, one hex digit each), which
sim/text_screen_tdv_tb.v reads on its own to check the drawing.

ADDRESS AND DATA (RetroCore TdvDisplay.cs, read from the board):
    A0     BLKFRQ  blink phase
    A1-A4  the cell's attribute, low four bits
    A5     UNLIEN  the underline scan line (scan 11)
    A6     /CURSEN high when the cursor is NOT on this cell
    A7     VON     video on
    A8     BKCUR   block cursor (0 = line cursor)
    D0     ELONG   double width
    D1     INVERT  the dot stream inverted
    D2     high while the dot stream is shown (low = INVIS)
    D3     high for normal intensity (low = LOWINT)
"""

import hashlib
import os
import re
import sys

EXPECTED_MD5 = "da55c95b991b2360f144ed4d3f61df85"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    text = open(sys.argv[1], encoding="utf-8").read()
    m = re.search(r"byte\[\]\s+U55\s*=\s*new\s+byte\[\]\s*\{(.*?)\}", text, re.S)
    if not m:
        sys.exit("no U55 array in %s" % sys.argv[1])
    data = bytes(int(v, 16) for v in re.findall(r"0x([0-9a-fA-F]{2})", m.group(1)))
    if len(data) != 512:
        sys.exit("expected 512 entries, got %d" % len(data))
    md5 = hashlib.md5(data).hexdigest()
    if md5 != EXPECTED_MD5:
        sys.exit("U55 MD5 is %s, the facts file says %s" % (md5, EXPECTED_MD5))

    lines = []
    lines.append("//============================================================================")
    lines.append("//! TDV 2200/9 S attribute PROM U55 (961127, 82S131, 512 x 4) - GENERATED")
    lines.append("//!")
    lines.append("//! Made by font/tdv2200_u55_from_retrocore.py from RetroCore's dump")
    lines.append("//! (MD5 %s, the value in RetroCore's" % md5)
    lines.append("//! tdv2200-9s-hardware-facts.md). Do not hand-edit.")
    lines.append("//!")
    lines.append("//! Address: [0] BLKFRQ blink phase, [4:1] the cell's attribute low four")
    lines.append("//! bits, [5] UNLIEN underline scan, [6] /CURSEN (1 = cursor NOT here),")
    lines.append("//! [7] VON video on, [8] BKCUR block cursor.")
    lines.append("//! Data: [0] ELONG double width, [1] INVERT, [2] 1 = dots shown (0 =")
    lines.append("//! INVIS), [3] 1 = normal intensity (0 = LOWINT).")
    lines.append("//! One clock of latency, registered output, like the font ROM beside it.")
    lines.append("//============================================================================")
    lines.append("")
    lines.append("`default_nettype none")
    lines.append("")
    lines.append("module tdv_attr_prom (")
    lines.append("    input  wire       clk,   //! pixel clock")
    lines.append("    input  wire [8:0] addr,  //! see the header")
    lines.append("    output reg  [3:0] data   //! valid one clock later")
    lines.append(");")
    lines.append("")
    lines.append("  always @(posedge clk) begin")
    lines.append("    case (addr)")
    for a, v in enumerate(data):
        lines.append("      9'h%03X: data <= 4'h%X;" % (a, v & 0x0F))
    lines.append("      default: data <= 4'h0;")
    lines.append("    endcase")
    lines.append("  end")
    lines.append("")
    lines.append("endmodule")
    lines.append("")
    lines.append("`default_nettype wire")
    lines.append("")

    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "rtl", "tdv_attr_prom.v")
    with open(out, "w", newline="\n") as f:
        f.write("\n".join(lines))
    hexpath = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tdv_u55.hex")
    with open(hexpath, "w", newline="\n") as f:
        f.write("".join("%X\n" % (v & 0x0F) for v in data))
    print("wrote %s and %s (MD5 %s)" % (os.path.normpath(out), os.path.normpath(hexpath), md5))


if __name__ == "__main__":
    main()
