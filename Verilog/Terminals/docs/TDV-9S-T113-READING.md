# TDV 2200/9 S firmware: the routines behind BUGS.md T1.13

What was read in the 9 S program ROMs (U93 965090-24 at 0000-3FFF, U32
965094-24 at 8000-9FFF) for the points BUGS.md T1.13 lists. Every line here
was read from the bytes (disassembled with z80dasm from the exact address;
the 8085 code reads as Z80). Where a line says MEASURED it was also run on
the real firmware in RetroCore; the raw output is `sim/tdv_measured/measured.txt`.
Addresses and bytes are hexadecimal, as in the ROM listing.

## Firmware calls used below

| Call | Goes to | What it does (as used here) |
|---|---|---|
| 0094 | 124B | set the cursor to row H, column L (both from 1) |
| 0097 | 124F | read the cursor into H (row), L (column) |
| 00A0 | 13B7 | read the attribute of the cursor cell |
| 00A3 | 1383 | load the attribute latch and switch it on: the attribute of the characters that follow |
| 00A6 | 139D | switch the attribute latch off (cells written keep their attribute), unless 5EF8 is set |
| 009D | 13D4 | set the attribute for one write |
| 00A9 | 148E | write a character at the cursor |
| 21F1 | - | wait for the next host byte |

## RAM

| Address | Use |
|---|---|
| 5810, 5811, 5812 | the attribute walk's start: column, row, attribute (9594 sets 01, 01, 00) |
| 581B | line width of the cursor line: 48 = normal, 41 = double width |
| 581D | Underline mode: the attribute SO gives (from 5F2C, see 25DB) |
| 5821 | the national set in use (column of the table at U93 2A2C) |
| 5823 | Underline mode: the attribute in force (SO sets it, SI clears it) |
| 5F22 | Extended Control: 0 Off, 1 On |
| 5F24 | Graphic Rendition: 0 Attr., 1 Underline, 2 SGR |
| 5F36 | Nationality as set up |

## The set-up switches: CSI n h / CSI n l (U93 3AC3 / 3B30, table U32 91BA)

`CSI n h` enters at 3AC3 with C = 0, `CSI n l` at 3B30 with C = 1. For each
parameter (39F7) the table at 91BA is searched; a number that is not in it is
skipped. Each entry is three bytes: the number, the offset of the set-up byte
in 5F00, and how many choices it has. With `h` the byte goes up by one unless
it is already at its last choice (3AF3-3AF9); with `l` it is set to 0 (3B35).

| CSI | Byte | Choices | Set-up line |
|---|---|---|---|
| 7 | 5F2E | 2 | Vertical Editing |
| 31 | 5F1F | 2 | Begin of Line Wrap |
| 32 | 5F21 | 2 | Carriage Return |
| 36 | 5F23 | 2 | End of Line Wrap |
| 40 | 5F2D | 5 | Printer code format |
| 42 | 5F0B | 12 | Printer speed |
| 43 | 5F09 | 2 | Printer handshake |
| 47 | 5F29 | 2 | Roll / Page |
| 53 | 5F14 | 2 | Key click |
| 54 | 5F25 | 2 | Margin bell |
| 55 | 5F15 | 2 | Auto repeat |
| 56 | 5F2C | 14 | Underline representation |
| 60 | 5F2A | 2 | Roll type |
| 61 | 5F20 | 3 | Clear lamps |
| 62 | 5F24 | 3 | Graphic Rendition |
| 66 | 5F22 | 2 | Extended Control |
| 67 | 5F30 | 3 | Communication handshake |
| 68 | 5F0C | 2 | Cursor type |
| 69 | 5F28 | 3 | Printer mode |
| 72 | 5F2F | 4 | Printer form-feed |
| 79 | 5F32 | 4 | Transmission delay |
| 80 | 5F34 | 2 | Numeric pad |
| 86 | 5F1B | 2 | Display type |

(The set-up line names are from the RetroTerm firmware findings; the numbers,
bytes and choice counts are the ROM table.)

After the last parameter (3AFD): 9E16 works out the printer format bytes
5F0A / 5F08 from 5F2D; if Extended Control is now Off and Graphic Rendition
is SGR, Graphic Rendition becomes Attr. (3B03-3B13); and only if Graphic
Rendition is not what it was before the command (5946), the screen is
cleared (0109), 581B is set to 48 (23F1) and the attribute walk is reset
(9594).

## Where the switches are used

Cursor calls: 007F left (carry in column 1), 0082 left and, in column 1, to
column 80 of the line above (carry on row 1), 0073 right (carry in column
80), 0076 right and, in column 80, to column 1 of the line below, 0088 up,
008E down (carry on row 25), 006A column 1.

- BS (250F), normal-width line: 007F; in column 1, if Begin of Line Wrap
  (5F1F) is On, 0082 and then the line-width check 959F.
- CR (25A0): 006A; if Carriage Return (5F21) is not 0, the LF routine too.
- LF (257F): 9587, 008E, 959F; on row 25: nothing if Roll / Page (5F29) is
  Page, else the roll 955B. VT (2593) is 008E and 959F, never a roll. FF
  (259A) is 9587 and the roll 955B, whatever Roll / Page says.
- After a character is stored (94C8): on a normal-width line 0073; in
  column 80, if End of Line Wrap (5F23) is On: below row 25 the cursor goes
  to column 1 of the next row (9587 first, 959F after); on row 25 nothing
  with Page, else 9587, the roll 955B and column 1.
- The roll 955B: 00F7 or 00F4 by Roll type (5F2A). Then, by Graphic
  Rendition: Attr. - the attribute walk starts again (9594); Underline - if
  the attribute latch is not 0, row 25 gets that attribute (014E); SGR - the
  line-width check 959F.
- 9587: if Printer mode (5F28) is 2, the cursor line goes to the printer
  (9918).
- CSI L / CSI M (3901 / 3906): with Vertical Editing (5F2E) On and Graphic
  Rendition not Attr. the lines are row 1 to the cursor row (3998), the
  count is limited to the cursor row number, and the roll routines are
  0193 for L and 0199 for M; with it Off the lines are the cursor row to
  row 25 and the routines 0190 and 0196. 959F after the last roll.
- After the last parameter of CSI h / l (3AFD): see above; when Graphic
  Rendition changed: 0109 (erase the screen, cursor home), 00A6, 23F1
  (581B = 48), 9594.

MEASURED, all of it: the M-B-sm-* and M-B-gr-* cases.

## CSI n U, the national set (U93 34F0)

One parameter, the first (39EF, which gives 1 for none or 0). 20 copies the
set-up Nationality 5F36 into 5821. Any other value of 17 or more is ignored.
A value n of 1-16 stores n - 1 in 5821. MEASURED: `CSI U`, `CSI 0 U` and
`CSI 1 U` all give Norwegian; 13-16 give character 00 for every national
byte (those columns of the table at 2A2C hold 00); 17 changes nothing.

## CSI m, the attribute (U93 3B3A)

Nothing unless Graphic Rendition is SGR (5F24 = 2). Register C starts at 0.
The parameters are read from the last one back to the first (39F7 counts the
index 5858 down). For each:

- 8: C = 0F and the routine goes straight to the end, past the check below;
- 50: the attribute latch is switched off (00A6), 581C = 10, done;
- a number in the table at 3BA1 (0: 00, 2: 02, 4: 04, 5: 08, 7: 01) is ORed
  into C; any other number is passed over.

At the end, C = 0E or 0F is thrown away: nothing changes. Otherwise C goes
to 581C, and to the attribute latch (00A3) when the line is normal width
(581B = 48). So the attribute is built from 0 at every `CSI m`; nothing is
kept from the one before. MEASURED: `CSI 2;4;5;7 m` changes nothing, `CSI 7 m`
then `CSI 22;4 m` gives 04, `CSI 22 m` alone gives 00.

The attribute is a latch on the board (port 70, written by 1F00 with bits
7-6 from 5E02): while it is on (port 60 bit 0, set by 00A3) every character
written takes the latch as its attribute. 00A6 switches it off unless a
national letter has been stored (5EF8).

## Underline mode (Graphic Rendition = 1)

- SO (25B4): 25DB turns the Underline representation 5F2C into an attribute:
  0 gives 04, 1-4 give 00-03, 5-13 give 05-0D, 14 or more gives nothing (SO
  is ignored). That attribute becomes the one in force (00A3) and is kept in
  581D and 5823.
- SI (265D): the attribute in force becomes 00, 5823 = 00. 581D is kept.
- A byte of 80 or more (2343): the 7-bit value below 20 is handled as that
  C0 byte; 7F is dropped; 20-7E is written with the attribute in 581D for
  that one write (009D), whatever SO / SI state the line is in.
- With SGR (2367): 7F is dropped, any other value is handled as its 7-bit
  byte. With Attr. (235A): the value is an attribute mark (25F2).

## The line-width check (U32 959F)

Acts only with Graphic Rendition SGR. It reads the cursor and the attribute
of the cursor cell (bits 5-0).

- The cell holds 0E (a double-width line):
  - 581B was 48: the attribute in force becomes 0E; the column c becomes
    2c - 1, at most 4F (column 1 stays 1); 581B = 41.
  - 581B was 41 already: a column of 50 becomes 4F.
- The cell does not hold 0E: the attribute in force is put back (by 581C);
  if 581B was 41 the column c becomes (c + 1) / 2, and 581B = 48.

Callers: the cursor move 2442 (246F); 2523, 253D (BS); 2588, 2597 (LF, VT);
26A4 (ETB); 26CC; 26F1, 26F7 (cursor up, home); 3874, 3883 and 39C4 (CSI
editing); U32 94FE and 9583 (after a character at the line end).

## The cursor move (U93 2442)

Row 1-25 and column 1-80, else nothing. The cursor is set. If 581B is 41
(the line the cursor LEFT was double width), the column c becomes
2 * min(c, 40) - 1. Then 959F runs on the new cell.

## HT on a double-width line (U93 2556)

With 581B = 41: the column c becomes c / 2 + 1, the normal tab (9ECD) runs
from there, and the column it reaches, t, becomes 2 * min(t, 40) - 1.

## ESC # (U93 279A)

Only with Graphic Rendition SGR; the next byte is read at once.

- `5` (27AF): nothing when 581B is 48. Else the characters in cells 1, 3,
  5 ... 79 are moved to cells 1 ... 40 with their U63 block bits, cells
  41-80 are cleared, and 95C3 halves the cursor column and sets 581B = 48.
- `6` (27FE): nothing when 581B is 41. Else, from cell 40 down to 1, each
  character moves to cell 2n - 1 with a space in the cell after it; the row
  gets attribute 0E (014E); 95DB doubles the cursor column and sets 581B = 41.
- Any other byte: nothing.

## The privacy message (U93 2746, loop 28F5)

The cursor is saved (58A0), row 25 is saved (01B7 to 58A3) and cleared, the
message position 589E is row 25 column 1, Roll/Page 5F29 is saved (58A2) and
set to 1 (Page), 581B = 48, attribute 00.

Loop: ESC goes to 2936, which reads the next byte: `\` ends the message; any
other byte goes back into the loop AS THE BYTE JUST READ (28F8) - so a second
ESC is an ESC again, and a printing byte after ESC is written as text. A byte
below 20 or of 7F and more is dropped. A byte of 20-7E is written at 589E
through the national table (2B2C).

After `ESC \` (293E): keyboard bytes are read and dropped until FB. Then row
25 and the cursor are put back, the attribute in force is set again from
Graphic Rendition (with SGR, a cursor cell of 0E sets 581B = 41), and 5F29
is put back.

## Who calls the line-width check

959F is called from: the end of 2442 (246F; CSI A B C D H and DLE all go
through 2442), BS when it wrapped to the line above (2523, and 253D on a
double-width line), LF (2588), VT (2597), ETB (26A4), EM (26CC), FS (26F1),
GS (26F7), CSI 2 K and CSI 2 J (3874, 3883), CSI L / M (39C4), the wrap at
the end of a line (94FE) and the roll with Graphic Rendition SGR (9583).
CR does not call it.

On a double-width line BS (2526) goes one column left (007F) and one more
with the wrap (0082). From column 1 it wraps only with Begin of Line Wrap
On; after the check a normal line above leaves the cursor in column 80
(2540). CAN (26BF) is a jump to 94C8, the cursor step after a stored
character. EOT (24C0) on a double-width line writes a space into every
second cell from column 79 down to 1 (24D9). CSI Z (3A1F) halves the
column, goes back one tab stop and doubles it.

## Erasing and editing on a double-width line

The erase routine 010C (153E) takes a mode in A (stored in 5E25 by 2056).
With mode 1 and the read-modify flag 5EF8 set, each cell is read, its
attribute bits 5-0 written back with bits 7-6 from 5E02, and the character
written 00. With mode 2 the character and the attribute are written new.

- CSI K / J (372F / 3735) act on parameter 0, 1 and 2 only (5859, 373E).
  On a double-width line (376F, 37EB) the part on the cursor line is erased
  with mode 1; for J the other rows with mode 2. With parameter 2 the line
  (0106) or the screen (0109) is erased whole, then 959F.
- CSI @ / P (3895 / 389A): on a double-width line the count is doubled
  (RLCA, 38CD) and the mode is 1.
- CSI X (363E) with SGR: cell by cell from the cursor. On a normal row:
  latch 00, character 00, next cell. On a double-width row: latch in its
  keep state, character 00, two cells on. At the end of a row it goes on in
  column 1 of the next and reads that cell's attribute to choose between
  the two (367C, 36A8). It stops after the count or after row 25.
- ESC # 5 (27AF): cell e (1-40) gets the character and attribute bits 7-6
  of cell 2e - 1, written through the latch loaded with 00; cells 41-80
  get character 00; then 95C3 halves the cursor column and stores 48.
  The latch stays 00 until the next 959F.
- 014E (140E) keeps attribute bits 7-6 when 5EF8 is set, as it is at ESC # 6
  (0181 with B = 1 at 2837).

## The printer (U32 99C4, U93 0D4E / 0FA1)

99C4 puts one byte into the printer queue through 00B2 and tries again
while the queue is full; with 5818 not 0 it returns at once. 0D4E turns the
transmit interrupt on (port 18) and calls 0FA1, which uses the 32-byte ring
at 5DC0 (count 5DE1, full at 20h, 0EAF) or, with 5DFE not 0, a 2000-byte
buffer. What sets 5DFE and 5818 was not read.

- CSI i (3BAC): nothing at all with Printer mode Log (5F28 = 2); with no
  parameter or 0 the screen (9923), with 5 the host bytes until ESC [ 4 i.
- 9923: a form feed first when 5F2F bit 0 is set, CR, the 25 rows (994B),
  a form feed after when 5F2F bit 1 is set.
- 9587: with Printer mode Log the cursor line goes to the printer (9918,
  the row loop of 994B for one row, no CR before it). Called first thing by
  LF (257F), FF (259A) and the wrap at the end of a line (94E7).
- MEASURED: with CSI 5 i AB CSI 4 i C the two bytes went into the queue and
  C was shown; in Log mode AB LF put four bytes there (A B CR LF).

## How the board draws a double-width cell

Read from the KiCad redraw of the TDV 2200 mainboard schematic (the
`tandberg-tdv2200-series` repository, sheets 3 and 4, nets built from the
wires and the symbol library) and its `notes/mainboard.md`. That drawing is
of the TDV 2215 board; a 9 S board drawing was not found.

- A cell is nine periods of the 20.2608 MHz clock CRTCLK. The cell counter
  U73 (74S163) gives one load pulse per cell (-CHRLD, SRLD = its inverse).
- The dots are shifted out of U77 (74LS299): load when SRLD is high on a
  rising DOTCLK edge, else shift. Eight dots come from the character PROM;
  the serial input (the ninth dot) is a registered copy of the eighth.
- DOTCLK comes from the multiplexer U87 (74S157): CRTCLK normally, and with
  -ELG low the output of a divide-by-two (U79, 74S74, second half). While
  ELG is off the divider is held set, so it always starts the same way.
- Nothing changes the load pulse in double width. The halved clock rises on
  every second CRTCLK edge and a cell is nine edges, so the load edge is hit
  in every second cell only: the character loaded is shifted out over two
  cells, each dot twice, and the cell between is never loaded.
- ELONG is output O1 of the attribute PROM U55, latched in U65 (74S374) with
  the other three outputs. In the PROM dump (961127) ELONG is set for
  attribute E only and never while the picture is blanked (VON = 0), so the
  divider starts again on every scan line.
- The stages after the dot latch are clocked by CRTCLK, not DOTCLK.

NOT ESTABLISHED from the drawing:

- U79 pin 2, the D input of the flip-flop whose output is -ELG, has no wire
  in the redraw, and the label ELONG ends on a stub. That ELONG goes there
  is the only loose output and input in the block - GUESS, NOT VALIDATED.
- Which cell of each pair is the one loaded. It follows from how many clock
  edges lie between the attribute latch and the first load, and from when
  the display controller changes its address; neither is in the drawing.
  The firmware stores the characters in cells 1, 3, 5 ... of the line with a
  space after each (27FE). RetroCore's TdvDisplay.cs says the firmware's
  own set-up headings put a double-width space before the first letter;
  that was not checked here.

## As booted (MEASURED)

In both spec states (A: Extended Control Off, Attr.; B: On, SGR) the set-up
bytes are: 5F1F = 0, 5F21 = 0, 5F23 = 0, 5F28 = 0 (Printer mode Local/Rem.),
5F29 = 0 (Roll), 5F2B = 0, 5F2C = 2, 5F2E = 0 (Vertical Editing off),
5F2F = 0 (no form-feed), 5F36 = 0 (Norwegian), 5821 = 0, 581B = 48.
