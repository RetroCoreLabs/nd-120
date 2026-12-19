#!/usr/bin/env python3
r"""
memcard_wavedrom.py - draw every bus cycle of the ND-bus memory card
(ND-BUS-DEVICES/MEMCARD/circuit/ND_BUS_MEMCARD.v) from RECORDED machine runs.
Nothing is typed by hand: each picture is cut from the CSVs written by
Verilog/sim/examples/memcard_wave_probe.py (the ND-120 CPU and the bus test
device are the bus masters).

Lanes are recorded at the card's ports:
  - the bus lines as the card sees them, WITHOUT the card's own drive
    (BMEM~ BAPR~ BINPUT~ BDAP~ BIOXE~, BREF~, and BD~ from the other agents);
  - what the card itself drives: BD~, BDRY~, BPERR~;
  - the card's ECC control register ECCR (not a bus line).
All bus lines are active low and drawn at their real level. BD values are the
logic level (the inverse of the line), in octal. One column = one sysclk tick
(25.43 ns on the real 3202D board, 39.3216 MHz; the RTL has no gate delays).
A long unchanged stretch is cut and drawn as '|'.

Every picture is CHECKED against named rules before it is written; a rule that
fails stops the run with "TB_RESULT: FAIL (...)":
  - the card answers exactly the cycles it should (its range, ECCR) and drives
    nothing at all in the others;
  - read data (and BPERR~ + error code) are on BD~ at least one tick BEFORE
    BDRY~, and stay unchanged until the master takes BDAP~ away;
  - the card lets go of BD~, BDRY~ and BPERR~ after BDAP~ (memory) or BIOXE~
    (IOX) goes away;
  - read data, error code and BPERR~ equal the ND-06.015 5.8.1 test-bit table
    and the ANY / DIS rules (expected values below, from the manual);
  - ECCR takes the value written by IOX 100115.

Output (strict JSON, fixed key order, no paths or run times inside):
  <out>/<name>.json (+ .svg with --svg) for each picture, and
  <out>/cycles.txt  the measured edge times of every picture, in ticks.
Usage: python3 memcard_wavedrom.py <csv dir> --out <dir> [--svg]
"""
import argparse
import csv
import json
import os
import sys

CARD = "ND120_TOP.CORE.gen_memcard.BUS_MEMCARD."
BREF = "ND120_TOP.CORE.BREF_n"
ALL24 = 0o77777777
TICK_NS = 25.43
CUT = 6          # an unchanged stretch longer than this is cut to '|'


def fail(msg):
    print("TB_RESULT: FAIL (%s)" % msg)
    sys.exit(1)


def load(path):
    if not os.path.exists(path):
        fail("recording missing: %s" % os.path.basename(path))
    seen = {}
    with open(path, newline="") as f:
        rd = csv.reader(f)
        head = next(rd)
        for r in rd:
            if len(r) != len(head):
                continue   # a cut-off last line
            row = {h: int(v, 10 if h == "tick" else 8) for h, v in zip(head, r)}
            seen[row["tick"]] = row   # windows may overlap: one row per tick
    for c in ("BD_n", "BMEM_n", "BAPR_n", "BINPUT_n", "BDAP_n", "BIOXE_n",
              "BD_n_OUT", "BDRY_n_OUT", "BPERR_n_OUT", "eccr"):
        if CARD + c not in head:
            fail("column missing from %s: %s" % (os.path.basename(path), c))
    return [seen[t] for t in sorted(seen)]


def g(row, name):
    return row[BREF] if name == "BREF_n" else row[CARD + name]


class Cycle:
    """One bus cycle as the card saw it, from its BAPR~ fall to the moment every
    handshake line is free again (or the recording window ends)."""

    def __init__(self, rows, i):
        self.rows = rows
        self.s = i
        r = rows[i]
        self.mem = g(r, "BMEM_n") == 0
        self.addr = (~g(r, "BD_n")) & (ALL24 if self.mem else 0o177777)
        self.read = g(r, "BINPUT_n") == 1   # memory: BINPUT~ high = read
        busy = False
        e = i
        for k in range(i + 1, len(rows)):
            if rows[k]["tick"] != rows[k - 1]["tick"] + 1:
                break   # end of this recording window
            e = k
            rk = rows[k]
            if g(rk, "BDAP_n") == 0 or g(rk, "BIOXE_n") == 0:
                busy = True
            free = (g(rk, "BDAP_n") and g(rk, "BIOXE_n") and g(rk, "BDRY_n_OUT")
                    and g(rk, "BPERR_n_OUT") and g(rk, "BAPR_n")
                    and g(rk, "BD_n_OUT") == ALL24)
            if busy and free:
                break
        self.e = e

    def first(self, name, want, start=None):
        for k in range(self.s if start is None else start, self.e + 1):
            if g(self.rows[k], name) == want:
                return k
        return None

    def t(self, k):
        return None if k is None else self.rows[k]["tick"] - self.rows[self.s]["tick"]

    def answered(self):
        return self.first("BDRY_n_OUT", 0) is not None

    def card_silent(self):
        for k in range(self.s, self.e + 1):
            r = self.rows[k]
            if (g(r, "BDRY_n_OUT") == 0 or g(r, "BPERR_n_OUT") == 0
                    or g(r, "BD_n_OUT") != ALL24):
                return False
        return True


def cycles(rows):
    out = []
    for i in range(1, len(rows)):
        if (g(rows[i], "BAPR_n") == 0 and g(rows[i - 1], "BAPR_n") == 1
                and rows[i]["tick"] == rows[i - 1]["tick"] + 1):
            out.append(Cycle(rows, i))
    return out


# ---- rules -----------------------------------------------------------------
def rule_read(c, name, want_data, want_perr, want_code):
    k_bdry = c.first("BDRY_n_OUT", 0)
    k_bd = None
    for k in range(c.s, c.e + 1):
        if g(c.rows[k], "BD_n_OUT") != ALL24:
            k_bd = k
            break
    k_rel = c.first("BDAP_n", 1, k_bdry)
    if k_bd is None and want_data == 0 and not want_perr and want_code == 0 and k_bdry:
        # a word of all zeros IS the released level on a wired-AND bus (BD~ high):
        # driving it and not driving it look the same, so take it from BDRY~
        k_bd = k_bdry - 1
    if None in (k_bdry, k_bd, k_rel):
        fail("%s: read not answered (BDRY %r, data %r, BDAP off %r)" % (name, k_bdry, k_bd, k_rel))
    if not k_bd < k_bdry:
        fail("%s: data on BD~ at %d, not before BDRY~ at %d" % (name, c.t(k_bd), c.t(k_bdry)))
    word = (~g(c.rows[k_bd], "BD_n_OUT")) & ALL24
    perr = g(c.rows[k_bd], "BPERR_n_OUT") == 0
    for k in range(k_bd, k_rel):
        r = c.rows[k]
        if (~g(r, "BD_n_OUT")) & ALL24 != word or (g(r, "BPERR_n_OUT") == 0) != perr:
            fail("%s: data or BPERR~ changed at %d, before BDAP~ went away at %d"
                 % (name, c.t(k), c.t(k_rel)))
        if k >= k_bdry and g(r, "BDRY_n_OUT") != 0:
            fail("%s: BDRY~ let go at %d, before BDAP~ went away" % (name, c.t(k)))
    data, code = word & 0o177777, (word >> 16) & 0o77
    if data != want_data or perr != want_perr or code != want_code:
        fail("%s: data %06o BPERR %d code %02o, manual says %06o %d %02o"
             % (name, data, perr, code, want_data, want_perr, want_code))
    if word >> 22:
        fail("%s: card drove BD22/BD23 (%08o)" % (name, word))
    if c.first("BDRY_n_OUT", 1, k_bdry) is None:
        fail("%s: card never let go of BDRY~" % name)


def rule_write(c, name):
    k_dap = c.first("BDAP_n", 0)
    k_bdry = c.first("BDRY_n_OUT", 0)
    if k_dap is None or k_bdry is None or k_bdry < k_dap:
        fail("%s: write not answered after BDAP~ (BDAP %r, BDRY %r)" % (name, k_dap, k_bdry))
    for k in range(c.s, c.e + 1):
        if g(c.rows[k], "BD_n_OUT") != ALL24 or g(c.rows[k], "BPERR_n_OUT") == 0:
            fail("%s: card drove BD~ or BPERR~ in a write" % name)
    if c.first("BDRY_n_OUT", 1, k_bdry) is None:
        fail("%s: card never let go of BDRY~" % name)


def rule_silent(c, name):
    if not c.card_silent():
        fail("%s: the card drove the bus in a cycle that is not its own" % name)


def rule_eccr(c, name, want):
    k_iox = c.first("BIOXE_n", 0)
    k_bdry = c.first("BDRY_n_OUT", 0)
    if k_iox is None or k_bdry is None or k_bdry < k_iox:
        fail("%s: IOX 100115 not answered" % name)
    if g(c.rows[c.e], "eccr") != want:
        fail("%s: ECCR %02o after the write, want %02o" % (name, g(c.rows[c.e], "eccr"), want))
    for k in range(c.s, c.e + 1):
        if g(c.rows[k], "BD_n_OUT") != ALL24 or g(c.rows[k], "BPERR_n_OUT") == 0:
            fail("%s: card drove BD~ or BPERR~ in the ECCR write" % name)


# ---- drawing -----------------------------------------------------------------
def compress(rows, keys):
    """Indices of the rows to draw; None marks a cut ('|')."""
    out, run = [], 0
    for i, r in enumerate(rows):
        same = i > 0 and all(r[k] == rows[i - 1][k] for k in keys)
        run = run + 1 if same else 0
        if run < CUT:
            out.append(i)
        elif run == CUT:
            out.append(None)
    return out


def bit_wave(vals):
    out, prev = [], None
    for v in vals:
        if v is None:
            out.append("|")
            continue
        out.append("." if v == prev else str(v))
        prev = v
    return "".join(out)


def bus_wave(vals, colour, released):
    wave, data, prev = [], [], "start"
    for v in vals:
        if v is None:
            wave.append("|")
            continue
        key = None if v == released else v
        if key == prev:
            wave.append(".")
        elif key is None:
            wave.append("z")
        else:
            wave.append(colour)
            data.append("%o" % ((~v & ALL24) if released == ALL24 else v))
        prev = key
    return "".join(wave), data


LANES = [  # (label, column, kind)
    ("BMEM~", "BMEM_n", "bit"),
    ("BAPR~", "BAPR_n", "bit"),
    ("BINPUT~", "BINPUT_n", "bit"),
    ("BDAP~", "BDAP_n", "bit"),
    ("BIOXE~", "BIOXE_n", "bit"),
    ("BREF~", "BREF_n", "bit"),
    ("BD~ from master", "BD_n", "bd3"),
    ("BD~ card drives", "BD_n_OUT", "bd4"),
    ("BDRY~ card drives", "BDRY_n_OUT", "bit"),
    ("BPERR~ card drives", "BPERR_n_OUT", "bit"),
    ("ECCR (in card)", "eccr", "reg"),
]


def draw(rows, s, e, title, note, skip=()):
    w0, w1 = max(0, s - 3), e + 3
    win = [r for r in rows[w0:w1 + 1]]
    # stop at a gap between recording windows
    for k in range(1, len(win)):
        if win[k]["tick"] != win[k - 1]["tick"] + 1:
            win = win[:k]
            break
    keys = [CARD + c for _, c, _ in LANES if c != "BREF_n"] + [BREF]
    idx = compress(win, keys)
    cut = sum(1 for i in idx if i is None)
    sig = [[], [], []]
    for lab, col, kind in LANES:
        if lab in skip:
            continue
        vals = [None if i is None else g(win[i], col) for i in idx]
        if kind == "bit":
            lane = {"name": lab, "wave": bit_wave(vals)}
        elif kind == "reg":
            wv, dt = bus_wave(vals, "5", None)
            lane = {"name": lab, "wave": wv, "data": dt}
        else:
            wv, dt = bus_wave(vals, kind[2], ALL24)
            lane = {"name": lab, "wave": wv, "data": dt}
        if "data" in lane and len(lane["data"]) != sum(ch in "=23456789" for ch in lane["wave"]):
            fail("data label count wrong in %s / %s" % (title, lab))
        group = 2 if kind == "reg" else (1 if "card" in lab else 0)
        sig[group].append(lane)
    doc = {
        "signal": [["bus, other agents"] + sig[0], {}, ["memory card"] + sig[1] + sig[2]],
        "head": {"text": title},
        "foot": {"text": "Recorded in simulation. 1 tick = %.2f ns. Active low, real level; BD = logic level, octal.%s"
                         % (TICK_NS, " | = stretch cut." if cut else "")},
        "config": {"hscale": 1 if len(idx) > 40 else 2},
    }
    return doc


def timeline(c):
    """Edge times in ticks from the BAPR~ fall, for cycles.txt and the foot."""
    parts = []
    for lab, col, want, after in (
            ("BDAP~ low", "BDAP_n", 0, None), ("BIOXE~ low", "BIOXE_n", 0, None),
            ("BDRY~ low", "BDRY_n_OUT", 0, None), ("BDAP~ high", "BDAP_n", 1, "BDAP_n"),
            ("BIOXE~ high", "BIOXE_n", 1, "BIOXE_n"), ("BDRY~ high", "BDRY_n_OUT", 1, "BDRY_n_OUT")):
        start = c.first(after, 0) if after else None
        if after and start is None:
            continue
        k = c.first(col, want, start)
        if k is not None:
            parts.append("%s +%d" % (lab, c.t(k)))
    for k in range(c.s, c.e + 1):
        if g(c.rows[k], "BD_n_OUT") != ALL24:
            parts.append("card data on BD~ +%d" % c.t(k))
            break
    k = c.first("BPERR_n_OUT", 0)
    if k is not None:
        parts.append("BPERR~ low +%d" % c.t(k))
    parts.append("cycle end +%d" % c.t(c.e))
    return ", ".join(parts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csvdir")
    ap.add_argument("--out", required=True)
    ap.add_argument("--svg", action="store_true")
    a = ap.parse_args()

    def rec(name):
        rows = load(os.path.join(a.csvdir, "memcard_%s.csv" % name))
        return rows, cycles(rows)

    pics = []   # (file name, rows, cycle, title, note)

    def card_cycles(cs, mem=None):
        return [c for c in cs if mem is None or c.mem == mem]

    # --- rw: write then read 054321 at 14000000 ---------------------------
    rows, cs = rec("rw")
    mc = [c for c in cs if c.mem and c.addr == 0o14000000]
    if len(mc) != 2 or mc[0].read or not mc[1].read:
        fail("rw: want one write and one read at 14000000, got %d cycles" % len(mc))
    rule_write(mc[0], "mem_write")
    rule_read(mc[1], "mem_read", 0o054321, False, 0)
    pics += [("mem_write", rows, mc[0], "Memory write: CPU writes 054321 to 14000000",
              "The card takes the word while BDAP~ is low and answers BDRY~."),
             ("mem_read", rows, mc[1], "Memory read: CPU reads 14000000 (054321)",
              "Data on BD~ one tick before BDRY~, held until BDAP~ goes high.")]

    # --- range: 14200000 = UL, nobody answers -----------------------------
    rows, cs = rec("range")
    mc = [c for c in cs if c.mem and c.addr == 0o14200000]
    if len(mc) != 2:
        fail("range: want a write and a read at 14200000, got %d" % len(mc))
    for c, n in zip(mc, ("mem_write_out_of_range", "mem_read_out_of_range")):
        rule_silent(c, n)
        if c.answered():
            fail("%s: card answered" % n)
    pics += [("mem_write_out_of_range", rows, mc[0],
              "Memory write to 14200000 (the card's upper limit): not answered",
              "Outside LL..UL-1 the card drives nothing; the CPU ends the cycle on its time-out "
              "(IIC 11, memory out of range)."),
             ("mem_read_out_of_range", rows, mc[1],
              "Memory read of 14200000 (the card's upper limit): not answered",
              "Outside LL..UL-1 the card drives nothing; the CPU ends the cycle on its time-out "
              "(IIC 11, memory out of range).")]

    # --- ECC cases: IOX ECCR, write 0, IOX ECCR, read ----------------------
    # expected values: ND-06.015 5.8.1 test-bit table and the ANY/DIS rules
    cases = [
        ("ecc_any", 0o11, 0o04, 0o000001, True, 0o03,
         "mem_read_single_error_any",
         "Read with a single error, ECCR 4 (ANY): corrected and REPORTED",
         "Word written with ECCR 11 (DIS + 0TST). Data bit 0 corrected (000001), BPERR~ "
         "low and code 03 (E0) on BD16-21 with the data: the SINTRAN memory-type probe."),
        ("ecc_quiet", 0o11, 0o00, 0o000001, False, 0,
         "mem_read_single_error_quiet",
         "Read with a single error, ECCR 0: corrected, NOT reported",
         "Same word; without ANY a single error is corrected silently: no BPERR~, code 0."),
        ("ecc_fatal", 0o13, 0o00, 0o000000, True, 0o77,
         "mem_read_fatal_error",
         "Read with a multiple error, ECCR 0: REPORTED as FATAL",
         "Word written with ECCR 13 (DIS + 15TST + 0TST): code 77 (FATAL + syndrome 37) "
         "with BPERR~; the data is not corrected."),
        ("ecc_dis", 0o11, 0o10, 0o000000, False, 0,
         "mem_read_ecc_disabled",
         "Read with ECCR 10 (DIS): no correction, nothing reported",
         "Same word as the single-error case: the raw stored data 000000, no BPERR~."),
    ]
    for scen, e_w, e_r, d, perr, code, fname, title, note in cases:
        rows, cs = rec(scen)
        seq = [c for c in cs if (c.mem and c.addr == 0o14000020) or
               (not c.mem and c.addr == 0o100115)]
        kinds = ["m%s" % ("r" if c.read else "w") if c.mem else "x" for c in seq]
        if kinds[:4] != ["x", "mw", "x", "mr"]:
            fail("%s: cycle order %r, want IOX, write, IOX, read" % (scen, kinds))
        rule_eccr(seq[0], scen + " ECCR", e_w)
        rule_write(seq[1], scen + " write")
        rule_eccr(seq[2], scen + " ECCR", e_r)
        rule_read(seq[3], scen + " read", d, perr, code)
        if scen == "ecc_any":
            pics += [("eccr_write", rows, seq[0],
                      "IOX write to 100115 (TRR ECCR): ECCR := 11",
                      "The card takes BD0-4 into ECCR when BIOXE~ falls and answers BDRY~ until "
                      "BIOXE~ goes high. Every memory card on the bus does this at once."),
                     ("mem_write_test_bits", rows, seq[1],
                      "Memory write of 000000 with ECCR 11 (DIS + 0TST)",
                      "0TST makes the check bits as if data bit 0 were 1; the 16 data bits are "
                      "stored unchanged. On the bus it is an ordinary write.")]
        pics.append((fname, rows, seq[3], title, note))

    # --- IOXT 100115 / 100114 / 100116 -------------------------------------
    rows, cs = rec("ioxt")
    io = [c for c in cs if not c.mem and c.addr in (0o100114, 0o100115, 0o100116)]
    if [c.addr for c in io] != [0o100115, 0o100114, 0o100116]:
        fail("ioxt: IOX cycles %r" % ["%o" % c.addr for c in io])
    rule_eccr(io[0], "ioxt 100115", 0)
    rule_silent(io[1], "ioxt 100114")
    rule_silent(io[2], "ioxt 100116")
    pics += [("ioxt_100115", rows, io[0], "IOXT 100115 (A = 0): ECCR := 0, answered",
              "The same IOX as TRR ECCR; ECCR is the only IOX address the card answers."),
             ("ioxt_100114", rows, io[1], "IOXT 100114: not answered",
              "Not an ECCR address: the card drives nothing; the CPU ends the IOX on its "
              "time-out."),
             ("ioxt_100116", rows, io[2], "IOXT 100116: not answered",
              "Not an ECCR address: the card drives nothing; the CPU ends the IOX on its "
              "time-out.")]

    # --- DMA by the bus test device ------------------------------------------
    rows, cs = rec("dma")
    mc = [c for c in cs if c.mem and 0o14000100 <= c.addr <= 0o14000103]
    w = [c for c in mc if not c.read]
    r = [c for c in mc if c.read]
    if len(w) != 4 or len(r) != 4:
        fail("dma: %d writes and %d reads, want 4 and 4" % (len(w), len(r)))
    for i, c in enumerate(w):
        rule_write(c, "dma write %d" % i)
    for i, c in enumerate(r):
        rule_read(c, "dma read %d" % i, 0o013570 + (c.addr - 0o14000100), False, 0)
    pics += [("dma_write", rows, w[0], "DMA write: the bus test device writes 013570 to 14000100",
              "Same handshake as a CPU write; the master is a DMA device."),
             ("dma_read", rows, r[0], "DMA read: the bus test device reads 14000100 (013570)",
              "Same handshake as a CPU read; the master is a DMA device.")]

    # --- refresh ---------------------------------------------------------------
    rows = load(os.path.join(a.csvdir, "memcard_refresh.csv"))
    k = None
    for i in range(1, len(rows)):
        if g(rows[i], "BREF_n") == 0 and g(rows[i - 1], "BREF_n") == 1:
            k = i
            break
    if k is None:
        fail("refresh: no BREF~ fall recorded")
    e = k
    while e + 1 < len(rows) and (g(rows[e], "BREF_n") == 0 or g(rows[e], "BMEM_n") == 0):
        e += 1
    for i in range(k, e + 1):
        if (g(rows[i], "BD_n_OUT") != ALL24 or g(rows[i], "BDRY_n_OUT") == 0
                or g(rows[i], "BPERR_n_OUT") == 0):
            fail("refresh: the card drove the bus in a refresh cycle")
    refresh = (rows, k, e)

    # --- write -------------------------------------------------------------------
    os.makedirs(a.out, exist_ok=True)
    lines = []
    written = []
    for fname, rws, c, title, note in pics:
        tl = timeline(c)
        skip = ["BREF~"]
        if c.mem:
            skip.append("BIOXE~")
        else:
            skip.append("BMEM~")
        doc = draw(rws, c.s, c.e, title, note + " Ticks from the BAPR~ fall: " + tl + ".", skip)
        written.append((fname, doc))
        lines.append("%-28s %s" % (fname, tl))
    rws, k, e = refresh
    doc = draw(rws, k, e, "Refresh cycle (BMEM~ + BREF~, no BAPR~): not answered by the card",
               "The CPU board's own memory PAL 44310D answers refresh; the card drives nothing.",
               ["BIOXE~", "BINPUT~", "BAPR~", "BDAP~"])
    written.append(("refresh", doc))
    lines.append("%-28s BREF~ low for %d ticks, card silent" % ("refresh", e - k + 1))

    for fname, doc in written:
        with open(os.path.join(a.out, fname + ".json"), "w", newline="\n") as f:
            json.dump(doc, f, indent=1)
            f.write("\n")
        if a.svg:
            import wavedrom
            wavedrom.render(json.dumps(doc)).saveas(os.path.join(a.out, fname + ".svg"))
    with open(os.path.join(a.out, "cycles.txt"), "w", newline="\n") as f:
        f.write("# edge times in sysclk ticks from the BAPR~ fall, recorded at the card\n")
        f.write("\n".join(lines) + "\n")
    print("\n".join(lines))
    print("%d pictures" % len(written))
    print("TB_RESULT: PASS")


if __name__ == "__main__":
    main()
