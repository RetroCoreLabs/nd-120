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

Result on 07-DEC-2026:

| File | Cases | Pass | Fail |
|---|---|---|---|
| keys.json (through pc-keymap.json) | 1372 | 1372 | 0 |
| host-sequences.json | 653 | 587 | 66 |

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

### T1.3 - character sets, SO/SI and 8-bit bytes (15 host cases left of 31)

Fixed 07-DEC-2026 with the same change (16 cases): ESC A .. ESC L (B-esc-41
.. 4C: the character's top bits and attribute 40/80/C0; that the choice lasts
one character is a GUESS - only one character after it is measured), SS2
(B-esc-4E: bit 7 = character set 2), and with Extended Control On the bytes
A0-FE printed with bit 7 dropped (B-high-A0, C1, E1).

Still failing, and what is missing for each:

- Extended Control Off, SO .. SI and the bytes 8E, A0, C1, DB, E1: the 9 S
  stores one cell with attribute 0F (character 11, 12, 14 or 1F) and gives
  every following cell TO THE END OF THE SCREEN a new attribute (01, 02, 04 or
  0F; A-so-si changes 2000 cells). How the byte after SO, or the high byte,
  becomes that attribute and that character is not decoded (facts file:
  "not decoded yet"). Cases: A-c0-mid-0E A-c0-top-0E A-high-8E A-high-A0
  A-high-C1 A-high-DB A-high-E1 A-so-si A-so-y-si
- ESC O: ESC O a stores 11/00; the rule for any other character is not
  known (only "a" is measured). Cases: B-esc-4F B-esc-O-two
- 9B with Extended Control On: an 8-bit CSI (9B 42 stores nothing; 9B 43
  42 stores A2/40). Not understood. Cases: B-high-9B B-high-9b-43
- DB with Extended Control On stores 02/40 (the core stores 5B, bit 7 dropped
  like A0/C1/E1). Not understood. Case: B-high-DB
- ESC 6: the 9 S stores ESC 6 a as plain 61/00. The core keeps its ESC 6
  box-drawing set (character bit 7), added 31-AUG-2026 from a live SCONF
  capture; removing it needs the owner's decision. Case: B-esc-36
### T1.4 - CSI editing functions (19 host cases)

`CSI @` (insert characters), `P` (delete characters), `L` / `M` (insert /
delete lines), `X` (erase characters), `Z` (tab back) and `i` are not in the
core, and `CSI n A`, `G`, `H`, `d`, `f` with the spec's parameters land on
other cells than the 9 S. (GUESS: part of the second group may be the
out-of-range rule of T1.6, not the function itself.)

Cases: B-csi-2-40 B-csi-2-41 B-csi-2-47 B-csi-2-48 B-csi-2-4C B-csi-2-4D
B-csi-2-50 B-csi-2-58 B-csi-2-5A B-csi-2-66 B-csi-40 B-csi-47 B-csi-4C
B-csi-4D B-csi-50 B-csi-5A B-csi-64 B-csi-66 B-csi-69

### T1.5 - DLE with an out-of-range address (6 host cases)

The 9 S leaves the cursor where it is for `DLE 20 20`, `DLE 25 2A` and
`DLE 40 40`; the core masks the bytes to 5 and 7 bits and moves the cursor
(to 0,32 / 5,42 / 0,64).

Cases: A-dle-2020 A-dle-252A A-dle-4040 B-dle-2020 B-dle-252A B-dle-4040

### T1.6 - cursor addressing and moves out of range (8 host cases)

The 9 S ignores `CSI 26;1 H`, `CSI 1;81 H`, `CSI 99;99 H`, `CSI 30 B` from
row 10 and `CSI 90 C` from column 20 (the cursor stays); the core clamps to
the edge. `CSI 12;40 f` does not move the cursor on the 9 S. `CSI 5 H` puts
the cursor at row 0, column 4 and `CSI ;5 H` at 0,0 (GUESS: a lone parameter
is read differently by the firmware - not read in the code).

Cases: B-cup--5H B-cup-1-81H B-cup-12-40f B-cup-26-1H B-cup-5H B-cup-99-99H
B-move-30B B-move-90C

### T1.7 - HT and tab stops with Extended Control On (7 host cases)

With Extended Control On the 9 S moves the cursor for HT (AAAA, HT, Z puts Z
in column 5; after `CSI 3 g` HT goes to column 79), and `ESC H` there is not
a tab-stop set (it stores AD/80, a character-set cell, T1.3). The core does
nothing for HT in either state.

Cases: B-c0-mid-09 B-c0-top-09 B-tab-at-col-20 B-tab-csi-3g B-tab-esc-h
B-tab-esc-h-csi-0g B-tab-plain

### T1.8 - US (1F) (4 host cases)

After US the 9 S does not print the next byte and hides the cursor (cursor
shown = false). The core drops US and prints the byte. (GUESS: US starts a
sequence that takes the next byte as an argument.)

Cases: A-c0-mid-1F A-c0-top-1F B-c0-mid-1F B-c0-top-1F

### T1.9 - the host switching Extended Control (3 host cases)

`CSI 66 l` (Extended Control Off) and `ESC Q` (On, in the factory set-up)
change the mode on the 9 S. In the core the mode is a board setting only.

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

## T2 - MEGA65 keyboard testbench expects the old F-key map (08-DEC-2026)

`fpga/mega65/sim` `make test-keys` (m65_keys_to_ps2_tb) fails 3 checks: F1,
Shift+F1 and F7 expect the 4580's F1/F2/F7 codes (B2, B4, C0), and the core
sends nothing. Cause: commit 57d3bd1e (07-DEC-2026) put the PC F1-F8 on the
4580's programmable keys P1-P8 (owner's PC map, spec pc-keymap.json), which
send nothing after power-on. The testbench (last changed 04-SEP-2026) was
not updated. Which is right for the MEGA65's own F-keys - the PC map or the
4580 F-keys - is the owner's call; the test stays red until then.
