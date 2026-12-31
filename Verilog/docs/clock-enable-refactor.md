# The CPU clocks in FF mode: registered clocks in place of gated clock nets

Parts: `CYC_TERM_D.v`, `CYC_CC_D.v` and the second `PAL_44307C` instance in
`CYC_36.v`.

## Why

The original CPU makes its clocks (ALUCLK, MCLK, MACLK, UCLK, CLK) with
combinational gates in `CYC_36` and fans them out as clock nets. On an
FPGA, Vivado force-inserts global buffers on exactly these nets and STA
cannot constrain the dozens of gated clock domains (Basys3 routed WNS
about -38.7 ns). In `FPGA_FF_MODE` they are clean sysclk-generated
flip-flop clocks instead.

## Phase-accurate clocks via validated mirrors

The gated-combinational clocks of `CYC_36` are clean sysclk-generated FF
clocks in `FPGA_FF_MODE`, boot byte-identical to golden (seqcheck IDENTICAL). The
key: each clock's enable fires on the FSM's **next-state**, which leads by one
cycle, so registering it lands the rising edge on the exact edge the gated
clock fires (net-zero latency).

- **Validated next-state mirrors** of `PAL_44601B` (PALs stay untouched & golden):
  - `CYC_TERM_D.v` - TERM next-state. Exhaustively validated == PAL (all 16 states x
    2 TERM x 128 inputs = 4096 checks, 0 err; mutation-tested). `make test-cyctermd`.
  - `CYC_CC_D.v` - CC3..CC0 next-state. Exhaustively validated == PAL (512 checks,
    0 err). `make test-ccd`. (Both in `CPU-BOARD-3202/circuit/sim/`.)
- **MCLK/MACLK/UCLK next values**: a SECOND (combinational) `PAL_44307C` instance is
  fed the next-state (TERM_D + CC_D) - the real PAL reused, no mirror of 44307.
- **Per clock**: register the predicted next LEVEL: `q <= <clock>_NEXT`.
  Registering only the rise pulse
  `<clock>_NEXT & ~<clock>_NOW` keeps every RISING edge phase-accurate
  (which is all boot seqcheck exercises) but collapses the HIGH phase to
  1 sysclk. Level consumers then break: `CPU_CS_ACAL_17`'s address latches are
  transparent while MACLK is HIGH, so with a 1-sysclk MACLK the WCS address
  (LUA) freezes mid-microcycle and the DGA instruction-dispatch address (WCA,
  e.g. o7250) never reaches the WCS -> FF-mode program execution hangs.
  MCLK/MACLK/UCLK are level-registered:
  identical rising edge, full high phase reproduced. RULE: a generated
  replacement for a gated clock must reproduce the WAVEFORM, not just the
  rising edge - transparent-latch consumers use it as a level.
  - ALUCLK: `aluclk_en = TERM_D & ~LCS`.
  - CLK (`~TERM_n`): `clk_en = TERM_D`; the clean `clk_pa` also feeds the FSM's own
    `PAL_44403/44404` `.CLK` (their clock source changes, the PALs do not).
  - MCLK/MACLK: `~(TERM_n_next & MCLK_n_next/MACLK_n_next)` from the 2nd 44307.
  - UCLK: `TERM_n_next & UCLK_44307_next`.
- **Not converted**: WRFSTB (no posedge/clock use - the WRF clocks on ALUCLK).
- **Consumers unchanged** - they still `posedge <clock>`, but on a clean FF clock
  instead of a gated LUT net. (A true single-sysclk domain, with consumers
  on `if(<clk>_en)`, is not built.)
- **OSC** (the FSM clock): `= sysclk` in sim; on FPGA `oc_select=2'b11` constant-
  folds it to `clk1`, so it is a clean clock net (not the gated-clock problem).

Gate for all of the above: `sim/seqcheck.py` after `make compare` -> address
sequence IDENTICAL, FF reaches o002001@69778 / o002047@72362.

## The two idioms, and WHEN to use each

The header of `Shared/ndlib/LATCH.v` records the trap:

> Edge-detect was tried first and broke LCS loading, because during LCS load
> `s_aluclk_n` is held high constantly - no rising edge ever appears, so an
> edge-detect FF never fires and CSEL_Q stayed at its init value.

So there are two patterns, and picking wrong silently breaks boot:

**A. Level-capture (the LATCH pattern) - the SAFE DEFAULT.**
```verilog
always @(posedge sysclk) if (enable_level) q <= d;   // tracks d while enable high
```
Use when the "clock"/enable can be **held static** across a whole phase (the LCS
load holds ALUCLK's source static). Matches `L4.v`/`L8.v`/`LATCH.v`. Transparent on a 1-sysclk grain - the closest synchronous analog of the
original 74xx transparent latch.

**B. Edge-enable (one-shot) - only where a true single pulse per cycle is needed.**
```verilog
reg d1; always @(posedge sysclk) d1 <= raw;
wire en = raw & ~d1;                                 // 1-sysclk pulse on rising edge
always @(posedge sysclk) if (en) q <= d;
```
Use for genuine edge-triggered registers whose source **pulses** every cycle
(MCLK/MACLK/UCLK per bus cycle). NEVER use where the source can sit static - that
is the trap in the LATCH header.

**The rule.** The level-vs-edge choice is decided
by the primitive's *type*, not per instance:

- **Transparent latches** (`LATCH`, `L4`, `L8`) are level-sensitive - they must
  track D across the whole enable-high window -> **pattern A (level-capture)**.
  The LCS trap only applies to these.
- **Edge flip-flops** (`D_FLIPFLOP`, `J_K_FLIPFLOP`, `T_FLIPFLOP`, `R81`, `R41P`,
  `R81P`, `SCAN_FF`) trigger on `posedge <clock>` -> **pattern B (edge-detect)**.
  There is NO LCS trap for them: a real edge FF clocked on a static-held signal
  *also* never fires, so edge-detect (`raw & ~raw_d`) is the exact equivalent.

So for the FF primitives the choice is uniform - edge-detect for all of
them - and `make compare` checks it.

## Why the enable must come from the next state

An enable derived from an already-risen clock is ONE sysclk late by
construction; edge-detect, level-capture and moving every consumer to
sysclk all capture one sysclk late for that reason. Each enable here comes
from the cycle FSM's NEXT state (available
combinationally before the edge), so the registered clock rises on the
exact sysclk edge the gated clock does.

## References
- `fpga-debug-methodology.md` 3.2 - timing closure on the Xilinx boards.
- `sim/FPGA_REFACTORING_GUIDE.md` - the async-clock -> synchronous pattern.
- `Shared/ndlib/LATCH.v` - the reference for pattern A and the LCS trap.
- `boot-golden-spec.md` - the boot phases `make compare` must still hit.
