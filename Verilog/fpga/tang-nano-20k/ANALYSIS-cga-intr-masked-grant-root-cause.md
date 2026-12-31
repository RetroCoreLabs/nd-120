# A short panel request taken as a macro interrupt: the level-10 switch on the Tang Nano 20K

A short panel request pulse can make the CPU switch to level 10 with no
interrupt pending. On the Tang Nano 20K this showed as a "masked level-10
grant". It is a stale-INTRQN panel pulse taken as a macro interrupt, reading
an empty vector that defaults to level 10 - not an Am2914 masked grant. This
page describes the mechanism (1), the measurement on the board (3e), the
trigger and how the board builds avoid it (3f), and what is still in the
design (3g).

---

## 1. The mechanism

The "masked level-10 grant" is a **cause-less trap dispatch**, not an Am2914
grant:

- `INTRQN` (CGA/INTR p.74, `CGA_INTR.v` `MEMORY_2`) = a one-MCLK-delayed register
  of `PAN | IRQ` (D = NAND(IRQN,PANN); async clear CLIRQN; **no hold feedback**,
  as on the schematic).
- The trap break trigger is `IFETCH & INTRQ` (CGA/TRAP/BRKDET p.103, `INTR` NAND,
  exactly two inputs on the schematic).
- The panel-vs-macro classification is the 5-input NAND (CGA/TRAP/TVGEN p.104,
  `GATES_6` → `L3V0_FF`): inputs VTRPN, IFETCH, INTRQ, PAN, DSTOPN -
  exactly five on the schematic, **no IRQ/claim input**. PAN up → trap vec 16
  (panel); PAN down → trap vec 17 (macro interrupt).
- Trap vec 17 microcode does `PIC,RVECT` (CS 000017). With nothing claiming the
  read returns 0, and the interrupt vector table `ITSRV` (CS 003740) maps **entry
  0 → Q=12 octal = level 10**.

So a dispatch taken off the **lagged** INTRQN, after its cause dropped, is
classified "macro interrupt" (live PAN=0), reads an **empty** vector = 0, and
switches to **level 10**. Measured signature: PIL 0→10, PIE=0,
P never advanced (instruction stream not involved). A *genuinely pending* level-10
would read 010 octal → level 14, not 10 - so the read is empty.

All four points above (TBUF inverters, TVGEN 5-input NAND, BRKDET INTR NAND,
INTRQN FF D-cone) match the original DELILAH sheets. **The window exists in
the design as drawn.** It is not a copying mistake in the trap logic.

## 3e. The cause, measured on the board

The on-chip capture (`grant_capture.py`, build define `TANG_GRANT_CAPTURE`)
steps to the hang and reads a debug word = {PAN, IRQ, INTRQ, PICV, MIREQ}.
Measured sequence around the dispatch:

    PAN=1 IRQ=0 INTRQ=1 PICV=0 MIREQ=0   <- PAN pulses; INTRQN asserts (from PAN)
    PAN=0 IRQ=0 INTRQ=1 PICV=0 MIREQ=0   <- PAN GONE, INTRQN STILL asserted = THE LAG
    PAN=0 IRQ=0 INTRQ=0 PICV=0 MIREQ=0   <- INTRQN clears
Summary: PAN pulsed=True, IRQ never asserted, INTRQ asserted, max PICV=0 (empty),
MIREQ never nonzero.

What the sequence shows:
1. A **PAN (panel request) pulse** sets the INTRQN flip-flop (CGA_INTR.v
   MEMORY_2, `d = PAN | IRQ`). PAN here is a panel/PRQ pulse from console
   activity (the MOPC/PRQ output path - not a maskable interrupt).
2. INTRQN is a **registered snapshot** (holds a full MCLK period, cleared only
   by CLIRQ), so it **outlives the PAN pulse** - the measured `PAN=0 INTRQ=1`.
3. There is **no real interrupt**: IRQ never asserts, MIREQ/IREQ are empty, PICV
   is always 0 across the whole window.
4. The trap unit fires on the **stale INTRQN**, but the panel-vs-macro
   classifier (CGA_TRAP_TVGEN_P2 GATES_6) uses **live PAN**, which is now 0 ->
   it dispatches a **macro interrupt (trap vector 17)**, not a panel interrupt
   (vector 16).
5. Trap-17 microcode does `PIC,RVECT` -> reads the empty vector `{PD=0,PICV=0}`
   = R1=0 -> `ITSRV+0` -> **PIL level 10** (level 10 is the default decode of
   "grant with empty vector").

So the "masked level-10 grant" is **a stale-INTRQN panel pulse taken as a
macro interrupt, reading an empty vector that defaults to level 10.** It is not
an Am2914 masked grant, not a real level-10 source and not metastability
(it is deterministic; it is the registered-snapshot lag).

**Why Verilator does not show it:** the lag (INTRQN holding after PAN drops) exists
in the RTL in both worlds, but on the board the real cadence (9600-baud console
PRQ pulses, real MCLK/TCLK phases) lands a PAN pulse's lag
window on the JAZ instruction fetch (step 18 of a single-step from P=0, CSA 00214
CONTINUE). Zero-delay Verilator's aligned delta-cycles and fast-UART cadence do
not place the lag window on an instruction boundary, so the stale INTRQN is
always re-evaluated consistently.

INTRQN (the grant, latched) is not interlocked with the live panel-vs-macro
classifier or the live vector read (PICV, strobed by S).

## 3f. The real MC68705U3 and the STAT3 source

From the U3 firmware and the sheet-40 schematic
(`Code/68705/3202D_PANCAL_SHEET40.png`):
- STAT3 = PB4 of the panel processor. The DGA (A282/A283) turns its rising
  edge into PRQ.
- **The panel processor has no connection to the console UART** - a console
  output character never touches it and never toggles STAT3.
- The ROM pulses PB4 about every 5.1 ms while idle: 255 polls of 20 cycles
  (BRSET 10, DEC 6, BNE 4) at 1 us (4 MHz crystal / 4), plus the 400 Hz timer
  interrupt (ROM 0x0153, see `docs/panel-clock-68705.md`).

The `conkick` in `IO_37.v` (pulse STAT3 once per console-TX character) is not
part of the ND design - it makes PRQ->PAN edges from console traffic, which the
real chip never does. Those PAN pulses are what the CGA_INTR/CGA_TRAP INTRQN
lag dispatches as a phantom macro interrupt -> level 10.

`IO_37.v` drives STAT3 from real panel activity only (IO_PANCAL) by default;
the console speed-up conkick is behind the opt-in
`ND120_CONKICK_CONSOLE_SPEEDUP` (default off). The cost: OPCOM console output
runs at the slower RTC-tick pacing.

Testing this needs a free run, not a single-step: single-stepping injects its
own panel Stop/Continue PAN pulses. A free-run cold start (400$ autostart, or
MACL+P=0+run) has no panel-step operations, no console output yet, and no RTC
tick in the first tens of microseconds.

## 3g. Current state: trigger removed, the window is still there

Only the trigger (the conkick) is gone. The INTRQN lag still makes any brief
PAN pulse (a legitimate panel operation, an RTC tick landing on a fetch) able
to cause the same switch. The logic is unchanged:

| Where | What it does today |
|---|---|
| `DELILAH-CPU/CGA_INTR/circuit/CGA_INTR.v`, `MEMORY_2` | INTRQN is still a registered copy of `PAN or IRQ`, so it can outlast a short PAN pulse |
| `DELILAH-CPU/CGA_TRAP/circuit/CGA_TRAP_BRKDET.v`, `INTR` | the trap still starts on `IFETCH & INTRQ` |
| `DELILAH-CPU/CGA_TRAP/circuit/CGA_TRAP_TVGEN_P2.v`, `GATES_6` | panel or macro is still decided by the LIVE PAN signal |

Storing PAN together with INTRQN, so that the trigger and the classifier use
one snapshot, is not built and not tested. A guard in CGA_TRAP that masks
INTRQ with the live cause (`INTRQ & (PAN | IRQ)`) is not in the design either:
it differs from the schematic.

The window is in the design as drawn: the four points in section 1 match the
DELILAH sheets, so the RTL has the window because the drawing has it.

**Consequences:**

- Do not define `ND120_CONKICK_CONSOLE_SPEEDUP` in a board build. It brings
  the trigger back.
- Any new source of short PAN pulses, including the idle STAT3 pulse of the
  real panel processor, can hit the window.
- OPCOM output on the boards runs at the speed ND designed: the microcode
  sends one character per panel interrupt, from the 20 ms tick, and OPCOM did
  not need to be fast. The conkick is a speed-up that is not part of the ND
  design. Measured on the Tang (`fast20`, 115200 console): a `0<17RD` dump of
  1170 bytes took about 21 s, about 55 characters per second. See the README,
  "OPCOM output is slow".
