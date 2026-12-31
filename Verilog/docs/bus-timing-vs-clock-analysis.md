# ND-bus timing against the CPU clock

Question: does the ND-120 make its ND-100 bus cycles the same as the original
board, whatever clock the FPGA build runs the CPU at (5, 20, 40 MHz ...)?

Short answer: **no** for the short bus edges, which are counts of ticks of
the CPU clock. **Yes** for refresh and the bus time-out: the refresh clock
RTOSC is made from `BOARD_CLK_FREQ` (section 5), so refresh and the time-out
are the original's real time on every board.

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

### The long timers

- **Refresh clock.** On the original board RTOSC = OSC / 256 = 153.6 kHz
  (39.3216 MHz / 256). In the RTL, `IO_DCD_38.v` makes 153.6 kHz from
  `BOARD_CLK_FREQ` (section 5). In the DGA,
  A633 halves it to RFCLK (`DECODE_DGA_POW.v`, READ). Refresh request
  every 13.02 µs (512 ticks at the original clock).
- **Bus time-out (BERROR~).** Not a timer of its own: flip-flop A631 samples
  the refresh request on each RFCLK rise; if it is still waiting, TOUT goes
  high (`DECODE_DGA_POW.v`, READ). So the time-out is 1.5 to 2.5
  refresh periods.
- **Panel oscillator PANOSC** is RFCLK / 2 (`DECODE_DGA_POW.v`, READ).
- **Delay chains** in the memory/bus interface (BLRQ->BLRQ50, CGNT->25/50,
  BGNT->25/50/75, REF->REF100 4 ticks, ...) are AM29C821 register stages on
  OSC (`CPU-BOARD-3202/circuit/sim/MEM_LBDIF_48_tb.v:21-28`, READ). There is no
  delay-line chip or one-shot model (74121/74123/74221) on the bus path.

### What runs in real time

These use `BOARD_CLK_FREQ` (Hz of the CPU clock):

| Item | Where | Note |
| --- | --- | --- |
| Refresh clock RTOSC | `IO_DCD_38.v` | section 5 |
| RTC 20 ms / 5 ms | `DECODE_DGA_POW.v:345-385` | FPGA only. Verilator uses 8192 / 2048 ticks unless `RTC_REAL_PERIOD` |
| Console UART bit time | `Shared/support/SC2661_UART.v` (DOC: `build-defines.md:98-100`) | |
| Panel clock (68705) | `IO_PANCAL_40.v:175-199`, `PANCAL_68705_CLOCK.v` | |

Each board sets `BOARD_CLK_FREQ` with its clock: Nexys `build.tcl:149,372`,
MiSTer `nd120.qsf:641` (20000000), Tang and MEGA65 per variant (READ /
`build-defines.md`, DOC). So the per-board frequency is known at
build time. The short bus edges do not use it.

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
LOKI's docs state this too (`PIO-BUS-ENGINE.md:17`, DOC).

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
| 11 | Refresh period | real time, not ticks (section 5); 512 at the original clock | 13.02 µs | 13.02 µs | 13.02 µs | 13.02 µs | about 15 µs | no |
| 12 | Refresh cycle, BMEM~ fall to BDRY~ rise (3->13) | 10 | 254 ns | 2.0 µs | 500 ns | 250 ns | 320 ns example | slower only |
| 13 | BREF~ low (3->9) | 6 | 153 ns | 1.2 µs | 300 ns | 150 ns | - | - |
| 14 | Bus time-out window (logic: 766-1280 ticks at the original clock; DOC) | real time, not ticks (section 5) | 19.5-32.5 µs | 19.5-32.5 µs | 19.5-32.5 µs | 19.5-32.5 µs | 8 µs (manual) - the 3202D is longer | no |
| 15 | BERROR~ / BDRY~ time-out pulse | 1 (CAPTURE) / 3 (DOC) | 25 / 76 ns | 200 / 600 ns | 50 / 150 ns | 25 / 75 ns | about 50 ns (LOKI `BUS-PROTOCOL.md:1122`) | 1 tick = 25 ns at 40 MHz is shorter than 50 ns |
| 16 | Gap between two bus cycles (DOC, PROBE) | 3 | 76 ns | 600 ns | 150 ns | 75 ns | - | - |

**Which scale with the clock:** every row but 11 and 14, which are real time
(within two board clocks, section 5). The others are tick counts.
The handshake rows (7-10) stay correct in order at any clock; only their
length changes. The rows with a fixed real-time meaning are 2, 4-6, 11, 12,
14 and 15.

Three values differ between the captures and `nd-bus-interface-3202d.md`;
which is right is not settled:
- Row 15: the pictures show TOUT/BERROR~/BDRY~ low for 1 tick
  (`iox_read_timeout.json`, `mem_read_timeout.json`); the timing summary in
  `nd-bus-interface-3202d.md` says 3 ticks (PROBE).
- Row 13: the picture shows BREF~ low 6 ticks; the same doc says 7.
- Row 8: the picture shows 1 tick; the same doc's summary says 2.

## 4. Measurements at other clocks

- **No bus timing has been recorded on any board** at any clock.
- **A Verilator run at another clock shows nothing new for the tick counts.**
  The simulator has no real time: one tick is one sysclk flip pair
  (`runSim/Run120.cpp`, DOC). The tick counts are the same whatever period
  a tick is said to have. The ns values in section 3 are tick counts times
  the period, not measurements.

## 5. The real-time time base

Below 39.32 MHz a tick is longer than 25.43 ns, so short
edges (rows 1-3, 7-10) cannot be as short as the original. They are
**never shorter** than the original there (which the bus allows: the manual
gives minimums). The long timers are **exact in real time** at any clock.

### The refresh clock RTOSC

`IO_DCD_38.v` makes RTOSC with a counter that adds
153600 every board clock and wraps at `BOARD_CLK_FREQ`; RTOSC is high while
the counter is in its upper half. It stands in for the second 74393
(CHIP_13C_2) in latch mode and bits 7:4 of the FF-mode counter; PPOSC (the
UART reference) is not part of it. At 39321600 the counter holds 153600 * n,
so RTOSC is bit for bit a /256 divider in both modes. `BOARD_CLK_FREQ` has no
default in `IO_DCD_38.v` and `DECODE_DGA_POW.v`: a build without it stops.
All simulations set 39321600.

The readers of RTOSC (all in `DECODE_DGA_POW.v`): A633 -> RFCLK
-> refresh request (A630) and time-out (A631, A636); A629 -> PANOSC -> the
68705 TIMER pin in `IO_PANCAL_40.v`, which nothing uses (it is in that
module's unused-bits list; the panel clock model counts `BOARD_CLK_FREQ`
itself); A623..A619 -> TESTO (not connected on sheet 39) and, through A620,
the A624/A616/A618/A617/A627/A626 RTC chain, whose outputs nothing reads
(the RTC is a `BOARD_CLK_FREQ` counter). PANOSC changes rate on boards other
than 39.3216 MHz, and nothing reads it.

Measured by `CPU-BOARD-3202/sim/IO_DCD_38_refresh_tb.v` (make
`test-iodcd38-refresh`, registered), whole sheet 38 with the DGA, both modes,
at 5, 6.75, 13.5, 20, 20.25, 27, 33.333, 39.3216 and 40 MHz: refresh average
13020.00-13022.22 ns (13020.83 exact at 39.3216 MHz), every single period
within one board clock of 13020.83 ns, time-out after a held cycle 19200 ns
(5 MHz, worst) to 32325 ns against the 19531.25-32552.08 ns window (the bench
allows 2 board clocks: 1 for the divider, 1 for edge sampling), TOUT high
6510.42 ns +- one board clock. With a fixed /256 divider the same bench fails
at every clock but 39.3216 MHz (refresh 102.4 us at 5 MHz, 75.9 us at
6.75 MHz, 15.36 us at 33.333 MHz, 12.8 us at 40 MHz).

Things that follow from it:

- The simulations define `BOARD_CLK_FREQ` = 39321600, so the other users of
  it in a sim build see that value: `ND120_CORE.v` `DEV_CLK_HZ` (SMD /
  Winchester delays in board clocks) and `IO_PANCAL_40.v`
  `PANEL_HOLD_CYCLES` (panel clock builds).
- A sim build that does not set `BOARD_CLK_FREQ=39321600` shifts every
  refresh and fails the golden trace gates.
- The fractional divider makes RFCLK edges one tick uneven; the time-out
  flip-flops sample on those edges. `IO_DCD_38_refresh_tb.v` shows this is
  harmless at nine clocks.
- At low clocks the refresh request comes more often in CPU ticks: at
  5 MHz every 64 ticks instead of 512, so refresh takes a larger share of the
  bus (10-tick refresh cycle: about 16% instead of 2%). CPU speed at 5 MHz
  drops by that share (worked out, not measured).
- The time-out window is shorter in ticks at low clocks (about 96-160
  ticks at 5 MHz).

### The short edges above 39.32 MHz

The short edges are 2-8 ticks of state machines inside PALs (44401B, 44801A)
and gate arrays. Above 39.32 MHz they are shorter than the original. A clock
enable that limits the bus PALs to one step per 25.43 ns is not built.

### The IDENT/grant delays (rows 4-6)

They are later than the manual's ~100 ns at every clock including the
original's. Slower is allowed by the bus, but LOKI's 320 ns rule (row 5)
assumes the search comes soon.

## 6. Not verified

- What LOKI actually does when an IDENT search comes after its 320 ns window
  (row 5): the LOKI code was not read, only its document.
- Which ND memory cards on a real bus depend on BREF~, and how long they can
  go without it (row 11).
- The three differences in section 3 between the captures and
  `nd-bus-interface-3202d.md`.
- Write data timing before BDAP~ in a CPU memory write: the picture draws
  address and data with the same level code, so the two are not separated.
