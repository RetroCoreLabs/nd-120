#!/usr/bin/env python3
###############################################################################
# check_alu_bus_operand.py - no microword reads the IDB as an ALU operand
# while the ALU drives the IDB.
#
# Inside the DELILAH gate array the ALU output mux drives the internal bus
# (FIDBO) and the ALU reads the bus back (FIDBI) as its D operand. With the
# bus source "ALU" selected (microword field CSIDBS, bits 41:37, code 0) the
# ALU output is on the bus; an ALU function that takes D as an operand in that
# same microword would feed the ALU its own result. The FPGA timing rules in
# fpga/nexys4ddr/nd120_timing.xdc leave that trip untimed (out of the ALU,
# over the bus, into the ALU a second time). This check is what makes that
# rule true: it fails the day a microcode image holds such a word.
#
# Method, from the files only:
#   - the two PROM images in Code/Microcode are put together into 64-bit
#     microwords exactly as gen_wcs_image.py does (PROM byte index =
#     address * 4 + RF, 45132L = low byte, 45133L = high byte);
#   - the assembler listing gives, per address, the ALU function name
#     (ALUF,<name>) and the bus source name (IDBS,<name>); from the words that
#     name exactly one of each, the ALU field (bits 63:55) is mapped to its
#     function name and the bus source field to its source name;
#   - a function name uses the D operand when it holds a D outside the words
#     AND and MASK (PASSD, Q-D, ANDDA, D+1, ...).
#
# The check FAILS when:
#   - bus source code 0 is not named ALU by the listing (the mapping moved);
#   - one ALU field code is named both by a D function and a non-D function;
#   - a word with bus source code 0 has an ALU field code the listing never
#     names (then nothing is known about it);
#   - a word with bus source code 0 has a D-operand ALU function.
#
# Run: make test-alu-bus-operand   (Verilog/tests; registered in
#      run_all_tests.sh with pass pattern "TB_RESULT: PASS")
###############################################################################
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MC = os.path.normpath(os.path.join(HERE, "..", "..", "Code", "Microcode"))
LISTING = "ND-120-DELILAH-L.LISTING.txt"
ALL_ONES = (1 << 64) - 1


def read_bytes(name):
    with open(os.path.join(MC, name)) as f:
        vals = [int(t, 16) for t in f.read().split()]
    if len(vals) != 32768:
        raise SystemExit("TB_RESULT: FAIL (%s: expected 32768 bytes, got %d)" % (name, len(vals)))
    return vals


def microwords():
    lo = read_bytes("AM27256_45132L.hex")
    hi = read_bytes("AM27256_45133L.hex")
    words = []
    for lua in range(8192):
        w = 0
        for rf in range(4):
            idx = lua * 4 + rf
            w |= ((hi[idx] << 8) | lo[idx]) << (16 * rf)
        words.append(w)
    return words


def listing_statements():
    """address (int) -> text of the FIRST statement at that address."""
    text = {}
    order = []
    with open(os.path.join(MC, LISTING), encoding="latin-1") as f:
        for line in f:
            m = re.match(r"\s*\d+\s+(\d{6})\s(.*)", line)
            if not m:
                continue
            a = int(m.group(1), 8)
            if a not in text:
                text[a] = ""
                order.append(a)
            text[a] += " " + m.group(2).split("%")[0]
    return [(a, text[a].split(";")[0]) for a in order]


def uses_d(name):
    return "D" in name.replace("AND", "").replace("MASK", "")


def main():
    words = microwords()
    alu_names = {}    # ALU field code -> set of function names
    idbs_names = {}   # bus source code -> set of source names
    for a, stmt in listing_statements():
        if a >= len(words):
            continue
        w = words[a]
        srcs = re.findall(r"IDBS,([A-Z0-9]+)", stmt)
        funs = re.findall(r"ALUF,([A-Z0-9+\-]+)", stmt)
        if len(srcs) == 1:
            idbs_names.setdefault((w >> 37) & 31, {}).setdefault(srcs[0], 0)
            idbs_names[(w >> 37) & 31][srcs[0]] += 1
        if len(funs) == 1:
            alu_names.setdefault((w >> 55) & 511, set()).add(funs[0])

    errors = []

    zero = idbs_names.get(0, {})
    if not zero or max(zero, key=zero.get) != "ALU":
        errors.append("bus source code 0 is not named ALU by the listing: %r" % zero)

    d_codes = set()
    for code in sorted(alu_names):
        kinds = {uses_d(n) for n in alu_names[code]}
        if len(kinds) > 1:
            errors.append("ALU field code %03o is named by D and non-D functions: %s"
                          % (code, sorted(alu_names[code])))
        if True in kinds:
            d_codes.add(code)

    checked = 0
    for lua in range(len(words)):
        w = words[lua]
        if w == 0 or w == ALL_ONES:
            continue                      # not programmed
        if (w >> 37) & 31 != 0:
            continue
        checked += 1
        code = (w >> 55) & 511
        if code not in alu_names:
            errors.append("word %06o: bus source ALU, ALU field code %03o has no name in the listing"
                          % (lua, code))
        elif code in d_codes:
            errors.append("word %06o: bus source ALU and ALU function %s takes the bus as operand"
                          % (lua, sorted(alu_names[code])[0]))

    for e in errors[:40]:
        print("FAIL: " + e)
    if errors:
        print("TB_RESULT: FAIL (%d faults in %d words with bus source ALU)" % (len(errors), checked))
        return 1
    print("TB_RESULT: PASS (%d words with bus source ALU, %d ALU field codes named, %d of them take the bus as operand, none together)"
          % (checked, len(alu_names), len(d_codes)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
