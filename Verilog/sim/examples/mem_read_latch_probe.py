#!/usr/bin/env python3
r"""
mem_read_latch_probe.py - record ONE CPU memory read answered on the ND bus by the
test memory card, with the CPU board's own read-side signals, so a diagram can show
WHEN the CPU stores the word and when it lets the card go.

The CPU program is part 3 of examples/bus_testdev_probe.py: write 054321 to physical
word 20000000 (the test memory card, ND-BUS-DEVICES/BUS-TESTDEV/circuit/
ND_BUS_TESTMEM.v), then read it back. The CPU's own memory never puts a CPU cycle on
the bus, so BAPR~ from the CPU marks exactly those two cycles.

Recorded besides the bus lines (all active low, real level):
  BDRY25~ / BDRY50~  BDRY~ after 1 / 2 OSC edges (sheet 8, chips 3D/4D)
  DSTB~              data strobe, PAL 44302B; its rise stores the word (sheet 11)
  CD                 what the 74AS646 chips 7B/6B put on the CPU data bus

Needs the engine built with the test device:  make probe-testdev   (in Verilog/sim)
Run:  LOKI_OUT=<dir> ND120_PROBE_BIN=obj_dir_probe_testdev/VND120_TOP \
      python3 examples/mem_read_latch_probe.py
Output: <dir>/mem_read_latch.csv  (diagram: Verilog/tests/mem_read_latch_wavedrom.py)
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from nd120_probe import Probe   # noqa: E402

OUT = os.environ.get("LOKI_OUT", ".")
ENGINE = os.environ.get("ND120_PROBE_BIN")
BOOT_TICKS = int(os.environ.get("LOKI_BOOT_TICKS", "2000000"))
# Which 64K-word bank the write+read goes to (SAT value, octal): 100 = the 8-word
# test memory card at 20000000 (default); 60 = the memory card with ECC at
# 14000000 (ND-BUS-DEVICES/MEMCARD), set with MEMREAD_BANK=60.
BANK = int(os.environ.get("MEMREAD_BANK", "100"), 8)

TOP = "ND120_TOP."
CORE = TOP + "CORE."
BIF = CORE + "CPU_BOARD.BIF"

WATCH = [
    TOP + "BAPR_n_OUT", TOP + "BMEM_n", TOP + "BINPUT_n_OUT",
    TOP + "BDAP_n_OUT", CORE + "s_bus_bdap_in_n",
    TOP + "BDRY_n_IN", CORE + "s_bus_bdry_in_n",
    TOP + "BD_23_0_n_OUT", CORE + "s_bus_bd_in_n",
    BIF + ".BCTL.s_bdry25_n", BIF + ".BCTL.s_bdry50_n",
    BIF + ".DPATH.s_dstb_n",
    BIF + ".DPATH.CDLBD.s_cd_15_0_out",
]

# Part 3 of bus_testdev_probe.py (see the listing there):
#   100 SEX; 101 SAT 100; 102 SAX 0; 103 LDA 120; 104 STATX (write, card answers);
#   105 SAA 0; 106 LDATX (read, card answers); 107 STA 121; 110 TRA IIC;
#   111 STA 122; 112 WAIT; 120 constant 054321
PART3 = {
    0o100: 0o150406, 0o101: 0o171100, 0o102: 0o171400, 0o103: 0o044015,
    0o104: 0o143304, 0o105: 0o170400, 0o106: 0o143300, 0o107: 0o004012,
    0o110: 0o150005, 0o111: 0o004011, 0o112: 0o151000,
    0o120: 0o054321,
}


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
    raise SystemExit("MOPC never came back after %r; console: %r" % (cmd, p.console_text()[-80:]))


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
        for a in (0o121, 0o122):
            p.deposit(a, 0o177777)
        for a, v in PART3.items():
            p.deposit(a, v)
        p.deposit(0o101, 0o171000 | (BANK & 0o377))   # SAT <bank>
        print("bank (SAT): %03o -> physical word %08o" % (BANK, BANK << 16))

        p.open(os.path.join(OUT, "mem_read_latch.csv"))
        p.set(pre=200, post=3000)
        p.rule("mem", "%sBAPR_n_OUT==0" % TOP, ["csv", "log"])
        run_command(p, "100!")
        p.rule_clear("all")
        p.capture(off=True)

        got = p.examine(0o121)
        iic = p.examine(0o122)
        print("word read back (121): %06o  (expect 054321)" % got)
        print("IIC after read (122): %06o  (expect 000000)" % iic)
        if got != 0o054321 or iic != 0:
            raise SystemExit("TB_RESULT: FAIL (read back wrong)")
        print("TB_RESULT: PASS")


if __name__ == "__main__":
    main()
