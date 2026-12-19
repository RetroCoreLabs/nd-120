#!/usr/bin/env python3
r"""
memcard_wave_probe.py - record every kind of bus cycle the ND-bus memory card
(ND-BUS-DEVICES/MEMCARD/circuit/ND_BUS_MEMCARD.v, LL 300, 4 units = physical
words 14000000-14177777) can see, driven by the REAL machine: the ND-120 CPU
and, for DMA, the bus test device. Nothing is driven by hand.

One CSV per scenario, one row per sysclk tick (values octal), recorded at the
card's own ports: the bus lines as the card sees them WITHOUT its own drive, and
the card's own drive (BD~, BDRY~, BPERR~) plus its ECCR register. The diagrams
are drawn from these files by Verilog/tests/memcard_wavedrom.py.

Scenarios (CPU programs deposited at MOPC and started with "<addr>!"):
  rw        write 054321 to 14000000 and read it back (memcard_probe.py part A)
  range     the same at 14200000 (t=61), the card's upper limit: nobody answers
  ecc_any   SINTRAN memory-type probe: ECCR 11, write 0, ECCR 4, read
            (single error in bit 0, reported because ANY is set)
  ecc_quiet ECCR 11, write 0, ECCR 0, read: the same error corrected, not reported
  ecc_fatal ECCR 13, write 0, ECCR 0, read: multiple error, reported (FATAL)
  ecc_dis   ECCR 11, write 0, ECCR 10, read: DIS, no correction, nothing reported
  ioxt      IOXT 100115 (A=0), IOXT 100114, IOXT 100116: only the ECCR address
            is answered
  dma       the bus test device writes 4 words to 14000100 by DMA and reads them
            back (memcard_probe.py part C)
  refresh   one refresh cycle while the card is idle

Needs the engine built with the test device:  make probe-testdev   (in Verilog/sim)
Run:  LOKI_OUT=<dir> ND120_PROBE_BIN=obj_dir_probe_testdev/VND120_TOP \
      python3 examples/memcard_wave_probe.py
Output: <dir>/memcard_<scenario>.csv. Ends with "TB_RESULT: PASS" or
"TB_RESULT: FAIL (...)" - a program that gives the wrong answer fails the run.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from nd120_probe import Probe   # noqa: E402

OUT = os.environ.get("LOKI_OUT", ".")
ENGINE = os.environ.get("ND120_PROBE_BIN")
BOOT_TICKS = int(os.environ.get("LOKI_BOOT_TICKS", "2000000"))
CORE = "ND120_TOP.CORE."
CARD = CORE + "gen_memcard.BUS_MEMCARD."

WATCH = [CARD + s for s in (
    "BD_n", "BMEM_n", "BAPR_n", "BINPUT_n", "BDAP_n", "BIOXE_n",
    "BD_n_OUT", "BDRY_n_OUT", "BPERR_n_OUT", "eccr", "err_lamp")] + [
    CORE + "BREF_n", CORE + "s_bus_bdry_in_n", "ND120_TOP.BDRY_n_IN"]

# memcard_probe.py part A: SEX; SAA -1; TRR IIE; TRA PES; TRA PEA; TRA IIC;
# SAT t; SAX x; LDA 140; STATX; SAA 0; LDATX; STA 141; TRA IIC; STA 142;
# SAA 0; TRR IIE; WAIT
PART_A = {
    0o100: 0o150406, 0o101: 0o170777, 0o102: 0o150105, 0o103: 0o150013,
    0o104: 0o150015, 0o105: 0o150005, 0o106: 0o171000, 0o107: 0o171400,
    0o110: 0o044030, 0o111: 0o143304, 0o112: 0o170400, 0o113: 0o143300,
    0o114: 0o004025, 0o115: 0o150005, 0o116: 0o004024, 0o117: 0o170400,
    0o120: 0o150105, 0o121: 0o151000,
}
# memcard_probe.py part B (the SINTRAN probe, PH-P2-OPPSTART.NPL 3850-3863):
# 410 = SAA <ECCR before the write>, 414 = SAA <ECCR before the read>
PART_B = {
    0o400: 0o150406, 0o401: 0o044047, 0o402: 0o150105, 0o403: 0o150013,
    0o404: 0o150015, 0o405: 0o150005, 0o406: 0o171060, 0o407: 0o171420,
    0o410: 0o170411, 0o411: 0o150115, 0o412: 0o170400, 0o413: 0o143304,
    0o414: 0o170404, 0o415: 0o150115, 0o416: 0o150110, 0o417: 0o143300,
    0o420: 0o004031, 0o421: 0o150005, 0o422: 0o004030, 0o423: 0o150013,
    0o424: 0o004027, 0o425: 0o150015, 0o426: 0o004026, 0o427: 0o150005,
    0o430: 0o170410, 0o431: 0o150115, 0o432: 0o170404, 0o433: 0o150115,
    0o434: 0o170400, 0o435: 0o150105, 0o436: 0o151000,
    0o450: 0o000400,
}
# IOXT to 100115, 100114, 100116 (ND-06.014: IOXT 150415, address in T):
#   500 LDT 540; 501 LDA 541; 502 IOXT; 503 LDT 542; 504 IOXT;
#   505 LDT 543; 506 IOXT; 507 STA 544; 510 WAIT
IOXT = {
    0o500: 0o050040, 0o501: 0o044040, 0o502: 0o150415, 0o503: 0o050037,
    0o504: 0o150415, 0o505: 0o050036, 0o506: 0o150415, 0o507: 0o004035,
    0o510: 0o151000,
    0o540: 0o100115, 0o541: 0o000000, 0o542: 0o100114, 0o543: 0o100116,
}
# memcard_probe.py part C: DMA by the bus test device at IOX 3000
PART_C1 = {
    0o200: 0o170460, 0o201: 0o167007, 0o202: 0o044036, 0o203: 0o167003,
    0o204: 0o044035, 0o205: 0o167001, 0o206: 0o170404, 0o207: 0o167005,
    0o210: 0o151000, 0o240: 0o000100, 0o241: 0o013570,
}
PART_C2 = {
    0o250: 0o167004, 0o251: 0o004017, 0o252: 0o167006, 0o253: 0o004016,
    0o254: 0o170400, 0o255: 0o167007, 0o256: 0o151000,
}

FAILS = []


def check(cond, what):
    print(("ok    " if cond else "FAIL  ") + what)
    if not cond:
        FAILS.append(what)


def run_command(p, cmd, chunk=200000, limit=40):
    """Type `cmd` + CR at MOPC and run until it has echoed and a new '#' prompt
    follows. Fails loudly if the prompt never comes."""
    before = len(p.console_text())
    p.send(cmd + r"\r")
    for _ in range(limit):
        p.run(chunk)
        new = p.console_text()[before:]
        k = new.find(cmd)
        if k >= 0 and "#" in new[k + len(cmd):]:
            return
    raise SystemExit("TB_RESULT: FAIL (MOPC never came back after %r; console: %r)"
                     % (cmd, p.console_text()[-80:]))


def deposit_all(p, words):
    for a, v in words.items():
        p.deposit(a, v)


def recorded(p, name, start, post=1500):
    """Record every card-visible cycle (BAPR~ fall at the card) while MOPC runs
    `start`, into <OUT>/memcard_<name>.csv."""
    p.open(os.path.join(OUT, "memcard_%s.csv" % name))
    p.set(pre=12, post=post)
    p.rule("c", "%sBAPR_n==0" % CARD, ["csv"])
    run_command(p, start)
    p.rule_clear("all")
    p.capture(off=True)


def ecc_case(p, name, eccr_write, eccr_read, want_data, want_iic, want_code):
    words = dict(PART_B)
    words[0o410] = 0o170400 | eccr_write
    words[0o414] = 0o170400 | eccr_read
    deposit_all(p, words)
    for a in (0o451, 0o452, 0o453, 0o454):
        p.deposit(a, 0o177777)
    recorded(p, name, "400!")
    data, iic, pes = p.examine(0o451), p.examine(0o452), p.examine(0o453)
    code = (pes >> 8) & 0o77 if iic == 0o10 else 0
    print("  %s: data %06o IIC %06o PES %06o" % (name, data, iic, pes))
    check(data == want_data and iic == want_iic and code == want_code,
          "%s: data %06o, IIC %o, code %02o" % (name, want_data, want_iic, want_code))


def main():
    kw = {"engine": ENGINE} if ENGINE else {}
    with Probe(**kw) as p:
        unresolved = []
        for s in WATCH:
            try:
                p.watch(s)
            except Exception as ex:   # an unresolved name fails the run, never faked
                unresolved.append((s, ex))
        if unresolved:
            for s, ex in unresolved:
                print("[watch] unresolved:", s, ex)
            raise SystemExit("TB_RESULT: FAIL (unresolved signal names)")

        p.run(BOOT_TICKS)

        print("rw / range - CPU write and read")
        for name, t, want_iic in (("rw", 0o60, 0), ("range", 0o61, 0o11)):
            words = dict(PART_A)
            words[0o106] = 0o171000 | t
            words[0o140] = 0o054321
            words[0o141] = 0o177777
            words[0o142] = 0o177777
            deposit_all(p, words)
            recorded(p, name, "100!")
            got, iic = p.examine(0o141), p.examine(0o142)
            print("  %s: read %06o IIC %06o" % (name, got, iic))
            if want_iic == 0:
                check(got == 0o054321 and iic == 0, "rw: word read back, IIC 0")
            else:
                check(iic == 0o11, "range: IIC 11, memory out of range")

        # expected values: ND-06.015 5.8.1 test-bit table (0TST -> 000011,
        # 0TST+15TST -> 111111 FATAL) and ANY/DIS rules
        print("ECC cases")
        ecc_case(p, "ecc_any", 0o11, 0o04, 0o000001, 0o10, 0o03)
        ecc_case(p, "ecc_quiet", 0o11, 0o00, 0o000001, 0o00, 0o00)
        ecc_case(p, "ecc_fatal", 0o13, 0o00, 0o000000, 0o10, 0o77)
        ecc_case(p, "ecc_dis", 0o11, 0o10, 0o000000, 0o00, 0o00)

        print("ioxt - IOXT 100115 / 100114 / 100116")
        deposit_all(p, IOXT)
        p.deposit(0o544, 0o177777)
        recorded(p, "ioxt", "500!")
        check(p.get(CARD + "eccr") == 0, "ioxt: ECCR written to 0")

        print("dma - bus test device")
        deposit_all(p, PART_C1)
        p.open(os.path.join(OUT, "memcard_dma.csv"))
        p.set(pre=12, post=300)
        p.rule("c", "%sBAPR_n==0" % CARD, ["csv"])
        run_command(p, "200!")
        p.run(400000)
        p.rule_clear("all")
        p.capture(off=True)
        deposit_all(p, PART_C2)
        p.deposit(0o270, 0o177777)
        p.deposit(0o271, 0o177777)
        run_command(p, "250!")
        check(p.examine(0o270) == 0o10 and p.examine(0o271) == 4,
              "dma: done, no error, 4 words matched")

        print("refresh")
        p.open(os.path.join(OUT, "memcard_refresh.csv"))
        p.set(pre=6, post=20)
        p.rule("r", "%sBREF_n==0" % CORE, ["csv"])
        p.runto("%sBREF_n==0" % CORE, maxticks=20000)
        p.run(100)
        p.rule_clear("all")
        p.capture(off=True)

        if FAILS:
            print("TB_RESULT: FAIL (%d checks)" % len(FAILS))
            sys.exit(1)
        print("TB_RESULT: PASS")


if __name__ == "__main__":
    main()
