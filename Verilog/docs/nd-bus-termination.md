# ND-bus termination and pull-ups on the 3202D CPU board

What is known about how the ND-100 bus lines the ND-120 CPU board (3202D) drives
and receives are held at a level when nobody drives them. Every fact names its
source and says whether it was read, inferred or is still open.

Source drawing: `DesignDocuments/CPU-BOARD-3202/3202-REV-D-OCT-87-600DPI.pdf`.
PDF page N is sheet N. The sheets are drawn rotated; read them turned 90 degrees
clockwise.

## Short answer

- The **bus termination is on the backplane**, at both ends of the crate, not
  on the CPU board (see "Backplane termination").
- The CPU board **also pulls up a few backplane lines itself**: the panel/control
  lines LOAD~, RESTART~, CONTINUE~ and the interrupt lines BINT~15, 13, 12, 11,
  10 (RN3, sheet 4).
- The **bus cycle lines have no pull-up on the CPU board**: BIOXE~, BINACK~,
  BREF~, BERROR~, BMEM~, OUTIDENT~ at the plug, BD~23-0, SEMRQ~, BINPUT~,
  BPERR~, BDAP~, BDRY~, BAPR~, BREQ~, STOP~, OUTGRANT~. When the board lets go
  of them, only the backplane terminators set their level.

## Resistor packs on the bus sheets (read)

All packs are marked `4610X_101_102`. Read as the Bourns 4600X family:
4610X = 10-pin single-row pack, `-101` = bussed (pin 1 is common to all nine
resistors), `-102` = 1 kOhm. **The part decode is not checked against a
datasheet.** On every sheet below, pin 1 goes to the supply symbol (T), so each
resistor is a pull-up. Which supply the T symbol means (+5 V or +5 V standby) is
not checked.

| Pack | Sheet | Pin | Signal | Backplane line? |
| --- | --- | --- | --- | --- |
| RN3 | 4 (C plug) | 2 | LOAD~ | yes, C B12 |
| RN3 | 4 | 3 | RESTART~ | yes, C B13 |
| RN3 | 4 | 4 | CONTINUE~ | yes, C B15 |
| RN3 | 4 | 5 | BINT~15 | yes, C C17 |
| RN3 | 4 | 6 | BINT~13 | yes, C C16 |
| RN3 | 4 | 7 | BINT~12 | yes, C A16 |
| RN3 | 4 | 8 | BINT~11 | yes, C C15 |
| RN3 | 4 | 9 | BINT~10 | yes, C A15 |
| RN3 | 7 (bus drivers) | 10 | OUTIDENT~ (74F241 3A pin 18 side) | board side of the driver |
| RN13 | 3 (B plug) | 2, 3 | STR16, STR17 straps | no |
| RN13 | 3 | 4 | EBUS (B B3) | B plug, not the ND bus |
| RN13 | 7 | 6 | IOXERR~ | no, internal |
| RN13 | 7 | 7 | MOR~ | no, internal |
| RN19 | 11 | 2-9 | CD15-CD8 | no, CPU data bus |
| RN20 | 11 | 2-9 | CD7-CD0 | no, CPU data bus |
| RN1, RN2 | 2 (A plug) | - | front panel / console lines (OSCCL~, LOAD~ (SWLD~), STOP~ (SWSTP~), DP~1-5 ...) | A plug, panel side |

RN3 and RN13 each appear on two sheets with different pins; that fits one
9-resistor bussed pack each, used across sheets. Inferred from the pin numbers,
not from a parts list.

Not pulled up on the CPU board, by sheet:

- Sheet 4: BD~23-0 (C plug, straight to the 74AS648 transceivers on sheet 10),
  BREQ~ (C C12), STOP~ (C B16), SEMRQ~, BINPUT~, BPERR~, BDAP~, BDRY~, BAPR~
  (straight to the 74F244 receiver 5C), BREF~, BERROR~, BINACK~, BIOXE~,
  BMEM~, OUTIDENT~, OUTGRANT~ (straight to the plug). BMCL~, RUN~, BMINH~ are
  driven by 7406/7407 open-collector gates with no pull-up on the board.
- Sheet 7: BIOXE~ and BINACK~ leave the 74F241 (3A, pins 16 and 14), whose
  outputs can switch off. No resistor on either.
- Sheets 5, 6, 8, 9, 10, 12: no resistors at all.

## Backplane termination

Taken from the ND-Schematics project (`src/docs/BUGS.md`, "ND-100 bus
termination: open, not modelled"):

- ND-80.001.2, printed page 40: crate positions 0 and 23, the two ends of the
  bus, are "used for bus terminations".
- Photos of backwiring 322650 show dual terminator packs marked
  "BI 899-5 R220/330" and "14-3- 181/391G" (180/390 Ohm): split terminators,
  one resistor to +5 V and one to ground per line.
- Open: which resistor of each pair goes to +5 V, and which lines each pack
  covers. The wanted source is ND-06.017.01 (backplane/bus description), not
  found.
- Trap: ND-06.016.01 Figure II.4.2 "Bus Termination Circuitry" is about ending
  a bus cycle (the timeout and IOX error), not about resistors.

## Manuals and other cards

- ND-80.001.2 (NDInsight `Reference-Manuals/500/ND-80.001.2 TO NEC CCIS Data
  Processing Subsystem.md`, line 2559): "Positions 0 and 23 are used for bus
  terminations. Position no. 2 is not used. ... The C-plug row is the main
  ND-100 bus." OCR text only; the page image was not checked.
- ND-06.017.01: no copy found by file name anywhere on the development drives.
- A search of the OCR'd manuals found no ND-100 terminator values, no wiring
  direction and no list of terminated lines.
- The "1K to +5 V" bus pull-up in ND-Schematics (BUGS.md B36/B38) is **NORD-10
  only**: on the NORD-10 CPU's I/O cards (sheets 2A27 and 2A11). It says
  nothing about the ND-100.
- 3207 SCSI card (ND-Schematics transcriptions, `3207-readings/p22.txt`): R5,
  1K to +5 V, on INIDENT~. If that is the IDENT line arriving from the bus, it
  is a card-side pull-up on a bus line. Inferred from the name only; the
  transcription does not show it reaching the plug. Its 3.3K/4.7K resistors on
  SDOUT00-23 (`p20.txt`) are on the card side of the bus drivers, not on BD~.
- SMD-3044 (`Logisim/ND-BUS-DEVICES/SMD-3044/readme.md`): no pull-up on a
  backplane line found.

## How the Verilog models it

- **The CPU board's let-go lines.** `CPU-BOARD-3202/circuit/BIF_BCTL_BDRV_7.v`
  gives BIOXE~, BINACK~, BERROR~ and BDRY~ as the 74F241's driven value plus
  its output enable (`*_OE`: EIOD~ low for the first two, TOUT for the other
  two). The CPU board does not pull them up. ND3202D passes the pairs out to
  the C plug.
- **The board's own pull-ups stay on the board.** OUTIDENT~ (RN3 pin 10),
  IOXERR~ and MOR~ (RN13 pins 6 and 7) read 1 when the 74F241 lets go, inside
  `BIF_BCTL_BDRV_7.v`, because those resistors are on the 3202D.
- **The backplane terminator is one module:**
  `Shared/support/ND_BUS_TERMINATOR.v`. For one active-low line it takes each
  driver's value and enable and gives the wired-AND: 0 if any enabled driver
  drives 0, 1 when nobody pulls low. No pullup, tri1 or z, so it builds the
  same in every FPGA flow.
- **Where it is used:** `ND120_CORE.v`, where the CPU board meets the bus
  devices. It makes BIOXE~, BINACK~ and BERROR~ (one driver each), the time-out
  part of BDRY~, and RUN~ (the 7407 open-collector buffer: pulls low or lets
  go). The terminated BIOXE~ goes back into the board (`BIOXE_n_IN`) for the
  board's memory, which reads the line, not the driver.
- **BDRY~ has two drivers on the CPU board:**
  - the memory's: PAL 44310D 3F pin 18 (/BDRY; a PAL16L8 output that is
    always enabled, `IF (VCC) BDRY` in
    `DesignDocuments/PAL-Code/SRC/44310D.txt`) feeds a 7407 open-collector
    buffer, 7A pins 13 -> 12, onto BDRY~ (sheet 48, read at 600 dpi). It
    pulls low while the PAL output is 0 and lets go otherwise. ND3202D
    gives the PAL output on `BDRY_n_OUT`, and ND120_CORE terminates it as
    "drive 0, enabled while the PAL output is 0";
  - the 74F241 time-out driver (2Y4), out as `BDRY_TOUT_n` /
    `BDRY_TOUT_OE`.

  Both join the other drivers in ND120_CORE and come back into the board
  through `BDRY_n_IN`.
- **Behaviour is unchanged by construction:** for every line, value + enable +
  terminator gives the same level the old `enable ? value : 1` gave.
  `CPU-BOARD-3202/sim/BIF_BCTL_BDRV_7_tb.v` checks this on all 262144 inputs,
  and `Shared/support/sim/ND_BUS_TERMINATOR_tb.v` checks the terminator for
  one to four drivers (`make test-busterm`).
- **Not split yet:** the other bus lines are still
  value-only: the existing wired-AND in `ND120_CORE.v` (BD~, BINPUT~, BDAP~,
  BAPR~, BREQ~, BINT~) treats a device's 1 as "not pulling low". The drivers
  on those lines are open-collector (7407/7438) or devices modelled the same
  way, so the result is the same. On sheet 7, BINPUT~, BREF~ and BAPR~ come
  from 7407 and BDAP~ and BMEM~ from 7438 open-collector gates (read from a
  low-resolution render of the sheet; the other lines' drivers are not
  checked).
- Outside `ND120_CORE` there is no bus model. Every bus input the boards do
  not use is tied to 1 (inactive), e.g. `BD_23_0_n_IN` all ones, in
  `ND120_TOP.v` (lines 198-218), `fpga/nexys4ddr/nd120_nexys4ddr_top.v`
  (lines 376-378) and `fpga/tang-nano-20k/src/ND120_TANG20K_TOP.v`
  (lines 149-154).

## Checked against the C emulator

nd100x (the C ND-100 emulator) has no signal-level bus, so there are no
BIOXE~ or BINACK~ lines to compare. What it does model is the result of a bus
line nobody drives. An IOX read nobody answers returns 0 and raises an IOX
error on level 14 (`src/devices/devicemanager.c`, `devmgr_read`). In the
Verilog, a BD~ line nobody drives reads 1, which is data 0. Both agree.

In this repository, the runSim console gate (`make test-full`) runs the CPU
against the C device models and compares the console byte for byte with the
golden log.

## Related work in ND-Schematics

- ND-Schematics' 3202 bus cycle text (`src/sheets/nd-100/3202-n-120-cx-cpu-mm.rsc`,
  lines 682 and 688) takes two timings from this repository's Verilog/PAL: data
  40 ns before BIOXE, BINACK 75 ns after BINPUT. If either changes here, that
  file must follow.

## Still open

- Which resistor of each backplane pair goes to +5 V, and which lines are
  terminated (ND-06.017.01 or a measurement).
- The 4610X-101-102 decode against a datasheet, and which supply the T symbol on
  the packs is.
- BINT~14 is not on the C plug list on sheet 4; where level 14 comes from was not
  traced.
