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
| keys.json (through pc-keymap.json) | 1372 | 1336 | 36 |
| host-sequences.json | 653 | 563 | 90 |

The causes below are what the failure lines show (spec value against core
value). Where a line says GUESS, the mechanism on the real terminal has not
been read or measured; only the bytes in the spec are known.

### T1.1 - keypad 8, 2 and 4 send arrows (36 key cases) - NEEDS A DECISION

The owner's PC map puts the PC keypad on the 4580 keypad (spec pc-keymap.json
NumPad2 = B52, NumPad4 = C51, NumPad8 = D52). Their PS/2 codes without the E0
prefix (72, 6B, 75) are the codes the Nexys 4 DDR's USB-to-PS/2 bridge sends
for the Down, Left and Up ARROWS, because it drops E0 for those three keys
(measured on the board 01/02-SEP-2026, `rtl/ps2_ascii_table_tdv.v`). The core
keeps them as arrows so the Nexys arrows work; so the keypad 8, 2 and 4 send
1C, 0B and 08 instead of 38, 32 and 34 on every board.

Fixing it on every board but the Nexys needs a per-board setting; on the
Nexys the two keys cannot be told apart at all. That choice is the owner's.

Cases: every `NumPad2:B52:*`, `NumPad4:C51:*` and `NumPad8:D52:*` case,
states A and B, modifiers plain, shift, ctrl, ctrl+shift, lock, caps
(3 keys x 2 states x 6 = 36).

### T1.2 - the 9 S attribute codes from SGR (8 host cases)

The core keeps its own attribute bits (cell bit 8 reverse, 9 bold, 10
underline, 11 blink). The 9 S stores the U55 attribute PROM code instead
(spec README: 1 inverse, 2 low intensity, 4 underline, 8 blink, E double
width, F invisible), and the spec shows SGR 1 storing nothing (attr 00),
SGR 2 storing 02, SGR 8 storing 0F, and `CSI 5;0 m` leaving blink (08) on.
Changing the cell layout touches `text_screen.v`, which the VT100 build
shares.

Cases: B-csi-2-6D B-sgr-1 B-sgr-2 B-sgr-8 B-sgr-pair-1-4 B-sgr-pair-2-5
B-sgr-pair-5-0 B-sgr-pair-7-8

### T1.3 - character sets, SO/SI and 8-bit bytes (31 host cases)

The 9 S stores the character set in the cell itself (character code bit 7
and attribute bits 40/80/C0: `ESC B a` stores 81/40, `ESC N a` stores E1/00,
`ESC O a` stores 11/00). The core has one graphics bit (cell bit 12) and does
not store these values. With Extended Control Off, SO and the bytes 80-FF
store a cell with attribute 0F and change the attribute of what follows
(`A, C1, B` stores 11/0F then 42/01). With it On, 9B is an 8-bit CSI and
A0-FF are printed as other characters. None of this is modelled.

Cases: A-c0-mid-0E A-c0-top-0E A-high-8E A-high-A0 A-high-C1 A-high-DB
A-high-E1 A-so-si A-so-y-si B-esc-36 B-esc-41 B-esc-42 B-esc-43 B-esc-44
B-esc-45 B-esc-46 B-esc-47 B-esc-48 B-esc-49 B-esc-4A B-esc-4B B-esc-4C
B-esc-4E B-esc-4F B-esc-O-two B-high-9B B-high-9b-43 B-high-A0 B-high-C1
B-high-DB B-high-E1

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
space); the core swallows the sequence.

Cases: B-esc-23-36

### T1.12 - replies to the host (1 host case)

`CSI 6 n` makes the 9 S send the cursor position (`ESC [ 04;08 R`).
`terminal_ctrl_tdv.v` has no path back to the host line at all.

Cases: B-csi-6n-r3c7
