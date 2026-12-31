# MPY: the multiply loop, overflow and the Q register serial input

How the MPY microcode builds its product and sets the overflow bits, and why
the Q register's bit-15 mux (MUXQ15 in
`DELILAH-CPU/CGA_ALU/circuit/CGA_ALU_QREG.v`) must take F[0] on its D3 input.

With Q[0] on that input instead of F[0], every MPY product's low word is 0
and the +/-32768 boundary overflow is lost. INSTRUCTION-B MEMORY-REFERENCE
then reports:
`DYNAMIC OVERFLOW BIT NOT SET. SHOULD HAVE BEEN -> "MPY" FAILED (MPY2OP)`

## How MPY sets overflow (from the DELILAH listing)
`ND-120-DELILAH-K.LISTING.TXT` 11642-11665, multiply loop MPY1/MPY2 (CSA 4424-4434):
- 004431: `B,R5 ALUF,PASSB ALUD,SRD ... COND,F=0 F,NEXT F,HOLD` — evaluates the
  F=0 condition on the (shifted) multiply result in R5.
- 004432: `B,R4 ALUF,ZERO ALUD,B ... T,JMP MPY3 CONDENABL` — conditional jump to
  MPY3. NOTE this word's own ALU op is `ALUF,ZERO` (result 0 -> live ZF=1).
- 004433 (fall-through = overflow): `B,R4 ALUF,PASSD ALUD,B IDBS,ARG 60` — load R4=060.
- 004434 MPY3: `A,STS B,R4 ALUF,ORAB ... STS,LO` — STS <- STS OR R4, sets bits
  4 (static ovf, 020) and 5 (dynamic ovf, 040).
Intended: overflow => branch NOT taken => 004433 runs (R4=060) => both bits set.

## The other parts on the overflow path
- STS register `CGA_ALU_STS.v` ("Page 51"): bit4 = STS4_MUX, bit5 = STS5_MUX;
  CSTS=11 selects D0 (databus FIDBO) for both; bits 4/5 are structurally
  identical on the databus path -> the register cannot set bit4 while dropping
  bit5. STS,LO decodes to CSTS_1_0=11 (via CGA_CPU_ALU_CONTR).
- ALU overflow `CGA_CPU_ALU_RALU.v`: s_ovf = signed-add overflow;
  ALU zero-flag ZF is 1 iff F==0, via GATES_6/7/11.
- MIC condition select `CGA_MIC_CSEL.v`: F=0 token (0o340) -> TSEL selects the ZF
  mux input (idx6); JMP/NEXT follow the true/false mapping.

## The Q register serial input (MUXQ15 D3)

CGA_ALU_QREG.v MUXQ15 input D3 is the qsel=11 shift-right-double serial
input. It takes F[0], the bit leaving the R-side shifter. In the FMU multiply
loop (microword 004427: ALUF,A+B ALUD,SRD ALUM,FMU) the product's low bits
stream from R5 into Q through exactly that input. Q is cleared at MPY entry
(004424 ALUF,ZERO ALUD,Q).

If D3 takes Q[0] instead - a 16-bit ROTATE of Q onto itself - Q stays 0
through the whole loop: the product low word is always 0, PASSQ (004436)
returns A=0, and the SLD overflow probe (004430, RLI=Q15) loses the +/-32768
boundary bit, so boundary overflows (product exactly +32768: 000002x040000,
100000x177777) do not set the overflow bits. Every other bit of the qsel=11
mux chain takes Q[i+1] (a true right shift), and the mirror link for
shift-LEFT-double is RLI = Q15 in CGA_CPU_ALU_CONTR GATES_18/40.

This is a data-path connection with no clocks involved; it is the same in
latch and FF modes.

On the original schematic (CGA page 43, QREG) the MUXQ15 inputs are D0=Q15,
D1=F15, D2=Q14, D3=F0, and the mux output goes to the R81P A input whose QA
output is Q15. The original PDF scan is very unclear at exactly this point.

Measured with a 10-pair MPY operand sweep (deposited program
`MPYSWEEP2.BPUN`, results read back from RAM), in both USE_LATCHES=0 and =1:
- all 10 sweep products are correct (2x037777=077776, 177777x177777=000001, ...);
- the overflow bits (Q=020 dynamic, O=040 static) match the nd100x reference
  emulator's MPY rule "abs(result) > 32767 -> set O and Q" on all 10 pairs,
  including product exactly -32768 (fits, but the negate-first microcode
  algorithm still flags it - nd100x does the same).

REGENERATION HAZARD: Logisim is the source for this generated Verilog, and
the Logisim CGA_ALU QREG sheet has Q0 on the MUXQ15 D3 wire. Regenerating
CGA_ALU_QREG.v from Logisim brings the wrong wiring back; the drawing must be
corrected (Q0 -> F0) before any regeneration.

## How to probe MPY

- Deposit programs and the run recipe: `runSim/mpy-tests/README.md`
  (`mpycheck.s`, `mpylvl.s`, `mpysweep2.s`; results read back from RAM).
- Microcode-level probe: build runSim with
  `make compile USE_LATCHES=0 EXTRA_VDEFINES="--public-flat-rw" EXTRA_CFLAGS="-DND120_PROBE_MPY"`.
  The `ND120_PROBE_MPY` block in `runSim/Run120.cpp` prints `[mpy]` lines for
  CSA 004425-004435. Start the deposited program from MOPC with `1000!`; both
  input pacing (`ND120_STDIN_GAP=300000`) and `stdbuf -oL` are needed, or the
  `1000!` is dropped and the probe output is not live. `loadfile()` does not
  set P, so MOPC `1000!` is how a deposited program is started.
