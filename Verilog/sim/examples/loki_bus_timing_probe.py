#!/usr/bin/env python3
r"""
loki_bus_timing_probe.py - measure the ND-bus timing the ND-120 CPU board
produces, for the LOKI ND-100 bus card project.

Runs the whole ND-120 (probe engine, FF mode) and records, one row per sysclk
tick, the bus control lines, the bus arbiter state and the DGA bus-timeout
watchdog (A630/A631/TOUT). In the simulation sysclk = OSC = CLOCK_1, and
RTOSC = sysclk/256 (IO_DCD_38.v), so one tick stands for one period of the
39.3216 MHz crystal (25.43 ns) on the real board. The RTL has NO gate delays:
every time measured here is a whole number of clock ticks.

Three captures:
  1. power-up   - the first ticks after the engine starts (sys_rst_n low)
  2. program    - a small program, deposited at octal 20 and started with 20!:
                    020 170777  SAA -1
                    021 150105  TRR IIE         ; enable every internal interrupt source
                    022 150406  SEX             ; 24-bit physical addresses
                    023 171100  SAT 100         ; T = 100 -> physical word 100*2^16
                    024 171400  SAX 0
                    025 143300  LDATX           ; memory read nobody answers (>= 4 MB)
                    026 150005  TRA IIC
                    027 004011  STA 040
                    030 165500  IOX 1500        ; IOX read nobody answers
                    031 150005  TRA IIC
                    032 004007  STA 041
                    033 165501  IOX 1501        ; IOX write nobody answers
                    034 150005  TRA IIC
                    035 004005  STA 042
                    036 124012  JMP 050
                    050 164402  IOX 402         ; IOX read, answered (paper tape C model)
                    051 170400  SAA 0
                    052 164403  IOX 403         ; IOX write, answered
                    053 151000  WAIT            ; back to MOPC
                  Words 040-042 get the IIC after each timeout.
  3. reset      - a sys_rst_n pulse after the program, to see the drivers
                  during reset / master clear.

Usage (WSL, after `make probe USE_LATCHES=0` in Verilog/sim):
    LOKI_OUT=/some/dir python3 examples/loki_bus_timing_probe.py
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from nd120_probe import Probe   # noqa: E402

OUT = os.environ.get("LOKI_OUT", ".")
BOOT_TICKS = int(os.environ.get("LOKI_BOOT_TICKS", "2000000"))
RUN_TICKS = int(os.environ.get("LOKI_RUN_TICKS", "3000000"))

B = "ND120_TOP.CORE.CPU_BOARD"
POW = B + ".IO.DCD.DGA.POW"
BCTL = B + ".BIF.BCTL"
BDRV = BCTL + ".BDRV"
BDLBD = B + ".BIF.DPATH.BDLBD"

WATCH = [
    # DGA watchdog (DECODE_DGA_POW.v)
    POW + ".s_rtosc", POW + ".s_rfclk", POW + ".s_refrq_n", POW + ".s_a631_q",
    POW + ".s_tout", POW + ".s_ref_n", POW + ".s_bdry50_n",
    # arbiter PAL 44801A and timing PAL 44401B (BIF_BCTL_6.v)
    BCTL + ".s_crq_n", BCTL + ".s_iorq_n", BCTL + ".s_cact_n", BCTL + ".s_mem_n",
    BCTL + ".s_iod_n", BCTL + ".s_gnt_n", BCTL + ".s_ref_n", BCTL + ".s_sem_n",
    BCTL + ".s_mr_n", BCTL + ".s_q_2_0_n", BCTL + ".s_apr_n", BCTL + ".s_dap_n",
    BCTL + ".s_eiod_n", BCTL + ".s_term_n", BCTL + ".s_bdry25_n",
    BCTL + ".s_ibdry_n", BCTL + ".s_ibinput_n", BCTL + ".s_cc2_n",
    # sheet 7 drivers (BIF_BCTL_BDRV_7.v)
    BDRV + ".s_1g_oe", BDRV + ".s_2g_oe", BDRV + ".s_binput75_n",
    BDRV + ".s_ioxerr_n", BDRV + ".s_mor_n", BDRV + ".s_outident_n",
    BDRV + ".s_out_2b_8", BDRV + ".s_out_2a_8", BDRV + ".s_bmem_n",
    BDRV + ".s_bdap_n", BDRV + ".s_gnt50_n", BDRV + ".s_ibreq_n",
    # BD transceivers 74AS648 4A/5A/6A (BIF_DPATH_BDLBD_10.v)
    BDLBD + ".s_ebd_n", BDLBD + ".s_wbd_n",
    # bus lines at the C plug as the harness sees them
    "ND120_TOP.BAPR_n_OUT", "ND120_TOP.BDAP_n_OUT", "ND120_TOP.BDRY_n_OUT",
    "ND120_TOP.BDRY_n_IN", "ND120_TOP.BINPUT_n_OUT", "ND120_TOP.BINPUT_n_IN",
    "ND120_TOP.BIOXE_n", "ND120_TOP.BINACK_n", "ND120_TOP.BERROR_n",
    "ND120_TOP.BMEM_n", "ND120_TOP.BREF_n", "ND120_TOP.OUTGRANT_n",
    "ND120_TOP.OUTIDENT_n", "ND120_TOP.MCL", "ND120_TOP.SEMRQ_n_OUT",
    "ND120_TOP.BD_23_0_n_OUT", "ND120_TOP.BD_23_0_n_IN",
]

PROG = {
    0o20: 0o170777, 0o21: 0o150105, 0o22: 0o150406, 0o23: 0o171100,
    0o24: 0o171400, 0o25: 0o143300, 0o26: 0o150005, 0o27: 0o004011,
    0o30: 0o165500, 0o31: 0o150005, 0o32: 0o004007, 0o33: 0o165501,
    0o34: 0o150005, 0o35: 0o004005, 0o36: 0o124012,   # JMP *+12 -> 050
    # answered IOX pair, then stop
    0o50: 0o164402, 0o51: 0o170400, 0o52: 0o164403, 0o53: 0o151000,
}


def main():
    with Probe() as p:
        for s in WATCH:
            try:
                p.watch(s)
            except Exception as ex:   # an unresolved name is reported, never faked
                print("[watch] unresolved:", s, ex)

        # 1. power-up window
        p.open(os.path.join(OUT, "powerup.csv"))
        p.set(pre=1, post=4000)
        p.rule("pwr", "%s.s_mr_n==0 || %s.s_mr_n==1" % (BCTL, BCTL), ["csv", "log"])
        p.run(4100)
        p.rule_clear("all")

        print("[boot] %d ticks to the MOPC prompt" % BOOT_TICKS)
        p.run(BOOT_TICKS)
        print("[boot] console tail: %r" % p.console_text()[-80:])

        # 2. program window
        p.open(os.path.join(OUT, "program.csv"))
        p.set(pre=12000, post=60000)
        for a in (0o40, 0o41, 0o42):
            p.deposit(a, 0o177777)
        for a, v in PROG.items():
            p.deposit(a, v)
        p.rule("tout", "%s.s_tout==1" % POW, ["csv", "log"])
        p.rule("refgap", "%s.s_ref_n==0" % BCTL, ["log"])
        p.send(r"20!\r")
        p.run(RUN_TICKS)
        print("IIC after LDATX   (040): %06o" % p.examine(0o40))
        print("IIC after IOX 1500(041): %06o" % p.examine(0o41))
        print("IIC after IOX 1501(042): %06o" % p.examine(0o42))
        p.rule_clear("all")

        # 3. reset window
        p.open(os.path.join(OUT, "reset.csv"))
        p.set(pre=200, post=4000)
        p.rule("rst", "%s.s_mr_n==0" % BCTL, ["csv", "log"])
        p.reset()
        p.run(4300)
        p.rule_clear("all")
        p.capture(off=True)
        for e in p.events():
            if "trig=refgap" not in e.raw:
                print(e.raw)


if __name__ == "__main__":
    main()
