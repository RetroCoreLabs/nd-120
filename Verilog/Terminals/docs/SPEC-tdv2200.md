# TDV 2200 terminal - protocol and keyboard reference

The default terminal of the VGA console is a Tandberg TDV 2200. It is built
from `Verilog/Terminals/rtl/terminal_ctrl_tdv.v`, `ps2_ascii_table_tdv.v`,
`ps2_decoder_tdv.v`, `ps2_keyboard_tdv.v` and `key_tdv2200.v`. These are
separate modules from the VT100 ones, selected at compile time with
`` `ifdef ND120_TERMINAL_VT100 `` (default = TDV2200; `-VT100Terminal` on the
Nexys builds the VT100 variant instead). See `Verilog/docs/build-defines.md`.

Why a TDV and not a VT100: a VT100 works for display output, but SINTRAN's
screen editors (PED, LED) are built around the Tandberg keyboard's key set,
not VT100 CSI input.

**The target is terminal type 93** ("Tandberg TDV-2200/9S ND-NOTIS"), not
type 53 ("Tandberg TDV 2200/9", no S). These are different hardware models.
Most of the reference below was read for type 53.

**PED start-up at type 93.** This sequence was captured from a host and is
replayed byte-exact by `terminal_ctrl_tdv_tb.v`:
```
ESC Q
ESC[30;7;80l  ESC[62;62h        (mode set/reset, unmarked)
ESC P L10 ESC\  (x4, L10/L20/L30/L40)   (DCS soft-key programming - skipped
                                         as a unit)
ESC[001;001H                    (CUP, zero-padded parameters)
ESC[2J
```
Home is bare `GS 0x1D`: PED's own guide says "HOME - Move to command line
(PED:)", and `GS 0x1D` puts the cursor exactly there.

**Frame lines come from character set 2, through `ESC N`.** PED draws every
frame cell with SS2 (`ESC N <char>`), a single shift into **character
set 2** of the terminal's own ROM (a serial trace shows repeated `1B 4E`
then one data byte per cell). Set 2 is NOT the VT100 DEC Special Graphics
alphabet: it has the horizontal line at `0x60` where DEC has a diamond, and
the corners/tees at `0x61-0x6A`. In the real character ROM (U63, upper half
= character set 2) the horizontal line is at code 60 (E0) and the top-left
corner at 67 (E7). `ESC 6` does not reach set 2: on the real 9 S firmware, in
the factory set-up `ESC 6` is swallowed and the next characters are stored
plain (`ESC 6 a` = 61/00); with Extended Control Off the `6` is printed. The
set-2 glyphs in the font are the real ROM's
(`font/tdv2200_set2_from_retrocore.py` -> `font/tdv2200_set2.py`), with the
eleven line glyphs drawn at full cell height so they join between cells.

**Backspace sends `DEL` (0x7F).** `BS` (0x08) is pure cursor-left on a TDV,
with no delete at all - it is the same byte Left arrow sends. A destructive
backward-delete needs `DEL`, the same as the PC Delete key
(`ps2_ascii_table_tdv.v`).

**Alt + letter** sends the TDV keys a PC keyboard does not have
(`ps2_decoder_tdv.v` tracks Alt, scancode 0x11, both Left and Right). A key
with no Alt binding sends nothing while Alt is held. The table of Alt keys
is in `Verilog/Terminals/README.md`.

**SINTRAN echoes cursor moves as CSI.** SINTRAN's own cursor-move echo for a
TDV keypress is standard CSI, not another bare TDV byte:

```
TX 08 BS   (TDV: cursor left)   -> RX ESC[D  CUB
TX 0B VT   (TDV: cursor down)   -> RX ESC[B  CUD
TX 1C FS   (TDV: cursor up)     -> RX ESC[A  CUU
TX 18 CAN  (TDV: cursor right)  -> RX ESC[C  CUF
```

So the display side handles CSI `A`/`B`/`C`/`D` (CUU/CUD/CUF/CUB) beside
`H`/`f`/`J`/`K`, and also `G` (CHA), `d` (VPA) and `m` (SGR - PED's status
line uses `ESC[2;7m`, dim reverse). Without them the echoed cursor move is
swallowed and the cursor does not visibly move.

The rest of this page is a TDV 2200 reference read out of the source and
documents of RetroTerm (MIT licence).

## The C0 codes are not the ASCII ones

**Source:** `docs/TDV-COMPLETE-ESCAPE-SEQUENCE-REFERENCE.md` in the RetroTerm repository
and `TDV-COMPREHENSIVE-REFERENCE.md`, cross-checked against each other, plus
`TDV-DLE-CURSOR-BUG-FIX.md`.

### The TDV C0 set (implemented in terminal_ctrl_tdv.v)

| Byte | Name | TDV meaning | What ANSI would have done |
|---|---|---|---|
| 0x02 | STX | video OFF (screen kept) | - |
| 0x03 | ETX | video ON | - |
| 0x04 | EOT | **erase line** | - |
| 0x05/06/15 | ENQ/ACK/NAK | LED 1/2/3 on | - |
| 0x07 | BEL | bell | same |
| 0x08 | BS | cursor left | same |
| 0x09 | HT | tab | same |
| 0x0A/0B | LF/VT | cursor down | same |
| **0x0C** | **FF** | **ROLL UP (scroll)** | **clear the screen** |
| 0x0D | CR | column 0 | same |
| 0x0E/0F | SO/SI | **two meanings - see below** | - |
| **0x10** | **DLE** | **cursor addressing, 2 bytes follow** | - |
| 0x16 | SYN | all lamps off | - |
| 0x17 | ETB | ROLL DOWN | - |
| 0x18 | CAN | cursor right | - |
| **0x19** | **EM** | **ERASE PAGE** | - |
| 0x1C | FS | cursor up | - |
| 0x1D | GS | cursor home | - |

**FF is a scroll, not a clear.** An ANSI reading wipes the
screen every time SINTRAN rolls the page. EM is the clear. A testbench fails
if the two are swapped.

### DLE - cursor addressing with no escape sequence at all

`DLE row col` - three bytes. Row is the next byte masked `0b0001_1111`,
column the byte after masked `0b0111_1111`, both 0-based.

**SINTRAN positions the cursor this way** - shown by a live RX capture of
terminal type 53 (`TDV-DLE-CURSOR-BUG-FIX.md`). Full-screen cursor addressing
this way costs a three-state machine and **no escape parser**.

**The column mask is 7 bits.**
`TDV-COMPLETE-ESCAPE-SEQUENCE-REFERENCE.md` says the COLUMN mask is 5 bits,
which cannot express the documented range 0-79. RetroTerm's code uses 7 bits
and its bug-fix report calls the 5-bit figure a doc defect. The
testbench addresses column 79, so a change to 5 bits fails.

### SO (0x0E) and SI (0x0F) - two meanings, by mode

SO and SI mean different things in different **modes**. RetroTerm implements
both:

| Mode | SO (0x0E) | SI (0x0F) | Where |
|---|---|---|---|
| native TDV2200/2215 | invoke G1 | invoke G0 | `TDV2200Emulator.cs:303-306` |
| 2115 compatibility | underline ON | underline OFF | `TDV2115CompatibilityHandler.cs:218-234` |

2115 mode is entered by ND private mode 66 - **the same mode that swaps the
whole keyboard encoding** from `ESC[nn_` to single C0 bytes (rule C below). So
the two meanings travel together: in 2115 mode SO/SI change meaning
along with the keyboard.

RetroTerm's own 2115 handler says:

> "0x0E SO / 0x0F SI. Here they mean Underline / Normal, a 2115 attribute
> feature. Outside 2115 mode they are Shift Out / Shift In - G1/G0 invocation -
> which the emulator already handles. Routing them here would silently break
> character-set switching."

## A plain-text terminal is enough for a login

A login on a SINTRAN III VSX/500 console (ESC, login as SYSTEM,
`@WHO-IS-ON`) is **plain text with CR/LF**: the banner, the ENTER/PASSWORD
prompts, the `@` prompt and the terminal listing. Nothing on screen needs
cursor addressing.

So a glass TTY - printable ASCII, CR, LF, BS, BEL - gets a SINTRAN
login and the `@`-command loop.

What the full-screen tools need (the LED editor, QED, the ND-500 monitor
screens) is the TDV C0 set plus DLE cursor addressing: that is what they
position with.

## Geometry - 80 x 25, NOT 80 x 24

From RetroTerm's `EmulatorFactory` (line ~200): TDV 2200 and TDV 2215 are
**80 columns by 25 rows**. A whole row is a whole row of BRAM and a scroll
region off by one.

## The grammar - why a VT100 parser is not enough

TDV extended control keys use **`ESC [ nn _`** - CSI, two DECIMAL digits,
terminator **underscore (0x5F)**. 0x5F is **outside the ANSI final-byte range
0x40-0x7E**, so an ECMA-48 parser never terminates on it. The CSI state needs
`_` added as a final, or its own state.

ND-specific CSI finals (`TDVEmulatorBase.IsNDSpecificFinal`):

| Final | Name | What it does |
|---|---|---|
| `z` | NDSAR | set attribute over a RECTANGLE |
| `u` | NDSREC | save rectangle |
| `v` | NDRREC | restore rectangle |
| `~` | NDDWA | define work area |
| `<` | NDVIDEO | alpha/graphics toggle |

A VT100 parser silently swallows all five. ND private modes (`CSI ? n h/l`)
include **66** (2115 compatibility), **67** NDSSM smooth scroll, **68** NDBLWM
blink, **69** enhanced blink.

## The keyboard - the rules matter more than the table

Source of truth:
`src\RetroTerm.Core\Terminal\Emulators\TDV\TDV2200KeyRegistry.cs` (1303 lines).
Each key is one `Reg(gridPosition, name, colour, flags, vk, extNormal,
extShift, extCtrl, simpleAscii, numPadFunc)` - **five possible encodings per
key**.

### Rule A - shifted is unshifted PLUS ONE

Holds across the whole table. Store one base number per key and add the shift
bit; do not build 60 separate constants.

| Key | Base | Key | Base |
|---|---|---|---|
| MERK | 00 | STRYK | 10 |
| FELT | 02 | KOPI | 12 |
| AVSH | 04 | FLYTT | 14 |
| SETN | 06 | TAB | 16 |
| ORD | 08 | SEARCH | 18 |
| REPLACE | 20 | FUNK | 42 |
| SKRIV | 44 | HJELP | 46 |
| SLUTT | 48 | F1 | 50 |
| F2 | 52 | F3 | 55 |
| F4 | 58 | NEWPARA | 86 |

Only F2 and F3 have a ctrl variant, at base+2.

### Rule B - arrows and HOME are NEVER escape sequences

An older RetroTerm document (`docs\TDV-KEYBOARD-COMPLETE-REFERENCE.md`) had a
table saying the arrows send `ESC [ A/B/C/D` in "TDV2200 Extended" mode and
C0 codes only in 2115 mode. `TDV2200KeyRegistry.cs` disagrees, and the
registry is the source of truth:

```csharp
Reg("C48","UP",   ...AlwaysSameCode, 38, "","",null,"",null);
Reg("A48","DOWN", ...AlwaysSameCode, 40, "","",null,"",null);
Reg("B47","LEFT", ...AlwaysSameCode, 37, "","",null,"",null);
Reg("B49","RIGHT",...AlwaysSameCode, 39, "","",null,"",null);
Reg("B48","HOME", ...AlwaysSameCode, 36, "","",null,"",null);
```

Same C0 byte in the normal, shift AND simple-ASCII columns, with the flag
`AlwaysSameCode`. **So the C0 codes are right.**
HOME is the exception the registry itself shows: 0x1D native, 0x10 in
Simple ASCII, exactly as stated below.

Implemented in `ps2_ascii_table_tdv.v`.

#### What the navigation keys really are

Read as a VT220, the navigation keys come out wrong. What the keys actually
are - two of them are not what a PC keyboard would suggest:

| Grid | A VT220 reading | **TDV (registry)** |
|---|---|---|
| arrows | `ESC[A/B/C/D` natively | **C0 bytes in EVERY mode**, AlwaysSameCode |
| HOME | `ESC[H` native / 0x1D in 2115 | **INVERTED**: 0x1D native, 0x10 in 2115 |
| D47 | "Page Down", `ESC[6~` | **ROLLUP** - `ESC[28_` / shift `ESC[29_` / 2115 0x06 |
| D49 | "Page Up", `ESC[5~` | **ROLLDN** - `ESC[32_` / shift `ESC[33_` / 2115 0x05 |
| C49 | "Insert", `ESC[2~` | **FIELDRIGHT** - `ESC[36_` |
| G47 | "Delete", `ESC[3~` | **STRYK** - `ESC[10_` |
| END | `ESC[F` | **there is no END key on a TDV** - returns null |
| F1-F12 | `ESC[11~` for F1 | **F1 = `ESC[50_`** (rule A base 50) |
| PUSH P1-P8 | `ESC[?n~` | **no fixed sequence exists at all** |

On a TDV the keys nearest to a PC Page Up / Page Down are
**ROLLDN / ROLLUP**, not any VT-style page sequence - and a TDV has no END
key.

There is no VT220-ish TDV mode: DECCKM does
rewrite `ESC[A` into `ESC O A`, but only in the VT100/VT220 mapper classes,
which are never in the path for a TDV.


Bare C0 bytes, identical in every mode (flag `AlwaysSameCode`):

| Key | Byte | Key | Byte |
|---|---|---|---|
| UP | 0x1C | DOWN | 0x0B |
| LEFT | 0x08 | RIGHT | 0x18 |
| HOME | 0x1D | RETURN | 0x0D |
| DEL | 0x7F | | |

A real difference from VT100 - **no `ESC [ A`**. Emit VT100 arrows and the
SINTRAN full-screen tools will not see cursor keys at all. Note LEFT = 0x08 =
backspace, and HOME = 0x1D (0x10 in Simple ASCII mode - the one key whose code
changes between modes).

### Rule C - Simple ASCII mode (2115 compatibility, ND private mode 66)

Replaces the escape sequences with single C0 bytes: FELT 0x02, AVSH 0x01,
SETN 0x03, TAB 0x09, SEARCH 0x11, REPLACE 0x14, F1 0x1E, F2 0x1F, F3 0x18,
FIELDLEFT 0x0C, FIELDRIGHT 0x17, TABLEFT 0x15, TABRIGHT 0x09, NEWPARA 0x08.

So the key encoder needs a mode bit choosing rule A or rule C.

### Rule D - the numeric pad has a third encoding

Used only in numeric-pad-function mode: KP1 `ESC[69_`, KP2 `ESC[70_`,
KP3 `ESC[71_`, and so on. KPENTER is 0x0D always.

### What is awkward from a PS/2 or MEGA65 keyboard

- **PUSH keys G1-G8 are PROGRAMMABLE with no fixed sequence at all** (flag
  `IsProgrammable`, every sequence null). There is nothing to emit until the
  host defines them.
- **13 Norwegian legends with no PC equivalent** - MERK, FELT, AVSH, SETN,
  ORD, STRYK, KOPI, FLYTT, JUST, SKRIV, HJELP, SLUTT, FUNK - plus shifted
  variants. This core reaches them through a fixed Alt+letter layer (top of
  this page).
- LOKAL (G14) and CAPS (E0) are local toggles that send nothing.
- **The keyboard is addressed by GRID POSITION** (G0, F51, C13, B48...), not
  by legend, because the same physical position carries different legends per
  national variant. Hardcode legends and it has to be redone for every
  national keyboard.

## Attributes - per cell, but the wire protocol is per region

The cell carries a `CharacterAttributes` ushort
(`src\RetroTerm.Core\Terminal\Buffer\CharacterAttributes.cs`): Bold, Dim,
Italic, Underline, Blink, RapidBlink, Reverse, Hidden, Strikethrough,
DoubleWidth, DoubleHeightTop, DoubleHeightBottom, and more above bit 11.

**The interaction that matters for BRAM:** NDSAR (`CSI ... z`) sets an
attribute over a RECTANGLE, and NDSREC/NDRREC save and restore rectangles - so
the wire protocol is region-oriented while the storage is per-cell. Store per
cell and NDSAR is a fill loop; try to store per region to save BRAM and you
fight every other sequence.

Reverse and underline are what the ND full-screen tools lean on. **Which
attributes SINTRAN actually uses is not measured.**

`char_ram.v` carries a 16-bit cell (8 character + 8 attribute).

## Traps, collected

1. **80x25, not 80x24.**
2. The `_` terminator is outside the ANSI final range - tell the CSI state
   machine, or it never terminates.
3. Shifted = base+1 across the whole key table.
4. Arrows are C0 bytes, not escape sequences.
5. HOME is the only key whose code changes between modes (0x1D vs 0x10).
6. **Two mapper classes that must not be conflated:**
   `Terminal\Input\KeyboardMapper.cs` holds `TDV2200KeyboardMapper`, keyed by
   **VK code** - the one the factory builds;
   `Emulators\TDV\TDVKeyboardMapper.cs` is keyed by key **name**.
7. **No VT100 fallback, deliberately.** A key with no TDV equivalent returns
   null and sends nothing rather than degrading to a VT100 sequence. Add a
   fallback and you send bytes a real TDV never sent.
8. **Escape sequences ARRIVE SPLIT ACROSS READS.** Not theoretical -
   RetroTerm's `InputParser.cs` is a state machine with a 100 ms timeout for
   exactly this reason. Over a UART the same happens, with ESC in one
   byte-time and `[` in the next. **Never write a matcher that needs the whole
   sequence in one buffer.** (A hardware state machine gets this right for
   free - but this is why it must stay a state machine.)
9. If any of this is ever turned into C or C# tables: `"\x1ba"` is ONE
   character, not ESC followed by `a` - the hex escape is greedy and takes as
   many hex digits as it can. Verilog is safe; a generator script is not.

## Reading order in the RetroTerm source

1. `Terminal\Emulators\TDV\TDV2200KeyRegistry.cs` - the key table, START HERE
2. `Terminal\Emulators\TDV\TDVEmulatorBase.cs` - ND finals, private modes
3. `Terminal\Input\KeyboardMapper.cs` - the VK-keyed mapper the factory builds
4. `Terminal\Buffer\CharacterAttributes.cs` - the attribute bits
5. `Configuration\EmulatorFactory.cs` - geometry per terminal type (line ~200)
6. `Terminal\Parsing\EscapeSequenceParser.cs` - the split-across-reads machine
7. `Protocols.TelnetServer\Parsing\InputParser.cs` - a smaller worked example

**Not** `TerminalEmulatorBase.cs` - it is the enormous ECMA-48 core, and it is
not the TDV story.
