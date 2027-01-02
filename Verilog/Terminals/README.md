# Terminals - the ND-120's console on a screen and a keyboard

**Full path:** `Verilog/Terminals/`

Every ND-120 FPGA target so far puts the OPCOM/SINTRAN console on a UART and
you attach a PC terminal program to the other end. Two of the new targets -
**MiSTer** (`fpga/mister/`) and **MEGA65** (`fpga/mega65/`) - are whole
machines with their own HDMI/VGA output and their own keyboard. What is
missing is the piece in between: a terminal. That is what lives here.

**First test rig: the Nexys 4 DDR**, not MiSTer or MEGA65 - it is the only
board that today has a booting SINTRAN, a VGA connector AND a USB keyboard
host all at once, so the terminal was the only new thing in the build.

**That work is DONE.** The screen-and-keyboard console is built and running
on the Nexys, the MiSTer and the MEGA65. This README is the current state.

This folder is **board-independent RTL**. It knows nothing about MiSTer,
MEGA65, Tang or Nexys. Each board supplies the two ends - a source of key
events and a video sink - and the board folder owns that wiring.

## Module list

| File | What it is | Used by |
|---|---|---|
| `rtl/terminal_top.v` | the whole terminal: bytes in, pixels out. Selects VT100 vs TDV2200 at compile time - see below | every board |
| `rtl/terminal_ctrl.v` | **VT100** (type 6): ESC/CSI parser, CUP/ED/EL, SGR, DECSTBM, charsets | every board (via `-DND120_TERMINAL_VT100`) |
| `rtl/terminal_ctrl_tdv.v` | **TDV2200** (type 93, DEFAULT): TDV-native C0 table, DLE binary cursor addressing, generic mode/DCS swallow | every board (default, no define) |
| `rtl/text_screen.v` | the pixel pipeline: RAM -> font -> pixel, attributes | every board |
| `rtl/char_ram.v` | cells (80x24 VT100 / 80x25 TDV2200), 8 bits character + 8 bits attribute | every board |
| `rtl/byte_fifo.v` | 16-byte slack in front of the controller (region scroll > 1 byte time) | every board |
| `rtl/vga_timing.v` | parameterised sync generator, 800x600@60 default | every board |
| `rtl/font_rom.v` | 8x16 glyphs from `font/font8x16.hex`: four 128-glyph pages - US, Norwegian, DEC Special Graphics (VT100 build), TDV2200 character set 2 (TDV build - both `ESC 6` Box and SS2/`ESC N`, what PED draws frames with) | every board |
| `rtl/cdc_byte.v` | one-byte clock crossing, full valid/ready handshake | every board |
| `rtl/term_banner.v` | power-on self-test message sender | every board |
| `rtl/term_banner_rom.v` | the message itself - **GENERATED**, see below | every board |
| `rtl/ps2_decoder.v` | scancode -> byte, VT100 marker scheme: modifiers, caps, ctrl; arrows/HOME emit sequence markers | Nexys **and** MiSTer |
| `rtl/ps2_decoder_tdv.v` | scancode -> byte for the TDV 2200/9 S with its 4580 keyboard: modifiers, caps, ctrl, Alt; special keys follow the Extended Control Mode setting (see below) | every board (TDV build) |
| `rtl/key_vt100.v` | expands VT100 markers to `ESC [ x` toward the UART, with the FIFO that makes 3-5 bytes per keypress survive | Nexys/MiSTer (via `-DND120_TERMINAL_VT100`) |
| `rtl/key_tdv2200.v` | expands TDV2200 markers to `ESC [ nn _` (shift = n+1), and F5/F6's `000`/`00`, toward the UART | every board (TDV build) |
| `rtl/ps2_ascii_table.v` | the VT100 scancode lookup tables | Nexys and MiSTer |
| `rtl/ps2_ascii_table_tdv.v` | the TDV2200 scancode tables: typewriter keys, and every special key's bytes in both Extended Control modes, measured on the real 9 S | every board (TDV build) |
| `rtl/ps2_keyboard.v` | PS/2 **serial** front end (11-bit framing, prefixes) + VT100 decoder | Nexys only, via `-DND120_TERMINAL_VT100` |
| `rtl/ps2_keyboard_tdv.v` | same framing, TDV2200 decoder | Nexys only, default |
| `rtl/console_uart_rx.v` / `_tx.v` | the machine seam, 7/8 bits + optional parity | Nexys only |
| `rtl/term_panel_1834.v` | the picture of the ND operator panel with the LCD (PCB 1834), drawn below the console text | Nexys 4 DDR, build option `panel1834` |

![The operator panel as drawn under the console text: the green LCD window with two lines of 40 characters on the left, the print of the panel front around it, the key legends to the right, with LOCAL, LISTEN OFF and RUNNING bright](docs/panel-1834.png)

The picture is drawn by `rtl/term_panel_1834.v` in the simulator, in the Nexys 4 DDR's colours and
enlarged two times. The LCD holds a sample of the panel program's statistics
picture. The chequered cell at the end of line 2 is a character code the console
font does not have, put there to show how such a code is drawn.
`make picture-panel-1834` in `sim/` makes it again. What is real in it and what is not
is in the header of `rtl/term_panel_1834.v`; the keys and the build option are in
`fpga/nexys4ddr/README.md`.

**VT100 and TDV2200 are two genuinely separate module pairs, never both
elaborated in the same build** - selected by `` `ifdef ND120_TERMINAL_VT100 ``
in `terminal_top.v` and each board's top level (Nexys: `-VT100Terminal`
build flag). Default is TDV2200 (type 93): PED and LED are
built for the Tandberg keyboard's own key set, not VT100 CSI input - see
`docs/SPEC-tdv2200.md`. The MiSTer runs TDV2200 too: its TDV keyboard path
(`ps2_decoder_tdv` + `key_tdv2200`) is wired, and
`fpga/mister/rtl/nd120_console_mister.v` warns not to re-add the VT100 define.

The keyboard is split in two on purpose. MiSTer's `hps_io` delivers scancodes
that Linux has already framed, and the MEGA65 has a matrix behind a CPLD -
neither has a serial line to decode. Keeping the part with the actual logic in
it (`ps2_decoder.v`) separate from the framing means a keyboard bug found on
one board is fixed on all of them.

**A pixel clock too fast for the character logic.** The byte buffer, the
controller and the controller's side of the character memory do the work of a
terminal, not of a video signal: they need to keep up with the serial line, not
with the pixels. On a board whose pixel clock is faster than that logic can
follow (the Nexys 4 DDR's 139.7 MHz mode), `terminal_top`'s input
`char_half_rate` makes those three step on every second pixel clock, and the
board gives the paths inside them two clock periods in its timing rules. The
drawing of pixels is not touched. The board must raise the input before it
switches to the fast clock and lower it after it has left it. Every other
board ties it low. `make test-terminal-half-rate` in `sim/` runs two whole
terminals, one at each rate, through every case of the TDV test sets and
compares them.

`term_banner_rom.v` is generated by `font/make_banner.py`. Edit the text there
and re-run it; do not edit the ROM. The generator exists so that the message
and its length can never disagree - and in fact no length constant survives at
all, because the ROM returns 0x00 past the end and the sender stops there.


## TDV 2200 keyboard and the Extended Control Mode setting

The TDV build sends what the real **TDV 2200/9 S with its 4580 keyboard**
sends. Every special key's bytes come from RetroCore
`Nuget/_shared/docs/tdv2200-9s-hardware-facts.md` ("Every key's host bytes,
both modes"), measured on the real firmware with each key's own ROM code.

### The setting

**Extended Control Mode** is the terminal's own set-up switch (Function
Switches page). Here it is a board setting, **On by default**: Off is TDV 2115 compatibility, and PED/LED at type 93
need On. (The real terminal leaves the factory with it Off.)

| | Off | On (default) |
|---|---|---|
| Special keys | one byte: STRYK `04`, ANGRE `15`, F1 `1E` ... (some send nothing) | `ESC [ nn _`, Shift `nn+1` |
| `ESC [` from the host | NOT a sequence start: stored as one cell (character 02, attribute 40) and the rest printed, as the real 9 S does | CSI sequences work |
| Other `ESC x` from the host | `ESC` + A-L, 1-9, c, H, O: the ESC is dropped and the letter printed; `ESC ^` / `ESC \` / `ESC #` stored as one cell | as before |

One bit drives both the keyboard and the screen. Where to set it:

| Board | Setting | Help |
|---|---|---|
| Nexys 4 DDR | slide switch `sw[8]`, inverted: down = On, up = Off | `fpga/nexys4ddr/README.md`, switch table |
| MiSTer | OSD item "TDV Extended Control" On / Off (`status[10]`, 0 = On) | the OSD itself |
| MEGA65 | build parameter `EXT_CTRL` of `nd120_console_mega65` (1 = On, the default) - no menu item yet | this README |

**Note for SINTRAN's PED/LED at terminal type 93:** they send CSI sequences
(`ESC[001;001H`, `ESC[2J`). With the setting Off the real terminal prints
those, and so does this one; that is why the default here is On. Programs
such as NOTIS-WP switch the real terminal On themselves - the host switching
it (`CSI 66 l`, `ESC Q` with Graphic Rendition SGR) is not modelled.

### PC key -> TDV key

Ctrl+Shift is Ctrl on every key. Keys that send nothing with Ctrl on the real
keyboard send nothing here.

| PC key | TDV key | Off | On (Shift = +1) |
|---|---|---|---|
| arrows, Home | arrows, Home | `1C` `0B` `08` `18` / `1D` | same |
| Backspace | E14 DEL | `7F` | `7F` |
| Delete | E14 DEL | `7F` | `7F` |
| Tab | A49 tab right (same key as Alt+T) | `09` | `ESC [ 40 _` |
| Ctrl+Tab | F47 TAB (Ctrl is not passed on) | `09` | `ESC [ 16 _` |
| Esc | G0 ESC | `1B` | `1B` |
| Enter / keypad Enter | carriage return / B54 ENTER | `0D` | `0D` |
| F1-F8 | G1-G8 P1-P8 | nothing | nothing |
| F9, F11 | G53 HJELP | nothing | `ESC [ 46 _` |
| F10, Windows key | G51 FUNK | `16` | `ESC [ 42 _` |
| F12, End | G54 SLUTT | nothing | `ESC [ 48 _` |
| Page Up / Page Down | D47 RollUp / D49 RollDown | `06` / `05` | `ESC [ 28 _` / `ESC [ 32 _` |
| Insert | D99 EKSP INNS | `07` | `ESC [ 82 _` |
| keypad 0 1 3 5 6 7 9 - . | the 4580 keypad | the digit, `2D`, `2E` | same |
| Scroll Lock | C0 LOCK | latches Shift; Shift releases it | same |

The map is the shared spec's `pc-keymap.json` (RetroCore's map plus the
Alt keys here): F1-F8 = P1-P8 (empty after
power-on), F11 = HJELP, F12 = SLUTT, Page Up = RollUp, Page Down = RollDown.
SKRIV and ANGRE are on Alt+P and Alt+A. Under LOCK the special keys with the
`ESC [ nn _` pattern send nothing, the typewriter keys their shifted
character. On the Nexys the USB bridge drops E0 from Up/Down/Left, so keypad
8, 2, 4 act as arrows on every board.

### Alt + letter: the TDV keys a PC keyboard lacks

Each sends exactly what the real key sends in the current mode. Alt on any
other key sends nothing.

| Alt+ | TDV key | Off | On |
|---|---|---|---|
| S | G47 STRYK | `04` | `ESC [ 10 _` |
| A | D48 ANGRE | `15` | `ESC [ 30 _` |
| M | G9 MERK | `0E` | `ESC [ 00 _` |
| F | G10 FELT | `02` | `ESC [ 02 _` |
| V | G11 AVSN | `01` | `ESC [ 04 _` |
| N | G12 SETN | `03` | `ESC [ 06 _` |
| O | G13 ORD | nothing | `ESC [ 08 _` |
| J | E48 JUST | `12` | `ESC [ 24 _` |
| K | G48 KOPI | `10` | `ESC [ 12 _` |
| Y | G49 FLYTT | `19` | `ESC [ 14 _` |
| P | G52 SKRIV | nothing | `ESC [ 44 _` |
| U | G51 FUNK | `16` | `ESC [ 42 _` |
| H | G53 HJELP | nothing | `ESC [ 46 _` |
| X | G54 SLUTT | nothing | `ESC [ 48 _` |
| I | D99 EKSP INNS | `07` | `ESC [ 82 _` |
| T | A49 tab right | `09` | `ESC [ 40 _` |
| R | A47 tab left | `15` | `ESC [ 38 _` |
| G | C49 field right | `17` | `ESC [ 36 _` |
| D | C47 field left | `0C` | `ESC [ 34 _` |
| E | E13 new paragraph | `08` | `ESC [ 86 _` |
| B | E47 `<< >>` | `1A` | `ESC [ 22 _` |
| C | E49 `<> ><` | `13` | `ESC [ 26 _` |
| W | F48 `(... ...)` | `11` | `ESC [ 18 _` |
| Q | F49 `/aaa aaa` | `14` | `ESC [ 20 _` |
| Z | C99 squiggle | `05` | `ESC [ 84 _` |

Not mapped: the unmarked keys and the 4580's F1-F8. LOKAL (PC Pause) sends
nothing, as the real key. Testbenches: `sim/tdv_keys_tb.v`
(`make test-tdv-keys`) checks the keys above in both modes, and
`sim/tdv_spec_keys_tb.v` (`make test-tdv-spec-keys`) checks every key case of
the shared TDV 2200/9 S spec (RetroTermWeb `spec/tdv2200/`), with
`sim/tdv_spec_host_tb.v` (`make test-tdv-spec-host`) doing the same for every
host-sequence case. `sim/tdv_spec_vectors.py` turns the spec JSON into
`sim/tdv_spec/*.vec`. `make test-tdv-measured-host` runs the same bench on
`sim/tdv_measured/tdv_measured_host.vec`: 203 more cases measured on the 9 S
firmware (set-up switches, Underline mode, double-width lines, the printer,
the privacy message), made from `sim/tdv_measured/measured.json` by
`sim/tdv_measured_vectors.py`.

## Layout

| Path | What |
|---|---|
| `rtl/` | the terminal RTL (Verilog) |
| `sim/` | testbenches, per the repo convention; every one gets registered in `Verilog/tests/run_all_tests.sh` with a strict pass pattern |
| `font/` | character-generator ROM data + the script that builds it |
| `docs/` | the spec notes |

## The VT100 build

The VT100 build (`ND120_TERMINAL_VT100`) is a plain VT100, matching SINTRAN
terminal type 6 (`@SET-TERMINAL-TYPE <n> 6`). TDV2200 is the default build (see
the module table above).

What the controller implements - the list, with the reasons, is the header of
`rtl/terminal_ctrl.v`:

- CSI: CUP/HVP, CUU/CUD/CUF/CUB, CHA, VPA, ED 0/1/2, EL 0/1/2,
  SGR (reverse, bold, underline, blink), DECSTBM scroll regions,
  DECLL lamps, modes DECSCNM / DECOM / DECAWM / DECTCEM / LNM.
- ESC: IND, NEL, RI, DECSC/DECRC, RIS, charset designation.
- The VT100 last-column flag (autowrap done right).
- Character sets: G0/G1 with **DEC Special Graphics** (`ESC ( 0` / `ESC ) 0`
  + SO/SI) - font page 2, generated by `font/make_font.py`, so line-drawn
  boxes render. Page 0 US, page 1 Norwegian NS 4551-1 (the `national` pin).
- NOT implemented, deliberately: anything needing a transmit path (DA/DSR/CPR
  reports - SINTRAN is configured, it does not probe), VT102 IL/DL/ICH/DCH,
  132 columns, double-size lines. Unknown sequences are swallowed, never
  printed.

Scrolling: full-screen scroll is still the `top_row` ring; a DECSTBM region
scroll is a real row copy through the character RAM's second port (~96 us
worst case at 40 MHz), which is why `byte_fifo.v` now sits in front of the
controller - one 115200 byte time is only 87 us and the UART does not wait.

**Keyboard: the full DEC key set.** Every special key leaves
`ps2_ascii_table.v` as a sequence marker (bit 7 flag, 2 family bits, 5
payload bits) and `key_vt100.v` expands it on the way to the console UART:
arrows `ESC[A-D`; Home/Insert/Delete/End/PgUp/PgDn as the DEC editing six
`ESC[1~..6~` (Home=FIND, End=SELECT - `ESC[H` was xterm's Home, not DEC's,
and is gone); F1-F4 as DEC PF1-PF4 `ESC O P/Q/R/S`; F5-F12 as the VT220
codes `ESC[15~..24~`. Modifiers per the standard: Shift/Ctrl on a special
key send the base sequence (no modifier encoding existed in this era), Alt
sends nothing. Sequences up to five bytes ride a 16-deep FIFO. Full
analysis + the VTM-side evidence: [docs/SPEC-vt100-keys.md](docs/SPEC-vt100-keys.md).
Wired on the Nexys top; MiSTer build 1 has no UART, its local-echo path
drops the markers harmlessly (noted in `nd120_console_mister.v`).

**The scancode table is verified against the standard, not against fingers.**
Every set-2 code in `ps2_ascii_table.v` was cross-checked against
two independent published references - the OSDev wiki set-2 table and Vetra
Systems' translation table - and both agree with every entry, F7=0x83
included. Scan code set 2 is a fixed standard, so the codes are settled by
documentation. What still needs checking on real hardware:
that the Nexys USB-HID bridge behaves as the standard says, and the
**Norwegian layout positions**, which come from RetroTerm's KBD-ND-246 grid
rather than from any scancode standard - parentheses, colon, comma, full
stop and slash are the ones SINTRAN needs first.

## The seam

The ND-120 console UART is `IO_UART_42` inside the board;
`ND120_TOP.v:890` brings `.TXD(uartTx)` out, and boards wire that to
`cpu_txd` / `RXD`. The terminal attaches with two byte FIFOs:

- **TX:** ideally tap the console byte *before* serialization, so baud and
  framing never reach the screen. Note the framing is **not a constant**: the
  console chip is a programmable `SC2661_UART` (`IO_UART_42.v:179`) and this
  repo's own `console.ps1:17` says the OPCOM console is "7E1 in some
  configurations", board checks 8N1. The "7E2" in the MEGA65 plan is not
  confirmed anywhere. On the Nexys we instead deserialize `cpu_txd`,
  which needs no shared-RTL change and proves the real framing.
- **RX:** keyboard bytes are injected as if they had been received.

Identical on every board. Only the ends differ:

| | Nexys 4 DDR (Artix-7) | MiSTer (Cyclone V) | MEGA65 (Artix-7) |
|---|---|---|---|
| Keys in | onboard USB host hands the FPGA plain **PS/2** on F4/B2 - a ~50-line receiver, no USB stack | `hps_io` gives `ps2_key[10:0]` - USB keyboard handled by Linux | vendored mega65-core keyboard files (LGPLv3, own directory) |
| Video out | 12-bit VGA connector straight off the pins, 40 MHz pixel clock free from the existing MMCM | `CLK_VIDEO` + `CE_PIXEL` + `VGA_*` into the framework `video_mixer`; HDMI free | VGA timing straight to the board's VDAC |
| Console switch | build define `ND120_CONSOLE_VGA`; the serial console stays live in parallel | an OSD status bit picks screen vs framework UART | build-time or a config switch |

## Where the specification comes from

**RetroTerm** (its own repository) is an MIT-licensed terminal
emulator and it already implements VT100, VT52, ECMA-48, TDV and Tektronix.
That makes it a clean, unrestricted specification source - unlike PDP2011's
VT100, whose files are non-commercial-only and cannot be touched. Paths:

- `src/RetroTerm.Core/Terminal/Emulators/` - `TerminalEmulatorBase.cs` (360 KB,
  the real behaviour), `VT100Emulator.cs`, `Vt52Emulator.cs`,
  `Ecma48Emulator.cs`, `TDV/`, `Tektronix/`
- `spec/TDV2200/Term and keyboard info/TDV-Keys.md` - implementation guide
  (control sequences, screen model, the TDV-specific keys)
- `spec/TDV2200/OCR/*.md` - the OCR'ed Tandberg/ND manuals. **These are the
  primary source**; TDV-Keys.md is a derived guide that hedges in places
  ("firmware-specific", "may vary"), so anything load-bearing gets checked
  against the manual.
- `spec/TDV2200/DOC TDV2200/` - keyboard documentation + a ROM disassembly
- `spec/TDV2200/Export2215Code/` - Ghidra export of TDV2215 firmware
