# Shift types ROT/ZIN/LIN: how the shift-type bits are captured (SSEL latch)

The shift-type bits of a shift instruction are captured by the `SSEL_LATCH`
transparent latch in
`Verilog/DELILAH-CPU/CGA_ALU/circuit/CGA_CPU_ALU_CONTR.v`, the same way the
MIC captures its instruction register. This page says why it has to be a
latch and not a rising-edge flip-flop.

## What a flip-flop there does

With rising-edge flip-flops on LDIRV in that place, the INSTRUCTION-B
`SHIFT-INSTRUCTIONS` area reaches `== END OF TEST ==` with 3988
error lines: sub-tests `SHA5OP-8OP`, `SHD5OP-8OP`, `SHT5OP-8OP` (the
`ZIN SHR` / `ROT` / `ROT SHR` / `LIN` modes) fail **all 256 cases each**,
plus part of the `SAD*OP` (shift-double) family. Sub-tests 1OP-4OP (plain
arithmetic modes) pass.

The golden-trace 400-instruction windows cannot see this: the failing
sub-tests execute deeper in the area than the golden coverage reaches.

## Reference cases (deposit-BPUN, `Verilog/runSim/shift-tests/`)

`shiftcheck.s` runs 12 hand-encoded shift cases and stores (result, STS)
pairs. The reference is nd100x (`ShiftReg()` in `src/cpu/cpu_instr.c` of the
nd100x repository: ROT re-enters the shifted-out bit,
ZIN enters 0, LIN enters M, M := last bit shifted out; M = STS bit 7).

With the flip-flops **every shift executes in plain arithmetic mode**:
- `SHA ROT 1` of 0100001 gives 000002 (plain SHL) instead of 000003
- `SHA ZIN SHR 1` of 0100001 gives 0140000 (sign copy) instead of 0040000
- `SHA LIN 1` with M=1 gives 000000 instead of 000001
- `SHT`/`SHD` identical; the M flag itself is correct in every case
  (the shift-out path and STS update work; only the serial INPUT is wrong).

## The capture path

The shift-type field is instruction bits 10:9 (00 plain, 01 ROT, 10 ZIN,
11 LIN). In `CGA_CPU_ALU_CONTR` it is captured from the CD bus on the LDIRV
strobe, muxed with the microcode `CSMIS` field
(`CSMIS*_MUX`, selected by `CSALUM=11` = "take serial-input select from the
instruction"), registered into `SSEL` by `CONTR_REG` on ALUCLK, and decoded
by GATES_20-24/31-37 into the ALU serial inputs `RRI`/`RLI`/`QLI`.

A **rising-edge D flip-flop** clocked by LDIRV cannot make that capture.
Probing every LDIRV edge during a run (`ND120_PROBE_SHIFT` in
`runSim/Run120.cpp`) shows the phase relationship:

- at every LDIRV **rise**, CD = 000000 - the bus does not yet hold the
  instruction;
- at every LDIRV **fall**, CD holds the instruction word (155401, 156477,
  157401, ... each of the test's opcodes in program order, with the correct
  type bits present on the module's own `s_cd_10_9` input).

So a rising-edge capture gets 0 every time, `SSEL` decodes as 00, and every
shift runs plain. The MIC's own instruction register works for the same
reason: the CGA_MIC `IRLATCH` is an `L8` **transparent latch** gated by
LDIRV - it tracks CD through the LDIRV-high window and holds the value
present at the fall. The same is required here, in latch builds and FF
builds alike.

## The latch

One `L8` (`SSEL_LATCH`) gated by LDIRV, wired
exactly like the MIC IRLATCH: transparent through the LDIRV-high window in
latch mode, sysclk-sampled while LDIRV is high in FF mode. No ifdefs; the
downstream mux/register/decode chain is the generated one.

Measured with shiftcheck: all ROT/ZIN/LIN single-bit and multi-bit cases
match the nd100x reference. The `SHIFT-INSTRUCTIONS` area passes
(`Verilog/tests/instruction-verify/CAMPAIGN-STATUS.md`).

## Known difference from nd100x (the hardware's microcode decides)

`SHA LIN SHR 2` with M=1 on A=0: nd100x samples M **once** per instruction
(gives 0140000); the microcode loop inserts the **live** M each microcycle
and updates M per step (gives 0040000 - a link-chain shift).

## Logisim regeneration hazard

`CGA_CPU_ALU_CONTR.v` is Logisim-generated. If the Logisim CGA_ALU_ drawing
(schematic page 42) draws MEMORY_46/47 as D flip-flops on LDIRV, regenerating
the Verilog brings the flip-flops back. (The IR capture on the MIC sheet is
a latch.)

## Probe recipe

```
cd Verilog/runSim
make compile USE_LATCHES=0 EXTRA_CFLAGS="-DND120_PROBE_SHIFT" \
  VERILATOR_FLAGS="--trace -Wall --cc ../ND120_TOP.v --public-flat-rw \
  $(SUPPRESS_FLAGS) $(SIM_DEFINES)"
printf '1000!\r' | ND120_STDIN_GAP=300000 ND120_MAX_CNT=3300000 \
  ND120_BINLOAD_CHECK=1000:144 stdbuf -oL ./obj_dir/VND120_TOP \
  shift-tests/SHIFTCHECK.BPUN
```

`[shp-ir]` lines log LDIRV edges with the CD bus and captured bits;
`[shp]` lines log the SSEL/RRI/RLI/QLI decode whenever a shift-loop
microword (`CSALUM=11`) executes.
