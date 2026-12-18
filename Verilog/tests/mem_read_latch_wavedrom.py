#!/usr/bin/env python3
r"""
mem_read_latch_wavedrom.py - draw how the ND-120 CPU board takes the read word from
a memory card on the ND bus, from a RECORDED simulation run (nothing typed by hand).

Input: the CSV written by Verilog/sim/examples/mem_read_latch_probe.py (one row per
sysclk tick, values in octal; in the simulation sysclk = OSC, 1 tick = 25.43 ns on the
real board, 39.3216 MHz crystal; the RTL has no gate delays).

Output (strict JSON, fixed order, no paths or times inside):
    <out>/mem_read_cpu_latch.json   WaveJSON of the first CPU memory READ in the run
    <out>/mem_read_cpu_latch.svg    with --svg (Python package "wavedrom")

Checks, read from the recording, that fail loudly:
  - the order BDRY~ low -> BDRY25~ low -> DSTB~ rises -> BDAP~ high -> BDRY~ high;
  - DSTB~ rises (word stored) BEFORE BDAP~ goes high (card released);
  - the word on CD at the DSTB~ rise equals the data the card drove on BD0-15.

Usage: python3 mem_read_latch_wavedrom.py <mem_read_latch.csv> --out <dir> [--svg]
"""
import argparse
import csv
import json
import os
import sys

TOP = "ND120_TOP."
CORE = TOP + "CORE."
BIF = CORE + "CPU_BOARD.BIF"
ALL24 = 0o77777777

LINES = [  # (label, columns ANDed: every driver of that wired-AND line)
    ("BAPR~", [TOP + "BAPR_n_OUT"]),
    ("BMEM~", [TOP + "BMEM_n"]),
    ("BINPUT~", [TOP + "BINPUT_n_OUT"]),
    ("BDAP~", [TOP + "BDAP_n_OUT", CORE + "s_bus_bdap_in_n"]),
    ("BDRY~", [TOP + "BDRY_n_IN", CORE + "s_bus_bdry_in_n"]),
]
INNER = [  # CPU board inside, not on the bus
    ("BDRY25~", BIF + ".BCTL.s_bdry25_n"),
    ("BDRY50~", BIF + ".BCTL.s_bdry50_n"),
    ("DSTB~", BIF + ".DPATH.s_dstb_n"),
]
BD_CPU = TOP + "BD_23_0_n_OUT"
BD_CARD = CORE + "s_bus_bd_in_n"
CD = BIF + ".DPATH.CDLBD.s_cd_15_0_out"


def fail(msg):
    print("TB_RESULT: FAIL (%s)" % msg)
    sys.exit(1)


def load(path):
    with open(path, newline="") as f:
        rd = csv.reader(f)
        head = next(rd)
        rows = []
        for r in rd:
            if len(r) != len(head):
                continue   # a cut-off last line
            # the tick column is decimal, every signal value is octal
            rows.append({h: int(v, 10 if h == "tick" else 8) for h, v in zip(head, r)})
    need = [c for _, cols in LINES for c in cols] + [c for _, c in INNER] + [BD_CPU, BD_CARD, CD]
    missing = [c for c in need if c not in head]
    if missing:
        fail("columns missing from the recording: %s" % ", ".join(missing))
    return rows


def line(row, cols):
    v = 1
    for c in cols:
        v &= row[c]
    return v


def first_change(rows, start, get, want):
    for i in range(start, len(rows)):
        if get(rows[i]) == want and (i == 0 or get(rows[i - 1]) != want):
            return i
    return None


def bit_wave(vals):
    out, prev = [], None
    for v in vals:
        out.append("." if v == prev else str(v))
        prev = v
    return "".join(out)


def bus_wave(vals, colour, mask, released):
    """One character per tick; 'z' while the driver lets go of the lines."""
    wave, data, prev = [], [], None
    for v in vals:
        key = None if v == released else v
        if key == prev and wave:
            wave.append(".")
        elif key is None:
            wave.append("z")
        else:
            wave.append(colour)
            data.append("%o" % ((~v if released == ALL24 else v) & mask))
        prev = key
    return "".join(wave), data


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv")
    ap.add_argument("--out", required=True)
    ap.add_argument("--svg", action="store_true")
    a = ap.parse_args()
    rows = load(a.csv)

    bapr = lambda r: r[TOP + "BAPR_n_OUT"]
    # the first CPU BAPR~ with BINPUT~ high = a memory READ
    s = 0
    while True:
        s = first_change(rows, s, bapr, 0)
        if s is None:
            fail("no CPU memory read in the recording")
        if rows[s][TOP + "BINPUT_n_OUT"] == 1 and rows[s][TOP + "BMEM_n"] == 0:
            break
        s += 1

    bdry = lambda r: line(r, LINES[4][1])
    bdap = lambda r: line(r, LINES[3][1])
    t_bdry_on = first_change(rows, s, bdry, 0)
    t_b25 = first_change(rows, s, lambda r: r[INNER[0][1]], 0)
    t_store = first_change(rows, s + 1, lambda r: r[INNER[2][1]], 1)
    t_bdap_off = first_change(rows, t_bdry_on or s, bdap, 1)
    t_bdry_off = first_change(rows, t_bdry_on or s, bdry, 1)
    marks = [t_bdry_on, t_b25, t_store, t_bdap_off, t_bdry_off]
    if None in marks:
        fail("an expected edge is missing: %r" % marks)
    if not (t_bdry_on <= t_b25 <= t_store <= t_bdap_off <= t_bdry_off):
        fail("edges out of order: BDRY on %d, BDRY25 %d, DSTB rise %d, BDAP off %d, BDRY off %d"
             % tuple(marks))
    if not t_store < t_bdap_off:
        fail("word stored at %d, NOT before the card is released at %d" % (t_store, t_bdap_off))
    card_word = (~rows[t_store - 1][BD_CARD]) & 0o177777
    stored = rows[t_store][CD] & 0o177777
    if stored != card_word:
        fail("CD after the DSTB~ rise holds %06o, the card drove %06o" % (stored, card_word))

    w0, w1 = max(0, s - 3), min(len(rows), t_bdry_off + 4)
    win = rows[w0:w1]
    n = len(win)

    def node_at(pairs):
        nd = ["."] * n
        for t, ch in pairs:
            nd[t - w0] = ch
        return "".join(nd)

    sig = [{"name": "OSC tick", "wave": "p" + "." * (n - 1)}]
    bus = []
    for lab, cols in LINES:
        lane = {"name": lab, "wave": bit_wave([line(r, cols) for r in win])}
        if lab == "BDRY~":
            lane["node"] = node_at([(t_bdry_on, "a"), (t_bdry_off, "e")])
        if lab == "BDAP~":
            lane["node"] = node_at([(t_bdap_off, "d")])
        bus.append(lane)
    wv, dt = bus_wave([r[BD_CPU] for r in win], "3", ALL24, ALL24)
    bus.append({"name": "BD: CPU drives (address)", "wave": wv, "data": dt})
    wv, dt = bus_wave([r[BD_CARD] for r in win], "4", ALL24, ALL24)
    bus.append({"name": "BD: card drives (data)", "wave": wv, "data": dt})
    sig.append(["ND bus"] + bus)

    inner = []
    for lab, col in INNER:
        lane = {"name": lab, "wave": bit_wave([r[col] for r in win])}
        if lab == "BDRY25~":
            lane["node"] = node_at([(t_b25, "b")])
        if lab == "DSTB~":
            lane["node"] = node_at([(t_store, "c")])
        inner.append(lane)
    wv, dt = bus_wave([r[CD] & 0o177777 for r in win], "5", 0o177777, None)
    inner.append({"name": "CD (CPU data bus)", "wave": wv, "data": dt})
    sig.append(["CPU board"] + inner)

    for lane in sig[1:]:
        for l in lane[1:]:
            if "data" in l and len(l["data"]) != sum(ch in "=23456789" for ch in l["wave"]):
                fail("data label count wrong in lane %s" % l["name"])

    tns = 25.43
    doc = {
        "signal": sig,
        "edge": [
            "a-|>b +%d" % (t_b25 - t_bdry_on),
            "b-c",
            "c-|>d +%d" % (t_bdap_off - t_store),
            "d-|>e +%d" % (t_bdry_off - t_bdap_off),
        ],
        "head": {"text": "CPU memory read from a card on the ND bus (recorded in simulation)",
                 "tick": 0},
        "foot": {"text": "a card pulls BDRY~, b/c next OSC edge: BDRY25~ on, DSTB~ rises = word %06o "
                         "STORED, d one edge later: CPU drops BDAP~ = card may let go, e card "
                         "drops BDRY~. 1 tick = %.2f ns. Active low, real level, octal."
                         % (stored, tns)},
        "config": {"hscale": 3},
    }
    os.makedirs(a.out, exist_ok=True)
    jp = os.path.join(a.out, "mem_read_cpu_latch.json")
    with open(jp, "w", newline="\n") as f:
        json.dump(doc, f, indent=1)
        f.write("\n")
    if a.svg:
        import wavedrom
        wavedrom.render(json.dumps(doc)).saveas(os.path.join(a.out, "mem_read_cpu_latch.svg"))
    print("BDRY~ on %d, BDRY25 %d, stored %d, BDAP off %d, BDRY off %d (ticks from BAPR~: %d)"
          % (t_bdry_on - s, t_b25 - s, t_store - s, t_bdap_off - s, t_bdry_off - s, 0))
    print("TB_RESULT: PASS")


if __name__ == "__main__":
    main()
