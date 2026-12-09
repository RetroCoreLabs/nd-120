#!/usr/bin/env python3
r"""
bus_wavedrom.py - turn a recorded ND-bus run into WaveDrom (WaveJSON) diagrams,
one per kind of bus cycle.

The input is the tick CSV that the Verilator probe engine writes
(Verilog/sim/nd120_probe.cpp, "capture csv"): a header "tick,<signal>,..."
and one row per sysclk tick with every value in octal. The diagrams are made
ONLY from that recording - nothing here is typed by hand - so they show what
the simulation did. Plan: Verilog/docs/bus-waveform-docs-plan.md.

Output (strict JSON, fixed key order, no paths or times inside, so a test can
compare the text):
    <out>/<kind>.json    one WaveJSON diagram: the FIRST cycle of that kind
    <out>/cycles.txt     every cycle found: kind, start tick, length
With --svg, each .json is also drawn to <kind>.svg (Python package
"wavedrom"; the drawing is for people, the tests read the .json).

Usage:
    python3 bus_wavedrom.py <recording.csv> [<more.csv> ...] --out <dir> [--svg]

One wave character = one sysclk tick. In the simulation sysclk = OSC, so one
tick stands for 25.43 ns on the real board (39.3216 MHz crystal). The RTL has
no gate delays.
"""

import argparse
import csv
import json
import os
import sys

TOP = "ND120_TOP."
B = "ND120_TOP.CORE.CPU_BOARD"
BDLBD = B + ".BIF.DPATH.BDLBD"

CORE = "ND120_TOP.CORE."

# Lanes, in drawing order: (label, [columns]). A line's level is the AND of
# its columns - every driver of that wired-AND line that the recording holds
# (the CPU board's output and, through ND120_CORE, the other bus agents such
# as DMA masters). A column missing from a recording counts as "not pulling
# low". Every line is active low (0 = asserted) and is drawn at its real
# level, never inverted.
LINES = [
    ("BREQ~",     [CORE + "s_bus_breq_n"]),
    ("OUTGRANT~", [TOP + "OUTGRANT_n"]),
    ("BAPR~",     [TOP + "BAPR_n_OUT", CORE + "s_bus_bapr_in_n"]),
    ("BMEM~",     [TOP + "BMEM_n"]),
    ("BREF~",     [TOP + "BREF_n"]),
    # BINPUT_n_IN is what the C device models drive (an IOX read's "this is
    # an input register"); without it the IOX-read picture lost that edge.
    ("BINPUT~",   [TOP + "BINPUT_n_OUT", TOP + "BINPUT_n_IN", CORE + "s_bus_binput_in_n"]),
    ("BDAP~",     [TOP + "BDAP_n_OUT", CORE + "s_bus_bdap_in_n"]),
    ("BIOXE~",    [TOP + "BIOXE_n"]),
    ("BINACK~",   [TOP + "BINACK_n"]),
    ("OUTIDENT~", [TOP + "OUTIDENT_n"]),
    ("BDRY~ in",  [TOP + "BDRY_n_IN", CORE + "s_bus_bdry_in_n"]),
    ("BDRY~ out", [TOP + "BDRY_n_OUT"]),
    ("BERROR~",   [TOP + "BERROR_n"]),
    ("SEMRQ~",    [TOP + "SEMRQ_n_OUT"]),
]
BD_OUT = TOP + "BD_23_0_n_OUT"
BD_IN = TOP + "BD_23_0_n_IN"            # what the C harness drives (no Verilog devices)
BD_BUS_IN = CORE + "s_bus_bd_in_n"      # every other agent, incl. Verilog devices and DMA masters
EBD_N = BDLBD + ".s_ebd_n"   # 74AS648 OE~  (BIF_DPATH_BDLBD_10.v)
WBD_N = BDLBD + ".s_wbd_n"   # 74AS648 DIR~ (low = board drives BD)

# Lines that make a cycle "busy": a cycle starts when one of them goes low
# and ends when all of them have been high for QUIET ticks.
STROBES = ["BREQ~", "BAPR~", "BMEM~", "BREF~", "BDAP~", "BIOXE~", "BINACK~",
           "OUTIDENT~", "BDRY~ in", "BDRY~ out", "BERROR~", "OUTGRANT~"]
QUIET = 6        # ticks with every strobe high that end a cycle. An IOX has
                 # 4 quiet ticks between its address phase (BAPR~) and its
                 # strobe (BIOXE~) - measured - and must stay one cycle.
PAD_BEFORE = 3   # ticks drawn before the first strobe
PAD_AFTER = 3    # ticks drawn after the cycle ends
CUT = 8          # an unchanged stretch longer than this is cut to a gap '|'
KEEP = 2         # ticks kept at the start of a cut stretch


def read_runs(path):
    """Read a probe CSV. Returns a list of runs; a run is a list of rows
    (dict name -> int) with consecutive ticks. A jump in the tick column
    starts a new run (the probe writes separate PRE/POST windows)."""
    runs = []
    with open(path, newline="") as f:
        rd = csv.reader(f)
        head = next(rd)
        if head[0] != "tick":
            raise SystemExit("%s: not a probe CSV (first column is %r)" % (path, head[0]))
        names = head[1:]
        last = None
        cur = []
        for row in rd:
            if not row:
                continue
            t = int(row[0])
            vals = {}
            for n, v in zip(names, row[1:]):
                vals[n] = int(v, 8)
            vals["tick"] = t
            if last is not None and t != last + 1:
                if cur:
                    runs.append(cur)
                cur = []
            cur.append(vals)
            last = t
        if cur:
            runs.append(cur)
    # The CPU board's own lines must be there; the merged bus columns are
    # optional (older recordings and builds without Verilog devices).
    need = [cols[0] for _, cols in LINES if not cols[0].startswith(CORE)] + [BD_OUT, EBD_N, WBD_N]
    missing = [c for c in need if c not in names]
    if BD_IN not in names and BD_BUS_IN not in names:
        missing.append(BD_IN)
    if missing:
        raise SystemExit("%s: columns missing from the recording: %s" % (path, ", ".join(missing)))
    return runs


def lane_value(row, label):
    for lab, cols in LINES:
        if lab == label:
            v = 1
            for c in cols:
                if c in row:
                    v &= row[c] & 1
            return v
    raise KeyError(label)


def busy(row):
    for lab in STROBES:
        if lane_value(row, lab) == 0:
            return True
    return False


def find_cycles(run):
    """Return (first, last) row indexes of each bus cycle in one run."""
    cycles = []
    i = 0
    n = len(run)
    while i < n:
        if not busy(run[i]):
            i += 1
            continue
        start = i
        quiet = 0
        j = i
        split = False
        while j < n and quiet < QUIET:
            # A bus request (BREQ~ falling) after at least one quiet tick is
            # the start of the NEXT cycle: a DMA master can ask for the bus
            # 2 ticks after the CPU's IOX ends (measured, bus test device).
            if (quiet > 0 and j > start and lane_value(run[j], "BREQ~") == 0
                    and lane_value(run[j - 1], "BREQ~") == 1):
                split = True
                break
            # Likewise BMEM~ falling after a quiet tick: a new memory cycle.
            # A CPU memory read was recorded starting 3 ticks after a refresh
            # ended (bus test memory card), and would otherwise be drawn as
            # one cycle with that refresh in front of it.
            if (quiet > 0 and j > start and lane_value(run[j], "BMEM~") == 0
                    and lane_value(run[j - 1], "BMEM~") == 1):
                split = True
                break
            quiet = quiet + 1 if not busy(run[j]) else 0
            j += 1
        if split:
            cycles.append((start, j - quiet - 1))
            i = j
            continue
        if quiet < QUIET:
            break               # the recording ends inside the cycle: not drawn
        end = j - QUIET          # last busy row
        cycles.append((start, end))
        i = j
    return cycles


def iox_address(rows):
    """The address the CPU drove on BD while BAPR~ was low (logic level)."""
    for r in rows:
        if lane_value(r, "BAPR~") == 0:
            return (~r[BD_OUT]) & 0o77777777
    return 0


def classify(rows):
    """Name the cycle from what the lines did. Read from the recording only."""
    low = {lab: any(lane_value(r, lab) == 0 for r in rows) for lab, _ in LINES}
    # Refresh is named only when nothing else happened in the cycle. (The
    # refresh that a time-out blocks follows it 3 ticks later (recorded); the
    # BMEM~ split in find_cycles makes it a cycle of its own.)
    if low["OUTIDENT~"]:
        kind = "ident"
    elif low["BIOXE~"]:
        # Direction from the IOX address, not from BINPUT~: in this model the
        # CPU leaves BINPUT~ high on an IOX write (recorded, IOX 1501). ND
        # convention used by the probe program: odd device register = write.
        kind = "iox_write" if (iox_address(rows) & 1) else "iox_read"
    elif low["OUTGRANT~"]:
        # Another master's memory cycle. BINPUT~ low = data into memory.
        kind = "dma_write" if low["BINPUT~"] else "dma_read"
    elif low["BAPR~"]:
        kind = "mem_write" if low["BINPUT~"] else "mem_read"
    elif low["BREF~"]:
        kind = "refresh"
    else:
        kind = "other"
    if low["BERROR~"]:
        kind += "_timeout"
    if low["SEMRQ~"]:
        kind += "_semaphore"
    return kind


def bd_state(row):
    """What the CPU board does with BD, and the logic value on the bus.
    Returns ('drive', value) when the board drives BD (OE~ and DIR~ low),
    else ('bus', value): what the other agents (devices, DMA masters, the
    C harness) put on BD. Values are the logic
    level (the lines are active low), 24 bits, shown in octal."""
    if (row[EBD_N] & 1) == 0 and (row[WBD_N] & 1) == 0:
        return ("drive", (~row[BD_OUT]) & 0o77777777)
    other = row[BD_BUS_IN] if BD_BUS_IN in row else row[BD_IN]
    return ("bus", (~other) & 0o77777777)


def build_diagram(kind, rows, t0, t1):
    """rows = the ticks to draw. Returns an OrderedDict-like dict (insertion
    order is kept by json.dumps) holding one WaveJSON diagram."""
    # Per-tick column states.
    cols = []
    for r in rows:
        bits = [lane_value(r, lab) for lab, _ in LINES]
        cols.append((tuple(bits), bd_state(r)))

    # Decide which ticks are drawn: cut long unchanged stretches to a gap.
    plan = []   # list of ('tick', index) or ('gap', None)
    i = 0
    while i < len(cols):
        j = i
        while j + 1 < len(cols) and cols[j + 1] == cols[i]:
            j += 1
        length = j - i + 1
        if length > CUT:
            for k in range(i, i + KEEP):
                plan.append(("tick", k))
            plan.append(("gap", j - i + 1 - KEEP - 1))
            plan.append(("tick", j))
        else:
            for k in range(i, j + 1):
                plan.append(("tick", k))
        i = j + 1

    waves = ["" for _ in LINES]
    bd_out_w = ""
    bd_out_d = []
    bd_in_w = ""
    bd_in_d = []
    prev_bits = None
    prev_out = None
    prev_in = None
    gaps_total = 0
    for step, k in plan:
        if step == "gap":
            gaps_total += k
            for li in range(len(LINES)):
                waves[li] += "|"
            bd_out_w += "|"
            bd_in_w += "|"
            continue
        bits, (who, val) = cols[k]
        for li, b in enumerate(bits):
            c = "1" if b else "0"
            if prev_bits is not None and prev_bits[li] == b:
                c = "."
            waves[li] += c
        # BD as the board drives it: data while driving, z when let go.
        cur_out = ("d", val) if who == "drive" else ("z", None)
        if cur_out == prev_out:
            bd_out_w += "."
        elif cur_out[0] == "z":
            bd_out_w += "z"
        else:
            bd_out_w += "3"
            bd_out_d.append("%o" % val)
        prev_out = cur_out
        # BD as the board reads it from the bus (only while not driving).
        cur_in = ("d", val) if who == "bus" else ("z", None)
        if cur_in == prev_in:
            bd_in_w += "."
        elif cur_in[0] == "z":
            bd_in_w += "z"
        else:
            bd_in_w += "4"
            bd_in_d.append("%o" % val)
        prev_in = cur_in
        prev_bits = bits

    # data count must equal data cycles (WaveDrom matches them by position)
    assert bd_out_w.count("3") == len(bd_out_d)
    assert bd_in_w.count("4") == len(bd_in_d)

    signal = []
    for (lab, _), w in zip(LINES, waves):
        if set(w) <= set("1.|") and "1" in w:
            continue            # line never moved in this cycle: left out
        signal.append({"name": lab, "wave": w})
    signal.append({"name": "BD driven by CPU", "wave": bd_out_w, "data": bd_out_d})
    signal.append({"name": "BD from other agents", "wave": bd_in_w, "data": bd_in_d})

    text = "%s: %d ticks (1 tick = 25.43 ns), from simulation" % (kind, t1 - t0 + 1)
    foot = "Recorded ticks %d-%d. '|' = unchanged stretch cut (%d ticks). BD values: logic level, octal." % (
        t0, t1, gaps_total)
    return {"signal": signal,
            "head": {"text": text},
            "foot": {"text": foot},
            "config": {"hscale": 1}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", nargs="+")
    ap.add_argument("--out", required=True)
    ap.add_argument("--svg", action="store_true")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)

    first = {}
    listing = []
    for path in a.csv:
        for run in read_runs(path):
            for s, e in find_cycles(run):
                kind = classify(run[s:e + 1])
                listing.append("%-24s start %d  length %d" % (kind, run[s]["tick"], e - s + 1))
                if kind in first:
                    continue
                lo = max(0, s - PAD_BEFORE)
                hi = min(len(run) - 1, e + PAD_AFTER)
                first[kind] = build_diagram(kind, run[lo:hi + 1], run[lo]["tick"], run[hi]["tick"])

    with open(os.path.join(a.out, "cycles.txt"), "w", newline="\n") as f:
        f.write("\n".join(listing) + "\n")
    for kind in sorted(first):
        p = os.path.join(a.out, kind + ".json")
        with open(p, "w", newline="\n") as f:
            json.dump(first[kind], f, indent=1)
            f.write("\n")
        print("wrote", p)
        if a.svg:
            import wavedrom   # pip install wavedrom
            wavedrom.render(json.dumps(first[kind])).saveas(os.path.join(a.out, kind + ".svg"))
    if not first:
        print("no complete bus cycle found in the recording", file=sys.stderr)
        return 1
    if a.svg:
        write_index(a.out, first, listing)
    return 0


def write_index(out, first, listing):
    """The page that shows the pictures. Generated - never edit it by hand."""
    counts = {}
    for line in listing:
        k = line.split()[0]
        counts[k] = counts.get(k, 0) + 1
    lines = [
        "<!-- GENERATED by Verilog/tests/bus_wavedrom.py (make bus-cycles in Verilog/sim). Do not edit. -->",
        "# ND-bus cycles, recorded in simulation",
        "",
        "Each picture is drawn from a recorded run of the whole ND-120 (Verilator,",
        "flip-flop mode, the bus-timing probe program in",
        "`Verilog/sim/examples/loki_bus_timing_probe.py`). Nothing here is drawn by",
        "hand. One column = one clock tick = 25.43 ns on the real board; the RTL",
        "has no gate delays. Every line is active low and drawn at its real level.",
        "`|` marks a long unchanged stretch that was cut out. BD values are the",
        "logic level in octal. The test `make test-bus-cycles` compares the",
        "`.json` text of each picture with a new run.",
        "",
        "Signal list and meanings: [nd-bus-interface-3202d.md](../nd-bus-interface-3202d.md).",
        "",
        "| Cycle kind | Seen in the run |",
        "| --- | --- |",
    ]
    for kind in sorted(first):
        lines.append("| [%s](#%s) | %d |" % (kind, kind.replace("_", "-"), counts.get(kind, 0)))
    lines.append("")
    for kind in sorted(first):
        lines += ["## %s" % kind, "", "![%s](%s.svg)" % (kind, kind), "",
                  "Text: [%s.json](%s.json)" % (kind, kind), ""]
    with open(os.path.join(out, "index.md"), "w", newline="\n") as f:
        f.write("\n".join(lines))


if __name__ == "__main__":
    sys.exit(main())
