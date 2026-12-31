# The interrupt status fence, level 14 and the IIC code (INSTRUCTION-B RUN area)

How the DELILAH interrupt controller stops an interrupt it has just taken
from being dispatched again (the Am2914 status fence), and how the `TRA IIC`
microcode finds the internal interrupt code. The INSTRUCTION-B `RUN` area is
the only test that exercises both. RUN has not been run to its end and is not
gated - see `tests/instruction-verify/CAMPAIGN-STATUS.md`.

The numbers below are probe-measured on the FF-mode runSim build (probes:
`ND120_PROBE_RUNIDENT` in `runSim/Run120.cpp`).

## What RUN does at level 14

1. RUN starts its stressors. The dummy-output phase performs IOX writes that
   raise real IOX-error internal interrupts (`ioxerr_n` input pulses,
   ~every 1000 evals).
2. Each pulse latches request bit 10 in `CGA_INTR` (IRSRC bit map: bits 0-3 =
   external levels 10-13; bits 8-13 = internal detects: 8=Z, 10=IOXERR,
   11=PARERR, 12=NOR, 13=POWFAIL; latched in IRQ_REG RQBITs, set/hold until
   CLRQ).
3. The CPU switches to PIL 14 correctly (measured PIL trace: ...10, 13, 12,
   then 14).
4. The level-14 handler ends in the `TRA IIC` microcode (TAIIC, csa 03665),
   which ends in `CLR14: R1:=037760; CLRXX: PIC,MCLPID` = the internal-detect
   clear. The status fence is what lets the handler get that far. With the
   fence dead (`ND120_INTR_STATUS_FENCE_OFF`), at PIL 14 EVERY macro
   instruction boundary re-dispatches the internal-interrupt service
   (csa 03756 -> EXT14 -> PLINT -> MACRI): measured 14,487 EXT14 dispatches
   for 14,486 MACRI boundaries in 1.1M evals, while TAIIC stays at 21
   entries. The level-14 handler never executes its dismissal, the detect bit
   never clears, levels 10-13 starve, and RUN stalls right after
   `== DUMMY OUTPUT STARTED ==` without printing `IOX-ERROR STARTED`.

## The PIC mask

`CGA_INTR` has NO PIL input - suppression of requests at-or-below the
current level is done via the PIC mask register (MPIE, `PICMASK` in
CNTLR/IRQ_MASK). The level-switch microcode reloads it on every switch
(PLINT -> PLVO -> PICFM/PICF2, `PIC,LMSK`); for a switch TO level 14 the
mask must disable the internal detect bits (the microcode's own constant
077760 = bits 4-13 appears at PICF2+1 for exactly this).

## The status register cells (SBIT, schematic p.87)

The DELILAH interrupt system is a close copy of the **Am2914** Vectored
Priority Interrupt Controller (1978 Am2900 Family Data Book). The Am2914
rule that RUN depends on:

> "The Read Vector microinstruction ... **also automatically loads the value
> 'vector plus one' into the Status Register**." (Am2900 Family Data Book)

The Status Register is the fence that stops the interrupt just taken from
being re-dispatched. Our `CGA_INTR_CNTLR_VECGEN_STAT` implements it as six
`SBIT` cells (schematic p.87), whose D input is:

```
D = (SIN & DCDG & DCDF & GPE)      <- load S-bus data   (LDSTAT)
  | (DCDG & DCDFN & STS)           <- hold
  | (VINN & DCDF & DCDGN)          <- load vector+1     (RDVECT)
```

The sheet has two places where the transcription is easy to get wrong:

1. **Cell** (`..._STAT_SBIT.v` GATES_3): the vector-load NAND's middle input
   is **`DCDF`**, as the sheet's SBIT detail box shows. With `GPE` there the
   vector+1 load cannot fire.
2. **Instances** (`..._STAT.v`, all six): the six SBIT blocks on the sheet
   are drawn WITHOUT pin names (only the detail box names them), so the pin
   order has to be read off the drawing. Pin reads (top SBIT = HISTAT2, pins
   from top):
   pin2 = the XNOR increment output (**VINN** = the vector+1 bit),
   pin3 = **HIF** (the group F strobe, also on HISTAT1/HISTAT0),
   pin6 = **G_N** (same on all six SBITs).

The wiring in `CGA_INTR_CNTLR_VECGEN_STAT.v` (all four cases fall out of the
cell equation + the MDCD strobe polarities):

    DCDF/DCDFN = HIF / HIF_n     (group F strobe: RDVECT-of-this-group, LDSTAT)
    DCDG/DCDGN = G / G_N         (G is ACTIVE LOW: 1 idle, 0 on RDVECT/MCLR)
    VINN       = XNOR chain      (the vector+1 bits)
    GPE        = HIGE / LOGE     (group-enable, the FIDBO3/FIDBO4 buffers)
    SIN        = S-bus
      idle -> hold | LDSTAT -> load S-bus | RDVECT -> load vector+1 | MCLR -> clear

The comparator (VECGEN_CMP/MAGCMP, p.88) computes VGES = (V >= S), the
Am2914 rule.

Nothing but RUN exercises the fence: all 13 other INSTRUCTION-B areas pass
with the fence dead.

REGENERATION HAZARD: the Logisim CGA_INTR sheet does not carry this wiring
(cell GATES_3 input + the six instance pin maps). Regenerating
`CGA_INTR_CNTLR_VECGEN_STAT*.v` from it brings the dead fence back.

## Fence dead against fence live (measured)

The live fence is the RTL default; `ND120_INTR_STATUS_FENCE_OFF` builds the
dead fence:

| | fence dead | fence live (default) |
|---|---|---|
| EXT14 re-dispatches in the storm window | **14 487** | **1** |
| TRA IIC reached (the handler's dismissal) | 21 (all pre-storm) | **22 - it runs** |
| HISTAT / LOSTAT | stuck 0 / {0,7} | real values (7,3,2,5...) |
| CPU self-test | passes | **passes** |
| INSTRUCTION-B boots | yes | **yes** |

## Related parts of the interrupt controller

- MDCD HIK/LOK strobe gates: match the schematic (p.96) exactly - D0N/D1N/
  D4N with EPICN and the vector-clear-enable flops. A-OP 1 = CLRMPID and
  A-OP 4 = LCLRMPID are real PIC commands (Microprogrammer's Guide ND-06.031
  ch.3), but the DELILAH microcode NEVER issues them - DELILAH dismisses
  internal detects via CLR14/MCLPID (data-path J clear).
- Unanswered IDENTs: INSTRUCTION-B's init sweeps all levels with no devices
  answering and proceeds.

## HIVCE hold-term input: R (the scan is illegible there)

The schematic scan (p.96) is unreadable at the HIVCE flop's hold input -
it could be `P` or `R`. The RTL uses **R**, on these grounds:
(1) the HI/LO halves are mirror-symmetric everywhere else and LOVCE legibly
uses R; (2) R = the {MCLR,CLRMPID,LCLRMPID,RDVECT}&EPIC strobe, which gives
the flop exactly the "armed by RDVECT until the next clear-family command"
lifetime that LCLRMPID ("clear int for LAST vector read") requires; (3) the
only P-candidate (IRGEL PD) has no functional story here.
`CGA_INTR_CNTLR_MDCD.v` uses the R-equivalent (`s_gates41_out`) for both
flops. The choice has no effect on this machine: the DELILAH microcode never
issues LCLRMPID.

## IIC mapping

In the nd100x reference emulator, TRA IIC returns calcIIC() = HIGHEST SET
BIT of (IID & IIE), then clears IID/IIC. IID is a SEPARATE register from the
Am2914 IREQ. IID bit -> IIC code (console prints code in OCTAL):
  bit5=Z bit6=PI bit7=IOX bit8=PTY(10o) bit9=MOR(11o) bit10=POW(12o)

Mapping for the DELILAH hardware (IRSRC IREQ bits -> IIC):
  IOX IREQ10(hivec2) -> IID/IIC bit 7  (IIC 7)
  PAR IREQ11(hivec3) -> IID/IIC bit 8  (IIC 10o)
  MOR IREQ12(hivec4) -> IID/IIC bit 9  (IIC 11o)
  POW IREQ13(hivec5) -> IID/IIC bit 10 (IIC 12o)
  => IIC_bit = IREQ_bit - 3  (= hivec + 5)

## The LDSTAT path: FIDBO bits 2:0 go straight through

`CGA_INTR_CNTLR.v` assigns `s_fidbo_2_0[2:0]` straight through from
`s_fidbo_15_0[2:0]`. This is the status-fence write path (s_fidbo_2_0 ->
VECGEN.FIDBO_2_0 -> HISIN/LOSIN, the value the microcode LDSTAT writes into
the Am2914 status register). The `CGA_INTR_CNTLR_tb.v` testbench carries
dedicated FIDBO no-swap assertions.

What a swap of bits 1 and 2 on this path does: it maps 2<->4 and 3<->5
(values where bit1!=bit2); 0,1,6,7 are unchanged. The AIIC (TRA IIC)
microcode scans the status fence: it writes fence=Q and checks
IRQ = (hivec >= status). With the swap the hardware stores
histat = swap(Q&7) while the comparator uses the UNSWAPPED hivec. For IOX
(hivec 2): hivges passes only when swap(Q&7) <= 2, i.e. Q&7 in {0,1,4};
highest = 4. So the microcode brackets IOX at ITS fence value 4 and computes
the IIC for vector 4 = MOR = IIC 11 octal, instead of vector 2 = IOX = IIC 7.

Only the LDSTAT (microcode-written status) path goes through
`s_fidbo_2_0`. The normal interrupt fence uses the hardware RDVECT vector+1
auto-load (VINN), which does not. So the self-test, RTC (level 13), and all
13 instruction areas - which use RDVECT-based fencing - do not exercise this
path; RUN's internal-interrupt TRA IIC scan (LDSTAT-based, and the only test
exercising vectors 2/3 through it) does.

The IIE&37760 mask: LMSK sets PICMASK[14]=1, and hivec drops 6->2.

TRA IIC clears the IOX/MOR sources and keeps the level-14 bit 14; nd100x
does the same (gIID=0 clears the sources, gPID bit14 is separate).

Measured: self-test 0 STERR, all 13 instruction-verify areas pass, and RUN
handles IOX-ERROR and reaches LEVEL 13 / ARGUMENT == END OF TEST ==. That is
one area's end inside RUN's level loop, not the end of RUN: RUN as a whole
is NOT proven and not gated (see
`tests/instruction-verify/CAMPAIGN-STATUS.md`).
