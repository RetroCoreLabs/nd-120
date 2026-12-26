# Terminals - known defects

Open defects in the board-independent terminal core. Each entry names the
failing test cases by id. A case listed here stays FAILING in its testbench;
nothing is skipped and no failure count is tolerated.

## T1 - the TDV core against the shared TDV 2200/9 S spec (07-DEC-2026)

The spec is the RetroTermWeb repository's `spec/tdv2200/` (version 1.0.0),
measured by running the real 9 S firmware in RetroCore. `sim/tdv_spec_vectors.py`
turns its JSON into `sim/tdv_spec/*.vec`; `sim/tdv_spec_keys_tb.v`
(`make test-tdv-spec-keys`) and `sim/tdv_spec_host_tb.v`
(`make test-tdv-spec-host`) check every case.

Result on 13-DEC-2026:

| File | Cases | Pass | Fail |
|---|---|---|---|
| keys.json (through pc-keymap.json) | 1372 | 1372 | 0 |
| host-sequences.json | 653 | 653 | 0 |

(Earlier on 13-DEC-2026: 631 pass, 22 fail; 09-DEC-2026: 609 pass, 44 fail;
08-DEC-2026: 588 pass, 65 fail.)

Every case passes. What the core still does not do, and the guesses it
rests on, is in T1.13.

The causes below are what the failure lines show (spec value against core
value). Where a line says GUESS, the mechanism on the real terminal has not
been read or measured; only the bytes in the spec are known.

### T1.1 - keypad 8, 2 and 4 send arrows - FIXED 07-DEC-2026

Owner's decision 2026-12-07: the keypad follows PC Num Lock. Num Lock on
(the start state, chosen because the spec's keypad cases are the digits and a
PC starts with Num Lock on) sends the 4580 keypad digits; Num Lock off makes
the keypad the PC's arrows, Home, End, Insert, Delete, Page Up and Page Down
(`rtl/ps2_decoder_tdv.v`, `rtl/ps2_ascii_table_tdv.v`). The E0 arrow keys stay
arrows. On the Nexys 4 DDR the Up, Down and Left arrows arrive without E0
(measured on the board 01/02-SEP-2026, recorded in `rtl/ps2_ascii_table_tdv.v`;
Digilent's reference manual does not mention it), so there they follow Num
Lock too. The keyboard's Num Lock LED is not driven: the PS/2 receiver has no
host-to-keyboard sender. All 36 keypad cases pass.

### T1.2 - the 9 S attribute codes from SGR - FIXED 07-DEC-2026

Owner's decision 2026-12-07 (option A of docs/tdv-cell-format-analysis.md):
the TDV cell now holds the 9 S's own bytes, {attribute, character}, and SGR
builds the U55 code (2 -> 02, 4 -> 04, 5 -> 08, 7 -> 01, 8 -> 0F, ORed; 0
resets only as the first parameter). All 8 cases pass. Two parts of the
rule are read off the spec data, not out of the firmware: why CSI 5;0 m
keeps blink on, and what 22/24/25/27 do (the core clears 02/04/08/01 - GUESS;
alone they store nothing, as the spec shows).

### T1.3 - character sets, SO/SI and 8-bit bytes (10 host cases left of 31)

Fixed 07-DEC-2026 with the same change (16 cases): ESC A .. ESC L (B-esc-41
.. 4C: attribute 40/80/C0), SS2 (B-esc-4E: bit 7 = character set 2), and
with Extended Control On the bytes A0-FE printed with bit 7 dropped
(B-high-A0, C1, E1).

Fixed 13-DEC-2026 (4 cases), read in 9 S U93: ESC A .. ESC L (2996), ESC N
(28C0) and ESC O (28D1) read the NEXT byte at once, a C0 byte too. ESC A .. L
store it as byte - 20h + 00/40/80/C0 (table at 29A8), so ESC H CR is AD/80
(B-tab-esc-h, B-tab-esc-h-csi-0g). ESC O stores 30-4F as byte + 50h and
50-6F as byte - 50h, drops the rest except 20 (B-esc-4F, B-esc-O-two). With
Extended Control On and Graphic Rendition SGR, a byte of 80h or more is
handled as its 7-bit byte (2333-236D), so 9B is ESC (B-high-9B, B-high-9b-43).

Fixed 08-DEC-2026 (owner's decision): ESC 6 is swallowed and the next
characters are stored plain (B-esc-36), as measured on the real firmware;
the core's own ESC 6 box-drawing switch was removed. Frame lines come from
character set 2 through ESC N.

Fixed 13-DEC-2026, the last 10 cases, read in 9 S U93 / U32:

- National letters on the store side (owner's decision). Every printed byte
  in 23-27, 40, 5B-60, 7B-7E goes through the table at U93 2A2C (row = the
  byte, column = the nationality, 5821) and is stored with attribute 40
  (U32 94AB, U93 2B2C). Norwegian is column 0, US column 4. `text_screen.v`
  no longer swaps codes at drawing time; the font ROM now holds all four
  U63 blocks and attribute bits 7-6 pick the block. The table is generated
  from the ROM (`font/tdv2200_national_from_rom.py`). The Extended Control
  Off ESC pairs are the same mechanism: ESC with Extended Control Off reads
  the next byte raw, Q turns Extended Control on, any other byte is handled
  as a new byte (U93 26D9) - so ESC [ is the national '[' = 02/40.
  Case: B-high-DB (and A-high-DB).
- Graphic Rendition Attr. (5F24 = 0, the spec's state A): a byte of 80h or
  more is an attribute mark (U93 25F2: the 7-bit value 20-2F gives attribute
  02, 30-3F 08, 40-4F 01, 50-5F 04, 60-6F 0F, 70-7E 00; the cell gets
  character 10 + attribute, attribute 0F). SO starts a loop where every byte
  is a mark until SI or another C0 byte (25C2). The main loop's attribute
  walk (2243-2297) then gives every cell the attribute of the last mark
  before it on the screen. Cases: A-c0-mid-0E A-c0-top-0E A-high-8E
  A-high-A0 A-high-C1 A-high-DB A-high-E1 A-so-si A-so-y-si.

### T1.4 - CSI editing functions (1 host case left of 19)

Fixed 09-DEC-2026 (7 cases), from the 9 S firmware U93 (research notes
2026-12-09 in RetroCore's tdv2200-9s-hardware-facts.md, checked byte by byte
by a second session): finals 40-5F go through the table at 9 S U93 34B0, and
G's slot there is 28B5 (nothing); of the lower-case finals only g n h l m i
are handled (350D), so `CSI d` and `CSI f` do nothing either. CUP takes the
last parameter as the column (T1.6). `CSI 2 A` from row 2 is refused (T1.6).
Cases now green: B-csi-2-41 B-csi-47 B-csi-2-47 B-csi-2-48 B-csi-64 B-csi-66
B-csi-2-66.

Fixed 13-DEC-2026 (11 cases), routines read in 9 S U93 / U32 for the state
the core models (Graphic Rendition SGR, normal-width line): `@` (3895) and
`P` (389A) insert / delete characters in the cursor line, `L` (3901) and `M`
(3906) insert / delete lines from the cursor row to row 25, `X` (363E)
erases cells on into the next rows, `Z` (3A11 -> U32 9EB7) goes back to the
previous tab stop and takes no count. GUESS, NOT VALIDATED, in the comments
of `dispatch_csi`: that 5F2E is 0 in the spec state (the spec's L / M
results match that branch) and that X writes attribute 00.

Fixed 13-DEC-2026, the last case: `CSI i` (3BAC). The core has a printer
port now (`prn_*`). With no parameter U32 9923 copies the screen to it;
`CSI 5 i` copies host bytes to it until `ESC [ 4 i`. Every printer byte
waits in U32 99C4 until the printer queue takes it, with no time limit. The
spec bench ties the printer to "never ready", which is the reading that fits
the spec (the `*` after `CSI i` never reaches the screen) - GUESS, see
T1.13. Case: B-csi-69

### T1.5 - DLE with an out-of-range address - FIXED 09-DEC-2026

The 9 S drops bit 7 of the row and column bytes and ignores an address out
of range (9 S U93, research notes 2026-12-09). The core masked the row to 5
bits, so `DLE 20 20` and `DLE 40 40` moved the cursor to row 0. It now keeps
7 bits of each. All 6 cases pass (A/B-dle-2020, -252A, -4040).

### T1.6 - cursor addressing and moves out of range - FIXED 09-DEC-2026

From 9 S U93 (research notes 2026-12-09): every move goes through 2442,
which moves only to row 1-25 and column 1-80 and otherwise leaves the cursor
where it is (no clamping). CUP (3623) takes the last parameter as the column
and the one before it as the row, so `CSI 5 H` is row 1, column 5 and
`CSI ;5 H` (row 0) does not move; a last parameter of 0 homes. CUU/CUD refuse
a count of 25 or more, CUF/CUB 80 or more (35D3, 35E8, 35FB, 360E). A
parameter over 255 drops the whole sequence (28A6). `CSI f` is not handled
(T1.4). All 8 cases pass. `sim/terminal_ctrl_tdv_tb.v` expected `CSI 20 A`
to clamp at row 0; it now expects the cursor to stay.

Not modelled: 2442 also reads 581B and limits the column to 40 when it is
not 48 (2459-2469) - GUESS, NOT VALIDATED: a double-width line (T1.11).

### T1.7 - HT and tab stops with Extended Control On - FIXED 13-DEC-2026

HT (9 S U93 2551) does nothing while Extended Control is off (5F22 = 0);
otherwise it goes to the next '+' in the tab table at 5954, else column 80
(U32 9E99). `CSI g` / `CSI 0 g` clear the stop at the cursor (9EFE), `CSI 3 g`
every stop (9F08). At power-on 9E6F builds the table from set-up store bytes
10h-19h, bit 7 of byte 10h = column 1. The core starts with every column a
stop: that is what an erased set-up store gives (an erased ER3400 word reads
F, RetroCore Er3400.cs), and it is what every spec case shows. Still NOT
known: whether a real terminal leaves the factory with those bytes
programmed. All 7 cases pass (B-c0-mid-09 B-c0-top-09 B-tab-at-col-20
B-tab-csi-3g B-tab-esc-h B-tab-esc-h-csi-0g B-tab-plain); the two ESC H
cases needed the ESC H fix in T1.3.

### T1.8 - US (1F) - FIXED 13-DEC-2026

US (U93 26FA) acts only with the TD720 graphics board (RAM 5953 = 'G'): it
sends 1F to the board, hides the cursor, and every host byte then goes to
the board as 82 and the 7-bit byte until CAN (U32 97A9). The spec machine
had the board. terminal_ctrl_tdv's parameter GFX_BOARD (0 on every ND-120
board: US does nothing) selects it; the spec bench sets 1. Cases:
A-c0-mid-1F A-c0-top-1F B-c0-mid-1F B-c0-top-1F

### T1.9 - the host switching Extended Control - FIXED 13-DEC-2026

Extended Control and Graphic Rendition are run-time registers now: ESC Q
with it Off turns it on (U93 26D9); CSI 66 h / l and CSI 62 h / l change
them (3AC3, table U32 91BA); Off with SGR becomes Attr. (3B0A). The core's
`ext_ctrl_now` output drives the keyboard decoder on the Nexys 4 DDR, MiSTer
and MEGA65 builds; the set-up input only starts it. Cases:
A-csi-66l-esc-q-csi-c A-esc-q-then-csi-c B-csi-66l-then-csi-c

### T1.10 - privacy message ESC ^ ... ESC \ - FIXED 13-DEC-2026

U93 2746: row 25 columns 1-79 are saved, the row erased, the text goes to
row 25 from column 1 through the national table with attribute 0, and after
ESC \ the terminal takes no host byte until the keyboard sends code FB
(Ctrl + CLEAR, key F54; spec keys.json). Then row 25 and the cursor are put
back (16DF). Each board feeds Ctrl + CLEAR to `privacy_clear`. Cases:
B-esc-5E B-esc-privacy

### T1.11 - double width ESC # 6 - FIXED 13-DEC-2026 (store side)

U93 279A / 27FE: with Graphic Rendition SGR, ESC # 6 spreads the line over
two cells per character (every second cell a space), sets the row's low
attribute bits to 0E, doubles the cursor column; on such a line characters
are stored with attribute 0E and the cursor steps two cells. Case:
B-esc-23-36. Drawing: see T1.13.

### T1.12 - replies to the host - FIXED 13-DEC-2026

`CSI 6 n` (3A77) sends `ESC [ rr ; cc R`. The core's `reply_*` port goes
through `rtl/term_tx_merge.v` into the same UART as the keyboard on every
board (`make test-tx-merge`). Case: B-csi-6n-r3c7

### T1.13 - what is still open after the spec went green

The points of this entry were measured on the 9 S firmware: 203 cases, raw
output in `sim/tdv_measured/` (`measured.txt`, `measured.json`, the
measurement program `Meas.cs.txt`), the firmware's own code read in
`docs/TDV-9S-T113-READING.md`. `make test-tdv-measured-host` runs every one
of them through the spec's bench: 203 cases, 203 pass.

FIXED from the firmware's own routines: CSI m (3B3A), CSI n U (34F0), the
set-up switches the host changes with CSI h / l (table U32 91BA),
Graphic Rendition Underline (25B4, 265D, 2343), the double-width line rules
(the line-width check 959F with its callers, the move 2442, BS, HT, CAN,
EOT, CSI Z, CSI @ / P, CSI X, CSI J / K, ESC # 5), the 32-byte printer
queue (99C4, 0FA1), Printer mode Log (9587, 9918) and the Printer form-feed
switch (992C, 993E), ESC inside the privacy message.

Still open, each by name:

- **Double width is drawn as RetroCore's picture shows it, NOT CHECKED
  AGAINST THE BOARD** (Ronny's decision). `text_screen.v` takes the cells in
  pairs, an even column and the odd one after it, and draws the even cell's
  character over both, each dot twice; `make test-text-screen-tdv` compares
  it dot for dot with the spec picture `attr-double-width.png`. Read in the
  TDV 2215/2200 schematic: the dot clock is halved for such a cell (U79 /
  U87), so each dot shows twice and every second character load is missed;
  ELONG comes from the attribute PROM U55 for attribute 0E only. NOT
  established: which cell of each pair the board loads, and where U79 pin 2
  goes (the wire is missing in the redrawn sheet). The board's cell is 9
  dots wide; with 9 the core draws 16 glyph dots and 2 blank ones. A photo
  of a real screen would settle it.
- **The spec pictures and the national letters disagree.** In
  `attr-normal.png` and `attr-double-width.png` the cell 37/40 (the letter
  the firmware stores for `_`, U63 block 1) is drawn as the block-0 glyph of
  code 37, a "7". The core draws block 1 (a low line), as the character ROM
  and attribute bits 7-6 say. Which is right on the real screen is NOT
  KNOWN; the picture test compares the first two pairs only. RetroTerm's
  source agrees with the core on both points (the national letters are
  stored and drawn from page 1; a double-width character is drawn over two
  cells at twice its width) - read, not rendered. RetroCore's display code
  was not looked at.
- **Read in the ROM, NOT MEASURED** (no measurement run was possible after
  they were read):
  - the attribute latch's keep state after CSI 50 m and after a Graphic
    Rendition change (00A6): a character then keeps the attribute its cell
    already has (`ST_KEEP`);
  - Graphic Rendition Underline: after a roll the row that came in gets the
    latch attribute when it is not 0 (955B / 26B0, 014E; `ST_AFILL`);
  - attribute bits 7-6 on a double-width line: CSI @ / P move them with the
    character in the core; the erase with mode 1 (153E) writes them from
    5E02, the core writes 0;
  - CSI J / K with a parameter other than 0, 1, 2 do nothing (373E).
- **Not read:** what sets 5DFE (the firmware then uses a 2000-byte printer
  buffer in place of the 32-byte queue); 5818 (99C4 drops the printer byte
  when it is not 0); what the keyboard side does with Printer mode (5F28 at
  U32 83FB and 8413); the scan for a 1x attribute cell that the editing
  functions do first with Graphic Rendition Attr. (38A6 / 3912).
- **GUESS, NOT VALIDATED,** each marked in the source:
  - the US national set is column 4 of the national table
    (`rtl/terminal_ctrl_tdv.v`, port `national`);
  - the tab table is not rebuilt by anything but power-on (9E6F);
  - the cursor is a line at the factory set-up (`rtl/terminal_top.v`,
    `CURSOR_BLOCK`);
  - an inverted cell is inverted over the blank ninth column as well
    (`rtl/text_screen.v`).
- STX / ETX (video off / on) is not modelled.
- The printer in the measurement sent at line speed: the print-screen cases
  ended with 47 bytes taken and the firmware waiting in 99C4. The bench's
  printer takes nothing, so the core waits after 32. The end state is the
  same (the byte after CSI i is not handled); the count is not compared.

## T2 - MEGA65 keyboard testbench expected the old F-key map - FIXED 08-DEC-2026

Owner's decision 2026-12-08: the MEGA65 F-keys follow the decided PC map (PC
F1-F8 = P1-P8, nothing until programmed), like the other keyboard tests.
`m65_keys_to_ps2_tb.v` now expects nothing for F1, Shift+F1 and F7.
