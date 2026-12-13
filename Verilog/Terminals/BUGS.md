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
| host-sequences.json | 653 | 631 | 22 |

(09-DEC-2026: host-sequences 609 pass, 44 fail; 08-DEC-2026: 588 pass, 65 fail.)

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

Still failing, and what is missing for each:

- Extended Control Off, SO .. SI and the bytes 8E, A0, C1, DB, E1: the 9 S
  stores one cell with attribute 0F (character 11, 12, 14 or 1F) and gives
  every following cell TO THE END OF THE SCREEN a new attribute (01, 02, 04 or
  0F; A-so-si changes 2000 cells). How the byte after SO, or the high byte,
  becomes that attribute and that character is not decoded (facts file:
  "not decoded yet"). Cases: A-c0-mid-0E A-c0-top-0E A-high-8E A-high-A0
  A-high-C1 A-high-DB A-high-E1 A-so-si A-so-y-si
- DB with Extended Control On stores 02/40 (the core stores 5B). Found in
  9 S U93: DB becomes 5B, and every printed byte goes through 2B2C, which
  sends 23-27, 40, 5B-60 and 7B-7E through the national table at 2A2C
  (row = character, column = 5821, the nationality) and stores the result
  with attribute 40. Norwegian (column 0) gives 5B -> 02. The Extended
  Control Off ESC pairs the core stores (esc_off_code) are column 0 of the
  same table. Why it stays open: the core does not do this for plain
  printed text; text_screen.v maps six Norwegian codes at drawing time
  instead (its `national` input). Moving that mapping to the store side
  changes how every board shows text and needs the owner's decision.
  Case: B-high-DB (and A-high-DB above)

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

Still failing: `CSI i` (3BAC). With no parameter it calls U32 9923, which
copies the screen to the printer port (99C4); `CSI 5 i` copies host bytes to
the printer until `ESC [ 4 i`. The core has no printer port. On the spec run
the `*` after `CSI i` never reached the screen; why (the print still running,
or waiting for a printer that is not there) is NOT known.

Case: B-csi-69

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

### T1.8 - US (1F) (4 host cases)

After US the 9 S does not print the next byte and hides the cursor (cursor
shown = false). The core drops US and prints the byte. (GUESS: US starts a
sequence that takes the next byte as an argument.)

Cases: A-c0-mid-1F A-c0-top-1F B-c0-mid-1F B-c0-top-1F

### T1.9 - the host switching Extended Control (3 host cases)

`CSI 66 l` (Extended Control Off) and `ESC Q` (On, in the factory set-up)
change the mode on the 9 S. In the core the mode is a board setting only.

Read in 9 S U93 26D2: with 5F22 = 0, ESC followed by Q sets 5F22 = 1. Why it
is still open: the same flag drives the keyboard (ps2_decoder_tdv.ext_ctrl),
so a host switch needs a path from this core to the keyboard decoder on
every board, not only a register here.

Cases: A-csi-66l-esc-q-csi-c A-esc-q-then-csi-c B-csi-66l-then-csi-c

### T1.10 - privacy message ESC ^ ... ESC \ (2 host cases)

With Extended Control On the 9 S writes the text between `ESC ^` and `ESC \`
on row 24 and then stops host text (spec README). The core prints it at the
cursor.

Cases: B-esc-5E B-esc-privacy

### T1.11 - double width ESC # 6 (1 host case)

The 9 S makes the line double width (attribute 0E, every second cell a
space); the core swallows the sequence. Drawing is missing too: text_screen.v
reads the U55 ELONG output but draws an attribute-E cell at single width.

Cases: B-esc-23-36

### T1.12 - replies to the host (1 host case)

`CSI 6 n` makes the 9 S send the cursor position (`ESC [ 04;08 R`).
`terminal_ctrl_tdv.v` has no path back to the host line at all.

Cases: B-csi-6n-r3c7

## T2 - MEGA65 keyboard testbench expected the old F-key map - FIXED 08-DEC-2026

Owner's decision 2026-12-08: the MEGA65 F-keys follow the decided PC map (PC
F1-F8 = P1-P8, nothing until programmed), like the other keyboard tests.
`m65_keys_to_ps2_tb.v` now expects nothing for F1, Shift+F1 and F7.
