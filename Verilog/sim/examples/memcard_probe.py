#!/usr/bin/env python3
r"""
memcard_probe.py - the whole machine against the bus memory card with ECC
(ND-BUS-DEVICES/MEMCARD/circuit/ND_BUS_MEMCARD.v), fitted by ND120_CORE with
INCLUDE_TESTDEV at lower limit 0o300 x 16K words = physical word 0o14000000,
size 4 x 16K words = 0o200000 words (0o14000000 .. 0o14177777).

Needs the engine built with the test device:  make probe-testdev   (in Verilog/sim)
Run:  ND120_PROBE_BIN=obj_dir_probe_testdev/VND120_TOP python3 examples/memcard_probe.py

Instruction codes are from ND-06.014 (argument instructions sign-extend their
8-bit value; TRA = 150000 + register, TRR = 150100 + register: IIE 5, IIC 5,
CCL 10, PES 13, PEA 15, ECCR 15; LDA/STA are P-relative 044000/004000 + offset).
The physical address of STATX / LDATX is T * 2^16 + X (as in bus_testdev_probe.py).

Part A, at 100, patched per case (SAT t, SAX x, value at 140):
    100 150406 SEX            101 170777 SAA -1        102 150105 TRR IIE
    103 150013 TRA PES        104 150015 TRA PEA       105 150005 TRA IIC
    106 1710tt SAT t          107 1714xx SAX x         110 044030 LDA 140
    111 143304 STATX          112 170400 SAA 0         113 143300 LDATX
    114 004025 STA 141        115 150005 TRA IIC       116 004024 STA 142
    117 170400 SAA 0          120 150105 TRR IIE       121 151000 WAIT
  In range: the word reads back, IIC 0, the card counts one write and one read.
  Out of range (just below the lower limit, at the upper limit): IIC 11 (memory
  out of range, ND-06.014 IIC codes) and the card counts nothing.

Part B, at 400: the SINTRAN memory-type probe, step by step as
PH-P2-OPPSTART.NPL 3850-3863 (NDInsight) does it on one word:
    400 150406 SEX            401 044047 LDA 450 (=400) 402 150105 TRR IIE
    403 150013 TRA PES        404 150015 TRA PEA       405 150005 TRA IIC
    406 171060 SAT 60         407 171420 SAX 20
    410 170411 SAA 11         411 150115 TRR ECCR      ; DIS + 0TST
    412 170400 SAA 0          413 143304 STATX         ; 0 =: word
    414 170404 SAA 4          415 150115 TRR ECCR      ; ANY
    416 150110 TRR 10 (CCL)   417 143300 LDATX         ; read the word
    420 004031 STA 451        421 150005 TRA IIC       422 004030 STA 452
    423 150013 TRA PES        424 004027 STA 453       425 150015 TRA PEA
    426 004026 STA 454        427 150005 TRA IIC
    430 170410 SAA 10         431 150115 TRR ECCR      432 170404 SAA 4
    433 150115 TRR ECCR       434 170400 SAA 0         435 150105 TRR IIE
    436 151000 WAIT
  Expected (ND-06.015 5.8.1 and the NPL test "IF A=10"): IIC 10 (parity
  error), PES bits 13-8 = 000011 (E0), PEA = 000020 (low 16 address bits),
  and the word read as 000001: E0 is "corrected" in bit 0 (5.8.1: the test bit
  makes a wrong code, the data is stored unchanged).

Part C, at 200 then 250: the bus test device (IOX 3000) as DMA master writes
seed..seed+3 to words 0o14000100..103 and reads them back:
    200 170460 SAA 60         201 167007 IOX 3007      ; address bits 23-16
    202 044036 LDA 240        203 167003 IOX 3003      ; address bits 15-0
    204 044035 LDA 241        205 167001 IOX 3001      ; seed
    206 170404 SAA 4          207 167005 IOX 3005      ; start
    210 151000 WAIT           240 000100   241 013570
    250 167004 IOX 3004       251 004017 STA 270       ; status (expect 010 done)
    252 167006 IOX 3006       253 004016 STA 271       ; matches (expect 4)
    254 170400 SAA 0          255 167007 IOX 3007      ; bits 23-16 back to 0
    256 151000 WAIT
  then the CPU reads the four words with part R (at 300) and must see the seeds:
    300 150406 SEX            301 170777 SAA -1        302 150105 TRR IIE
    303 150005 TRA IIC        304 171060 SAT 60        305 1714xx SAX x
    306 143300 LDATX          307 004031 STA 340       310 150005 TRA IIC
    311 004030 STA 341        312 170400 SAA 0         313 150105 TRR IIE
    314 151000 WAIT
  (IIE on, so a read nobody answers shows as IIC 11 here, not 0)
Ends with "TB_RESULT: PASS" or "TB_RESULT: FAIL (...)".
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from nd120_probe import Probe   # noqa: E402

ENGINE = os.environ.get("ND120_PROBE_BIN")
BOOT_TICKS = int(os.environ.get("LOKI_BOOT_TICKS", "2000000"))
CARD = "ND120_TOP.CORE.gen_memcard.BUS_MEMCARD."

PART_A = {
    0o100: 0o150406, 0o101: 0o170777, 0o102: 0o150105, 0o103: 0o150013,
    0o104: 0o150015, 0o105: 0o150005, 0o106: 0o171000, 0o107: 0o171400,
    0o110: 0o044030, 0o111: 0o143304, 0o112: 0o170400, 0o113: 0o143300,
    0o114: 0o004025, 0o115: 0o150005, 0o116: 0o004024, 0o117: 0o170400,
    0o120: 0o150105, 0o121: 0o151000,
}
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
PART_C1 = {
    0o200: 0o170460, 0o201: 0o167007, 0o202: 0o044036, 0o203: 0o167003,
    0o204: 0o044035, 0o205: 0o167001, 0o206: 0o170404, 0o207: 0o167005,
    0o210: 0o151000, 0o240: 0o000100, 0o241: 0o013570,
}
PART_C2 = {
    0o250: 0o167004, 0o251: 0o004017, 0o252: 0o167006, 0o253: 0o004016,
    0o254: 0o170400, 0o255: 0o167007, 0o256: 0o151000,
}
PART_R = {
    0o300: 0o150406, 0o301: 0o170777, 0o302: 0o150105, 0o303: 0o150005,
    0o304: 0o171060, 0o305: 0o171400, 0o306: 0o143300, 0o307: 0o004031,
    0o310: 0o150005, 0o311: 0o004030, 0o312: 0o170400, 0o313: 0o150105,
    0o314: 0o151000,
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


def counters(p):
    return p.get(CARD + "reads"), p.get(CARD + "writes")


def part_a(p, t, x, value, in_range, label):
    words = dict(PART_A)
    words[0o106] = 0o171000 | (t & 0o377)
    words[0o107] = 0o171400 | (x & 0o377)
    words[0o140] = value
    words[0o141] = 0o177777
    words[0o142] = 0o177777
    deposit_all(p, words)
    r0, w0 = counters(p)
    run_command(p, "100!")
    r1, w1 = counters(p)
    got, iic = p.examine(0o141), p.examine(0o142)
    phys = (t << 16) + (x & 0o177777)
    print("  %s: word %08o  wrote %06o read %06o  IIC %06o  card reads +%d writes +%d"
          % (label, phys, value, got, iic, (r1 - r0) & 0o377, (w1 - w0) & 0o377))
    if in_range:
        check(got == value and iic == 0, "%s: word reads back, IIC 0" % label)
        check(((r1 - r0) & 0o377) == 1 and ((w1 - w0) & 0o377) == 1,
              "%s: the card answered one write and one read (not the cache)" % label)
    else:
        check(iic == 0o11, "%s: IIC 11, memory out of range" % label)
        check(r1 == r0 and w1 == w0, "%s: the card answered nothing" % label)


def main():
    kw = {"engine": ENGINE} if ENGINE else {}
    # Extra engine arguments, e.g. ND120_PROBE_ARGS=+MEMCARD_DELAY=79 to make the
    # card answer late (the slow-card measurement, ND-BUS-DEVICES/MEMCARD/README.md).
    if os.environ.get("ND120_PROBE_ARGS"):
        kw["extra_args"] = os.environ["ND120_PROBE_ARGS"].split()
    with Probe(**kw) as p:
        try:
            counters(p)
        except Exception as ex:   # the card must be in this engine, never faked
            raise SystemExit("TB_RESULT: FAIL (card not in this engine: %s)" % ex)

        p.run(BOOT_TICKS)

        print("Part A - CPU reads and writes, range")
        part_a(p, 0o60, 0, 0o054321, True, "lower limit")
        part_a(p, 0o60, 1, 0o177777, True, "lower limit + 1")
        part_a(p, 0o60, 0o177, 0o000000, True, "lower limit + 177")
        part_a(p, 0o60, -1, 0o125252, True, "upper limit - 1")
        part_a(p, 0o57, -1, 0o052525, False, "just below the lower limit")
        part_a(p, 0o61, 0, 0o052525, False, "the upper limit")

        print("Part B - the SINTRAN memory-type probe")
        deposit_all(p, PART_B)
        for a in (0o451, 0o452, 0o453, 0o454):
            p.deposit(a, 0o177777)
        run_command(p, "400!")
        data, iic, pes, pea = (p.examine(0o451), p.examine(0o452),
                               p.examine(0o453), p.examine(0o454))
        print("  data %06o  IIC %06o  PES %06o  PEA %06o  ECCR now %02o"
              % (data, iic, pes, pea, p.get(CARD + "eccr")))
        check(iic == 0o10, "IIC 10: parity error -> SINTRAN takes the page as Local")
        check((pes >> 8) & 0o77 == 0o03, "PES bits 13-8 = 000011 (E0)")
        check(pea == 0o20, "PEA = 000020, the low 16 address bits")
        check(data == 0o000001, "word read as 000001: the E0 'correction' of bit 0")
        check(p.get(CARD + "eccr") == 0o4, "ECCR left at 4, as SINTRAN leaves it")

        print("Part C - DMA by the bus test device, CPU read-back")
        deposit_all(p, PART_C1)
        r0, w0 = counters(p)
        run_command(p, "200!")
        p.run(400000)
        deposit_all(p, PART_C2)
        p.deposit(0o270, 0o177777)
        p.deposit(0o271, 0o177777)
        run_command(p, "250!")
        status, matches = p.examine(0o270), p.examine(0o271)
        r1, w1 = counters(p)
        print("  card reads +%d writes +%d" % ((r1 - r0) & 0o377, (w1 - w0) & 0o377))
        check(((r1 - r0) & 0o377) == 4 and ((w1 - w0) & 0o377) == 4,
              "the card itself answered the 4 DMA writes and 4 DMA reads")
        print("  status %06o  matches %d" % (status, matches))
        check(status == 0o10, "DMA done, no error (status 010)")
        check(matches == 4, "DMA read back all four words")
        for i in range(4):
            words = dict(PART_R)
            words[0o305] = 0o171400 | (0o100 + i)
            words[0o340] = 0o177777
            words[0o341] = 0o177777
            deposit_all(p, words)
            run_command(p, "300!")
            got, iic = p.examine(0o340), p.examine(0o341)
            check(got == 0o013570 + i and iic == 0,
                  "CPU reads DMA word %08o = %06o (got %06o, IIC %06o)"
                  % (0o14000100 + i, 0o013570 + i, got, iic))

        if FAILS:
            print("TB_RESULT: FAIL (%d checks)" % len(FAILS))
            sys.exit(1)
        print("TB_RESULT: PASS")


if __name__ == "__main__":
    main()
