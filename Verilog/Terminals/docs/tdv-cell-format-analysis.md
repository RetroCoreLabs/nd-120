# TDV 2200 cell format - analysis for a decision (07-DEC-2026)

Question from the owner: before the TDV terminal core's screen cell format is
changed (BUGS.md T1.2 and T1.3, 39 failing spec cases), what should the format
be? Nothing in the RTL has been changed for this document.

Sources: `rtl/char_ram.v`, `rtl/text_screen.v`, `rtl/terminal_ctrl.v`,
`rtl/terminal_ctrl_tdv.v`, `sim/tdv_spec_host_tb.v`, the shared spec
(RetroTermWeb repository, `spec/tdv2200/`, commit 05282d7: `README.md`,
`host-sequences.json`), RetroCore's `Nuget/_shared/docs/tdv2200-9s-hardware-facts.md`
(called "the facts file" below), and the board build reports under `fpga/`.

## Short answer

The real 9 S stores **one 8-bit character code and one 8-bit attribute byte
per cell: 16 bits**. The core's character RAM is **already 16 bits wide**.
So the T1.2/T1.3 failures are not a lack of RAM bits: the TDV controller
puts its own bits in the word instead of the 9 S's bytes. The recommended
fix (option A) stores the 9 S bytes exactly, changes only how the TDV
branch of `text_screen.v` reads them, and costs no extra block RAM on
Xilinx. VT100 does not change.

## 1. Today's cell format

`char_ram.v` holds `COLS*ROWS` words of 16 bits (`reg [15:0] s_cells`,
char_ram.v line "reg [15:0] s_cells[0:CELLS-1]"), port A for the controller
(write and copy-read), port B read-only for `text_screen.v`.

| Bit | VT100 (`terminal_ctrl.v` put_char) | TDV (`terminal_ctrl_tdv.v` put_cell, line 432) | Read by `text_screen.v` |
|---|---|---|---|
| 7:0 | character code | character code | bits 6:0 only, as the font index (lines 396, 424). Bit 7 is ignored ("replaced, not ORed", line 376) |
| 8 | reverse | reverse (`s_at_rev`) | yes, `s_reverse_d2` (line 460) |
| 9 | bold | bold (`s_at_bold`) | **no** - nothing reads it |
| 10 | underline | underline | yes, `s_under_d2` (line 461) |
| 11 | blink | blink | yes, `s_blink_d2` (line 462) |
| 12 | graphics set (G0/G1 gfx) | set 2: SS2 armed, or G0/G1 Box (ESC 6) | yes: VT100 font page (line 379); TDV `font_rom_tdv .gfx` and no national mapping (lines 397, 414) |
| 13 | 0 | 0 (spare) | no |
| 14 | 0 | "upper attribute 40" (ESC [ / ESC ^ / ESC \ / ESC # with Extended Control Off) | no (comment at terminal_ctrl_tdv.v 399-407) |
| 15 | 0 | 0 (spare) | no |

Blank cell: VT100 `{00, 20}` (terminal_ctrl.v line 126); TDV `{00, 00}`
(terminal_ctrl_tdv.v line 132).

Who touches cells besides put_char/put_cell: the clear engine writes
`BLANK_CELL` (terminal_ctrl_tdv.v 598, 623; terminal_ctrl.v 521, 557) and
the copy engine copies whole 16-bit words (`ram_wdata <= ram_rdata2`,
terminal_ctrl_tdv.v 643, terminal_ctrl.v 582). Both move the full word, so
they do not care what the bits mean. Scrolling is a `top_row` register, not a
copy (text_screen.v 25-28).

The spec testbench compares the whole word: attribute = bits 15:8, character
= bits 7:0 (`sim/tdv_spec_host_tb.v` 204-209). So a TDV cell passes only when
the word is exactly the 9 S's `{attr, char}`.

## 2. What the real 9 S stores per cell

From the spec and the facts file:

- **Character: 8 bits; attribute: 8 bits.** Facts file line 102: "The
  attribute RAM is 8 bits wide on the 9 S" (read from the self test at 0777,
  and run: a 4-bit register gives ERROR NO.:11). Spec README: a cell is
  `{row, col, char, attr}`, "exactly as the terminal stores them".
- **Attribute low 4 bits** go to the U55 PROM: 1 inverse, 2 low intensity,
  4 underline, 8 blink, E double width, F invisible (spec README; facts
  348-350). They are a CODE, not independent flags: E and F are not "all
  four flags on". Values seen in the spec cells: 00 01 02 04 05 08 0A 0E 0F
  40 80 C0.
- **Attribute upper bits 40/80/C0**: stored, set by ESC A..ESC L. Spec
  B-esc-41..4C: `ESC A a` stores 41/40, `ESC B a` 81/40, `ESC C a` C1/40,
  `ESC D a` 01/40; E..H the same with 80, I..L with C0. So the set choice
  lives in BOTH the attribute's top two bits and the character's top two
  bits. What the upper bits change in the picture: **not known** (spec
  README "not known yet"; facts line 107 "OPEN"; U55 has only four attribute
  address lines, so they do not reach it).
- **Character bit 7** is stored: SS2 `ESC N a` stores E1/00 (B-esc-4E), so
  set 2 is the character code with bit 7 set, not a separate bit. This
  matches `font_rom_tdv`'s "set 2 is U63 0x80-0xFF" (terminal_top.v 626).
- `ESC 6 a` stores 61/00 (B-esc-36): plain, no set bit in the stored cell.
  The core stores attribute 10 there today (its bit 12). Why the 9 S shows
  ESC 6 this way in state B, and how SCONF's box drawing (which the core's
  ESC 6 support was built for) then looks, is **GUESS, NOT VALIDATED** -
  only this one case is measured.
- `ESC O a` stores 11/00 (B-esc-4F, B-esc-O-two). Rule for other characters:
  **GUESS** - only "a" is measured.
- Which U63 page a cell draws from (U63 is 16 KB, facts 127-131): **OPEN**.
  Perhaps the upper attribute bits - the facts file itself calls that a
  guess.
- State A (Attr., Extended Control Off): `A SO B SI C` stores 41/00, 11/0F,
  43/01, and **every following cell to the end of the screen** gets
  attribute 01 (A-so-si: 2000 cells changed, rows 0-24). The facts file
  (line 389-390) says "rest of that line"; the spec data shows rest of the
  SCREEN. How SO..SI and C1 bytes are decoded into the attribute value:
  **GUESS** (facts 342-343 "not decoded yet").

## 3. Options

Block RAM per board. The figures are from the build reports in `fpga/`
(MEASURED) and the block sizes of the families: Xilinx 7-series RAMB18 =
2048 x 9 at this depth, RAMB36 = 2048 x 18; Cyclone V M10K = 2048 x 5 at this
depth. The Xilinx sizes are from the vendor's memory guide and were NOT
re-checked in this repository; the M10K size IS confirmed by the MiSTer fit
report (11 used bits took 3 M10K per copy = ceil(11/5)).

Measured today:

| Board | Device | Block RAM in use | Character RAM today |
|---|---|---|---|
| Nexys A7-100T | xc7a100tcsg324-1 | 91.5 of 135 RAMB36 (`fpga/nexys4ddr/util.rpt`, 08-SEP) | not split out: all of terminal_top is 3 RAMB36 |
| MEGA65 (r6) | xc7a200tfbg484-2 | 80 of 365 RAMB36 (`fpga/mega65/build/r6/util.rpt`, 04-SEP) | terminal_top 3 RAMB36 |
| MiSTer DE10-Nano | 5CSEBA6U23I7 | 167 of 553 M10K (`fpga/mister/output_files/nd120.fit.summary`, 02-SEP) | 6 M10K: two copies (one per read port) of 1920 x 11 bits |

Note: these reports are from September; the TDV cell has used bit 14 since
07-DEC, so the MiSTer count may already be different. Not rebuilt for this
document.

Screen: 80 x 25 = 2000 cells for TDV (Nexys passes ROWS 25), 80 x 24 = 1920
for VT100. Both fit a 2048-deep block.

### Option A - store the 9 S bytes exactly in the existing 16 bits (TDV only)

TDV cell = `{attr[7:0], char[7:0]}` as the 9 S stores them. The TDV
controller builds the attribute byte the 9 S way (SGR -> U55 code, ESC A..L
-> upper bits plus character top bits, SS2 -> char bit 7). The `TDV != 0`
branch of `text_screen.v` decodes: char[7:0] -> `font_rom_tdv` (bit 7 picks
set 2, replacing today's bit 12), attr[3:0] -> the U55 code (inverse, low
intensity, underline, blink, double width, invisible).

- RAM: no width change. Xilinx: 16 bits needs a 2048 x 18 RAMB36 (or two
  RAMB18) - the same as today, because the declared word is already 16
  bits. MiSTer: Quartus today drops the unused bits; with all 16 used it is
  ceil(16/5) = 4 M10K per copy, 8 total instead of 6 (+2 of 553).
- Timing in `text_screen.v`: the attribute decode is a 4-bit compare on
  `ram_rdata[11:8]` at the same stage the three bits are registered today
  (lines 460-462); a small LUT, and it can be registered there. Low risk.
  The 1080p mode at 139.7 MHz is where this would show (text_screen.v
  78-84); this has to be confirmed by a build, not by this document.
  Low intensity needs a second ink level out of `text_screen` (today it has
  one `pixel` bit), which means a port change on the TDV build and in each
  board's colour mixing.
- VT100: untouched. `terminal_ctrl.v` keeps its bits 8-12, and the
  `TDV == 0` branch keeps reading them. `text_screen.v` already chooses per
  build with the TDV parameter (line 505-506).
- Cases: the format makes every expected value storable. Fixed once the
  controller writes the 9 S values: T1.2 all 8 (rules in spec README and
  facts 357-359; `CSI 5;0 m` keeping blink is taken from the data, why is a
  GUESS); ESC A..L 12, ESC N 1, ESC 6 1 (from one case each per letter).
  That is 22 with known rules. ESC O (2) and the state-B high bytes (A0,
  C1, E1 drop bit 7 - facts 355 - so 3 more are known; 9B, 9b-43, DB are not
  understood) and the 9 state-A cases (SO..SI decoding and the fill to the
  end of the screen) need controller rules that are not decoded yet. Up to
  25 of 39 with known rules; the other 14 can be matched to the data but
  their mechanism is a GUESS.

### Option B - widen the TDV cell to 18 bits (char 8 + attr 8 + 2 own bits)

Same as A, plus two bits of the core's own, for example a "drawn as box set"
bit separate from the stored code.

- RAM: Xilinx: 18 bits still fits one 2048 x 18 RAMB36 - no extra blocks.
  MiSTer: ceil(18/5) = 4 per copy, same 8 as option A.
- Timing: as A. `char_ram.v`, the controller ports and the testbench's word
  compare all change width; `ram_rdata` in `text_screen.v` becomes a
  parameter width.
- VT100: needs `char_ram` width as a parameter; VT100 passes 16.
- Cases: the same as A. The extra bits store nothing the 9 S stores, so
  they fix no case; their only use would be drawing state the 9 S keeps
  elsewhere, and nothing measured says there is such state.

### Option C - keep today's bits, translate at draw time and in the testbench

Keep bit 12 and the separate flags, and convert to/from the 9 S bytes.

- RAM: no change.
- Cannot work: the 9 S values are codes, not flags (E double width, F
  invisible, upper bits 40/80/C0 with two character bits), and the 16-bit
  word has no room for both the core's flags and the 8-bit character plus
  the upper attribute bits. Converting in the testbench would also make it
  test a translation instead of the stored value - the kind of shortcut
  the project's rules forbid. Fixes no case honestly. Listed only so it is
  ruled out with a reason.

## 4. Recommendation

**Option A.** It stores what the real terminal stores, uses the 16 bits the
RAM already has, costs no Xilinx block RAM and 2 M10K on MiSTer, and leaves
the VT100 path alone because `text_screen.v` already splits on the TDV
parameter.

Downside: low intensity, double width and invisible need new drawing in
the TDV branch, and low intensity needs a second ink level on the video
output, which reaches every board's colour mixing. The meaning of the
attribute upper bits and of U63's other pages is still open, so cells with
40/80/C0 will be stored right but drawn from the plain page until that is
found. And about 14 of the 39 cases need controller rules nobody has decoded
yet; the format change alone turns none of them green.
