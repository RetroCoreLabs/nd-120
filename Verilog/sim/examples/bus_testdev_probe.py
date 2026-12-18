#!/usr/bin/env python3
r"""
bus_testdev_probe.py - drive the simulation-only bus test device at IOX 3000
(ND-BUS-DEVICES/BUS-TESTDEV/circuit/ND_BUS_TESTDEV.v) and record every bus
line once per tick, for the bus-cycle diagrams (docs/bus-waveform-docs-plan.md).

Needs the probe engine built WITH the device: `make probe-testdev` ->
obj_dir_probe_testdev/VND120_TOP (or set ND120_PROBE_BIN).

The machine boots to the MOPC prompt, then two small programs run.

Part 1, deposited at 20 and started with 20!:
    020 044020  LDA 040        ; A = memory word address (070000)
    021 167003  IOX 3003       ; write the address register
    022 044017  LDA 041        ; A = data seed (012345)
    023 167001  IOX 3001       ; write the seed register
    024 167000  IOX 3000       ; read the seed back
    025 004015  STA 042
    026 167002  IOX 3002       ; read the address back
    027 004014  STA 043
    030 170404  SAA 4          ; control: start (bit 2), interrupt still off
    031 167005  IOX 3005       ; -> 4 DMA writes, then 4 DMA reads
    032 151000  WAIT           ; back to MOPC
    040 070000, 041 012345     constants
The device then writes 012345..012350 to words 070000..070003 and reads
them back, through its own ND_DMA_MASTER and the real bus arbiter.

Part 2, deposited at 50 and started with 50! once the transfers are done:
    050 167004  IOX 3004       ; status (expect 010: done)
    051 004373  STA 044
    052 167006  IOX 3006       ; matches (expect 4)
    053 004372  STA 045
    054 170401  SAA 1          ; control: interrupt enable -> level 10 pending
    055 167005  IOX 3005
    056 143604  IDENT PL10     ; the device answers with its ident code 177
    057 004367  STA 046
    060 167004  IOX 3004       ; status again (interrupt enable cleared: 010)
    061 004366  STA 047
    062 151000  WAIT
The interrupt is turned on only here, right before the IDENT that clears
it: with it on while MOPC waits at its prompt, the console stopped answering.

Part 3, at 100 (100!): a CPU memory write and read at physical word 20000000,
answered by the test memory card (see PART3 below).
Results are read back with the probe's examine and printed; the recording
goes to <LOKI_OUT>/testdev.csv.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from nd120_probe import Probe   # noqa: E402

OUT = os.environ.get("LOKI_OUT", ".")
ENGINE = os.environ.get("ND120_PROBE_BIN")
BOOT_TICKS = int(os.environ.get("LOKI_BOOT_TICKS", "2000000"))

TOP = "ND120_TOP."
CORE = TOP + "CORE."
B = CORE + "CPU_BOARD"
BDLBD = B + ".BIF.DPATH.BDLBD"
TDM = CORE + "gen_testdev.TESTDEV_DMA_MASTER"

WATCH = [
    TOP + "BAPR_n_OUT", TOP + "BDAP_n_OUT", TOP + "BDRY_n_OUT", TOP + "BDRY_n_IN",
    TOP + "BINPUT_n_OUT", TOP + "BIOXE_n", TOP + "BINACK_n", TOP + "BERROR_n",
    TOP + "BMEM_n", TOP + "BREF_n", TOP + "OUTGRANT_n", TOP + "OUTIDENT_n",
    TOP + "SEMRQ_n_OUT", TOP + "BD_23_0_n_OUT", TOP + "BD_23_0_n_IN",
    CORE + "s_bus_breq_n", CORE + "s_bus_bapr_in_n", CORE + "s_bus_binput_in_n",
    CORE + "s_bus_bdap_in_n", CORE + "s_bus_bd_in_n", CORE + "s_bus_bdry_in_n",
    BDLBD + ".s_ebd_n", BDLBD + ".s_wbd_n",
    TDM + ".BREQ_n",
]

PART1 = {
    0o20: 0o044020, 0o21: 0o167003, 0o22: 0o044017, 0o23: 0o167001,
    0o24: 0o167000, 0o25: 0o004015, 0o26: 0o167002, 0o27: 0o004014,
    0o30: 0o170404, 0o31: 0o167005, 0o32: 0o151000,
    0o40: 0o070000, 0o41: 0o012345,
}
PART2 = {
    0o50: 0o167004, 0o51: 0o004373, 0o52: 0o167006, 0o53: 0o004372,
    0o54: 0o170401, 0o55: 0o167005, 0o56: 0o143604, 0o57: 0o004367,
    0o60: 0o167004, 0o61: 0o004366, 0o62: 0o151000,
}
# Part 3: a CPU memory write and read ANSWERED on the bus, by the test memory
# card (ND-BUS-DEVICES/BUS-TESTDEV/circuit/ND_BUS_TESTMEM.v) at physical word
# 20000000 (4 MB). Same address as the time-out read in loki_bus_timing_probe.py,
# which has no card there.
#   100 150406  SEX            ; 24-bit physical addresses
#   101 171100  SAT 100        ; T = 100 -> physical word 100*2^16 = 20000000
#   102 171400  SAX 0
#   103 044015  LDA 120        ; A = 054321
#   104 143304  STATX          ; memory write, answered by the card
#   105 170400  SAA 0
#   106 143300  LDATX          ; memory read, answered by the card
#   107 004012  STA 121        ; expect 054321
#   110 150005  TRA IIC
#   111 004011  STA 122        ; expect 0: no error on either cycle
#   112 151000  WAIT
#   120 054321                 constant
PART3 = {
    0o100: 0o150406, 0o101: 0o171100, 0o102: 0o171400, 0o103: 0o044015,
    0o104: 0o143304, 0o105: 0o170400, 0o106: 0o143300, 0o107: 0o004012,
    0o110: 0o150005, 0o111: 0o004011, 0o112: 0o151000,
    0o120: 0o054321,
}

# Part 4: a semaphore (locked read-then-write) cycle on the bus. TSETP reads a
# physical word and writes -1 back to it as one locked operation; the decode
# gate array's SSEMA flag makes the CPU board pull SEMRQ~ low on the read
# (docs/nd-bus-interface-3202d.md "Semaphore"). The target is the test memory
# card's word 0, which part 3 left holding 054321.
#   140 150406  SEX
#   141 171100  SAT 100        ; T = bank 100
#   142 171400  SAX 0          ; X = offset 0 -> physical word 20000000
#   143 140516  TSETP          ; A = old word, word = 177777
#   144 004014  STA 160        ; expect 054321
#   145 170400  SAA 0
#   146 143300  LDATX          ; read the word back
#   147 004012  STA 161        ; expect 177777 (pre-set to 0)
#   150 150005  TRA IIC
#   151 004011  STA 162        ; expect 0
#   152 151000  WAIT
PART4 = {
    0o140: 0o150406, 0o141: 0o171100, 0o142: 0o171400, 0o143: 0o140516,
    0o144: 0o004014, 0o145: 0o170400, 0o146: 0o143300, 0o147: 0o004012,
    0o150: 0o150005, 0o151: 0o004011, 0o152: 0o151000,
}


def run_command(p, cmd, chunk=200000, limit=40):
    """Type `cmd` + CR at MOPC and run until it has echoed and a new '#'
    prompt follows. The engine paces typed characters ~300000 ticks apart
    (MOPC has no input buffer, see serviceUartTx in nd120_probe.cpp), so a
    fixed tick count is not enough. Fails loudly if the prompt never comes."""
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
        for s in WATCH:
            try:
                p.watch(s)
            except Exception as ex:   # an unresolved name is reported, never faked
                print("[watch] unresolved:", s, ex)

        print("[boot] %d ticks to the MOPC prompt" % BOOT_TICKS)
        p.run(BOOT_TICKS)
        print("[boot] console tail: %r" % p.console_text()[-80:])

        for a in range(0o42, 0o50):
            p.deposit(a, 0o177777)
        for a in range(0o70000, 0o70004):
            p.deposit(a, 0)
        for a, v in PART1.items():
            p.deposit(a, v)
        for a, v in PART2.items():
            p.deposit(a, v)
        for a in (0o121, 0o122):
            p.deposit(a, 0o177777)
        for a, v in PART3.items():
            p.deposit(a, v)
        p.deposit(0o160, 0o177777)
        p.deposit(0o161, 0)
        p.deposit(0o162, 0o177777)
        for a, v in PART4.items():
            p.deposit(a, v)

        # One window from the first IOX of part 1 to the end of the DMA.
        p.open(os.path.join(OUT, "testdev.csv"))
        p.set(pre=200, post=6000)
        p.rule("iox", "%sBIOXE_n==0" % TOP, ["csv", "log"])
        run_command(p, "20!")
        p.rule_clear("all")

        # Part 2: status, matches, IDENT - its own window.
        p.set(pre=200, post=3000)
        p.rule("iox2", "%sBIOXE_n==0" % TOP, ["csv", "log"])
        run_command(p, "50!")
        p.rule_clear("all")

        # Part 3: memory write + read answered by the test memory card. The
        # CPU's own memory never puts a CPU cycle on the bus, so BAPR~ from the
        # CPU marks exactly these two cycles here.
        p.set(pre=200, post=3000)
        p.rule("mem", "%sBAPR_n_OUT==0" % TOP, ["csv", "log"])
        run_command(p, "100!")
        p.rule_clear("all")

        # Part 4: the semaphore cycle, its own window.
        p.set(pre=200, post=3000)
        p.rule("sem", "%sBAPR_n_OUT==0" % TOP, ["csv", "log"])
        run_command(p, "140!")
        p.rule_clear("all")
        p.capture(off=True)

        print("seed read back      (042): %06o" % p.examine(0o42))
        print("address read back   (043): %06o" % p.examine(0o43))
        print("status after DMA    (044): %06o" % p.examine(0o44))
        print("matches             (045): %06o" % p.examine(0o45))
        print("IDENT PL10 code     (046): %06o" % p.examine(0o46))
        print("status after IDENT  (047): %06o" % p.examine(0o47))
        for a in range(0o70000, 0o70004):
            print("memory %06o: %06o" % (a, p.examine(a)))
        print("bus memory read back(121): %06o" % p.examine(0o121))
        print("IIC after bus memory(122): %06o" % p.examine(0o122))
        print("TSETP old word      (160): %06o" % p.examine(0o160))
        print("word after TSETP    (161): %06o" % p.examine(0o161))
        print("IIC after TSETP     (162): %06o" % p.examine(0o162))
        print("[end] console tail: %r" % p.console_text()[-80:])


if __name__ == "__main__":
    main()
