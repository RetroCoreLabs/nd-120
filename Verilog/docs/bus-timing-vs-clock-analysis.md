# ND-bus timing against the CPU clock

Question: does the ND-120 make its ND-100 bus cycles the same as the original
board, whatever clock the FPGA build runs the CPU at (5, 20, 40 MHz ...)?

Short answer: **no** for the short bus edges, which are counts of ticks of
the CPU clock. **Yes** for refresh and the bus time-out since Part A of the fix
(section 5) was done: the refresh clock RTOSC is now made from
`BOARD_CLK_FREQ`, so refresh and the time-out are the original's real time on
every board.

Sections 1-4 describe the RTL as it was when this analysis was written (the
fixed /256 divider). Section 5, Part A, says what changed.

Labels used below: **READ** = read in the file and line given; **CAPTURE** =
decoded from the recorded bus-cycle pictures in [bus-cycles/](bus-cycles/index.md)
(Verilator, flip-flop mode); **DOC** = taken from another document, not
re-checked here; **UNVERIFIED** = not checked.

## 1. One clock drives the whole bus

- On the real 3202D board, the bus state machines (PAL 44401B, arbiter PAL
  44801A, the BDRY25/50/75 sync stages, the memory delay chains) are clocked
  by OSC, taken from the 39.3216 MHz crystal XTAL1. One tick = 25.43 ns
  (`CPU-BOARD-3202/circuit/ND3202D.v:25`, `IO_DCD_38.v:43`, READ;
  [nd-bus-interface-3202d.md](nd-bus-interface-3202d.md) "About the times", DOC).
  The stage names 25/50/75 are nanoseconds at that clock.
- In every FPGA build OSC is the CPU clock: `ND120_CORE.v:1369`
  `.CLOCK_1(clk_cpu)`, and `IO_DCD_38.v:378-383` drives OSC straight from
  XTAL1 (READ). The Nexys/Basys top says the same: "clk_cpu also feeds
  CLOCK_1/CLOCK_2 (the OSC/bus inputs)" (`ND120_TOP.v:352,423`, READ).
- So one tick = one CPU clock period. At 20.25 MHz (Tang `fast20`) a tick is
  49.4 ns, at 6.75 MHz 148 ns, at 33.333 MHz (Nexys) 30 ns.

### The long timers are counters of that same clock

- **Refresh clock.** RTOSC = sysclk / 256 (`IO_DCD_38.v:407-417`, READ;
  comment "RTOSC going to DGA (153.6Khz)" = 39.3216 MHz / 256). In the DGA,
  A633 halves it to RFCLK (`DECODE_DGA_POW.v:472-499`, READ). Refresh request
  every 512 ticks.
- **Bus time-out (BERROR~).** Not a timer of its own: flip-flop A631 samples
  the refresh request on each RFCLK rise; if it is still waiting, TOUT goes
  high (`DECODE_DGA_POW.v:256,491-497`, READ). So the time-out is 1.5 to 2.5
  refresh periods, in ticks.
- **Panel oscillator PANOSC** is RFCLK / 2 (`DECODE_DGA_POW.v:486-487`, READ),
  so it moves too.
- **Delay chains** in the memory/bus interface (BLRQ->BLRQ50, CGNT->25/50,
  BGNT->25/50/75, REF->REF100 4 ticks, ...) are AM29C821 register stages on
  OSC (`CPU-BOARD-3202/circuit/sim/MEM_LBDIF_48_tb.v:21-28`, READ). There is no
  delay-line chip or one-shot model on the bus path: a search for
  "delay line", "one-shot", 74121/74123/74221 found none in the bus RTL.

### What already runs in real time

Only things outside the bus use `BOARD_CLK_FREQ` (Hz of the CPU clock):

| Item | Where | Note |
| --- | --- | --- |
| RTC 20 ms / 5 ms | `DECODE_DGA_POW.v:345-385` | FPGA only. Verilator uses 8192 / 2048 ticks unless `RTC_REAL_PERIOD` |
| Console UART bit time | `Shared/support/SC2661_UART.v` (DOC: `build-defines.md:98-100`) | |
| Panel clock (68705) | `IO_PANCAL_40.v:175-199`, `PANCAL_68705_CLOCK.v` | |

Each board sets `BOARD_CLK_FREQ` with its clock: Nexys `build.tcl:149,372`,
MiSTer `nd120.qsf:641` (20000000), Tang and MEGA65 per variant (READ /
`build-defines.md`, DOC). So the per-board frequency is already known at
build time; the bus logic simply does not use it.

## 2. What the ND-100 bus manual fixes in real time

From ND-06.016 as summarised in [nd100-bus-dma.md](nd100-bus-dma.md) (DOC)
and LOKI's `docs/BUS-PROTOCOL.md` / `docs/PIO-BUS-ENGINE.md` (DOC):

| Manual item | Value | Source |
| --- | --- | --- |
| Address held after BAPR~ leading edge | about 50 ns | III.2.4; `nd100-bus-dma.md:229` |
| OUTGRANT after BMEM~ leading edge | about 100 ns | V.5.1; `nd100-bus-dma.md:162` |
| IDENT search after BAPR~ | about 100 ns | `nd100-bus-dma.md:472`; LOKI `PIO-BUS-ENGINE.md:112` |
| Bus cycle timer (BCU) | 8 µs | II.4.2; `nd100-bus-dma.md:631,816` |
| Refresh request | about every 15 µs | II.4; `nd100-bus-dma.md:624,795` |
| Cycle lengths (examples) | refresh 320 ns, CPU 200-320 ns, DMA 550-650 ns | II.4; `nd100-bus-dma.md:148` |

Everything else in the handshake is **order**, not time: BDRY~ after BDAP~,
release after BDRY~, and so on. Those are real handshakes in the RTL (the CPU
waits for BDRY~), so they stay correct at any clock. The 20 order rules (applied over 11 cycle kinds) in
`Verilog/tests/bus_cycle_rules.py` check only order (file header lines 19-22,
READ) and do not depend on the clock.

Note: the 3202D does not have the manual's 8 µs timer. Its time-out is the
refresh-starvation detector above, 19.5-32.5 µs at its own crystal
([nd-bus-interface-3202d.md](nd-bus-interface-3202d.md) "The bus watchdog", DOC).
LOKI's docs already state this (`PIO-BUS-ENGINE.md:17`, DOC).

## 3. Every bus timing, in ticks and at 5 / 20 / 40 MHz

Ticks come from the recorded pictures (CAPTURE, decoded edge by edge from the
`.json` files in `bus-cycles/`) unless marked. ns = ticks x period. 39.3216 MHz
is the original board.

| # | Timing | Ticks | Original 39.32 MHz | 5 MHz | 20 MHz | 40 MHz | Manual / need | Breaks? |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | Address on BD before BAPR~ falls (mem_read 3->5) | 2 | 51 ns | 400 ns | 100 ns | 50 ns | LOKI master uses >= 40 ns (`PIO-BUS-ENGINE.md:178`) | no (would above 50 MHz) |
| 2 | Address held after BAPR~ falls (BD released 5->8) | 3 | 76 ns | 600 ns | 150 ns | 75 ns | about 50 ns | no |
| 3 | BAPR~ low | 2 | 51 ns | 400 ns | 100 ns | 50 ns | none given | no |
| 4 | BIOXE~ / OUTIDENT~ after BAPR~ falls (iox, ident 3->9) | 6 | 153 ns | 1.2 µs | 300 ns | 150 ns | about 100 ns | later than the manual at every clock; see 5 |
| 5 | OUTIDENT~ after BAPR~ rises (ident 5->9) | 4 | 102 ns | 800 ns | 200 ns | 100 ns | LOKI treats "no BAPR~ for 320 ns" as "no IDENT coming" (`PIO-BUS-ENGINE.md:112`) | **yes for LOKI below 12.5 MHz** (6.75 and 5 MHz). Effect on LOKI UNVERIFIED |
| 6 | OUTGRANT~ after BMEM~ falls (dma 3->8) | 5 | 127 ns | 1.0 µs | 250 ns | 125 ns | about 100 ns | slower only |
| 7 | BINACK~ after BINPUT~ (iox_read 10->12) | 2 | 51 ns | 400 ns | 100 ns | 50 ns | handshake | no |
| 8 | BIOXE~ released after BDRY~ in (iox 13->14, 10->11) | 1 | 25 ns | 200 ns | 50 ns | 25 ns | handshake | no |
| 9 | Board memory BDRY~ after BDAP~, DMA read (12->20) | 8 | 203 ns | 1.6 µs | 400 ns | 200 ns | inside 8 µs | no |
| 10 | Board memory BDRY~ after BDAP~, DMA write (12->14) | 2 | 51 ns | 400 ns | 100 ns | 50 ns | inside 8 µs | no |
| 11 | Refresh period (`cycles.txt` starts 512 apart) | 512 | 13.02 µs | 102 µs | 25.6 µs | 12.8 µs | about 15 µs | **yes below 34 MHz** |
| 12 | Refresh cycle, BMEM~ fall to BDRY~ rise (3->13) | 10 | 254 ns | 2.0 µs | 500 ns | 250 ns | 320 ns example | slower only |
| 13 | BREF~ low (3->9) | 6 | 153 ns | 1.2 µs | 300 ns | 150 ns | - | - |
| 14 | Bus time-out window (logic: 766-1280; DOC) | 766-1280 | 19.5-32.5 µs | 153-256 µs | 38-64 µs | 19.2-32 µs | 8 µs (manual) - the 3202D was already longer | grows 8x at 5 MHz |
| 15 | BERROR~ / BDRY~ time-out pulse | 1 (CAPTURE) / 3 (DOC) | 25 / 76 ns | 200 / 600 ns | 50 / 150 ns | 25 / 75 ns | about 50 ns (LOKI `BUS-PROTOCOL.md:1122`) | 1 tick = 25 ns at 40 MHz is shorter than 50 ns |
| 16 | Gap between two bus cycles (DOC, PROBE) | 3 | 76 ns | 600 ns | 150 ns | 75 ns | - | - |

**Which scale with the clock today: all of them.** Rows 1-16 are tick counts.
The handshake rows (7-10) stay correct in order at any clock; only their
length changes. The rows with a fixed real-time meaning are 2, 4-6, 11, 12,
14 and 15.

Conflicts found while reading the captures (not resolved here):
- Row 15: the pictures show TOUT/BERROR~/BDRY~ low for 1 tick
  (`iox_read_timeout.json`, `mem_read_timeout.json`); the timing summary in
  `nd-bus-interface-3202d.md` says 3 ticks (PROBE).
- Row 13: the picture shows BREF~ low 6 ticks; the same doc says 7.
- Row 8: the picture shows 1 tick; the same doc's summary says 2.

## 4. Measurements at other clocks

- **No bus timing has been recorded on any board** at any clock. Searched:
  every `.md` under `Verilog/fpga`, `Verilog/docs`, `Verilog/sim`,
  `Verilog/tests` for BAPR/BDRY. Hits are generated module pages, the rig
  wiring plan and the documents already cited; none holds a board trace.
- **A Verilator run at another clock would show nothing new.** The simulator
  has no real time: one tick is one sysclk flip pair
  ([loki-pio-real-cpu-test-plan.md](loki-pio-real-cpu-test-plan.md) section 3,
  `runSim/Run120.cpp:713`, DOC). The tick counts are the same whatever period
  we say a tick has. So no simulation was run for this analysis. The ns values
  above are tick counts times the period, not measurements.

## 5. Proposed fix

Goal, in Ronny's words: the bus cycle works like the original, independent of
the CPU clock.

What is possible: below 39.32 MHz a tick is longer than 25.43 ns, so short
edges (rows 1-3, 7-10) cannot be made as short as the original. They can be
made **never shorter** than the original (which the bus allows: the manual
gives minimums) - that is already true below 39.32 MHz. The long timers can
be made **exact in real time** at any clock.

### Part A - one real-time time base for the long timers (DONE)

**Done as follows.** `IO_DCD_38.v` makes RTOSC with a counter that adds
153600 every board clock and wraps at `BOARD_CLK_FREQ`; RTOSC is high while
the counter is in its upper half. It replaces the second 74393 (CHIP_13C_2)
in latch mode and bits 7:4 of the FF-mode counter; PPOSC (the UART reference)
is untouched. At 39321600 the counter holds 153600 * n, so RTOSC is bit for
bit the old /256 in both modes. `BOARD_CLK_FREQ` has no default any more in
`IO_DCD_38.v` and `DECODE_DGA_POW.v`: a build without it stops. All
simulations set 39321600.

Every reader of RTOSC was traced (all in `DECODE_DGA_POW.v`): A633 -> RFCLK
-> refresh request (A630) and time-out (A631, A636); A629 -> PANOSC -> the
68705 TIMER pin in `IO_PANCAL_40.v`, which nothing uses (it is in that
module's unused-bits list; the panel clock model counts `BOARD_CLK_FREQ`
itself); A623..A619 -> TESTO (not connected on sheet 39) and, through A620,
the old A624/A616/A618/A617/A627/A626 RTC chain, whose outputs nothing reads
since the RTC became a `BOARD_CLK_FREQ` counter. So the PANOSC risk in
section 7 is closed: PANOSC changes rate on boards other than 39.3216 MHz,
and nothing reads it.

Measured by `CPU-BOARD-3202/sim/IO_DCD_38_refresh_tb.v` (make
`test-iodcd38-refresh`, registered), whole sheet 38 with the DGA, both modes,
at 5, 6.75, 13.5, 20, 20.25, 27, 33.333, 39.3216 and 40 MHz: refresh average
13020.00-13022.22 ns (13020.83 exact at 39.3216 MHz), every single period
within one board clock of 13020.83 ns, time-out after a held cycle 19200 ns
(5 MHz, worst) to 32325 ns against the 19531.25-32552.08 ns window (the bench
allows 2 board clocks: 1 for the divider, 1 for edge sampling), TOUT high
6510.42 ns +- one board clock. On the old /256 the same bench failed at every
clock but 39.3216 MHz (refresh 102.4 us at 5 MHz, 75.9 us at 6.75 MHz,
15.36 us at 33.333 MHz, 12.8 us at 40 MHz).

Side effect to know: the simulations now define `BOARD_CLK_FREQ`, so the
other users of it in a sim build see 39321600 instead of their own 100 MHz
fallback: `ND120_CORE.v` `DEV_CLK_HZ` (SMD / Winchester delays in board
clocks, 2.54 times fewer) and `IO_PANCAL_40.v` `PANEL_HOLD_CYCLES` (panel
clock builds). The sim/ start-up trace does not use them; the runSim gates
that run the Verilog disc devices or the panel clock must be rerun.

The original proposal:


1. Replace the fixed `/256` RTOSC divider (`IO_DCD_38.v:407-417`) with a
   counter that makes 153.6 kHz from `BOARD_CLK_FREQ`: a fractional
   accumulator (add 153600 each tick, emit a pulse when it passes
   `BOARD_CLK_FREQ`), so the average rate is exact and the jitter is one tick.
   This one change puts back, in real time:
   refresh every 13.02 µs (row 11), the time-out window 19.5-32.5 µs (row 14),
   and PANOSC.
2. `BOARD_CLK_FREQ` must be set in every build that uses it. Today it falls
   back to 100 MHz silently (`DECODE_DGA_POW.v:348-350`). For the bus the
   fallback must be removed so a build without it fails.
3. Verilator: today's golden traces assume 1 tick = 25.43 ns. Setting
   `BOARD_CLK_FREQ=39321600` for the sims makes the new divider exactly /256,
   so the traces stay byte-identical. That has to be proven with
   `make compare` and the golden gates.

### Part B - minimum widths above 39.32 MHz

The short edges are 2-8 ticks of state machines inside PALs (44401B, 44801A)
and gate arrays. Above 39.32 MHz they get shorter than the original. Nothing
on today's boards runs above 33.333 MHz, so this is not urgent. If a faster
build comes, the bus PALs would need a clock enable that limits them to one
step per 25.43 ns. That touches the PAL equations and the CPU's own cycle, so
it needs its own design.

### Part C - the IDENT/grant delays (rows 4-6)

They are later than the manual's ~100 ns at every clock including the
original's. Slower is allowed by the bus, but LOKI's 320 ns rule (row 5)
assumes the search comes soon. Either LOKI's window is tied to the CPU
clock, or slow builds are not used with LOKI. A question for Ronny.

### Other option - a separate fixed bus clock

Run the bus interface (PALs, arbiter, refresh, time-out) on its own fixed
39.3216 MHz clock and cross to the CPU clock. All bus times would then be
the original's to the tick. **Not recommended without Ronny's decision:** on
the original board CPU and bus share OSC, the CPU-board signals (CACT,
BDRY50, GNT50 ...) are used by both sides every tick, and a clock crossing
there is a large change to the board's structure.

## 6. Test plan

1. **Unit test of the time base** (iverilog, `DECODE-GateArray/DGA/sim/` and
   `CPU-BOARD-3202/circuit/sim/`): run the new divider plus the DGA refresh
   and time-out logic with `BOARD_CLK_FREQ` = 5, 6.75, 13.5, 20, 20.25, 27,
   33.333, 39.3216 and 40 MHz, with the tb clock period set to match. Check in
   ns: refresh period 13.02 µs +- one tick, time-out for a held cycle inside
   19.5-32.5 µs +- one refresh period edge, TOUT pulse length. Verdict line
   `TB_RESULT: PASS`, registered in `Verilog/tests/run_all_tests.sh`.
2. **Whole-machine bus check at several clocks** (Verilator): give the probe a
   period setting (like `LOKI_CPU_PS` in the LOKI plan) and build with the
   matching `BOARD_CLK_FREQ`. Run `loki_bus_timing_probe.py` at 25, 50 and
   200 ns per tick. Keep the order rules of `bus_cycle_rules.py` as they
   are, and add a second table of time rules in ns with their sources: rows
   1, 2, 11, 12, 14 and 15 above, minimum or window per row. One run per clock
   (each is a full boot - about how long is UNVERIFIED).
3. **Golden traces unchanged at 39.3216 MHz:** `make compare`, `make test`,
   `make test-full`.
4. **LOKI in the simulated bus** at 20.25 and 6.75 MHz (the plan in
   [loki-pio-real-cpu-test-plan.md](loki-pio-real-cpu-test-plan.md) already
   runs both), then the Tang rig, then the Nexys.

## 7. Risks

- RTOSC feeds the panel oscillator too; changing it changes PANOSC. Traced
  since (section 5, Part A): nothing reads PANOSC.
- The fractional divider makes RFCLK edges one tick uneven; the time-out
  flip-flops sample on those edges. Shown harmless by
  `IO_DCD_38_refresh_tb.v` at nine clocks (section 5, Part A).
- At low clocks the refresh request now comes more often in CPU ticks: at
  5 MHz every 64 ticks instead of 512, so refresh takes a larger share of the
  bus (10-tick refresh cycle: about 16% instead of 2%). CPU speed at 5 MHz
  will drop by that share (worked out, not measured).
- The time-out window becomes shorter in ticks at low clocks (about 96-160
  ticks at 5 MHz). A slow card answering in ticks, not ns (the rig card adds
  two CPU clocks per answer, `loki-pio-real-cpu-test-plan.md:98-100`), keeps
  its margin, since LOKI answers in real time (about 1 µs, `PIO-BUS-ENGINE.md:11-15`).
- Golden traces: any build that forgets `BOARD_CLK_FREQ=39321600` in the sim
  shifts every refresh and fails the golden gates. That is the wanted loud
  failure, but it costs a run to find.

## 8. Open questions

1. "Identical to the original": is it enough that the long timers (refresh,
   time-out) are exact in real time and the short edges are never shorter than
   the original? Or must the short edges be the original's ns too, which needs
   the separate fixed bus clock (section 5, other option)?
2. Time-out: keep the 3202D's 19.5-32.5 µs (what the board does), or the
   ND-100 manual's 8 µs?
3. Should LOKI be expected to work with the slow Tang builds (6.75 and
   13.5 MHz), where the IDENT search comes later than LOKI's 320 ns window?

## 9. Not verified

- What LOKI actually does when an IDENT search comes after its 320 ns window
  (row 5): the LOKI code was not read, only its document.
- Which ND memory cards on a real bus depend on BREF~, and how long they can
  go without it (row 11 consequence).
- The three conflicts in section 3 between the captures and
  `nd-bus-interface-3202d.md`.
- Write data timing before BDAP~ in a CPU memory write: the picture draws
  address and data with the same level code, so it was not separated.
- How long a full-boot bus probe run takes.
