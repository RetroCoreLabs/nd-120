# The CGA IDB loop and FPGA timing

What the combinational loop on the CGA internal data bus (IDB) is, why the
FPGA timing tools cannot time it, what each board build does about it, and why
that is safe. Every measured number names the file it was read from. Most of
those files are build output kept on the build machine, not in git; where that
is the case it is said.

## What the loop is

The IDB of the DELILAH gate array is split into two one-way buses: FIDBI
(into the ALU and the IDB control block) and FIDBO (out of the ALU output
mux). In the netlist they close into a loop:

```
FIDBI --> ALU output mux, source SI[5] (EFIDB, the pass-through default)
      --> D_15_0[n] --> G_15_0[n] --> FIDBO
      --> BusDriver16 --> XFIDB_15_0_OUT                  [leaves the CGA]
      --> TTL_74245 --> board IDB --> TTL_74245
      --> XFIDB_15_0_IN
      --> BusDriver16  A_15_0_OUT = IO_15_0_IN   (no enable)
      --> XFIDBI --> CGA_IDBCTL_SEL6 .D (gated by ED)
      --> FIDBI    [closes]
```

- `DELILAH-CPU/CGA/circuit/BusDriver16.v`: `assign A_15_0_OUT = IO_15_0_IN;`
  - the pad is read back unconditionally.
- `DELILAH-CPU/CGA/circuit/CGA.v`: `assign s_FIDBO_15_0 = s_alu_IDB_15_0_OUT;`
  - FIDBO is driven only by the ALU output mux. The block comment above that
  line records the older form (FIDBO as an OR with the IDB control output) and
  the attempts made on it; the internal ring through PCR/PGS/PICMASK readback
  that it describes was cut by registering those readbacks.

A second arc runs from FIDBO through the MAC's PCR/SEG/XPT latches to the
logical-address path:

```
FIDBO --> MAC --> PCR / SEG / XPT (L8/L4 latches, transparent output used)
      --> MAC_LASEL / MAC_LA1025 --> LA_23_10
```

`Shared/ndlib/L8.v` models the latch as `L ? D : reg` in FPGA mode too, and
`CGA_MAC_SEGPT_SEG.v` leaves the registered tap `QA_R` unconnected. This is why
the worst paths on the Artix boards end at `MAC/MAC_LA1025/R_LA_L` (see the
table below).

The loop cannot be exercised by the machine: reading the IDB as an ALU operand
while driving the ALU result onto it would be two drivers on one bus.

## Why the timing tools cannot time it

The IDB source select `CSIDBS_4_0` is `CSBITS[41:37]`, a 5-bit binary field
of the microword (`CPU-BOARD-3202/circuit/CPU_PROC_CGA_33.v`). A binary field
has exactly one value, so the sources it selects are exclusive by
construction; no microcode scan is needed. The pass-through enables are
explicit defaults: `EFIDB` in `CGA_ALU_OUTMUX_IDBS.v`, and `ED` in
`CGA_IDBCTL.v` as the complement of the five internal enables:

```verilog
assign s_epins[5] = (s_epicmask_n & s_epicv_n & s_epics_n & s_epcr_n & s_epgs_n);
```

The tool cannot see this. The decoded enables are stored in flip-flops
(`IDBS_R1`/`IDBS_R2` in the output mux, five flip-flops in `CGA_DCD.v`) and
then cross module boundaries before they meet the data. What reaches each data
bit is a set of unrelated flip-flop outputs, data bits and an OR. Vivado's and
Gowin's loop checks are structural: any combinational cycle counts, whatever
the enables say.

So Vivado reports `[DRC LUTLP-1]` loops and, during synthesis, breaks each
loop itself with an auto-inserted false path (`Synth 8-326`) at a point its
heuristic picks. That point moves with every netlist change, and with it the
length of the worst reported path. A loop count is a property of one netlist:
the Nexys `build.tcl` comment records 5, 6 and 16 loops across 45 `drc.rpt`
files of the same source, and never 0. Never use a loop count as evidence that
something was fixed.

## Logic-level figures and their sources

The worst CPU path on each board, the same kind of path (control store WCS to
the MAC logical-address register) through the loop:

| board | clock | logic levels | data path delay | source |
|---|---|---|---|---|
| Nexys 4 DDR | 45.45 MHz | 31 | - | `fpga/nexys4ddr/timing-analysis/run_clk45/setup_paths_post_route.rpt:24` (build output) |
| QMTECH XC7A35T | 20 MHz | 49 | 44.564 ns | `fpga/qmtech-a35t/timing.rpt:431` (build output) |
| MEGA65 R6 | 20 MHz | 58 | 33.287 ns | `fpga/mega65/build/r6/timing-analysis/run_4/timing_summary_post_route.rpt` (build output) |
| MEGA65 R3 | 13.333 MHz | 93 | 56.906 ns | `fpga/mega65/build/r3/timing-analysis/run_2/timing_summary_post_route.rpt` (build output) |
| Cmod A7-35T | 27 MHz | 234 | 126.536 ns | `fpga/cmod-a7-35t/top5_paths.rpt`, five paths agree (build output) |
| Cmod A7-35T | 13.5 MHz | 232 | 122.594 ns | `fpga/cmod-a7-35t/README.md` (the `-slowclk` build) |

Same source, 31 to 234 levels: the number depends on where the tool broke the
loop, not on the machine. Halving the Cmod clock moved its path by 2 levels
and 4 ns (WNS -89.814 ns at 27 MHz, -48.963 ns at 13.5 MHz), so a lower clock
is not a fix.

A figure of "7 levels on the Nexys" circulated for a while. It came from a
sentence, not a report, and is wrong; the report says 31. Do not conclude from
the table that the unconstrained boards have large headroom: the Nexys (31,
with the rule below) and the QMTECH (49, without it) are close, and the gap is
just as well explained by the different part, memory and build options.

## What each board does

| board | rule for the loop | where |
|---|---|---|
| Nexys 4 DDR | explicit ordered false path through the ALU-result branch only, plus `LUTLP-1` downgraded to a warning | `fpga/nexys4ddr/nd120_timing.xdc`, `fpga/nexys4ddr/build.tcl` |
| QMTECH XC7A35T | no loop constraint; `LUTLP-1` downgraded, loop report written first to `drc_loops.rpt` | `fpga/qmtech-a35t/build.tcl` |
| Cmod A7-35T | no loop constraint (its `nd120_timing.xdc` holds one clock group only) | `fpga/cmod-a7-35t/nd120_timing.xdc` |
| MEGA65 R3 / R6 | no false path; the CPU period is chosen to fit the path (13.333 MHz on R3, 20 MHz on R4/R5/R6); `LUTLP-1` downgraded | `fpga/mega65/build.tcl` |
| Basys3 | `ALLOW_COMBINATORIAL_LOOPS` on the board nets, `LUTLP-1` downgraded | `fpga/basys3/nd120_basys3.xdc`, `fpga/basys3/vivado_build.tcl` |
| Tang Nano 20K | nothing for the loop in the `.sdc` | `fpga/tang-nano-20k/src/nd120_tang20k.sdc` |
| MiSTer | nothing for the loop in the `.sdc` | `fpga/mister/nd120.sdc` |

### The Nexys false path

```tcl
set_false_path \
  -through [get_pins -hier -filter {NAME =~ *DELILAH/ALU/FIDBI_15_0[*]}] \
  -through [get_pins -hier -filter {NAME =~ *DELILAH/ALU/ALU_OUTMUX/OUTMUX_IDBS/IDBS_R*/F_15_0[*]}] \
  -through [get_pins -hier -filter {NAME =~ *DELILAH/ALU/FIDBO_15_0_OUT[*]}]
```

The three `-through` points are ordered, so only the ALU-result (F) branch is
untimed. The legitimate path external IDB -> FIDBI -> output mux EFIDB ->
FIDBO -> MAC/INTR register loads stays timed.

Measured results, as recorded in the comment above that constraint in
`nd120_timing.xdc`: on the routed checkpoints of two failed builds it took
WNS -10.4 -> +0.044 ns (CPU domain +27.6 ns, 39 levels) and -50.7 -> -0.19 ns
(the remaining path a keyboard path); before it, the worst CPU path was
208 levels / 110 ns. The first real build with it closed at WNS +0.261 ns,
CPU worst path 40 levels / 42.8 ns. The `Synth 8-326` auto-cuts still appear;
synthesis breaks loops before any XDC applies.

Trap: the F pins exist only after elaboration, so the pre-synthesis read
reports `[Vivado 12-508]` "No pins matched"; that is expected. If
`[Vivado 12-4739]` appears after synthesis, a pattern was dropped and the long
path is back. Grep the build log for it whenever the WNS gate fails.

### The Nexys rule for the other way round

The rule above starts at the bus input. A path that starts at a register in
front of the ALU takes the ring the other way round:

```
register -> ALU result F -> output mux -> FIDBO
         -> MAC / interrupt / MMU readback -> FIDBI
         -> output mux D (the pass-through) -> ALU, as its D operand
         -> flags or carry -> next microcode address
```

F comes before FIDBI on it, so the rule above does not match. It is the same
impossible case: the bus source `ALU` is selected (`CSIDBS` code 0) and the ALU
function takes the bus as its operand. `tests/check_alu_bus_operand.py`
(`make test-alu-bus-operand`, in the unit suite) reads the two PROM images word
by word and fails if a word with bus source `ALU` has an ALU function with a D
operand. There is none.

`fpga/nexys4ddr/build.tcl` sets the rule after `synth_design`: ordered through
the output mux F pins, the FIDBO pins, the FIDBI pins and every output pin of
the `ALU_RALU` block. The last point is taken from the cell, because the pin
names on that block come out of synthesis. The build stops if one of the four
points is not found, and prints `ALU-bus-ALU trip untimed:` with the four
counts.

These paths are 39 to 45 logic levels and about three quarters wire. With a
small design around the CPU they fit the 30 ns period at 33.333 MHz by a small
margin; with more logic on the chip (the ND panel, the larger terminal) the
CPU is placed wider and they are the first to fail, although nothing was added
to them.

### The QMTECH result without the rule

From `fpga/qmtech-a35t/timing.rpt` (build output): WNS +4.645 ns, no failing
endpoint; the CPU clock `clk_cpu_pre` at 20 MHz closes at +4.645 ns over
27,692 endpoints. The same build has 16 `LUTLP-1` loops (`drc_loops.rpt`) and
10 `Synth 8-326` lines (`build.log`): the loop is there, and on this netlist
the tool happened to break it somewhere harmless. The Cmod A7, same die
family, without the rule, misses by 89.814 ns at 27 MHz.

## Why the rule is safe

- The loop cannot happen in the machine: the source select is one binary
  microword field decoded into distinct minterms, with the pass-through as the
  default (see above).
- The same source, with the same loops, boots SINTRAN III on the Tang Nano
  20K, the Nexys 4 DDR and the MiSTer, and the instruction-verify comparison
  against the ND-110 reference passes with it (see
  `tests/instruction-verify/CAMPAIGN-STATUS.md`).
- What it costs: Vivado's analysis through these paths is not trustworthy, so
  every CPU WNS on a board carrying the loop is a floor, not a guarantee.

One gap in simulation coverage: the PGS readback microwords (`IDBS,PGS`) run
only in SINTRAN-III paging traps, and no Verilator target boots SINTRAN. Only a
SINTRAN boot on a board exercises that leg.

## Clock constraints must be applied after synthesis

Not about the loop itself, but found on the same builds. Generated clocks do
not exist when an XDC is read before `synth_design`. The QMTECH's first
`nd120_timing.xdc` guarded its clock relationships with `get_clocks -quiet`;
the guard found nothing, no relationship was applied, and two storage-clock
crossings were timed against a 1.000 ns requirement (WNS -2.137 ns). The
Nexys and the QMTECH now apply clock relationships in Tcl after
`synth_design` (`fpga/qmtech-a35t/build.tcl`).

Do not use `set_clock_groups -asynchronous` for it: on the Nexys it left the
`nds_sync` handshake payload buses untimed, and floppy reads failed with
status 020032 and then hung. It also outranks `set_max_delay`, so it cannot
be softened afterwards. Use pairwise `set_max_delay -datapath_only`, bounded
at one destination period.

## The Verilog cut that was tried and reverted

A Verilog change that removes the loop was built: a second copy of the ALU
output network that FIDBI never enters (same enables, same other sources,
`SI[5]` tied low), driving only the outgoing bus driver, while the internal
FIDBO kept the pass-through. It passed its own equivalence bench
(`G_EXT(FIDBI = anything) == G(FIDBI = 0)`), the existing ALU benches and the
Verilator run to the OPCOM prompt. It was reverted because the Tang `fast20`
build lost timing with it: failing CPU endpoints 0 -> 1064, Fmax
22.849 -> 18.994 MHz, against a control build of the same tree without the
cut. Why is not established: either the extra logic congests a nearly full
part, or removing the loop made the analysis report paths that the loop's
breaking had hidden. The change was never committed, so no commit holds it;
its numbers were recorded only in this note.
