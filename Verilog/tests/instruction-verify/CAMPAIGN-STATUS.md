# Instruction verification: what passes

Two verification layers per INSTRUCTION-B area:
- **Deep verdict**: run the area to its own `== END OF TEST ==` and count
  error lines (the area's full case sweep, tens of thousands of
  instructions; catches what the golden window cannot).
- **Golden gate**: `run_area_test.sh <AREA>` - first 400 instructions
  trace-compared against the ND-110 reference, mechanical comparator.

Only the golden gate is automated (`make test-instr`, the 13 areas in
`INSTR_AREAS`). The deep verdicts were measured by hand in an
FF-mode build (`USE_LATCHES=0`); their logs are not in this repository, so
the "0 err" column cannot be re-checked from it - re-run an area to
its END OF TEST to confirm it.

| Area | Deep END-OF-TEST | Golden 400 gate |
|---|---|---|
| ARGUMENT | PASS, 0 err | PASS |
| MEMORY-REFERENCE | PASS, 0 err | PASS |
| REGISTER-OPERATIONS | PASS, 0 err | PASS |
| SHIFT-INSTRUCTIONS | PASS, 0 err | PASS |
| BIT-OPERATIONS | PASS, 0 err | PASS |
| SEQUENCE | PASS, 0 err | PASS |
| STACK | PASS, 0 err | PASS |
| BYTE-STRING | PASS, 0 err | PASS |
| BCD | PASS, 0 err | PASS |
| ND100-24BIT | PASS, 0 err | PASS |
| ND100-CX | PASS, 0 err | PASS |
| PRIVILEGED | PASS, 0 err | PASS |
| 32-BITS-FLOATING | PASS, 0 err | PASS |
| 48-BITS-FLOATING | **N/A** - machine is 32-bit-float configured (see docs/48bit-float-not-configured.md) | not gated (the 400 window ends before the float instructions, so a pass there proves nothing) |
| RUN | **NOT proven.** RUN handles IOX-ERROR and has reached LEVEL 13 / ARGUMENT `== END OF TEST ==` once - one area's end inside RUN's level loop, not the end of RUN. No error count was recorded and there is no log | not gated - not in `INSTR_AREAS` nor in `tests/run_all_tests.sh`; see `Verilog/docs/RUN-level14-livelock-analysis.md` |

Two places where the Verilog differs from what the Logisim drawings
generate, both needed for these areas to pass:
1. `CGA_ALU_QREG` MUXQ15.D3 - multiply product/overflow
   (docs/MPY-dynamic-overflow-rootcause.md).
2. `CGA_CPU_ALU_CONTR` SSEL latch - shift-type capture
   (docs/SHIFT-serial-input-rootcause.md).

Regenerating either file from the Logisim drawing brings the fault back
unless the drawing is corrected first.
CPU self-test: 0 execution-phase STERR visits.
