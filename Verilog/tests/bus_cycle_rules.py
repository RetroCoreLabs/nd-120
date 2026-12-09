#!/usr/bin/env python3
r"""
bus_cycle_rules.py - check named handshake rules on the bus-cycle text.

Reads the WaveJSON files that bus_wavedrom.py writes (one per kind of bus
cycle, e.g. Verilog/docs/bus-cycles/) and checks, for each kind, the order
rules the ND-100 bus manual gives for that handshake. Each rule has a name
and a source, so a failure says WHICH rule broke instead of only "the
picture is different" (plan: Verilog/docs/bus-waveform-docs-plan.md,
"How it works" point 4).

Usage:
    python3 bus_cycle_rules.py <dir with *.json> [--expect-fail]

Prints one line per rule checked, then "TB_RESULT: PASS" or
"TB_RESULT: FAIL". --expect-fail inverts the verdict (used by the self-test
that proves a broken cycle is caught).

How "after" is read: one wave character is one sysclk tick (25.43 ns on the
board). The RTL has no gate delays, so a cause and its answer can land on
the SAME tick. A rule "X after Y" therefore means "X is not EARLIER than Y"
(tick of X >= tick of Y). Where the manual says a line is already inactive
when another starts, the rule reads the level on that tick.

Sources (the manual is ND-06.016, NORD-100 Functional Description; the
summary with section numbers is Verilog/docs/nd100-bus-dma.md):
    V.4 Case 1/2  memory read/write data cycle   -> nd100-bus-dma.md 4.1-4.3
    III.2.4       IOX output / input             -> nd100-bus-dma.md 4.5, 7
    IV.2.2-2.4    IDENT                          -> nd100-bus-dma.md 7
    SEMRQ~        CPU board gates (no manual text): docs/nd-bus-interface-3202d.md
"""

import argparse
import glob
import json
import os
import sys


def levels(wave):
    """Expand a WaveJSON wave string into one character per tick.
    '.' and '|' repeat the previous tick ('|' marks a cut stretch)."""
    out = []
    for ch in wave:
        if ch in ".|":
            out.append(out[-1] if out else "x")
        else:
            out.append(ch)
    return out


def load(path):
    with open(path) as f:
        d = json.load(f)
    lanes = {}
    for s in d["signal"]:
        lanes[s["name"]] = levels(s["wave"])
    return lanes


class Cycle:
    def __init__(self, kind, lanes):
        self.kind = kind
        self.lanes = lanes

    def lane(self, prefix):
        """The lane whose label starts with prefix ('BDRY~' matches
        'BDRY~ in' and 'BDRY~ out'). None if the line never changed in
        this cycle (the converter leaves such lines out).

        An exact label ('BDRY~ in') gives that drawn lane only. A bare line
        name ('BDRY~') gives the wire itself: the AND of every lane drawn
        for it, because on the backplane BDRY~ is ONE wired-AND line. The
        pictures split it into what reached the CPU board ('in') and what
        the CPU board drove ('out', e.g. its own memory answering a DMA)."""
        if prefix in self.lanes:
            return self.lanes[prefix]
        parts = [v for name, v in self.lanes.items() if name.startswith(prefix + " ")]
        if not parts:
            return None
        out = []
        for i in range(len(parts[0])):
            lv = "1"
            for v in parts:
                if v[i] == "0":
                    lv = "0"
                elif v[i] != "1" and lv == "1":
                    lv = v[i]
            out.append(lv)
        return out

    def fall(self, prefix, n=1):
        """Tick of the n-th 1->0 edge, or None."""
        v = self.lane(prefix)
        if v is None:
            return None
        k = 0
        for i in range(1, len(v)):
            if v[i - 1] == "1" and v[i] == "0":
                k += 1
                if k == n:
                    return i
        return None

    def rise(self, prefix, after=0):
        """Tick of the first 0->1 edge at or after tick `after`, or None."""
        v = self.lane(prefix)
        if v is None:
            return None
        for i in range(max(after, 1), len(v)):
            if v[i - 1] == "0" and v[i] == "1":
                return i
        return None

    def at(self, prefix, tick):
        v = self.lane(prefix)
        if v is None or tick is None or tick >= len(v):
            return None
        return v[tick]


# A rule: (name, source, function(cycle) -> (ok, detail)).

def not_before(a_name, a, b_name, b):
    if a is None or b is None:
        return False, "%s at %s, %s at %s (an edge is missing)" % (a_name, a, b_name, b)
    return a >= b, "%s at tick %d, %s at tick %d" % (a_name, a, b_name, b)


def level_on(c, line, want, when_name, tick):
    lv = c.at(line, tick)
    if lv is None:
        return False, "%s missing or %s has no tick" % (line, when_name)
    return lv == want, "%s is %s on the tick %s (%d)" % (line, lv, when_name, tick)


def r_bapr_done_before_bdap(c):
    return level_on(c, "BAPR~", "1", "BDAP~ falls", c.fall("BDAP~"))


def r_bdry_after_bdap(c):
    return not_before("BDRY~ fall", c.fall("BDRY~"), "BDAP~ fall", c.fall("BDAP~"))


def r_bdap_release_after_bdry(c):
    return not_before("BDAP~ rise", c.rise("BDAP~", c.fall("BDAP~") or 0),
                      "BDRY~ fall", c.fall("BDRY~"))


def r_bdry_release_after_bdap(c):
    return not_before("BDRY~ rise", c.rise("BDRY~", c.fall("BDRY~") or 0),
                      "BDAP~ rise", c.rise("BDAP~", c.fall("BDAP~") or 0))


def r_binput_low_at_bapr(c):
    # BINPUT~ is an address-phase signal: memory latches the direction at
    # BAPR~. The figure's hatched stretch up to BDRY~ is "don't care"
    # (Ronny's ruling, nd100-bus-dma.md 10.6 E8), so only BAPR~ is checked.
    return level_on(c, "BINPUT~", "0", "BAPR~ falls", c.fall("BAPR~"))


def r_bmem_with_address(c):
    return not_before("BAPR~ fall", c.fall("BAPR~"), "BMEM~ fall", c.fall("BMEM~"))


def r_iox_bdry_after_bioxe(c):
    return not_before("BDRY~ fall", c.fall("BDRY~"), "BIOXE~ fall", c.fall("BIOXE~"))


def r_iox_bioxe_release_after_bdry(c):
    return not_before("BIOXE~ rise", c.rise("BIOXE~", c.fall("BIOXE~") or 0),
                      "BDRY~ fall", c.fall("BDRY~"))


def r_iox_bdry_release_after_bioxe(c):
    return not_before("BDRY~ rise", c.rise("BDRY~", c.fall("BDRY~") or 0),
                      "BIOXE~ rise", c.rise("BIOXE~", c.fall("BIOXE~") or 0))


def r_iox_bapr_done_before_bioxe(c):
    return level_on(c, "BAPR~", "1", "BIOXE~ falls", c.fall("BIOXE~"))


def r_binack_before_bdry(c):
    return not_before("BDRY~ fall", c.fall("BDRY~"), "BINACK~ fall", c.fall("BINACK~"))


def r_binack_after_binput(c):
    return not_before("BINACK~ fall", c.fall("BINACK~"), "BINPUT~ fall", c.fall("BINPUT~"))


def r_ident_token_after_bapr(c):
    return not_before("OUTIDENT~ fall", c.fall("OUTIDENT~"), "BAPR~ rise", c.rise("BAPR~"))


def r_ident_bdry_after_token(c):
    return not_before("BDRY~ fall", c.fall("BDRY~"), "OUTIDENT~ fall", c.fall("OUTIDENT~"))


def r_timeout_no_answer(c):
    v = c.lane("BDRY~ in")
    if v is None:
        return True, "no device pulled BDRY~"
    return "0" not in v, "BDRY~ in = %s" % "".join(v)


def r_timeout_berror_with_bdry(c):
    return not_before("BERROR~ fall", c.fall("BERROR~"), "BDRY~ out fall", c.fall("BDRY~ out"))


def r_sem_held_through_read(c):
    return level_on(c, "SEMRQ~", "0", "BDRY~ falls", c.fall("BDRY~"))


def r_sem_with_bmem(c):
    return not_before("SEMRQ~ fall", c.fall("SEMRQ~"), "BMEM~ fall", c.fall("BMEM~"))


V4 = "ND-06.016 V.4 (nd100-bus-dma.md 4.1-4.3)"
V4W = "ND-06.016 V.4 Case 2, Figure V.4.2 (nd100-bus-dma.md 10.6)"
III24 = "ND-06.016 III.2.4 (nd100-bus-dma.md 4.5, 7)"
IV2 = "ND-06.016 IV.2.2-2.4 (nd100-bus-dma.md 7)"
TOUT = "ND-06.016 II.4.2 (nd100-bus-dma.md 3.4)"
SEM = "CPU board SEMRQ~ gate (nd-bus-interface-3202d.md, Semaphore)"

MEM_RULES = [
    ("BMEM~ low by the time BAPR~ falls", V4, r_bmem_with_address),
    ("BAPR~ already high when BDAP~ falls", V4, r_bapr_done_before_bdap),
    ("BDRY~ falls after BDAP~ falls", V4, r_bdry_after_bdap),
    ("master releases BDAP~ after BDRY~ falls", V4, r_bdap_release_after_bdry),
    ("memory releases BDRY~ after BDAP~ is released", V4, r_bdry_release_after_bdap),
]
WRITE_RULES = [
    ("BINPUT~ low (write) when BAPR~ latches the address", V4W, r_binput_low_at_bapr),
]
IOX_RULES = [
    ("BAPR~ already high when BIOXE~ falls", III24, r_iox_bapr_done_before_bioxe),
    ("BDRY~ falls after BIOXE~ falls", III24, r_iox_bdry_after_bioxe),
    ("CPU releases BIOXE~ after BDRY~ falls", III24, r_iox_bioxe_release_after_bdry),
    ("device releases BDRY~ after BIOXE~ is released", III24, r_iox_bdry_release_after_bioxe),
]
IOX_READ_RULES = [
    ("CPU answers BINACK~ after the device's BINPUT~", III24, r_binack_after_binput),
    ("BDRY~ falls after BINACK~", III24, r_binack_before_bdry),
]
IDENT_RULES = [
    ("OUTIDENT~ token sent after BAPR~ ends", IV2, r_ident_token_after_bapr),
    ("BDRY~ falls after the OUTIDENT~ token", IV2, r_ident_bdry_after_token),
    ("CPU answers BINACK~ after the device's BINPUT~", IV2, r_binack_after_binput),
    ("BDRY~ falls after BINACK~", IV2, r_binack_before_bdry),
]
TIMEOUT_RULES = [
    ("no device answers BDRY~", TOUT, r_timeout_no_answer),
    ("BERROR~ comes with the CPU's own time-out BDRY~", TOUT, r_timeout_berror_with_bdry),
]
SEM_RULES = [
    ("SEMRQ~ falls with or after BMEM~", SEM, r_sem_with_bmem),
    ("SEMRQ~ still low when BDRY~ ends the read", SEM, r_sem_held_through_read),
]

RULES = {
    "mem_read": MEM_RULES,
    "mem_write": MEM_RULES + WRITE_RULES,
    "mem_read_semaphore": MEM_RULES + SEM_RULES,
    "dma_read": MEM_RULES,
    "dma_write": MEM_RULES + WRITE_RULES,
    "iox_write": IOX_RULES,
    "iox_read": IOX_RULES + IOX_READ_RULES,
    "ident": IDENT_RULES,
    "iox_read_timeout": TIMEOUT_RULES,
    "iox_write_timeout": TIMEOUT_RULES,
    "mem_read_timeout": TIMEOUT_RULES,
}

# Kinds with no handshake rule: refresh is driven by the CPU board's
# arbiter alone (BREF~ + BMEM~, nobody answers).
NO_RULES = {"refresh"}


def self_test():
    """Prove each rule family can FAIL: break known-good cycles on purpose
    and require the named rule to catch it. A checker that cannot fail
    proves nothing."""
    good = {
        "BAPR~": "1....0.1...........",
        "BMEM~": "1..0........1......",
        "BINPUT~": "1..0..........1....",
        "BDAP~": "1..........0..1....",
        "BDRY~ in": "1...........0..1...",
    }
    cases = [
        # (what is broken, lanes changed, rule name that must fail)
        ("BDRY~ answers before BDAP~", {"BDRY~ in": "1.........0.....1.."},
         "BDRY~ falls after BDAP~ falls"),
        ("master drops BDAP~ before BDRY~", {"BDAP~": "1.........01......."},
         "master releases BDAP~ after BDRY~ falls"),
        ("memory drops BDRY~ while BDAP~ is still low", {"BDRY~ in": "1...........01....."},
         "memory releases BDRY~ after BDAP~ is released"),
        ("BAPR~ still low when BDAP~ falls", {"BAPR~": "1....0......1......"},
         "BAPR~ already high when BDAP~ falls"),
        ("write without BINPUT~ at the address", {"BINPUT~": "1.................."},
         "BINPUT~ low (write) when BAPR~ latches the address"),
    ]
    bad = 0
    base = Cycle("mem_write", {k: levels(v) for k, v in good.items()})
    for name, fn_src, fn in RULES["mem_write"]:
        ok, detail = fn(base)
        if not ok:
            print("SELFTEST FAIL good cycle broke rule '%s': %s" % (name, detail))
            bad += 1
    for what, change, rule in cases:
        lanes = dict(good)
        lanes.update(change)
        c = Cycle("mem_write", {k: levels(v) for k, v in lanes.items()})
        hit = None
        for name, src, fn in RULES["mem_write"]:
            if name == rule:
                hit = fn(c)
        if hit is None or hit[0]:
            print("SELFTEST FAIL '%s' was not caught by '%s'" % (what, rule))
            bad += 1
        else:
            print("caught: %s -> '%s' (%s)" % (what, rule, hit[1]))
    print("TB_RESULT: %s" % ("FAIL" if bad else "PASS"))
    return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dir", nargs="?")
    ap.add_argument("--expect-fail", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if not a.dir:
        ap.error("give a directory, or --self-test")

    files = sorted(glob.glob(os.path.join(a.dir, "*.json")))
    if not files:
        print("no .json files in %s" % a.dir)
        print("TB_RESULT: FAIL")
        return 1
    bad = 0
    checked = 0
    for path in files:
        kind = os.path.splitext(os.path.basename(path))[0]
        if kind in NO_RULES:
            continue
        rules = RULES.get(kind)
        if rules is None:
            # A new kind must get rules before it can pass: never skip quietly.
            print("FAIL %-20s no rules written for this cycle kind" % kind)
            bad += 1
            continue
        c = Cycle(kind, load(path))
        for name, src, fn in rules:
            ok, detail = fn(c)
            checked += 1
            if not ok:
                bad += 1
            print("%s %-20s %s: %s  [%s]" % ("ok  " if ok else "FAIL", kind, name, detail, src))
    print("%d rules checked, %d failed" % (checked, bad))
    failed = bad > 0
    if a.expect_fail:
        failed = not failed
    print("TB_RESULT: %s" % ("FAIL" if failed else "PASS"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
