//============================================================================
//! Terminal control - TDV2200 (terminal type 93, Tandberg TDV-2200/9S
//! ND-NOTIS)
//!
//! Part of the board-independent terminal core (Verilog/Terminals/).
//! Sibling of terminal_ctrl.v (VT100, type 6) - same engine (clear/scroll/
//! copy/apply state machines, cursor-move arithmetic, address functions are
//! IDENTICAL, terminal-type-agnostic screen mechanics), different PARSER:
//! a TDV does not speak ECMA-48 C0 meanings or DEC CSI cursor letters for
//! input, and neither does SINTRAN when it thinks it is talking to one.
//!
//! GROUND TRUTH (see ps2_ascii_table_tdv.v's header for the full source
//! list) and the REAL CAPTURED PED-at-type-93 startup this parser is built
//! to survive byte-exact (Verilog/Terminals/docs/SPEC-tdv2200.md has the
//! full account):
//!   ESC Q                          exit/enable EC switch - swallowed
//!   ESC[30;7;80l  ESC[62;62h       mode set/reset, UNMARKED (no '?'),
//!                                  function unknown - swallowed generically
//!   ESC P L10 ESC\  (x4)           DCS soft-key programming - SKIPPED AS A
//!                                  UNIT, never rendered (matches RetroTerm's
//!                                  own TDV2200Emulator, which does not
//!                                  implement DCS soft-key programming either)
//!   ESC[001;001H                   CUP, ZERO-PADDED parameters
//!   ESC[2J                         ED, standard
//!
//! C0 CONTROL CODES have TDV-native meanings, not ASCII/ECMA-48 ones - this
//! is the single biggest difference from terminal_ctrl.v. Cursor movement is
//! C0 bytes (BS=left, VT=down, CAN=right, FS=up, GS=home), NOT escape
//! sequences - confirmed on real hardware (FINDINGS-2026-08-20.md: SENDKEY
//! HOME transmitted GS 0x1D, cursor landed on the PED: line, "exactly the
//! documented behaviour").
//!
//! DLE (0x10) starts 2-byte BINARY cursor addressing: row byte masked to 5
//! bits (0-24), column byte masked to 7 bits (0-79) - 7, not 5: 5 bits
//! cannot address column 79, and the RetroTerm source code comment disputes
//! the 5-bit claim some docs make on exactly this basis. The same masking
//! is tolerant of BOTH a raw 0-based encoding and SINTRAN's 0x7F+n 1-based
//! biased encoding - masking off the low 5/7 bits collapses both cases to
//! the same result, so no mode flag is needed to pick which one arrived.
//!
//! CHARACTER SETS: "ESC <digit>" (NDSS1-9, e.g. "ESC 6" for Box) - a bare
//! TWO-byte designation, NOT VT100's three-byte "ESC ( <final>". Only NDSS6
//! (Box, font page 3 - see font/make_font.py) actually renders differently;
//! every other digit falls back to plain ASCII (page 0), same conservative
//! choice terminal_ctrl.v makes for any VT100 charset it does not implement.
//! Found missing and fixed 31-AUG-2026 against a live SCONF capture: cell
//! 0x60 printed as a literal backtick instead of a top-left corner, because
//! this parser only recognised VT100's ESC( form, which a TDV never sends.
//!
//! DEFERRED, NOT IMPLEMENTED (no evidence PED/LED use them; add only if a
//! live capture shows otherwise): ND private rectangle ops (z { } u v ~ | p
//! q s t), Tektronix/ND graphics, DCS soft-key/PUSH-key PROGRAMMING (only
//! skip-and-discard is implemented), 132-column mode (no TDV terminal type
//! supports it), NDSS1-5/7-9 (Graphics I/II, Math, Greek, Diacritics, NIX,
//! T, ND private) and the ISO 646 national-variant switch (ESC %).
//!
//! CELL LAYOUT, clock domain, blink: identical to terminal_ctrl.v - see
//! that file's header.
//!
//! Written 31-AUG-2026.
//============================================================================

`default_nettype none

module terminal_ctrl_tdv #(
    parameter integer COLS     = 80,
    //! 80x25 is TDV2200 geometry - one more row than VT100's 80x24, the
    //! 25th row PED's status line uses (confirmed: FINDINGS-2026-08-20.md,
    //! "PED as a TDV gets one more text line... Line: 1-21... 25th row").
    parameter integer ROWS     = 25,
    parameter integer AWIDTH   = 11,
    //! Not used any more: HT goes to the 9 S tab table (s_tabs; see the
    //! 0x09 case). Kept so an instantiation that passes it still elaborates.
    parameter integer TAB_STOP = 8,
    //! The blink divider of the real board (RetroCore TdvDisplay.cs, from the
    //! U89 divider): a period of 20 frames, the blink phase high for 8 of
    //! them, from frame 8 to frame 15. 2.5 Hz at 50 Hz.
    parameter integer BLINK_PERIOD     = 20,
    parameter integer BLINK_HIGH_FROM  = 8,
    parameter integer BLINK_HIGH_COUNT = 8,
    //! 1 = the TD720 graphics board is fitted (RAM 5953 = 'G' on the 9 S,
    //! read at start-up from 0121 with HL = 000B). Then US (1F) hands the
    //! host line to the graphics board until CAN (U93 26FA, U32 97A9); the
    //! bytes go out on gfx_*. 0 = no graphics board, as on every ND-120
    //! board: US does nothing (26FA returns when 5953 is not 'G'). The spec
    //! (RetroTermWeb spec/tdv2200) was measured on a 9 S WITH the board.
    parameter integer GFX_BOARD = 0
) (
    input wire clk,  //! pixel clock (from nd120_console_mega65.clk and others)
    input wire rst_n,  //! async reset, active low (from nd120_console_mega65.rst_n and others)
    //! Clock enable: every register in this module moves only on a clock
    //! where ce is high. High all the time on most boards; a board whose
    //! pixel clock is too fast for this logic gives it every second clock
    //! (terminal_top, char_half_rate).
    input wire ce,

    input  wire       byte_valid,
    input  wire [7:0] byte_data,
    output wire       ready,

    //! The set-up switch Extended Control Mode (Function Switches page):
    //! 0 = Off, the factory setting; 1 = On. A board setting, the same one
    //! the keyboard decoder gets (ps2_decoder_tdv.ext_ctrl). With it Off the
    //! real 9 S does NOT take ESC [ as the start of a sequence: it stores
    //! ESC [ as one cell and prints the rest (MEASURED, RetroCore
    //! tdv2200-9s-hardware-facts.md "Control codes from the host",
    //! 2026-12-06). With it On, CSI sequences work.
    //! This input is the switch AS SET UP: at reset, and whenever the
    //! input changes (the operator set the terminal up again), it sets the
    //! run-time flag (9 S RAM 5F22, ext_ctrl_now) and Graphic Rendition
    //! (5F24: On = SGR, Off = Attr., the pair the spec's states B and A
    //! use). The host then changes both at run time: ESC Q turns Extended
    //! Control on (U93 26D2), CSI 66 l / h turn it off / on and CSI 62 h / l
    //! step / clear Graphic Rendition (U93 3AC3, table U32 91BA).
    input  wire       ext_ctrl,
    //! Extended Control Mode as it is NOW (9 S RAM 5F22). The keyboard
    //! decoder must get this, not the set-up switch: the 9 S keyboard path
    //! reads the same 5F22 (facts file: codes 80h and up go to U32 8000
    //! with it On, to U93 3CC2 with it Off).
    output wire       ext_ctrl_now,
    //! The set-up Nationality (9 S RAM 5F36), as the board has it: 0 = US,
    //! 1 = Norwegian. At reset (and when the input changes) it is copied
    //! into the national set in use (RAM 5821, U93 21AF): Norwegian is
    //! column 0 of the national table, US column 4. GUESS, NOT VALIDATED
    //! that 4 is the US set: it is the column whose U63 block-1 glyphs draw
    //! as plain ASCII (checked by drawing them; only '#' and '|' differ in
    //! shape); no table naming the columns was read (BUGS.md T1.13). CSI n U
    //! changes the set at run time (dispatch_csi "U").
    input  wire       national,

    //! Bytes the terminal sends to the host (U32 842A): the CSI 6 n cursor
    //! report. One byte is offered at a time and held until reply_ready.
    //! The terminal takes no more host bytes until the reply is out, as the
    //! 9 S waits in 843D. The board puts them on the same line the keyboard
    //! sends on.
    output wire       reply_valid,
    output wire [7:0] reply_data,
    input  wire       reply_ready,
    //! The printer port (9 S printer MC6850 at ports 18/19, U93 0D4E):
    //! CSI i copies the screen to it, CSI 5 i passes host bytes to it until
    //! CSI 4 i. Held until prn_ready; the 9 S waits for its printer queue in
    //! U32 99C4 with no time-out, so a printer that never takes a byte stops
    //! the terminal. A board with no printer ties prn_ready high: the bytes
    //! go nowhere, as on a 9 S strapped for "no printer connected".
    output wire       prn_valid,
    output wire [7:0] prn_data,
    input  wire       prn_ready,
    //! The graphics board port (OUT 80, U32 96E2; GFX_BOARD = 1 only).
    output wire       gfx_valid,
    output wire [7:0] gfx_data,
    input  wire       gfx_ready,
    //! One clock per press of the keyboard's CLEAR with Ctrl (key F54,
    //! keyboard code FB, spec keys.json). The privacy message (ESC ^ ...
    //! ESC \) holds the host text until it comes (U93 293E-2946).
    input  wire       privacy_clear,

    output reg               ram_we,
    output reg  [AWIDTH-1:0] ram_waddr,
    output reg  [      15:0] ram_wdata,
    output wire [AWIDTH-1:0] ram_raddr2,
    input  wire [      15:0] ram_rdata2,

    output reg  [7:0] top_row,  //! which stored row is displayed at the top (to text_screen.top_row)
    output reg  [7:0] cursor_col,
    output reg  [7:0] cursor_row,  //! cursor position in SCREEN coordinates (to text_screen.cursor_row)
    output wire       cursor_enable,  //! draw the cursor at all (to text_screen.cursor_enable)
    output reg        rev_screen,
    output wire       blink_on,

    input  wire frame_end,  //! one pulse per frame, un-delayed (for blink) (from text_screen.frame_end)
    output reg  bell,  //! one pix_clk per BEL received (to terminal_top.bell)
    output reg  [3:0] leds,  //! the keyboard lamps L1-L4: ENQ, ACK, NAK set, SYN clears (to terminal_top.leds)

    //! Debug tap: a STICKY latch set the first time ESC 6 is ever received
    //! and never cleared by anything but rst_n - answers "has the host
    //! ever sent ESC 6 at all". ESC 6 itself changes nothing on screen
    //! (see the ESC digit case).
    output reg  dbg_saw_esc6
);

  //! An erased cell: character 00, attribute 00 - what the real 9 S stores
  //! (spec host-sequences.json clearedScreen, measured on its firmware).
  //! Glyph 00 of the U63 character ROM is blank (font/font_tdv_u63.hex).
  //! It was a space (20) until 07-DEC-2026.
  localparam [15:0] BLANK_CELL = {8'h00, 8'h00};

  //--------------------------------------------------------------------------
  // Engine states - identical shape to terminal_ctrl.v (terminal-type-
  // agnostic screen mechanics).
  //--------------------------------------------------------------------------
  localparam [4:0] ST_RUN     = 5'd0;
  localparam [4:0] ST_CLEAR   = 5'd1;
  localparam [4:0] ST_COPY_RD = 5'd2;
  localparam [4:0] ST_COPY_WR = 5'd3;
  localparam [4:0] ST_APPLY   = 5'd4;
  //! The cell mover for the CSI editing functions @ P L M (insert/delete
  //! characters and lines): read one cell, then write it to its new place.
  //! When the move is done the cells left behind are erased (ST_CLEAR).
  localparam [4:0] ST_MV_RD   = 5'd5;
  localparam [4:0] ST_MV_WR   = 5'd6;
  //! Bytes out (reply, printer, graphics board), from s_oq. See ST_OUTQ.
  localparam [4:0] ST_OUTQ    = 5'd7;
  //! The line-width check after a move (U32 959F), see ST_CHK.
  localparam [4:0] ST_CHK     = 5'd8;
  //! ESC # 6: the cursor line made double width (U93 27FE), see ST_DW.
  localparam [4:0] ST_DW      = 5'd9;
  //! ESC ^: row 25 saved and erased for the privacy message (U93 2746).
  localparam [4:0] ST_PVS     = 5'd10;
  //! ESC \ after the message: waiting for Ctrl+CLEAR (U93 293E).
  localparam [4:0] ST_PVW     = 5'd11;
  //! Row 25 put back after the privacy message (U93 2949).
  localparam [4:0] ST_PVR     = 5'd12;
  //! CSI i: the screen copied to the printer (U32 9923), see ST_PS.
  localparam [4:0] ST_PS      = 5'd13;
  //! A character written while the attribute latch keeps (s_lat_keep): the
  //! cell is read, then written with its own low six attribute bits.
  localparam [4:0] ST_KEEP    = 5'd14;
  //! One row's attribute low bits set to the latch attribute, bits 7-6 and
  //! the characters kept (9 S 014E, U93 140E).
  localparam [4:0] ST_AFILL   = 5'd15;
  //! CSI X with Graphic Rendition SGR (U93 3652), see ST_ECH.
  localparam [4:0] ST_ECH     = 5'd16;
  //! ESC # 5: the cursor line made normal width again (U93 27AF).
  localparam [4:0] ST_DW5     = 5'd17;

  reg [4:0] s_state;

  //--------------------------------------------------------------------------
  // Parser states. P_DLE1/P_DLE2 (binary cursor addressing) and P_DCS/
  // P_DCS_ESC (skip a soft-key programming block) are new; P_ESC/P_ESCINT/
  // P_CSI carry the same shape as terminal_ctrl.v, dispatching different
  // finals.
  //--------------------------------------------------------------------------
  localparam [3:0] P_GROUND  = 4'd0;
  localparam [3:0] P_ESC     = 4'd1;
  localparam [3:0] P_ESCINT  = 4'd2;
  localparam [3:0] P_CSI     = 4'd3;
  localparam [3:0] P_DLE1    = 4'd4;  //! DLE seen, awaiting the row byte
  localparam [3:0] P_DLE2    = 4'd5;  //! row byte seen, awaiting the column byte
  localparam [3:0] P_DCS     = 4'd6;  //! inside ESC P ... - discard until ESC \
  localparam [3:0] P_DCS_ESC = 4'd7;  //! saw ESC while skipping a DCS block
  //! ESC N, ESC O or ESC A .. ESC L seen: the 9 S reads the NEXT byte at
  //! once, whatever it is - a C0 byte too (U93 28C0, 28D1, 2996 call 21F1
  //! for it) - so it is taken raw here, like the DLE bytes.
  localparam [3:0] P_TAKE    = 4'd8;
  //! SO with Graphic Rendition Attr. (U93 25C2): every byte from 20 up
  //! makes an attribute mark (U93 25F2) until SI or another C0 byte.
  localparam [3:0] P_SO      = 4'd9;
  //! ESC with Extended Control Off (U93 26D9): the next byte is read raw.
  localparam [3:0] P_ESCOFF  = 4'd10;
  //! ESC # with Graphic Rendition SGR (U93 279A): the next byte, raw.
  localparam [3:0] P_HASH    = 4'd11;
  //! Inside the privacy message (U93 28F5), and after an ESC in it (2936).
  localparam [3:0] P_PRIV    = 4'd12;
  localparam [3:0] P_PRIV_ESC = 4'd13;
  //! CSI 5 i: host bytes to the printer until CSI 4 i (U93 3BC6).
  localparam [3:0] P_PRN     = 4'd14;
  //! US with the graphics board: every byte to the board until CAN
  //! (U32 97A9).
  localparam [3:0] P_GFX     = 4'd15;

  reg [3:0] p_state;

  //! The byte the parser acts on (outside the raw-byte states). A byte of
  //! 80h or more has bit 7 dropped (9 S U93 2333, the 7-bit value to 5814)
  //! and what happens next depends on Graphic Rendition (s_gr): with SGR it
  //! is handled as that 7-bit byte - 9B is ESC, 8E is SO, C1 is "A", 7F is
  //! dropped (2333-236D); with Attr. a value of 20-7E is an attribute mark
  //! (25F2) and one below 20 is handled as that C0 byte. See P_GROUND.
  //! Set with a blocking assignment at the top of the main sequencer, from
  //! byte_data in the same clock (combinational, no register), so it reads
  //! byte_data at exactly the moment the sequencer always has.
  reg  [7:0] s_b;
  reg [7:0] s_par  [0:3];
  reg [2:0] s_npar;
  reg       s_priv;
  reg       s_ign;
  reg [7:0] s_escint;
  reg [6:0] s_dle_row;  //! latched between P_DLE1 and P_DLE2 (bit 7 dropped, 9 S U93)
  //! A CSI parameter went over 255: the 9 S drops the whole sequence when
  //! the final arrives (9 S U93 28A6; parameters are one byte each).
  reg       s_ovf;

  //--------------------------------------------------------------------------
  // Terminal modes and rendition state - the subset TDV mode actually uses.
  // No DECOM/DECAWM/DECSTBM/LNM: not confirmed in any TDV capture, and an
  // unimplemented mode already swallows safely (see dispatch_csi).
  //--------------------------------------------------------------------------
  reg s_cursor_vis;

  //! The attribute the next character is stored with: the low four bits of
  //! the 9 S attribute byte, the U55 code (1 inverse, 2 low intensity,
  //! 4 underline, 8 blink, E double width, F invisible - spec README). SGR
  //! sets it (see AP_SGR). It was four VT100-style flag bits until
  //! 07-DEC-2026.
  reg [3:0] s_attr;
  //! 9 S RAM 581C: the attribute the last CSI m gave (10 after CSI 50 m). On
  //! a double-width line the latch holds 0E and this keeps the SGR value; it
  //! goes back into the latch when the cursor leaves the line (U32 95B2).
  reg [4:0] s_attr_sv;
  //! CSI m: the attribute being built from the parameters (register C, 3B42).
  reg [3:0] s_sgr_c;
  //! ESC A .. ESC L (9 S U93 2996): the NEXT byte, any byte, is stored as
  //! ONE cell with code = byte - 20h + 00/40/80/C0 (A,E,I / B,F,J / C,G,K /
  //! D,H,L; the table at 29A8) and attribute bits 7-6 = 1 (A-D), 2 (E-H) or
  //! 3 (I-L) through 0181, set back to 0 after it. Spec B-esc-41..4C (ESC A
  //! a = 41/40, ESC D a = 01/40) and B-tab-esc-h (ESC H CR = AD/80).
  reg       s_lset_armed;
  reg [1:0] s_lset_code;  //! the offset's bits 7:6 (00 = A, 01 = B, 10 = C, 11 = D ...)
  reg [1:0] s_lset_attr;  //! the attribute's bits 7:6 (01 = 40, 10 = 80, 11 = C0)
  reg s_shift;    //! SO/SI: 0 = G0 active, 1 = G1 active

  //! SS2 (ESC N) - single-shift the NEXT character only through the
  //! TDV2200's CHARACTER SET 2 (code bit 7, U63's upper half, frame lines
  //! at E0..EA). ESC 6 does NOT reach this set - measured on the real 9 S
  //! firmware (B-esc-36). This is the mechanism PED's
  //! box-drawing (frame/fullbar in PLANC-SCREEN-H, per NDInsight's
  //! VTM-TERMINAL-INTERFACES.md) actually uses: RetroTerm's own
  //! TDVEmulatorBase.cs hardwires G2 to set 2 PERMANENTLY (no designation
  //! escape at all - see _g2CharacterSet's initializer), so ESC N + a data
  //! byte is the box-drawing character right there, not a delayed G0 mode
  //! change. Confirmed against a live capture 01-SEP-2026: PED repeats
  //! `ESC N <char>` once per graphics cell (e.g. the position ruler), never
  //! a lasting SO. One-shot: cleared the instant put_char consumes it.
  //!
  //! Set 2 is NOT the VT100 DEC Special Graphics alphabet. Measured on the
  //! Nexys 01-SEP-2026: with SS2 pointed at the DEC page, PED's frames came
  //! out as DIAMONDS, because in set 2 code 0x60 is the horizontal line
  //! (DEC: diamond) and the corners/tees sit at 0x61-0x6A. Page 3 carries
  //! the real TDV2200 character ROM as dumped in RetroCore's FontTDV2200.cs
  //! (font/tdv2200_set2_from_retrocore.py).
  reg s_ss2_armed;
  //! ESC O (9 S U93 28D1): the next byte 20 is stored as 20; 30-4F as
  //! byte + 50 (80-9F); 50-6F as byte - 50 (00-1F) when Graphic Rendition is
  //! not 0 (5F24; the core models SGR, 2); every other byte is dropped.
  //! Spec B-esc-4F: ESC O a = 11/00.
  reg s_ss3_armed;

  //--------------------------------------------------------------------------
  // Run-time terminal state that the 9 S keeps in RAM and the host can change
  //--------------------------------------------------------------------------

  //! Extended Control Mode now (9 S RAM 5F22): 0 Off, 1 On.
  reg       s_ext;
  //! Graphic Rendition (9 S RAM 5F24): 0 Attr., 1 Underline (see s_u_so),
  //! 2 SGR. The host reaches Underline with one CSI 62 h from Attr.
  reg [1:0] s_gr;
  //! The national set in use (9 S RAM 5821), the column of the national
  //! tables: 0 Norwegian ... 4 US (see the `national` port). CSI n U
  //! changes it (dispatch_csi).
  reg [3:0] s_nat;
  //! THE SET-UP SWITCHES the host can change with CSI n h / CSI n l (9 S U93
  //! 3AC3 / 3B30, table U32 91BA: number, byte in 5F00-5F36, how many
  //! choices). h steps the byte up by one unless it is at its last choice,
  //! l sets it to 0. On the 9 S they start from the set-up store; the core
  //! has no set-up store and starts them as the spec's machine had them
  //! (MEASURED, sim/tdv_measured M-B-boot: every one 0, Underline
  //! representation 2). Only the switches something in the core reads are
  //! kept here:
  //!    7  5F2E  Vertical Editing: CSI L / M work on the lines ABOVE the cursor
  //!   31  5F1F  Begin of Line Wrap: BS in column 1 goes to the end of the line above
  //!   32  5F21  Carriage Return: CR also does LF
  //!   36  5F23  End of Line Wrap: a character in column 80 moves to the next line
  //!   47  5F29  Roll / Page: with Page nothing rolls the screen up from row 25
  //!   56  5F2C  Underline representation (14 choices), see s_gr = 1
  //!   62  5F24  Graphic Rendition (s_gr), 66  5F22  Extended Control (s_ext)
  //!   69  5F28  Printer mode (3 choices; 2 = Log), 72  5F2F  Printer form-feed (4)
  //! The table's other numbers change bytes nothing here reads: 40 5F2D
  //! printer code format, 42 5F0B printer speed, 43 5F09 printer handshake,
  //! 53 5F14 key click, 54 5F25 margin bell, 55 5F15 auto repeat, 60 5F2A
  //! roll type (a jump or a smooth roll - the same cells afterwards), 61 5F20
  //! clear lamps, 67 5F30 communication handshake, 68 5F0C cursor type,
  //! 79 5F32 transmission delay, 80 5F34 numeric pad, 86 5F1B display type.
  reg       s_sw_vedit;
  reg       s_sw_bolwrap;
  reg       s_sw_crlf;
  reg       s_sw_eolwrap;
  reg       s_sw_page;
  reg [3:0] s_sw_urep;
  reg [1:0] s_sw_prn;
  reg [1:0] s_sw_ff;
  //! 5F29 as it was before the privacy message (RAM 58A2): the message sets
  //! Page and puts this back at its end (U93 2760, 2992).
  reg       s_pv_page;
  //! The attribute latch is in its "keep" state (9 S 00A6, U93 139D): a
  //! character written leaves the low six attribute bits of its cell as
  //! they are. CSI 50 m and a change of Graphic Rendition put it there;
  //! loading the latch (00A3) ends it.
  reg       s_lat_keep;
  //! A character waiting for its cell to be read (ST_KEEP): code and bits 7-6.
  reg [9:0] s_keep_q;
  //! GRAPHIC RENDITION UNDERLINE (5F24 = 1), 9 S U93 25B4, 265D, 2343:
  //!   - SO loads the attribute latch with the attribute the Underline
  //!     representation switch gives (5F2C through 25DB, see urep_attr) and
  //!     keeps it in 581D and 5823; SI loads the latch with 00 (5823 = 0,
  //!     581D kept). At start-up 581D is worked out the same way and 5823
  //!     is 0 (U32 9605).
  //!   - a byte of A0-FE: attribute 581D is written into the cursor cell
  //!     (009D), then the 7-bit byte is printed as usual. With the latch in
  //!     its keep state the character keeps that attribute; with the latch
  //!     loaded (after SO or SI) the latch's attribute replaces it.
  //!   - after a roll with a latch attribute that is not 0, the row that
  //!     came in gets that attribute (955B / 26A7, 014E).
  //! MEASURED: sim/tdv_measured M-B-u-*.
  reg [3:0] s_u_so;   //! RAM 581D
  reg [3:0] s_u_cur;  //! RAM 5823
  //! Set for the one put_cell of an A0-FE byte in Underline mode.
  reg       s_u_once;
  //! The row a roll brought in gets the latch attribute when its erase is
  //! done (Underline mode, see ST_AFILL).
  reg       s_af_pend;
  reg [7:0] s_af_row;

  //! The board inputs as last seen, to notice the operator changing them.
  reg       s_ext_in_q;
  reg       s_nat_in_q;

  //! The cursor line is double width (9 S RAM 581B = 41; 48 = normal). Set
  //! by ESC # 6 and by the line-width check (ST_CHK), cleared by that check
  //! and by ESC # 5. While set the attribute latch holds 0E, the cursor
  //! steps two cells (U32 94CB-94DF), and every move through U93 2442
  //! takes column 2 x (column, at most 40) - 1 (2459-246C, dbl_col).
  reg       s_dbl;
  //! The line-width check is owed (U32 959F): set by each function that
  //! calls 959F in the firmware, done in ST_CHK before the next byte is
  //! taken. The callers: every move through 2442 (CSI A B C D H, DLE), BS
  //! that wraps to the line above, LF, VT, FS, GS, ETB, EM, CSI 2 J,
  //! CSI 2 K, CSI L / M, the wrap at the end of a line and the roll.
  reg       s_chk_req;
  //! The check comes from BS on a double-width line that wrapped to the
  //! line above: if that line is normal width the cursor goes to column
  //! 80 (U93 2540).
  reg       s_chk_bs;
  //! The check comes from the end of the privacy message (U93 2960): the
  //! width and the latch follow the cursor cell, the column is not changed.
  reg       s_chk_pv;
  //! The erase keeps each cell's attribute bits 5-0 and writes character
  //! 00 (the firmware's erase with mode 1, U93 153E: the cell is read and
  //! its attribute written back). Used on a double-width line.
  reg       s_cl_keep;
  //! The erase writes s_cl_data into every second cell (EOT on a
  //! double-width line, U93 24D9).
  reg       s_cl_two;
  reg [15:0] s_cl_data;
  //! A second erase of whole rows after the first (CSI J on a double-width
  //! line: the line itself with mode 1, the other rows as usual).
  reg       s_cl2_pend;
  reg [7:0] s_cl2_r1, s_cl2_r2;
  //! The erase after a move keeps the attributes (s_cl_keep).
  reg       s_mv_keep;
  //! CSI X (ST_ECH): cells left, and whether the row being erased is
  //! double width.
  reg [7:0] s_ech_left;
  reg       s_ech_dbl;
  //! The privacy message is being written (attribute 0, U93 2768).
  reg       s_pv_on;

  //! THE ATTRIBUTE WALK of Graphic Rendition Attr. (9 S U93 2243-2297, run
  //! from the main loop whenever no host byte is waiting, 2223-2243). It
  //! goes round the screen for ever, a cell at a time, from row 1 column 1
  //! to row 25 column 80, carrying an attribute C (RAM 5812, position
  //! 5810): a cell whose attribute bits 7-6 are 0 and whose character is
  //! 10-1F is a MARK and sets C = character AND 0F; every other cell gets
  //! C in its attribute bits 5-0 (bits 7-6 kept, U93 13CE with 5EF8 set).
  //! At the top of the screen C starts again at 0. So every cell takes the
  //! attribute of the last mark before it on the screen - SO B SI gives
  //! attribute 01 to the rest of the screen (spec A-so-si, 2000 cells).
  //! Bits 7-6 are kept: the 9 S writes them back unchanged once 5EF8 is
  //! set, and 5EF8 is set by the first store of a national letter (U93
  //! 1376 from 0181, every caller with B = 1) - before that no cell has
  //! bits 7-6 set (only 0181 sets 5E02, U93 1367), so keeping them is the
  //! same in every state the terminal can be in.
  //! Runs only with Graphic Rendition Attr. (5F24 = 0) and 5F2B = 0. 5F2B
  //! is a set-up field the core does not have; as booted it is 0
  //! (MEASURED: the RAM dump in sim/tdv_measured/measured.txt).
  reg [7:0] s_wk_row, s_wk_col;
  reg [5:0] s_wk_c;
  reg       s_wk_ph;

  //! The cell reader for ST_DW, ST_PVS, ST_PVR and ST_PS (screen place).
  reg [7:0] s_rd_row, s_rd_col;
  reg [1:0] s_ph;      //! step within a cell, for those states
  reg [7:0] s_dw_e;    //! ESC # 6: the source column, 39 down to 0
  reg [15:0] s_dw_cell;

  //! Bytes out: a small queue drained by ST_OUTQ, to one of three ports.
  localparam [1:0] D_REPLY = 2'd0;
  localparam [1:0] D_PRN   = 2'd1;
  localparam [1:0] D_GFX   = 2'd2;
  //! The printer queue, 32 bytes (9 S RAM 5DC0, count 5DE1; U93 0FA1 /
  //! 0EAF: full at 20h). The firmware puts each printer byte there (U32
  //! 99C4) and waits only while it is full; the printer line takes the
  //! bytes out. The 2000-byte buffer the firmware uses instead when 5DFE is
  //! not 0 is not modelled: what sets 5DFE was not read (BUGS.md T1.13).
  reg [7:0] s_pq [0:31];
  reg [4:0] s_pq_w, s_pq_r;
  reg [5:0] s_pq_n;
  wire      s_pq_full = (s_pq_n == 6'd32);
  //! Printer mode Log (5F28 = 2, U32 9587): before LF, FF and the wrap at
  //! the end of a line the cursor line goes to the printer (9918), then
  //! the function itself is done. s_log_act says which one waits: 1 LF,
  //! 2 FF, 3 the wrap. MEASURED: sim/tdv_measured M-B-prn-log-lf (four
  //! bytes into the queue for AB LF).
  reg [1:0] s_log_act;
  reg       s_ps_one;  //! ST_PS prints the cursor line only

  reg [7:0] s_oq [0:7];
  reg [3:0] s_oq_n, s_oq_i;
  reg [1:0] s_oq_dst;
  reg [4:0] s_oq_ret;  //! the state to go back to when the queue is out
  reg       s_out_valid;
  reg [7:0] s_out_data;
  reg [1:0] s_out_dst;
  wire      s_out_ready = (s_out_dst == D_REPLY) ? reply_ready
                        : (s_out_dst == D_PRN)   ? !s_pq_full : gfx_ready;
  assign reply_valid = s_out_valid && (s_out_dst == D_REPLY);
  assign prn_valid   = (s_pq_n != 6'd0);
  assign gfx_valid   = s_out_valid && (s_out_dst == D_GFX);
  assign reply_data  = s_out_data;
  assign prn_data    = s_pq[s_pq_r];
  assign gfx_data    = s_out_data;

  wire      s_pq_push = s_out_valid && (s_out_dst == D_PRN) && !s_pq_full;
  wire      s_pq_pop  = (s_pq_n != 6'd0) && prn_ready;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_pq_w <= 5'd0; s_pq_r <= 5'd0; s_pq_n <= 6'd0;
    end else if (ce) begin
      if (s_pq_push) begin
        s_pq[s_pq_w] <= s_out_data;
        s_pq_w       <= s_pq_w + 5'd1;
      end
      if (s_pq_pop) s_pq_r <= s_pq_r + 5'd1;
      s_pq_n <= s_pq_n + {5'd0, s_pq_push} - {5'd0, s_pq_pop};
    end
  end
  assign ext_ctrl_now = s_ext;

  //! CSI 5 i: how much of ESC [ 4 i has been seen (0 none, 1 ESC, 2 ESC [,
  //! 3 ESC [ 4).
  reg [1:0] s_prn_k;

  //! The privacy message: where the next character goes (RAM 589E), the
  //! cursor to go back to (58A0), and row 25 columns 1-79 as they were
  //! (58A3, saved by U93 1708 - 79 cells, column 80 is not saved).
  reg [7:0]  s_pv_col;
  reg [7:0]  s_pv_crow, s_pv_ccol;
  //! The saved row is a small memory of its own, written in a block with no
  //! reset (below), so that it is built as memory cells and not as 1280
  //! single registers with an 80-way selector on each bit. Addresses 80-127
  //! are never used; the size is a power of two for the memory cells.
  reg [15:0] s_pv_buf [0:127];
  reg [15:0] s_pv_q;

  //! CSI i, the screen copy (U32 994B): step, blank count C (spaces not yet
  //! sent), spaces to send before the next character, and that character.
  reg [2:0] s_ps_st;
  reg [6:0] s_ps_blank;
  reg [6:0] s_ps_sp;
  reg [7:0] s_ps_char;

  reg s_pending;  //! last-column flag of the VT100-derived autowrap. Never set
                  //! any more: the 9 S with its factory set-up (End of Line
                  //! Wrap = Stop) does not wrap - MEASURED 2026-12-06, see
                  //! put_char. The set-up switch's other setting is not
                  //! modelled.

  reg [7:0] s_cl_row, s_cl_col, s_cl_erow, s_cl_ecol;

  reg [7:0] s_cp_dst;
  reg [7:0] s_cp_col;
  reg       s_cp_down;

  //! The cell mover (ST_MV_RD/ST_MV_WR), in screen coordinates: the cell
  //! read (src) and the cell written (dst) step together, forward for a
  //! delete, backward for an insert, wrapping from column 79 to column 0 of
  //! the next row (or back). s_mv_left counts the cells still to move; the
  //! erase of the cells left behind (s_mv_c*) follows.
  reg [7:0]  s_mv_srow, s_mv_scol, s_mv_drow, s_mv_dcol;
  reg [10:0] s_mv_left;
  reg        s_mv_back;
  reg [7:0]  s_mv_cr1, s_mv_cc1, s_mv_cr2, s_mv_cc2;

  //! The tab table of the 9 S (RAM 5954, one byte per column, '+' = a stop;
  //! here one bit per column, bit 0 = column 0). At power-on 9 S U32 9E6F
  //! builds it from set-up store bytes 10h-19h, bit 7 of byte 10h first =
  //! column 1. The core starts with EVERY column a stop: that is what an
  //! erased set-up store gives (an erased ER3400 word reads F, RetroCore
  //! Er3400.cs ErasedWord), and it is what the spec run measured (HT from
  //! column 0 lands on 1, from 20 on 21, from 4 on 5; CSI Z from 3 on 2).
  //! Whether a real terminal left the factory with those bytes programmed is
  //! NOT known. Nothing sets a stop here: no host sequence that calls the
  //! 9 S's stop-set routine (9EF4) has been read. ESC c does not rebuild the
  //! table - GUESS, NOT VALIDATED (9E6F is only known to run at power-on;
  //! BUGS.md T1.13).
  reg [COLS-1:0] s_tabs;

  //! Deferred cursor-move commit - same two-phase reasoning as
  //! terminal_ctrl.v (latch operands one cycle, commit the next) to keep
  //! the combinational cone off the cursor registers short. TDV has no
  //! scroll region, so there is no floor/ceiling clamp to register
  //! separately - every move clamps straight to the screen edges.
  //!
  //! CUU/CUD/CUF/CUB exist because SINTRAN's own cursor-move ECHO for an
  //! arrow keypress is standard VT100 CSI (ESC[A/B/C/D), not another bare
  //! TDV byte - measured on real hardware (RetroCore trace, 31-AUG-2026):
  //! sending TDV-native FS (cursor up) got ESC[A back, sending BS (cursor
  //! left) got ESC[D back, and so on for all four. Found missing here:
  //! this parser only handled H/f (CUP) - A/B/C/D fell through the
  //! `default: ;` and never moved the cursor, which is why arrows looked
  //! completely dead in PED even though the keyboard side was correct all
  //! along and SINTRAN was receiving and processing every keypress.
  localparam [3:0] AP_CUP = 4'd0;
  localparam [3:0] AP_CUU = 4'd1;
  localparam [3:0] AP_CUD = 4'd2;
  localparam [3:0] AP_CUF = 4'd3;
  localparam [3:0] AP_CUB = 4'd4;
  //! CHA (col-absolute) and VPA (row-absolute) - ported from terminal_ctrl.v
  //! along with the cursor moves above: SINTRAN's type-93 line speaks the
  //! same base ECMA-48 CSI set VT100 does (RetroTerm's own class hierarchy
  //! has TDV2200Emulator derive from the identical core VT100Emulator
  //! uses, adding ND extensions on top - not a separate protocol), so this
  //! parser should carry the same base set terminal_ctrl.v already proved,
  //! not reinvent a narrower one.
  localparam [3:0] AP_CHA = 4'd5;
  localparam [3:0] AP_VPA = 4'd6;
  //! SGR walks s_par like AP_MODE/AP_LED do in terminal_ctrl.v - one
  //! parameter per clock via s_ap_idx, not the two-phase latch above.
  localparam [3:0] AP_SGR = 4'd7;
  reg [3:0] s_ap_kind;
  reg       s_ap_phase;
  reg [7:0] s_ap_row_q;  //! CUP/VPA's row operand, or CUU/CUD/CUF/CUB/CHA's count/column
  reg [7:0] s_ap_col_q;  //! CUP's column operand only
  reg [2:0] s_ap_idx;    //! SGR parameter walk index

  //! Not while a line-width check is due: the byte offered now would be
  //! taken by the FIFO and then not handled.
  assign ready = (s_state == ST_RUN) && !s_wr_hold && !s_chk_req;

  reg       s_wr_hold;
  reg [7:0] s_wr_char;

  //--------------------------------------------------------------------------
  // Address arithmetic - identical to terminal_ctrl.v.
  //--------------------------------------------------------------------------

  function automatic [7:0] stored_row;
    input [7:0] top;
    input [7:0] screen;
    reg [8:0] sum;
    begin
      sum = {1'b0, top} + {1'b0, screen};
      stored_row = (sum >= ROWS) ? (sum[7:0] - ROWS[7:0]) : sum[7:0];
    end
  endfunction

  function automatic [AWIDTH-1:0] cell_addr;
    input [7:0] row;
    input [7:0] col;
    begin
      cell_addr = {row, 6'b0} + {row, 4'b0} + col;
    end
  endfunction

  //! A CSI parameter with its default: 0 or absent means `dflt` (ECMA-48).
  function automatic [7:0] par_or;
    input [7:0] value;
    input [7:0] dflt;
    begin
      par_or = (value == 8'd0) ? dflt : value;
    end
  endfunction

  function automatic [7:0] dig_acc;
    input [7:0] cur;
    input [7:0] digit;
    reg [11:0] wide;
    begin
      wide = {4'd0, cur} * 12'd10 + {8'd0, digit[3:0]};
      dig_acc = (wide > 12'd255) ? 8'd255 : wide[7:0];
    end
  endfunction

  //! True when one more digit takes a CSI parameter over 255.
  function automatic par_over;
    input [7:0] cur;
    input [7:0] digit;
    reg [11:0] wide;
    begin
      wide = {4'd0, cur} * 12'd10 + {8'd0, digit[3:0]};
      par_over = (wide > 12'd255);
    end
  endfunction

  wire [7:0] s_cp_src = s_cp_down ? (s_cp_dst - 8'd1) : (s_cp_dst + 8'd1);
  // The cell mover reads through the same port. Registered read: the RAM
  // takes the address in ST_MV_RD and the cell is on ram_rdata2 in ST_MV_WR.
  // In ST_RUN the attribute walk reads (s_wk_*), in ST_CHK the cursor cell,
  // in the other new states s_rd_*.
  assign ram_raddr2 = (s_state == ST_MV_RD || s_state == ST_MV_WR)
                    ? cell_addr(stored_row(top_row, s_mv_srow), s_mv_scol)
                    : (s_state == ST_COPY_RD || s_state == ST_COPY_WR)
                    ? cell_addr(stored_row(top_row, s_cp_src), s_cp_col)
                    : (s_state == ST_RUN)
                    ? cell_addr(stored_row(top_row, s_wk_row), s_wk_col)
                    : (s_state == ST_CLEAR)
                    ? cell_addr(stored_row(top_row, s_cl_row), s_cl_col)
                    : (s_state == ST_CHK)
                    ? cell_addr(stored_row(top_row, cursor_row), cursor_col)
                    : cell_addr(stored_row(top_row, s_rd_row), s_rd_col);

  //--------------------------------------------------------------------------
  // The national tables (9 S U93 2A2C and U32 9A16)
  //--------------------------------------------------------------------------

  //! U93 2B2C: is this printed byte one of the national ones (23-27, 40,
  //! 5B-60, 7B-7E), and its row in the store table.
  function automatic is_nat;
    input [7:0] b;
    begin
      is_nat = (b >= 8'h23 && b <= 8'h27) || b == 8'h40 ||
               (b >= 8'h5B && b <= 8'h60) || (b >= 8'h7B && b <= 8'h7E);
    end
  endfunction

  function automatic [3:0] nat_row;
    input [7:0] b;
    reg [7:0] r;
    begin
      // U93 2B53-2B62: SUI 23 / 3B / 55 / 6F.
      r = (b <= 8'h27) ? (b - 8'h23)
        : (b == 8'h40) ? (b - 8'h3B)
        : (b <= 8'h60) ? (b - 8'h55)
        :                (b - 8'h6F);
      nat_row = r[3:0];
    end
  endfunction

  // ---- BEGIN GENERATED by font/tdv2200_national_from_rom.py ----
  //! U93 2A2C: the national STORE table, row = place of the byte in
  //! 23-27, 40, 5B-60, 7B-7E (see nat_row), column = RAM 5821.
  function automatic [7:0] nat_store;
    input [3:0] row;
    input [3:0] col;
    begin
      case ({row, col})
        8'h00: nat_store = 8'h00;
        8'h01: nat_store = 8'h00;
        8'h02: nat_store = 8'h00;
        8'h03: nat_store = 8'h0A;
        8'h04: nat_store = 8'h00;
        8'h05: nat_store = 8'h12;
        8'h06: nat_store = 8'h00;
        8'h07: nat_store = 8'h12;
        8'h08: nat_store = 8'h12;
        8'h09: nat_store = 8'h12;
        8'h0A: nat_store = 8'h0A;
        8'h0B: nat_store = 8'h00;
        8'h0C: nat_store = 8'h00;
        8'h0D: nat_store = 8'h00;
        8'h0E: nat_store = 8'h00;
        8'h0F: nat_store = 8'h00;
        8'h10: nat_store = 8'h2B;
        8'h11: nat_store = 8'h2B;
        8'h12: nat_store = 8'h2B;
        8'h13: nat_store = 8'h2B;
        8'h14: nat_store = 8'h2B;
        8'h15: nat_store = 8'h2B;
        8'h16: nat_store = 8'h2B;
        8'h17: nat_store = 8'h2B;
        8'h18: nat_store = 8'h2B;
        8'h19: nat_store = 8'h2B;
        8'h1A: nat_store = 8'h2B;
        8'h1B: nat_store = 8'h2B;
        8'h1C: nat_store = 8'h00;
        8'h1D: nat_store = 8'h00;
        8'h1E: nat_store = 8'h00;
        8'h1F: nat_store = 8'h00;
        8'h20: nat_store = 8'h33;
        8'h21: nat_store = 8'h33;
        8'h22: nat_store = 8'h33;
        8'h23: nat_store = 8'h33;
        8'h24: nat_store = 8'h33;
        8'h25: nat_store = 8'h33;
        8'h26: nat_store = 8'h33;
        8'h27: nat_store = 8'h33;
        8'h28: nat_store = 8'h33;
        8'h29: nat_store = 8'h33;
        8'h2A: nat_store = 8'h33;
        8'h2B: nat_store = 8'h33;
        8'h2C: nat_store = 8'h00;
        8'h2D: nat_store = 8'h00;
        8'h2E: nat_store = 8'h00;
        8'h2F: nat_store = 8'h00;
        8'h30: nat_store = 8'h34;
        8'h31: nat_store = 8'h34;
        8'h32: nat_store = 8'h34;
        8'h33: nat_store = 8'h34;
        8'h34: nat_store = 8'h34;
        8'h35: nat_store = 8'h34;
        8'h36: nat_store = 8'h34;
        8'h37: nat_store = 8'h34;
        8'h38: nat_store = 8'h34;
        8'h39: nat_store = 8'h34;
        8'h3A: nat_store = 8'h34;
        8'h3B: nat_store = 8'h34;
        8'h3C: nat_store = 8'h00;
        8'h3D: nat_store = 8'h00;
        8'h3E: nat_store = 8'h00;
        8'h3F: nat_store = 8'h00;
        8'h40: nat_store = 8'h35;
        8'h41: nat_store = 8'h35;
        8'h42: nat_store = 8'h35;
        8'h43: nat_store = 8'h35;
        8'h44: nat_store = 8'h35;
        8'h45: nat_store = 8'h35;
        8'h46: nat_store = 8'h35;
        8'h47: nat_store = 8'h35;
        8'h48: nat_store = 8'h35;
        8'h49: nat_store = 8'h35;
        8'h4A: nat_store = 8'h35;
        8'h4B: nat_store = 8'h35;
        8'h4C: nat_store = 8'h00;
        8'h4D: nat_store = 8'h00;
        8'h4E: nat_store = 8'h00;
        8'h4F: nat_store = 8'h00;
        8'h50: nat_store = 8'h01;
        8'h51: nat_store = 8'h01;
        8'h52: nat_store = 8'h01;
        8'h53: nat_store = 8'h01;
        8'h54: nat_store = 8'h01;
        8'h55: nat_store = 8'h13;
        8'h56: nat_store = 8'h0A;
        8'h57: nat_store = 8'h01;
        8'h58: nat_store = 8'h01;
        8'h59: nat_store = 8'h13;
        8'h5A: nat_store = 8'h01;
        8'h5B: nat_store = 8'h3C;
        8'h5C: nat_store = 8'h00;
        8'h5D: nat_store = 8'h00;
        8'h5E: nat_store = 8'h00;
        8'h5F: nat_store = 8'h00;
        8'h60: nat_store = 8'h02;
        8'h61: nat_store = 8'h02;
        8'h62: nat_store = 8'h0B;
        8'h63: nat_store = 8'h02;
        8'h64: nat_store = 8'h2D;
        8'h65: nat_store = 8'h14;
        8'h66: nat_store = 8'h0B;
        8'h67: nat_store = 8'h2D;
        8'h68: nat_store = 8'h1F;
        8'h69: nat_store = 8'h14;
        8'h6A: nat_store = 8'h0B;
        8'h6B: nat_store = 8'h3D;
        8'h6C: nat_store = 8'h00;
        8'h6D: nat_store = 8'h00;
        8'h6E: nat_store = 8'h00;
        8'h6F: nat_store = 8'h00;
        8'h70: nat_store = 8'h03;
        8'h71: nat_store = 8'h03;
        8'h72: nat_store = 8'h0C;
        8'h73: nat_store = 8'h03;
        8'h74: nat_store = 8'h2E;
        8'h75: nat_store = 8'h15;
        8'h76: nat_store = 8'h0C;
        8'h77: nat_store = 8'h2E;
        8'h78: nat_store = 8'h39;
        8'h79: nat_store = 8'h15;
        8'h7A: nat_store = 8'h0C;
        8'h7B: nat_store = 8'h76;
        8'h7C: nat_store = 8'h00;
        8'h7D: nat_store = 8'h00;
        8'h7E: nat_store = 8'h00;
        8'h7F: nat_store = 8'h00;
        8'h80: nat_store = 8'h04;
        8'h81: nat_store = 8'h04;
        8'h82: nat_store = 8'h04;
        8'h83: nat_store = 8'h04;
        8'h84: nat_store = 8'h2F;
        8'h85: nat_store = 8'h0A;
        8'h86: nat_store = 8'h0F;
        8'h87: nat_store = 8'h2F;
        8'h88: nat_store = 8'h1C;
        8'h89: nat_store = 8'h0A;
        8'h8A: nat_store = 8'h04;
        8'h8B: nat_store = 8'h02;
        8'h8C: nat_store = 8'h00;
        8'h8D: nat_store = 8'h00;
        8'h8E: nat_store = 8'h00;
        8'h8F: nat_store = 8'h00;
        8'h90: nat_store = 8'h36;
        8'h91: nat_store = 8'h36;
        8'h92: nat_store = 8'h36;
        8'h93: nat_store = 8'h36;
        8'h94: nat_store = 8'h36;
        8'h95: nat_store = 8'h36;
        8'h96: nat_store = 8'h36;
        8'h97: nat_store = 8'h36;
        8'h98: nat_store = 8'h36;
        8'h99: nat_store = 8'h36;
        8'h9A: nat_store = 8'h36;
        8'h9B: nat_store = 8'h0C;
        8'h9C: nat_store = 8'h00;
        8'h9D: nat_store = 8'h00;
        8'h9E: nat_store = 8'h00;
        8'h9F: nat_store = 8'h00;
        8'hA0: nat_store = 8'h37;
        8'hA1: nat_store = 8'h37;
        8'hA2: nat_store = 8'h37;
        8'hA3: nat_store = 8'h37;
        8'hA4: nat_store = 8'h37;
        8'hA5: nat_store = 8'h37;
        8'hA6: nat_store = 8'h37;
        8'hA7: nat_store = 8'h37;
        8'hA8: nat_store = 8'h37;
        8'hA9: nat_store = 8'h37;
        8'hAA: nat_store = 8'h37;
        8'hAB: nat_store = 8'h37;
        8'hAC: nat_store = 8'h00;
        8'hAD: nat_store = 8'h00;
        8'hAE: nat_store = 8'h00;
        8'hAF: nat_store = 8'h00;
        8'hB0: nat_store = 8'h05;
        8'hB1: nat_store = 8'h05;
        8'hB2: nat_store = 8'h05;
        8'hB3: nat_store = 8'h05;
        8'hB4: nat_store = 8'h05;
        8'hB5: nat_store = 8'h05;
        8'hB6: nat_store = 8'h05;
        8'hB7: nat_store = 8'h05;
        8'hB8: nat_store = 8'h05;
        8'hB9: nat_store = 8'h05;
        8'hBA: nat_store = 8'h05;
        8'hBB: nat_store = 8'h3E;
        8'hBC: nat_store = 8'h00;
        8'hBD: nat_store = 8'h00;
        8'hBE: nat_store = 8'h00;
        8'hBF: nat_store = 8'h00;
        8'hC0: nat_store = 8'h06;
        8'hC1: nat_store = 8'h06;
        8'hC2: nat_store = 8'h0D;
        8'hC3: nat_store = 8'h06;
        8'hC4: nat_store = 8'h30;
        8'hC5: nat_store = 8'h16;
        8'hC6: nat_store = 8'h0D;
        8'hC7: nat_store = 8'h30;
        8'hC8: nat_store = 8'h15;
        8'hC9: nat_store = 8'h16;
        8'hCA: nat_store = 8'h0D;
        8'hCB: nat_store = 8'h3F;
        8'hCC: nat_store = 8'h00;
        8'hCD: nat_store = 8'h00;
        8'hCE: nat_store = 8'h00;
        8'hCF: nat_store = 8'h00;
        8'hD0: nat_store = 8'h07;
        8'hD1: nat_store = 8'h07;
        8'hD2: nat_store = 8'h0E;
        8'hD3: nat_store = 8'h07;
        8'hD4: nat_store = 8'h31;
        8'hD5: nat_store = 8'h17;
        8'hD6: nat_store = 8'h0E;
        8'hD7: nat_store = 8'h31;
        8'hD8: nat_store = 8'h38;
        8'hD9: nat_store = 8'h17;
        8'hDA: nat_store = 8'h0E;
        8'hDB: nat_store = 8'h3B;
        8'hDC: nat_store = 8'h00;
        8'hDD: nat_store = 8'h00;
        8'hDE: nat_store = 8'h00;
        8'hDF: nat_store = 8'h00;
        8'hE0: nat_store = 8'h08;
        8'hE1: nat_store = 8'h08;
        8'hE2: nat_store = 8'h08;
        8'hE3: nat_store = 8'h08;
        8'hE4: nat_store = 8'h32;
        8'hE5: nat_store = 8'h18;
        8'hE6: nat_store = 8'h10;
        8'hE7: nat_store = 8'h32;
        8'hE8: nat_store = 8'h1D;
        8'hE9: nat_store = 8'h18;
        8'hEA: nat_store = 8'h08;
        8'hEB: nat_store = 8'h06;
        8'hEC: nat_store = 8'h00;
        8'hED: nat_store = 8'h00;
        8'hEE: nat_store = 8'h00;
        8'hEF: nat_store = 8'h00;
        8'hF0: nat_store = 8'h09;
        8'hF1: nat_store = 8'h09;
        8'hF2: nat_store = 8'h09;
        8'hF3: nat_store = 8'h3A;
        8'hF4: nat_store = 8'h09;
        8'hF5: nat_store = 8'h19;
        8'hF6: nat_store = 8'h11;
        8'hF7: nat_store = 8'h09;
        8'hF8: nat_store = 8'h3B;
        8'hF9: nat_store = 8'h19;
        8'hFA: nat_store = 8'h09;
        8'hFB: nat_store = 8'h0E;
        8'hFC: nat_store = 8'h00;
        8'hFD: nat_store = 8'h00;
        8'hFE: nat_store = 8'h00;
        8'hFF: nat_store = 8'h00;
        default: nat_store = 8'h00;
      endcase
    end
  endfunction

  //! U32 9A16: the national PRINT table, row = stored code 00-3F of
  //! attribute block 1, column = RAM 5821.
  function automatic [7:0] nat_print;
    input [5:0] code;
    input [3:0] col;
    begin
      case ({code, col})
        10'h000: nat_print = 8'h23;
        10'h001: nat_print = 8'h23;
        10'h002: nat_print = 8'h23;
        10'h003: nat_print = 8'h00;
        10'h004: nat_print = 8'h23;
        10'h005: nat_print = 8'h00;
        10'h006: nat_print = 8'h23;
        10'h007: nat_print = 8'h00;
        10'h008: nat_print = 8'h00;
        10'h009: nat_print = 8'h00;
        10'h00A: nat_print = 8'h00;
        10'h00B: nat_print = 8'h23;
        10'h00C: nat_print = 8'h00;
        10'h00D: nat_print = 8'h00;
        10'h00E: nat_print = 8'h00;
        10'h00F: nat_print = 8'h00;
        10'h010: nat_print = 8'h40;
        10'h011: nat_print = 8'h40;
        10'h012: nat_print = 8'h40;
        10'h013: nat_print = 8'h40;
        10'h014: nat_print = 8'h40;
        10'h015: nat_print = 8'h00;
        10'h016: nat_print = 8'h00;
        10'h017: nat_print = 8'h40;
        10'h018: nat_print = 8'h40;
        10'h019: nat_print = 8'h00;
        10'h01A: nat_print = 8'h40;
        10'h01B: nat_print = 8'h00;
        10'h01C: nat_print = 8'h00;
        10'h01D: nat_print = 8'h00;
        10'h01E: nat_print = 8'h00;
        10'h01F: nat_print = 8'h00;
        10'h020: nat_print = 8'h5B;
        10'h021: nat_print = 8'h5B;
        10'h022: nat_print = 8'h00;
        10'h023: nat_print = 8'h5B;
        10'h024: nat_print = 8'h00;
        10'h025: nat_print = 8'h00;
        10'h026: nat_print = 8'h00;
        10'h027: nat_print = 8'h00;
        10'h028: nat_print = 8'h00;
        10'h029: nat_print = 8'h00;
        10'h02A: nat_print = 8'h00;
        10'h02B: nat_print = 8'h5D;
        10'h02C: nat_print = 8'h00;
        10'h02D: nat_print = 8'h00;
        10'h02E: nat_print = 8'h00;
        10'h02F: nat_print = 8'h00;
        10'h030: nat_print = 8'h5C;
        10'h031: nat_print = 8'h5C;
        10'h032: nat_print = 8'h00;
        10'h033: nat_print = 8'h5C;
        10'h034: nat_print = 8'h00;
        10'h035: nat_print = 8'h00;
        10'h036: nat_print = 8'h00;
        10'h037: nat_print = 8'h00;
        10'h038: nat_print = 8'h00;
        10'h039: nat_print = 8'h00;
        10'h03A: nat_print = 8'h00;
        10'h03B: nat_print = 8'h00;
        10'h03C: nat_print = 8'h00;
        10'h03D: nat_print = 8'h00;
        10'h03E: nat_print = 8'h00;
        10'h03F: nat_print = 8'h00;
        10'h040: nat_print = 8'h5D;
        10'h041: nat_print = 8'h5D;
        10'h042: nat_print = 8'h5D;
        10'h043: nat_print = 8'h5D;
        10'h044: nat_print = 8'h00;
        10'h045: nat_print = 8'h00;
        10'h046: nat_print = 8'h00;
        10'h047: nat_print = 8'h00;
        10'h048: nat_print = 8'h00;
        10'h049: nat_print = 8'h00;
        10'h04A: nat_print = 8'h5D;
        10'h04B: nat_print = 8'h00;
        10'h04C: nat_print = 8'h00;
        10'h04D: nat_print = 8'h00;
        10'h04E: nat_print = 8'h00;
        10'h04F: nat_print = 8'h00;
        10'h050: nat_print = 8'h60;
        10'h051: nat_print = 8'h60;
        10'h052: nat_print = 8'h60;
        10'h053: nat_print = 8'h60;
        10'h054: nat_print = 8'h60;
        10'h055: nat_print = 8'h60;
        10'h056: nat_print = 8'h60;
        10'h057: nat_print = 8'h60;
        10'h058: nat_print = 8'h60;
        10'h059: nat_print = 8'h60;
        10'h05A: nat_print = 8'h60;
        10'h05B: nat_print = 8'h27;
        10'h05C: nat_print = 8'h00;
        10'h05D: nat_print = 8'h00;
        10'h05E: nat_print = 8'h00;
        10'h05F: nat_print = 8'h00;
        10'h060: nat_print = 8'h7B;
        10'h061: nat_print = 8'h7B;
        10'h062: nat_print = 8'h20;
        10'h063: nat_print = 8'h7B;
        10'h064: nat_print = 8'h20;
        10'h065: nat_print = 8'h20;
        10'h066: nat_print = 8'h20;
        10'h067: nat_print = 8'h20;
        10'h068: nat_print = 8'h20;
        10'h069: nat_print = 8'h20;
        10'h06A: nat_print = 8'h20;
        10'h06B: nat_print = 8'h7D;
        10'h06C: nat_print = 8'h00;
        10'h06D: nat_print = 8'h00;
        10'h06E: nat_print = 8'h00;
        10'h06F: nat_print = 8'h00;
        10'h070: nat_print = 8'h7C;
        10'h071: nat_print = 8'h7C;
        10'h072: nat_print = 8'h20;
        10'h073: nat_print = 8'h7C;
        10'h074: nat_print = 8'h20;
        10'h075: nat_print = 8'h20;
        10'h076: nat_print = 8'h20;
        10'h077: nat_print = 8'h20;
        10'h078: nat_print = 8'h20;
        10'h079: nat_print = 8'h20;
        10'h07A: nat_print = 8'h20;
        10'h07B: nat_print = 8'h00;
        10'h07C: nat_print = 8'h00;
        10'h07D: nat_print = 8'h00;
        10'h07E: nat_print = 8'h00;
        10'h07F: nat_print = 8'h00;
        10'h080: nat_print = 8'h7D;
        10'h081: nat_print = 8'h7D;
        10'h082: nat_print = 8'h7D;
        10'h083: nat_print = 8'h7D;
        10'h084: nat_print = 8'h20;
        10'h085: nat_print = 8'h20;
        10'h086: nat_print = 8'h20;
        10'h087: nat_print = 8'h20;
        10'h088: nat_print = 8'h20;
        10'h089: nat_print = 8'h20;
        10'h08A: nat_print = 8'h7D;
        10'h08B: nat_print = 8'h00;
        10'h08C: nat_print = 8'h00;
        10'h08D: nat_print = 8'h00;
        10'h08E: nat_print = 8'h00;
        10'h08F: nat_print = 8'h00;
        10'h090: nat_print = 8'h7E;
        10'h091: nat_print = 8'h7E;
        10'h092: nat_print = 8'h7E;
        10'h093: nat_print = 8'h20;
        10'h094: nat_print = 8'h7E;
        10'h095: nat_print = 8'h20;
        10'h096: nat_print = 8'h20;
        10'h097: nat_print = 8'h7E;
        10'h098: nat_print = 8'h20;
        10'h099: nat_print = 8'h20;
        10'h09A: nat_print = 8'h7E;
        10'h09B: nat_print = 8'h00;
        10'h09C: nat_print = 8'h00;
        10'h09D: nat_print = 8'h00;
        10'h09E: nat_print = 8'h00;
        10'h09F: nat_print = 8'h00;
        10'h0A0: nat_print = 8'h20;
        10'h0A1: nat_print = 8'h20;
        10'h0A2: nat_print = 8'h20;
        10'h0A3: nat_print = 8'h23;
        10'h0A4: nat_print = 8'h20;
        10'h0A5: nat_print = 8'h5D;
        10'h0A6: nat_print = 8'h40;
        10'h0A7: nat_print = 8'h20;
        10'h0A8: nat_print = 8'h20;
        10'h0A9: nat_print = 8'h5D;
        10'h0AA: nat_print = 8'h23;
        10'h0AB: nat_print = 8'h00;
        10'h0AC: nat_print = 8'h00;
        10'h0AD: nat_print = 8'h00;
        10'h0AE: nat_print = 8'h00;
        10'h0AF: nat_print = 8'h00;
        10'h0B0: nat_print = 8'h20;
        10'h0B1: nat_print = 8'h20;
        10'h0B2: nat_print = 8'h5B;
        10'h0B3: nat_print = 8'h20;
        10'h0B4: nat_print = 8'h20;
        10'h0B5: nat_print = 8'h20;
        10'h0B6: nat_print = 8'h5B;
        10'h0B7: nat_print = 8'h20;
        10'h0B8: nat_print = 8'h20;
        10'h0B9: nat_print = 8'h20;
        10'h0BA: nat_print = 8'h5B;
        10'h0BB: nat_print = 8'h00;
        10'h0BC: nat_print = 8'h00;
        10'h0BD: nat_print = 8'h00;
        10'h0BE: nat_print = 8'h00;
        10'h0BF: nat_print = 8'h00;
        10'h0C0: nat_print = 8'h20;
        10'h0C1: nat_print = 8'h20;
        10'h0C2: nat_print = 8'h5C;
        10'h0C3: nat_print = 8'h20;
        10'h0C4: nat_print = 8'h20;
        10'h0C5: nat_print = 8'h20;
        10'h0C6: nat_print = 8'h5C;
        10'h0C7: nat_print = 8'h20;
        10'h0C8: nat_print = 8'h20;
        10'h0C9: nat_print = 8'h20;
        10'h0CA: nat_print = 8'h5C;
        10'h0CB: nat_print = 8'h5E;
        10'h0CC: nat_print = 8'h00;
        10'h0CD: nat_print = 8'h00;
        10'h0CE: nat_print = 8'h00;
        10'h0CF: nat_print = 8'h00;
        10'h0D0: nat_print = 8'h00;
        10'h0D1: nat_print = 8'h00;
        10'h0D2: nat_print = 8'h7B;
        10'h0D3: nat_print = 8'h00;
        10'h0D4: nat_print = 8'h00;
        10'h0D5: nat_print = 8'h00;
        10'h0D6: nat_print = 8'h7B;
        10'h0D7: nat_print = 8'h00;
        10'h0D8: nat_print = 8'h00;
        10'h0D9: nat_print = 8'h00;
        10'h0DA: nat_print = 8'h7B;
        10'h0DB: nat_print = 8'h00;
        10'h0DC: nat_print = 8'h00;
        10'h0DD: nat_print = 8'h00;
        10'h0DE: nat_print = 8'h00;
        10'h0DF: nat_print = 8'h00;
        10'h0E0: nat_print = 8'h00;
        10'h0E1: nat_print = 8'h00;
        10'h0E2: nat_print = 8'h7C;
        10'h0E3: nat_print = 8'h00;
        10'h0E4: nat_print = 8'h00;
        10'h0E5: nat_print = 8'h00;
        10'h0E6: nat_print = 8'h7C;
        10'h0E7: nat_print = 8'h00;
        10'h0E8: nat_print = 8'h00;
        10'h0E9: nat_print = 8'h00;
        10'h0EA: nat_print = 8'h7C;
        10'h0EB: nat_print = 8'h7E;
        10'h0EC: nat_print = 8'h00;
        10'h0ED: nat_print = 8'h00;
        10'h0EE: nat_print = 8'h00;
        10'h0EF: nat_print = 8'h00;
        10'h0F0: nat_print = 8'h00;
        10'h0F1: nat_print = 8'h00;
        10'h0F2: nat_print = 8'h00;
        10'h0F3: nat_print = 8'h00;
        10'h0F4: nat_print = 8'h00;
        10'h0F5: nat_print = 8'h00;
        10'h0F6: nat_print = 8'h5D;
        10'h0F7: nat_print = 8'h00;
        10'h0F8: nat_print = 8'h00;
        10'h0F9: nat_print = 8'h00;
        10'h0FA: nat_print = 8'h00;
        10'h0FB: nat_print = 8'h00;
        10'h0FC: nat_print = 8'h00;
        10'h0FD: nat_print = 8'h00;
        10'h0FE: nat_print = 8'h00;
        10'h0FF: nat_print = 8'h00;
        10'h100: nat_print = 8'h00;
        10'h101: nat_print = 8'h00;
        10'h102: nat_print = 8'h00;
        10'h103: nat_print = 8'h00;
        10'h104: nat_print = 8'h00;
        10'h105: nat_print = 8'h00;
        10'h106: nat_print = 8'h7D;
        10'h107: nat_print = 8'h00;
        10'h108: nat_print = 8'h00;
        10'h109: nat_print = 8'h00;
        10'h10A: nat_print = 8'h00;
        10'h10B: nat_print = 8'h00;
        10'h10C: nat_print = 8'h00;
        10'h10D: nat_print = 8'h00;
        10'h10E: nat_print = 8'h00;
        10'h10F: nat_print = 8'h00;
        10'h110: nat_print = 8'h00;
        10'h111: nat_print = 8'h00;
        10'h112: nat_print = 8'h00;
        10'h113: nat_print = 8'h00;
        10'h114: nat_print = 8'h00;
        10'h115: nat_print = 8'h00;
        10'h116: nat_print = 8'h7E;
        10'h117: nat_print = 8'h00;
        10'h118: nat_print = 8'h00;
        10'h119: nat_print = 8'h00;
        10'h11A: nat_print = 8'h00;
        10'h11B: nat_print = 8'h00;
        10'h11C: nat_print = 8'h00;
        10'h11D: nat_print = 8'h00;
        10'h11E: nat_print = 8'h00;
        10'h11F: nat_print = 8'h00;
        10'h120: nat_print = 8'h00;
        10'h121: nat_print = 8'h00;
        10'h122: nat_print = 8'h00;
        10'h123: nat_print = 8'h00;
        10'h124: nat_print = 8'h00;
        10'h125: nat_print = 8'h23;
        10'h126: nat_print = 8'h00;
        10'h127: nat_print = 8'h23;
        10'h128: nat_print = 8'h23;
        10'h129: nat_print = 8'h23;
        10'h12A: nat_print = 8'h00;
        10'h12B: nat_print = 8'h00;
        10'h12C: nat_print = 8'h00;
        10'h12D: nat_print = 8'h00;
        10'h12E: nat_print = 8'h00;
        10'h12F: nat_print = 8'h00;
        10'h130: nat_print = 8'h00;
        10'h131: nat_print = 8'h00;
        10'h132: nat_print = 8'h00;
        10'h133: nat_print = 8'h00;
        10'h134: nat_print = 8'h00;
        10'h135: nat_print = 8'h40;
        10'h136: nat_print = 8'h00;
        10'h137: nat_print = 8'h00;
        10'h138: nat_print = 8'h00;
        10'h139: nat_print = 8'h40;
        10'h13A: nat_print = 8'h00;
        10'h13B: nat_print = 8'h00;
        10'h13C: nat_print = 8'h00;
        10'h13D: nat_print = 8'h00;
        10'h13E: nat_print = 8'h00;
        10'h13F: nat_print = 8'h00;
        10'h140: nat_print = 8'h00;
        10'h141: nat_print = 8'h00;
        10'h142: nat_print = 8'h00;
        10'h143: nat_print = 8'h00;
        10'h144: nat_print = 8'h00;
        10'h145: nat_print = 8'h5B;
        10'h146: nat_print = 8'h00;
        10'h147: nat_print = 8'h00;
        10'h148: nat_print = 8'h00;
        10'h149: nat_print = 8'h5B;
        10'h14A: nat_print = 8'h00;
        10'h14B: nat_print = 8'h00;
        10'h14C: nat_print = 8'h00;
        10'h14D: nat_print = 8'h00;
        10'h14E: nat_print = 8'h00;
        10'h14F: nat_print = 8'h00;
        10'h150: nat_print = 8'h00;
        10'h151: nat_print = 8'h00;
        10'h152: nat_print = 8'h00;
        10'h153: nat_print = 8'h00;
        10'h154: nat_print = 8'h00;
        10'h155: nat_print = 8'h5C;
        10'h156: nat_print = 8'h00;
        10'h157: nat_print = 8'h00;
        10'h158: nat_print = 8'h7B;
        10'h159: nat_print = 8'h5C;
        10'h15A: nat_print = 8'h00;
        10'h15B: nat_print = 8'h00;
        10'h15C: nat_print = 8'h00;
        10'h15D: nat_print = 8'h00;
        10'h15E: nat_print = 8'h00;
        10'h15F: nat_print = 8'h00;
        10'h160: nat_print = 8'h00;
        10'h161: nat_print = 8'h00;
        10'h162: nat_print = 8'h00;
        10'h163: nat_print = 8'h00;
        10'h164: nat_print = 8'h00;
        10'h165: nat_print = 8'h7B;
        10'h166: nat_print = 8'h00;
        10'h167: nat_print = 8'h00;
        10'h168: nat_print = 8'h00;
        10'h169: nat_print = 8'h7B;
        10'h16A: nat_print = 8'h00;
        10'h16B: nat_print = 8'h00;
        10'h16C: nat_print = 8'h00;
        10'h16D: nat_print = 8'h00;
        10'h16E: nat_print = 8'h00;
        10'h16F: nat_print = 8'h00;
        10'h170: nat_print = 8'h00;
        10'h171: nat_print = 8'h00;
        10'h172: nat_print = 8'h00;
        10'h173: nat_print = 8'h00;
        10'h174: nat_print = 8'h00;
        10'h175: nat_print = 8'h7C;
        10'h176: nat_print = 8'h00;
        10'h177: nat_print = 8'h00;
        10'h178: nat_print = 8'h00;
        10'h179: nat_print = 8'h7C;
        10'h17A: nat_print = 8'h00;
        10'h17B: nat_print = 8'h00;
        10'h17C: nat_print = 8'h00;
        10'h17D: nat_print = 8'h00;
        10'h17E: nat_print = 8'h00;
        10'h17F: nat_print = 8'h00;
        10'h180: nat_print = 8'h00;
        10'h181: nat_print = 8'h00;
        10'h182: nat_print = 8'h00;
        10'h183: nat_print = 8'h00;
        10'h184: nat_print = 8'h00;
        10'h185: nat_print = 8'h7D;
        10'h186: nat_print = 8'h00;
        10'h187: nat_print = 8'h00;
        10'h188: nat_print = 8'h00;
        10'h189: nat_print = 8'h7D;
        10'h18A: nat_print = 8'h00;
        10'h18B: nat_print = 8'h00;
        10'h18C: nat_print = 8'h00;
        10'h18D: nat_print = 8'h00;
        10'h18E: nat_print = 8'h00;
        10'h18F: nat_print = 8'h00;
        10'h190: nat_print = 8'h00;
        10'h191: nat_print = 8'h00;
        10'h192: nat_print = 8'h00;
        10'h193: nat_print = 8'h00;
        10'h194: nat_print = 8'h00;
        10'h195: nat_print = 8'h7E;
        10'h196: nat_print = 8'h00;
        10'h197: nat_print = 8'h00;
        10'h198: nat_print = 8'h00;
        10'h199: nat_print = 8'h7E;
        10'h19A: nat_print = 8'h00;
        10'h19B: nat_print = 8'h00;
        10'h19C: nat_print = 8'h00;
        10'h19D: nat_print = 8'h00;
        10'h19E: nat_print = 8'h00;
        10'h19F: nat_print = 8'h00;
        10'h1A0: nat_print = 8'h00;
        10'h1A1: nat_print = 8'h00;
        10'h1A2: nat_print = 8'h00;
        10'h1A3: nat_print = 8'h00;
        10'h1A4: nat_print = 8'h00;
        10'h1A5: nat_print = 8'h00;
        10'h1A6: nat_print = 8'h00;
        10'h1A7: nat_print = 8'h00;
        10'h1A8: nat_print = 8'h00;
        10'h1A9: nat_print = 8'h00;
        10'h1AA: nat_print = 8'h00;
        10'h1AB: nat_print = 8'h00;
        10'h1AC: nat_print = 8'h00;
        10'h1AD: nat_print = 8'h00;
        10'h1AE: nat_print = 8'h00;
        10'h1AF: nat_print = 8'h00;
        10'h1B0: nat_print = 8'h00;
        10'h1B1: nat_print = 8'h00;
        10'h1B2: nat_print = 8'h00;
        10'h1B3: nat_print = 8'h00;
        10'h1B4: nat_print = 8'h00;
        10'h1B5: nat_print = 8'h00;
        10'h1B6: nat_print = 8'h00;
        10'h1B7: nat_print = 8'h00;
        10'h1B8: nat_print = 8'h00;
        10'h1B9: nat_print = 8'h00;
        10'h1BA: nat_print = 8'h00;
        10'h1BB: nat_print = 8'h00;
        10'h1BC: nat_print = 8'h00;
        10'h1BD: nat_print = 8'h00;
        10'h1BE: nat_print = 8'h00;
        10'h1BF: nat_print = 8'h00;
        10'h1C0: nat_print = 8'h00;
        10'h1C1: nat_print = 8'h00;
        10'h1C2: nat_print = 8'h00;
        10'h1C3: nat_print = 8'h00;
        10'h1C4: nat_print = 8'h00;
        10'h1C5: nat_print = 8'h00;
        10'h1C6: nat_print = 8'h00;
        10'h1C7: nat_print = 8'h00;
        10'h1C8: nat_print = 8'h5D;
        10'h1C9: nat_print = 8'h00;
        10'h1CA: nat_print = 8'h00;
        10'h1CB: nat_print = 8'h00;
        10'h1CC: nat_print = 8'h00;
        10'h1CD: nat_print = 8'h00;
        10'h1CE: nat_print = 8'h00;
        10'h1CF: nat_print = 8'h00;
        10'h1D0: nat_print = 8'h00;
        10'h1D1: nat_print = 8'h00;
        10'h1D2: nat_print = 8'h00;
        10'h1D3: nat_print = 8'h00;
        10'h1D4: nat_print = 8'h00;
        10'h1D5: nat_print = 8'h00;
        10'h1D6: nat_print = 8'h00;
        10'h1D7: nat_print = 8'h00;
        10'h1D8: nat_print = 8'h7D;
        10'h1D9: nat_print = 8'h00;
        10'h1DA: nat_print = 8'h00;
        10'h1DB: nat_print = 8'h00;
        10'h1DC: nat_print = 8'h00;
        10'h1DD: nat_print = 8'h00;
        10'h1DE: nat_print = 8'h00;
        10'h1DF: nat_print = 8'h00;
        10'h1E0: nat_print = 8'h00;
        10'h1E1: nat_print = 8'h00;
        10'h1E2: nat_print = 8'h00;
        10'h1E3: nat_print = 8'h00;
        10'h1E4: nat_print = 8'h00;
        10'h1E5: nat_print = 8'h00;
        10'h1E6: nat_print = 8'h00;
        10'h1E7: nat_print = 8'h00;
        10'h1E8: nat_print = 8'h00;
        10'h1E9: nat_print = 8'h00;
        10'h1EA: nat_print = 8'h00;
        10'h1EB: nat_print = 8'h00;
        10'h1EC: nat_print = 8'h00;
        10'h1ED: nat_print = 8'h00;
        10'h1EE: nat_print = 8'h00;
        10'h1EF: nat_print = 8'h00;
        10'h1F0: nat_print = 8'h00;
        10'h1F1: nat_print = 8'h00;
        10'h1F2: nat_print = 8'h00;
        10'h1F3: nat_print = 8'h00;
        10'h1F4: nat_print = 8'h00;
        10'h1F5: nat_print = 8'h00;
        10'h1F6: nat_print = 8'h00;
        10'h1F7: nat_print = 8'h00;
        10'h1F8: nat_print = 8'h5B;
        10'h1F9: nat_print = 8'h00;
        10'h1FA: nat_print = 8'h00;
        10'h1FB: nat_print = 8'h00;
        10'h1FC: nat_print = 8'h00;
        10'h1FD: nat_print = 8'h00;
        10'h1FE: nat_print = 8'h00;
        10'h1FF: nat_print = 8'h00;
        10'h200: nat_print = 8'h00;
        10'h201: nat_print = 8'h00;
        10'h202: nat_print = 8'h00;
        10'h203: nat_print = 8'h00;
        10'h204: nat_print = 8'h00;
        10'h205: nat_print = 8'h00;
        10'h206: nat_print = 8'h00;
        10'h207: nat_print = 8'h00;
        10'h208: nat_print = 8'h00;
        10'h209: nat_print = 8'h00;
        10'h20A: nat_print = 8'h00;
        10'h20B: nat_print = 8'h00;
        10'h20C: nat_print = 8'h00;
        10'h20D: nat_print = 8'h00;
        10'h20E: nat_print = 8'h00;
        10'h20F: nat_print = 8'h00;
        10'h210: nat_print = 8'h00;
        10'h211: nat_print = 8'h00;
        10'h212: nat_print = 8'h00;
        10'h213: nat_print = 8'h00;
        10'h214: nat_print = 8'h00;
        10'h215: nat_print = 8'h00;
        10'h216: nat_print = 8'h00;
        10'h217: nat_print = 8'h00;
        10'h218: nat_print = 8'h00;
        10'h219: nat_print = 8'h00;
        10'h21A: nat_print = 8'h00;
        10'h21B: nat_print = 8'h00;
        10'h21C: nat_print = 8'h00;
        10'h21D: nat_print = 8'h00;
        10'h21E: nat_print = 8'h00;
        10'h21F: nat_print = 8'h00;
        10'h220: nat_print = 8'h00;
        10'h221: nat_print = 8'h00;
        10'h222: nat_print = 8'h00;
        10'h223: nat_print = 8'h00;
        10'h224: nat_print = 8'h00;
        10'h225: nat_print = 8'h00;
        10'h226: nat_print = 8'h00;
        10'h227: nat_print = 8'h00;
        10'h228: nat_print = 8'h00;
        10'h229: nat_print = 8'h00;
        10'h22A: nat_print = 8'h00;
        10'h22B: nat_print = 8'h00;
        10'h22C: nat_print = 8'h00;
        10'h22D: nat_print = 8'h00;
        10'h22E: nat_print = 8'h00;
        10'h22F: nat_print = 8'h00;
        10'h230: nat_print = 8'h00;
        10'h231: nat_print = 8'h00;
        10'h232: nat_print = 8'h00;
        10'h233: nat_print = 8'h00;
        10'h234: nat_print = 8'h00;
        10'h235: nat_print = 8'h00;
        10'h236: nat_print = 8'h00;
        10'h237: nat_print = 8'h00;
        10'h238: nat_print = 8'h00;
        10'h239: nat_print = 8'h00;
        10'h23A: nat_print = 8'h00;
        10'h23B: nat_print = 8'h00;
        10'h23C: nat_print = 8'h00;
        10'h23D: nat_print = 8'h00;
        10'h23E: nat_print = 8'h00;
        10'h23F: nat_print = 8'h00;
        10'h240: nat_print = 8'h00;
        10'h241: nat_print = 8'h00;
        10'h242: nat_print = 8'h00;
        10'h243: nat_print = 8'h00;
        10'h244: nat_print = 8'h00;
        10'h245: nat_print = 8'h00;
        10'h246: nat_print = 8'h00;
        10'h247: nat_print = 8'h00;
        10'h248: nat_print = 8'h00;
        10'h249: nat_print = 8'h00;
        10'h24A: nat_print = 8'h00;
        10'h24B: nat_print = 8'h00;
        10'h24C: nat_print = 8'h00;
        10'h24D: nat_print = 8'h00;
        10'h24E: nat_print = 8'h00;
        10'h24F: nat_print = 8'h00;
        10'h250: nat_print = 8'h00;
        10'h251: nat_print = 8'h00;
        10'h252: nat_print = 8'h00;
        10'h253: nat_print = 8'h00;
        10'h254: nat_print = 8'h00;
        10'h255: nat_print = 8'h00;
        10'h256: nat_print = 8'h00;
        10'h257: nat_print = 8'h00;
        10'h258: nat_print = 8'h00;
        10'h259: nat_print = 8'h00;
        10'h25A: nat_print = 8'h00;
        10'h25B: nat_print = 8'h00;
        10'h25C: nat_print = 8'h00;
        10'h25D: nat_print = 8'h00;
        10'h25E: nat_print = 8'h00;
        10'h25F: nat_print = 8'h00;
        10'h260: nat_print = 8'h00;
        10'h261: nat_print = 8'h00;
        10'h262: nat_print = 8'h00;
        10'h263: nat_print = 8'h00;
        10'h264: nat_print = 8'h00;
        10'h265: nat_print = 8'h00;
        10'h266: nat_print = 8'h00;
        10'h267: nat_print = 8'h00;
        10'h268: nat_print = 8'h00;
        10'h269: nat_print = 8'h00;
        10'h26A: nat_print = 8'h00;
        10'h26B: nat_print = 8'h00;
        10'h26C: nat_print = 8'h00;
        10'h26D: nat_print = 8'h00;
        10'h26E: nat_print = 8'h00;
        10'h26F: nat_print = 8'h00;
        10'h270: nat_print = 8'h00;
        10'h271: nat_print = 8'h00;
        10'h272: nat_print = 8'h00;
        10'h273: nat_print = 8'h00;
        10'h274: nat_print = 8'h00;
        10'h275: nat_print = 8'h00;
        10'h276: nat_print = 8'h00;
        10'h277: nat_print = 8'h00;
        10'h278: nat_print = 8'h00;
        10'h279: nat_print = 8'h00;
        10'h27A: nat_print = 8'h00;
        10'h27B: nat_print = 8'h00;
        10'h27C: nat_print = 8'h00;
        10'h27D: nat_print = 8'h00;
        10'h27E: nat_print = 8'h00;
        10'h27F: nat_print = 8'h00;
        10'h280: nat_print = 8'h00;
        10'h281: nat_print = 8'h00;
        10'h282: nat_print = 8'h00;
        10'h283: nat_print = 8'h00;
        10'h284: nat_print = 8'h00;
        10'h285: nat_print = 8'h00;
        10'h286: nat_print = 8'h00;
        10'h287: nat_print = 8'h00;
        10'h288: nat_print = 8'h00;
        10'h289: nat_print = 8'h00;
        10'h28A: nat_print = 8'h00;
        10'h28B: nat_print = 8'h00;
        10'h28C: nat_print = 8'h00;
        10'h28D: nat_print = 8'h00;
        10'h28E: nat_print = 8'h00;
        10'h28F: nat_print = 8'h00;
        10'h290: nat_print = 8'h00;
        10'h291: nat_print = 8'h00;
        10'h292: nat_print = 8'h00;
        10'h293: nat_print = 8'h00;
        10'h294: nat_print = 8'h00;
        10'h295: nat_print = 8'h00;
        10'h296: nat_print = 8'h00;
        10'h297: nat_print = 8'h00;
        10'h298: nat_print = 8'h00;
        10'h299: nat_print = 8'h00;
        10'h29A: nat_print = 8'h00;
        10'h29B: nat_print = 8'h00;
        10'h29C: nat_print = 8'h00;
        10'h29D: nat_print = 8'h00;
        10'h29E: nat_print = 8'h00;
        10'h29F: nat_print = 8'h00;
        10'h2A0: nat_print = 8'h00;
        10'h2A1: nat_print = 8'h00;
        10'h2A2: nat_print = 8'h00;
        10'h2A3: nat_print = 8'h00;
        10'h2A4: nat_print = 8'h00;
        10'h2A5: nat_print = 8'h00;
        10'h2A6: nat_print = 8'h00;
        10'h2A7: nat_print = 8'h00;
        10'h2A8: nat_print = 8'h00;
        10'h2A9: nat_print = 8'h00;
        10'h2AA: nat_print = 8'h00;
        10'h2AB: nat_print = 8'h00;
        10'h2AC: nat_print = 8'h00;
        10'h2AD: nat_print = 8'h00;
        10'h2AE: nat_print = 8'h00;
        10'h2AF: nat_print = 8'h00;
        10'h2B0: nat_print = 8'h24;
        10'h2B1: nat_print = 8'h24;
        10'h2B2: nat_print = 8'h24;
        10'h2B3: nat_print = 8'h24;
        10'h2B4: nat_print = 8'h24;
        10'h2B5: nat_print = 8'h24;
        10'h2B6: nat_print = 8'h24;
        10'h2B7: nat_print = 8'h24;
        10'h2B8: nat_print = 8'h24;
        10'h2B9: nat_print = 8'h24;
        10'h2BA: nat_print = 8'h24;
        10'h2BB: nat_print = 8'h24;
        10'h2BC: nat_print = 8'h00;
        10'h2BD: nat_print = 8'h00;
        10'h2BE: nat_print = 8'h00;
        10'h2BF: nat_print = 8'h00;
        10'h2C0: nat_print = 8'h00;
        10'h2C1: nat_print = 8'h00;
        10'h2C2: nat_print = 8'h00;
        10'h2C3: nat_print = 8'h00;
        10'h2C4: nat_print = 8'h00;
        10'h2C5: nat_print = 8'h00;
        10'h2C6: nat_print = 8'h00;
        10'h2C7: nat_print = 8'h00;
        10'h2C8: nat_print = 8'h00;
        10'h2C9: nat_print = 8'h00;
        10'h2CA: nat_print = 8'h00;
        10'h2CB: nat_print = 8'h00;
        10'h2CC: nat_print = 8'h00;
        10'h2CD: nat_print = 8'h00;
        10'h2CE: nat_print = 8'h00;
        10'h2CF: nat_print = 8'h00;
        10'h2D0: nat_print = 8'h00;
        10'h2D1: nat_print = 8'h00;
        10'h2D2: nat_print = 8'h00;
        10'h2D3: nat_print = 8'h00;
        10'h2D4: nat_print = 8'h5B;
        10'h2D5: nat_print = 8'h00;
        10'h2D6: nat_print = 8'h00;
        10'h2D7: nat_print = 8'h5B;
        10'h2D8: nat_print = 8'h00;
        10'h2D9: nat_print = 8'h00;
        10'h2DA: nat_print = 8'h00;
        10'h2DB: nat_print = 8'h00;
        10'h2DC: nat_print = 8'h00;
        10'h2DD: nat_print = 8'h00;
        10'h2DE: nat_print = 8'h00;
        10'h2DF: nat_print = 8'h00;
        10'h2E0: nat_print = 8'h00;
        10'h2E1: nat_print = 8'h00;
        10'h2E2: nat_print = 8'h00;
        10'h2E3: nat_print = 8'h00;
        10'h2E4: nat_print = 8'h5C;
        10'h2E5: nat_print = 8'h00;
        10'h2E6: nat_print = 8'h00;
        10'h2E7: nat_print = 8'h5C;
        10'h2E8: nat_print = 8'h00;
        10'h2E9: nat_print = 8'h00;
        10'h2EA: nat_print = 8'h00;
        10'h2EB: nat_print = 8'h00;
        10'h2EC: nat_print = 8'h00;
        10'h2ED: nat_print = 8'h00;
        10'h2EE: nat_print = 8'h00;
        10'h2EF: nat_print = 8'h00;
        10'h2F0: nat_print = 8'h00;
        10'h2F1: nat_print = 8'h00;
        10'h2F2: nat_print = 8'h00;
        10'h2F3: nat_print = 8'h00;
        10'h2F4: nat_print = 8'h5D;
        10'h2F5: nat_print = 8'h00;
        10'h2F6: nat_print = 8'h00;
        10'h2F7: nat_print = 8'h5D;
        10'h2F8: nat_print = 8'h00;
        10'h2F9: nat_print = 8'h00;
        10'h2FA: nat_print = 8'h00;
        10'h2FB: nat_print = 8'h00;
        10'h2FC: nat_print = 8'h00;
        10'h2FD: nat_print = 8'h00;
        10'h2FE: nat_print = 8'h00;
        10'h2FF: nat_print = 8'h00;
        10'h300: nat_print = 8'h00;
        10'h301: nat_print = 8'h00;
        10'h302: nat_print = 8'h00;
        10'h303: nat_print = 8'h00;
        10'h304: nat_print = 8'h7B;
        10'h305: nat_print = 8'h00;
        10'h306: nat_print = 8'h00;
        10'h307: nat_print = 8'h7B;
        10'h308: nat_print = 8'h00;
        10'h309: nat_print = 8'h00;
        10'h30A: nat_print = 8'h00;
        10'h30B: nat_print = 8'h00;
        10'h30C: nat_print = 8'h00;
        10'h30D: nat_print = 8'h00;
        10'h30E: nat_print = 8'h00;
        10'h30F: nat_print = 8'h00;
        10'h310: nat_print = 8'h00;
        10'h311: nat_print = 8'h00;
        10'h312: nat_print = 8'h00;
        10'h313: nat_print = 8'h00;
        10'h314: nat_print = 8'h7C;
        10'h315: nat_print = 8'h00;
        10'h316: nat_print = 8'h00;
        10'h317: nat_print = 8'h7C;
        10'h318: nat_print = 8'h00;
        10'h319: nat_print = 8'h00;
        10'h31A: nat_print = 8'h00;
        10'h31B: nat_print = 8'h00;
        10'h31C: nat_print = 8'h00;
        10'h31D: nat_print = 8'h00;
        10'h31E: nat_print = 8'h00;
        10'h31F: nat_print = 8'h00;
        10'h320: nat_print = 8'h00;
        10'h321: nat_print = 8'h00;
        10'h322: nat_print = 8'h00;
        10'h323: nat_print = 8'h00;
        10'h324: nat_print = 8'h7D;
        10'h325: nat_print = 8'h00;
        10'h326: nat_print = 8'h00;
        10'h327: nat_print = 8'h7D;
        10'h328: nat_print = 8'h00;
        10'h329: nat_print = 8'h00;
        10'h32A: nat_print = 8'h00;
        10'h32B: nat_print = 8'h00;
        10'h32C: nat_print = 8'h00;
        10'h32D: nat_print = 8'h00;
        10'h32E: nat_print = 8'h00;
        10'h32F: nat_print = 8'h00;
        10'h330: nat_print = 8'h25;
        10'h331: nat_print = 8'h25;
        10'h332: nat_print = 8'h25;
        10'h333: nat_print = 8'h25;
        10'h334: nat_print = 8'h25;
        10'h335: nat_print = 8'h25;
        10'h336: nat_print = 8'h25;
        10'h337: nat_print = 8'h25;
        10'h338: nat_print = 8'h25;
        10'h339: nat_print = 8'h25;
        10'h33A: nat_print = 8'h25;
        10'h33B: nat_print = 8'h25;
        10'h33C: nat_print = 8'h00;
        10'h33D: nat_print = 8'h00;
        10'h33E: nat_print = 8'h00;
        10'h33F: nat_print = 8'h00;
        10'h340: nat_print = 8'h26;
        10'h341: nat_print = 8'h26;
        10'h342: nat_print = 8'h26;
        10'h343: nat_print = 8'h26;
        10'h344: nat_print = 8'h26;
        10'h345: nat_print = 8'h26;
        10'h346: nat_print = 8'h26;
        10'h347: nat_print = 8'h26;
        10'h348: nat_print = 8'h26;
        10'h349: nat_print = 8'h26;
        10'h34A: nat_print = 8'h26;
        10'h34B: nat_print = 8'h26;
        10'h34C: nat_print = 8'h00;
        10'h34D: nat_print = 8'h00;
        10'h34E: nat_print = 8'h00;
        10'h34F: nat_print = 8'h00;
        10'h350: nat_print = 8'h27;
        10'h351: nat_print = 8'h27;
        10'h352: nat_print = 8'h27;
        10'h353: nat_print = 8'h27;
        10'h354: nat_print = 8'h27;
        10'h355: nat_print = 8'h27;
        10'h356: nat_print = 8'h27;
        10'h357: nat_print = 8'h27;
        10'h358: nat_print = 8'h27;
        10'h359: nat_print = 8'h27;
        10'h35A: nat_print = 8'h27;
        10'h35B: nat_print = 8'h27;
        10'h35C: nat_print = 8'h00;
        10'h35D: nat_print = 8'h00;
        10'h35E: nat_print = 8'h00;
        10'h35F: nat_print = 8'h00;
        10'h360: nat_print = 8'h5E;
        10'h361: nat_print = 8'h5E;
        10'h362: nat_print = 8'h5E;
        10'h363: nat_print = 8'h5E;
        10'h364: nat_print = 8'h5E;
        10'h365: nat_print = 8'h5E;
        10'h366: nat_print = 8'h5E;
        10'h367: nat_print = 8'h5E;
        10'h368: nat_print = 8'h5E;
        10'h369: nat_print = 8'h5E;
        10'h36A: nat_print = 8'h5E;
        10'h36B: nat_print = 8'h00;
        10'h36C: nat_print = 8'h00;
        10'h36D: nat_print = 8'h00;
        10'h36E: nat_print = 8'h00;
        10'h36F: nat_print = 8'h00;
        10'h370: nat_print = 8'h5F;
        10'h371: nat_print = 8'h5F;
        10'h372: nat_print = 8'h5F;
        10'h373: nat_print = 8'h5F;
        10'h374: nat_print = 8'h5F;
        10'h375: nat_print = 8'h5F;
        10'h376: nat_print = 8'h5F;
        10'h377: nat_print = 8'h5F;
        10'h378: nat_print = 8'h5F;
        10'h379: nat_print = 8'h5F;
        10'h37A: nat_print = 8'h5F;
        10'h37B: nat_print = 8'h5F;
        10'h37C: nat_print = 8'h00;
        10'h37D: nat_print = 8'h00;
        10'h37E: nat_print = 8'h00;
        10'h37F: nat_print = 8'h00;
        10'h380: nat_print = 8'h00;
        10'h381: nat_print = 8'h00;
        10'h382: nat_print = 8'h00;
        10'h383: nat_print = 8'h00;
        10'h384: nat_print = 8'h00;
        10'h385: nat_print = 8'h00;
        10'h386: nat_print = 8'h00;
        10'h387: nat_print = 8'h00;
        10'h388: nat_print = 8'h7C;
        10'h389: nat_print = 8'h00;
        10'h38A: nat_print = 8'h00;
        10'h38B: nat_print = 8'h00;
        10'h38C: nat_print = 8'h00;
        10'h38D: nat_print = 8'h00;
        10'h38E: nat_print = 8'h00;
        10'h38F: nat_print = 8'h00;
        10'h390: nat_print = 8'h00;
        10'h391: nat_print = 8'h00;
        10'h392: nat_print = 8'h00;
        10'h393: nat_print = 8'h00;
        10'h394: nat_print = 8'h00;
        10'h395: nat_print = 8'h00;
        10'h396: nat_print = 8'h00;
        10'h397: nat_print = 8'h00;
        10'h398: nat_print = 8'h5C;
        10'h399: nat_print = 8'h00;
        10'h39A: nat_print = 8'h00;
        10'h39B: nat_print = 8'h00;
        10'h39C: nat_print = 8'h00;
        10'h39D: nat_print = 8'h00;
        10'h39E: nat_print = 8'h00;
        10'h39F: nat_print = 8'h00;
        10'h3A0: nat_print = 8'h00;
        10'h3A1: nat_print = 8'h00;
        10'h3A2: nat_print = 8'h00;
        10'h3A3: nat_print = 8'h7E;
        10'h3A4: nat_print = 8'h00;
        10'h3A5: nat_print = 8'h00;
        10'h3A6: nat_print = 8'h00;
        10'h3A7: nat_print = 8'h00;
        10'h3A8: nat_print = 8'h00;
        10'h3A9: nat_print = 8'h00;
        10'h3AA: nat_print = 8'h00;
        10'h3AB: nat_print = 8'h00;
        10'h3AC: nat_print = 8'h00;
        10'h3AD: nat_print = 8'h00;
        10'h3AE: nat_print = 8'h00;
        10'h3AF: nat_print = 8'h00;
        10'h3B0: nat_print = 8'h00;
        10'h3B1: nat_print = 8'h00;
        10'h3B2: nat_print = 8'h00;
        10'h3B3: nat_print = 8'h00;
        10'h3B4: nat_print = 8'h00;
        10'h3B5: nat_print = 8'h00;
        10'h3B6: nat_print = 8'h00;
        10'h3B7: nat_print = 8'h00;
        10'h3B8: nat_print = 8'h7E;
        10'h3B9: nat_print = 8'h00;
        10'h3BA: nat_print = 8'h00;
        10'h3BB: nat_print = 8'h7C;
        10'h3BC: nat_print = 8'h00;
        10'h3BD: nat_print = 8'h00;
        10'h3BE: nat_print = 8'h00;
        10'h3BF: nat_print = 8'h00;
        10'h3C0: nat_print = 8'h00;
        10'h3C1: nat_print = 8'h00;
        10'h3C2: nat_print = 8'h00;
        10'h3C3: nat_print = 8'h00;
        10'h3C4: nat_print = 8'h00;
        10'h3C5: nat_print = 8'h00;
        10'h3C6: nat_print = 8'h00;
        10'h3C7: nat_print = 8'h00;
        10'h3C8: nat_print = 8'h00;
        10'h3C9: nat_print = 8'h00;
        10'h3CA: nat_print = 8'h00;
        10'h3CB: nat_print = 8'h40;
        10'h3CC: nat_print = 8'h00;
        10'h3CD: nat_print = 8'h00;
        10'h3CE: nat_print = 8'h00;
        10'h3CF: nat_print = 8'h00;
        10'h3D0: nat_print = 8'h00;
        10'h3D1: nat_print = 8'h00;
        10'h3D2: nat_print = 8'h00;
        10'h3D3: nat_print = 8'h00;
        10'h3D4: nat_print = 8'h00;
        10'h3D5: nat_print = 8'h00;
        10'h3D6: nat_print = 8'h00;
        10'h3D7: nat_print = 8'h00;
        10'h3D8: nat_print = 8'h00;
        10'h3D9: nat_print = 8'h00;
        10'h3DA: nat_print = 8'h00;
        10'h3DB: nat_print = 8'h5B;
        10'h3DC: nat_print = 8'h00;
        10'h3DD: nat_print = 8'h00;
        10'h3DE: nat_print = 8'h00;
        10'h3DF: nat_print = 8'h00;
        10'h3E0: nat_print = 8'h00;
        10'h3E1: nat_print = 8'h00;
        10'h3E2: nat_print = 8'h00;
        10'h3E3: nat_print = 8'h00;
        10'h3E4: nat_print = 8'h00;
        10'h3E5: nat_print = 8'h00;
        10'h3E6: nat_print = 8'h00;
        10'h3E7: nat_print = 8'h00;
        10'h3E8: nat_print = 8'h00;
        10'h3E9: nat_print = 8'h00;
        10'h3EA: nat_print = 8'h00;
        10'h3EB: nat_print = 8'h60;
        10'h3EC: nat_print = 8'h00;
        10'h3ED: nat_print = 8'h00;
        10'h3EE: nat_print = 8'h00;
        10'h3EF: nat_print = 8'h00;
        10'h3F0: nat_print = 8'h00;
        10'h3F1: nat_print = 8'h00;
        10'h3F2: nat_print = 8'h00;
        10'h3F3: nat_print = 8'h00;
        10'h3F4: nat_print = 8'h00;
        10'h3F5: nat_print = 8'h00;
        10'h3F6: nat_print = 8'h00;
        10'h3F7: nat_print = 8'h00;
        10'h3F8: nat_print = 8'h00;
        10'h3F9: nat_print = 8'h00;
        10'h3FA: nat_print = 8'h00;
        10'h3FB: nat_print = 8'h7B;
        10'h3FC: nat_print = 8'h00;
        10'h3FD: nat_print = 8'h00;
        10'h3FE: nat_print = 8'h00;
        10'h3FF: nat_print = 8'h00;
        default: nat_print = 8'h00;
      endcase
    end
  endfunction
  // ---- END GENERATED by font/tdv2200_national_from_rom.py ----

  //! U32 99E6: the byte the printer gets for a code stored with attribute
  //! block 1. 76 is a backslash in set 11 (5821 = 0B), else a space; codes
  //! 40 and up are a space; the rest go through the print table.
  function automatic [7:0] nat_back;
    input [7:0] code;
    input [3:0] col;
    begin
      if (code == 8'h76)       nat_back = (col == 4'hB) ? 8'h5C : 8'h20;
      else if (code >= 8'h40)  nat_back = 8'h20;
      else                     nat_back = nat_print(code[5:0], col);
    end
  endfunction

  //! The attribute an attribute mark gives (U93 25F2-265A), for a 7-bit
  //! byte 20-7E: 20-2F 02, 30-3F 08, 40-4F 01, 50-5F 04, 60-6F 0F, 70-7E 00.
  function automatic [3:0] mark_attr;
    input [7:0] v;
    begin
      mark_attr = (v < 8'h30) ? 4'h2
                : (v < 8'h40) ? 4'h8
                : (v < 8'h50) ? 4'h1
                : (v < 8'h60) ? 4'h4
                : (v < 8'h70) ? 4'hF : 4'h0;
    end
  endfunction

  //! The next tab stop after column `col` (from 0), else the last column:
  //! 9 S U32 9E99 (HT) walks the table from the column after the cursor and
  //! stops at the first '+' or at column 80.
  function automatic [7:0] tab_next;
    input [COLS-1:0] tabs;
    input [7:0]      col;
    integer i;
    reg found;
    begin
      tab_next = COLS[7:0] - 8'd1;
      found = 1'b0;
      for (i = 0; i < COLS; i = i + 1)
        if (!found && i > col && tabs[i]) begin
          tab_next = i[7:0];
          found = 1'b1;
        end
    end
  endfunction

  //! The tab stop before column `col`, else column 0: 9 S U32 9EB7 (CSI Z)
  //! walks back and stops at the first '+' or at column 1.
  function automatic [7:0] tab_prev;
    input [COLS-1:0] tabs;
    input [7:0]      col;
    integer i;
    begin
      tab_prev = 8'd0;
      for (i = 0; i < COLS; i = i + 1)
        if (i < col && tabs[i]) tab_prev = i[7:0];
    end
  endfunction

  //--------------------------------------------------------------------------
  // Blink phase - the TDV board's divider, not terminal_ctrl.v's square wave.
  //
  // blink_on is BLKFRQ: high for frames BLINK_HIGH_FROM .. +BLINK_HIGH_COUNT-1
  // of every BLINK_PERIOD (8 of 20). Blinking text shows while it is high;
  // the line cursor shows while it is LOW (TdvDisplay.cs BlinkPhase). At
  // reset the divider is at frame 0 (MCL clears U89), so the phase is low.
  //
  // cursor_enable is NOT gated by the blink here any more: on a TDV the
  // cursor's shape decides whether it blinks (line cursor blinks, block
  // cursor is steady), and text_screen.v draws the shape, so it needs the
  // plain "cursor on" plus the phase.
  //--------------------------------------------------------------------------

  reg [7:0] s_blink_count;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_blink_count <= 8'd0;
    end else if (ce && frame_end) begin
      if (s_blink_count == BLINK_PERIOD - 1) s_blink_count <= 8'd0;
      else s_blink_count <= s_blink_count + 8'd1;
    end
  end

  wire s_blink_on = (s_blink_count >= BLINK_HIGH_FROM) &&
                    (s_blink_count <  BLINK_HIGH_FROM + BLINK_HIGH_COUNT);

  assign cursor_enable = s_cursor_vis;
  assign blink_on      = s_blink_on;

  //--------------------------------------------------------------------------
  // Screen movers - identical mechanics to terminal_ctrl.v, no DECSTBM
  // region (a TDV capture has never shown one; the ring always covers the
  // whole screen, which is the same code path terminal_ctrl.v uses for its
  // no-region case).
  //--------------------------------------------------------------------------

  task automatic start_clear;
    input [7:0] r1; input [7:0] c1;
    input [7:0] r2; input [7:0] c2;
    begin
      s_cl_row  <= r1;
      s_cl_col  <= c1;
      s_cl_erow <= r2;
      s_cl_ecol <= c2;
      s_cl_keep <= 1'b0;
      s_cl_two  <= 1'b0;
      s_cl_data <= BLANK_CELL;
      s_ph      <= 2'd0;
      s_state   <= ST_CLEAR;
    end
  endtask

  //! Move `count` cells from (sr,sc) to (dr,dc), stepping backward when
  //! `back`, then erase (r1,c1)..(r2,c2). With nothing to move it is only
  //! the erase.
  task automatic start_move;
    input [7:0]  sr; input [7:0] sc;
    input [7:0]  dr; input [7:0] dc;
    input [10:0] count;
    input        back;
    input [7:0]  r1; input [7:0] c1;
    input [7:0]  r2; input [7:0] c2;
    begin
      s_mv_srow <= sr; s_mv_scol <= sc;
      s_mv_drow <= dr; s_mv_dcol <= dc;
      s_mv_left <= count;
      s_mv_back <= back;
      s_mv_cr1  <= r1; s_mv_cc1 <= c1;
      s_mv_cr2  <= r2; s_mv_cc2 <= c2;
      s_mv_keep <= 1'b0;
      if (count == 11'd0) start_clear(r1, c1, r2, c2);
      else s_state <= ST_MV_RD;
    end
  endtask

  //! The roll up (U32 955B). Afterwards, by Graphic Rendition: Attr. - the
  //! attribute walk starts again (9594); Underline - if the latch attribute
  //! is not 0, row 25 gets it (9570-957B, 014E; read in the ROM, NOT
  //! MEASURED); SGR - the line-width check (959F).
  task automatic scroll_up;
    begin
      top_row <= (top_row == ROWS - 1) ? 8'd0 : (top_row + 8'd1);
      walk_reset;
      s_chk_req <= 1'b1;  // 9583, Graphic Rendition SGR
      if (s_gr == 2'd1 && s_attr != 4'h0) begin
        s_af_pend <= 1'b1;
        s_af_row  <= ROWS[7:0] - 8'd1;
      end
      start_clear(ROWS[7:0] - 8'd1, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
    end
  endtask

  //! The roll down (ETB, U93 269A). Afterwards: the line-width check, then
  //! Attr. - the walk starts again; Underline - row 1 gets the latch
  //! attribute (26B0, 014E; read in the ROM, NOT MEASURED).
  task automatic scroll_down;
    begin
      top_row <= (top_row == 8'd0) ? (ROWS[7:0] - 8'd1) : (top_row - 8'd1);
      walk_reset;
      s_chk_req <= 1'b1;  // 26A4
      if (s_gr == 2'd1 && s_attr != 4'h0) begin
        s_af_pend <= 1'b1;
        s_af_row  <= 8'd0;
      end
      start_clear(8'd0, 8'd0, 8'd0, COLS[7:0] - 8'd1);
    end
  endtask

  //! Cursor down (LF, U93 257F); on row 25 the screen rolls up (955B),
  //! unless Roll / Page is Page (5F29, 258B): then nothing happens.
  //! MEASURED: sim/tdv_measured M-B-sm-47h-lf.
  //! Start the print of the cursor line (9918), `act` done after it.
  task automatic log_line;
    input [1:0] act;
    begin
      s_log_act  <= act;
      s_ps_one   <= 1'b1;
      s_rd_row   <= cursor_row;
      s_rd_col   <= 8'd0;
      s_ps_blank <= 7'd0;
      s_ps_st    <= 3'd1;
      s_state    <= ST_PS;
    end
  endtask

  //! LF (U93 257F): in Log mode the cursor line is printed first.
  task automatic do_index;
    begin
      if (s_sw_prn == 2'd2) log_line(2'd1);
      else do_index_now;
    end
  endtask

  task automatic do_index_now;
    begin
      s_chk_req <= 1'b1;  // 2588
      if (cursor_row != ROWS - 1) cursor_row <= cursor_row + 8'd1;
      else if (!s_sw_page) scroll_up;
    end
  endtask

  //! Cursor down (VT) and cursor up (FS) do NOT roll the picture at the
  //! edge. MEASURED on the 9 S firmware, factory set-up (RetroCore,
  //! tdv2200-9s-hardware-facts.md "Control codes from the host",
  //! 2026-12-06): VT on row 24 and FS on row 0 do nothing at all.
  task automatic do_down_stop;
    begin
      s_chk_req <= 1'b1;  // 2597
      if (cursor_row != ROWS - 1) cursor_row <= cursor_row + 8'd1;
    end
  endtask

  task automatic do_up_stop;
    begin
      s_chk_req <= 1'b1;  // 26F1
      if (cursor_row != 8'd0) cursor_row <= cursor_row - 8'd1;
    end
  endtask

  //! A printed character (U32 94AB): through the national table, stored,
  //! the cursor stepped.
  task automatic put_char;
    input [7:0] ch;
    begin
      put_cell(ch, 1'b1);
    end
  endtask

  //! The cursor step after a stored character (U32 94C8). No wrap: in the
  //! last column the cursor stays, and the next character overwrites it.
  //! MEASURED on the 9 S firmware, factory set-up (End of Line Wrap =
  //! Stop). On a double-width line (s_dbl) the cursor steps two cells
  //! while it is at column 77 or less (1-based, 94D6: 4D < column is the
  //! end), so it stops on column 79, the last double-width place.
  //! With End of Line Wrap On (5F23, 94E7) the cursor goes to column 1 of
  //! the next line instead; on row 25 the screen rolls up first (955B),
  //! unless Roll / Page is Page (5F29, 9502), where the cursor stays.
  //! MEASURED: sim/tdv_measured M-B-sm-36h-*, M-B-sm-47h-wrap25.
  task automatic step_cursor;
    begin
      step_cursor_do(1'b1);
    end
  endtask

  task automatic step_cursor_do;
    input log;
    begin
      if (s_dbl ? (cursor_col <= 8'd76) : (cursor_col != COLS - 1)) begin
        cursor_col <= cursor_col + (s_dbl ? 8'd2 : 8'd1);
      end else if (s_sw_eolwrap && log && s_sw_prn == 2'd2 &&
                   !(cursor_row == ROWS - 1 && s_sw_page)) begin
        log_line(2'd3);  // 94E7 / 9509: 9587 first
      end else if (s_sw_eolwrap) begin
        if (cursor_row != ROWS - 1) begin
          cursor_row <= cursor_row + 8'd1;
          cursor_col <= 8'd0;
          s_chk_req  <= 1'b1;  // 94FE
        end else if (!s_sw_page) begin
          scroll_up;
          cursor_col <= 8'd0;
        end
      end
    end
  endtask

  //! THE CELL is the 9 S's own two bytes, {attribute[7:0], character[7:0]},
  //! as the real terminal stores them (spec host-sequences.json; the 9 S
  //! attribute RAM is 8 bits wide, facts file). text_screen.v draws the
  //! character from U63 (bit 7 = character set 2, attribute bits 7-6 = the
  //! U63 block) and the attribute's low four bits through the U55 PROM.
  task automatic put_cell;
    input [7:0] ch;
    input       use_nat;  //! a plain printed byte: through the national table
    reg   [7:0] code;
    reg   [7:0] attr;
    reg   [3:0] low;
    begin
      ram_we    <= 1'b1;
      ram_waddr <= cell_addr(stored_row(top_row, cursor_row), cursor_col);
      // The attribute latch: the SGR value, or 0E on a double-width line
      // (U32 95DB sets it to 0E; 581C keeps the SGR value for later).
      low = s_pv_on ? 4'h0 : s_dbl ? 4'hE : s_attr;
      // The character code:
      //   - SS2 (ESC N): character set 2 = bit 7 set, for exactly THIS
      //     character (spec B-esc-4E: ESC N a stores E1/00);
      //   - ESC O: moved by 50h (see s_ss3_armed);
      //   - ESC A .. ESC L: the top two bits replaced (s_lset_code), the
      //     attribute's bits 7-6 from the letter (s_lset_attr);
      //   - a plain printed byte in 23-27, 40, 5B-60, 7B-7E: the national
      //     store table (U93 2B2C, row = the byte, column = 5821), stored
      //     with attribute 40 (0181 with A = 1, U32 94B3-94BF) - Norwegian
      //     DB / 5B is 02/40, the AE of U63 block 1 (spec B-high-DB);
      //   - otherwise the byte as received (ESC 6 does not change it:
      //     spec B-esc-36, ESC 6 a stores plain 61/00).
      // SS2, ESC O and ESC A-L store through U32 94C5, past the national
      // table (U93 28CE, 28F2, 2A1F).
      if (s_ss2_armed) begin
        code = (ch == 8'h20) ? ch : (ch | 8'h80);   // U93 28C3: 20 stays 20
        attr = {4'h0, low};
      end else if (s_ss3_armed) begin
        code = (ch == 8'h20) ? ch : (ch < 8'h50) ? (ch + 8'h50) : (ch - 8'h50);
        attr = {4'h0, low};
      end else if (s_lset_armed) begin
        code = ch - 8'h20 + {s_lset_code, 6'b0};
        attr = {s_lset_attr, 2'b00, low};
      end else if (use_nat && is_nat(ch)) begin
        code = nat_store(nat_row(ch), s_nat);
        attr = {4'h4, low};
      end else begin
        code = ch;
        attr = {4'h0, low};
      end
      ram_wdata    <= {attr, code};
      // The latch keeps (00A6): the cell is read first and its own low six
      // attribute bits go back with the character (U93 14AC-14BD). The
      // privacy text and a double-width line load the latch themselves.
      if (s_u_once && s_lat_keep && !s_pv_on) begin
        // Underline mode, a byte of A0-FE: 009D wrote 581D into the cell
        // just before, and the keeping latch leaves it there.
        ram_wdata <= {attr[7:6], 2'b00, s_u_so, code};
        step_cursor;
      end else if (s_lat_keep && !s_pv_on && !s_dbl) begin
        ram_we   <= 1'b0;
        s_keep_q <= {attr[7:6], code};
        s_rd_row <= cursor_row;
        s_rd_col <= cursor_col;
        s_ph     <= 2'd0;
        s_state  <= ST_KEEP;
      end else begin
        step_cursor;
      end
      s_ss2_armed  <= 1'b0;
      s_ss3_armed  <= 1'b0;
      s_lset_armed <= 1'b0;
    end
  endtask

  //! An attribute mark (U93 2601-2629): the cell gets character 10 + the
  //! attribute and attribute 0F (00A9 then 009D), the cursor steps as for a
  //! character (94C8). If the mark is before the place the attribute walk
  //! has reached, the walk starts again at the mark (U93 260D-2622).
  task automatic put_mark;
    input [3:0] a;
    begin
      ram_we    <= 1'b1;
      ram_waddr <= cell_addr(stored_row(top_row, cursor_row), cursor_col);
      ram_wdata <= {8'h0F, 4'h1, a};
      if (cursor_row < s_wk_row ||
          (cursor_row == s_wk_row && cursor_col < s_wk_col)) begin
        s_wk_row <= cursor_row;
        s_wk_col <= cursor_col;
        s_wk_c   <= {2'b00, a};
        s_wk_ph  <= 1'b0;
      end
      step_cursor;
    end
  endtask

  //! U32 9594: the attribute walk starts again at row 1 column 1 with
  //! attribute 0 (after EM, ETB, FF, a scroll from LF, and a change of
  //! Graphic Rendition).
  task automatic walk_reset;
    begin
      s_wk_row <= 8'd0;
      s_wk_col <= 8'd0;
      s_wk_c   <= 6'd0;
      s_wk_ph  <= 1'b0;
    end
  endtask

  //! U93 25DB: the attribute SO gives in Underline mode, from the Underline
  //! representation switch 5F2C (0-13): 0 gives 04, 1-4 give 00-03, 5-13
  //! give 05-0D.
  function automatic [3:0] urep_attr;
    input [3:0] r;
    begin
      urep_attr = (r == 4'd0) ? 4'h4 : (r < 4'd5) ? (r - 4'd1) : r;
    end
  endfunction

  //! U93 2442 on a double-width line: an absolute move takes column
  //! 2 x (column, at most 40) - 1, 1-based (2459-246C). From 0: 2 x min(c, 39).
  function automatic [7:0] dbl_col;
    input       dbl;
    input [7:0] c;
    begin
      dbl_col = !dbl ? c : (c > 8'd39) ? 8'd78 : {c[6:0], 1'b0};
    end
  endfunction

  //! Queue bytes for ST_OUTQ (up to 8) and go there.
  task automatic out_start;
    input [1:0] dst;
    input [3:0] n;
    input [4:0] ret;
    begin
      s_oq_ret <= ret;
      s_oq_dst <= dst;
      s_oq_n   <= n;
      s_oq_i   <= 4'd0;
      s_state  <= ST_OUTQ;
    end
  endtask

  task automatic reset_modes;
    begin
      top_row      <= 8'd0;
      cursor_col   <= 8'd0;
      cursor_row   <= 8'd0;
      s_cursor_vis <= 1'b1;
      rev_screen   <= 1'b0;
      s_attr       <= 4'h0;
      s_attr_sv    <= 5'h00;
      s_sgr_c      <= 4'h0;
      s_lset_armed <= 1'b0;
      s_lset_code  <= 2'b00;
      s_lset_attr  <= 2'b00;
      s_shift      <= 1'b0;
      s_ss2_armed  <= 1'b0;
      s_ss3_armed  <= 1'b0;
      s_pending    <= 1'b0;
      s_dbl        <= 1'b0;
      s_chk_req    <= 1'b0;
      s_chk_bs     <= 1'b0;
      s_chk_pv     <= 1'b0;
      s_cl2_pend   <= 1'b0;
      leds         <= 4'b0000;
      p_state      <= P_GROUND;
    end
  endtask

  //--------------------------------------------------------------------------
  // CSI final dispatch. A/B/C/D (cursor moves), G/d (CHA/VPA), H/f (CUP),
  // J (ED), K (EL) and m (SGR) are the base ECMA-48/VT100 set, ported from
  // terminal_ctrl.v - see the AP_CHA/AP_VPA declaration above for why: a
  // type-93 line speaks this same base set, confirmed on real hardware
  // for A/B/C/D (SINTRAN's cursor-move ECHO for a TDV keypress) and for m
  // (the captured PED startup's own "ESC[2;7m" dim-reverse status line).
  // Every other final, INCLUDING every h/l mode set/reset (mode 62 among
  // them, "function unknown" per the real TDV2200 termcap's own init
  // string) is the existing `default: ;` - swallowed, never printed,
  // never corrupts parser state. That is deliberate: it is what lets an
  // unknown mode number arrive safely instead of needing to be enumerated
  // first, and it is also why DECSTBM/scroll-region CSI (`r`) and the DEC
  // private modes stay out - no capture has shown TDV mode using them.
  //--------------------------------------------------------------------------

  task automatic dispatch_csi;
    input [7:0] fin;
    reg [7:0] n;     // the count: the FIRST parameter, 0 or none = 1 (9 S U93 39EF)
    reg [7:0] m;     // cells from the cursor to the end of the line
    reg [7:0] k;     // rows from the cursor row to the bottom
    reg [8:0] lin;   // ECH: the last erased cell, as columns past the cursor's line start
    reg [7:0] erow, ecol;
    reg [1:0] g;     // CSI h / l: Graphic Rendition after the parameters
    reg       e;     // CSI h / l: Extended Control after the parameters
    reg [3:0] ur;    // CSI h / l: Underline representation after the parameters
    reg [1:0] pm, ff;  // CSI h / l: Printer mode and Printer form-feed
    reg [7:0] r1;    // CSI L / M with Vertical Editing: rows down to the cursor row
    reg [7:0] rr, cc;  // CSI 6 n: the cursor, counted from 1
    reg       dk;    // the cursor line is double width (Graphic Rendition SGR)
    reg [7:0] nc;    // CSI @ / P: the cells to insert or delete
    integer   i;
    begin
      n = par_or(s_par[0], 8'd1);
      dk = (s_gr == 2'd2) && s_dbl;
      // U93 38CA: on a double-width line the count is doubled (RLCA).
      nc = dk ? {n[6:0], n[7]} : n;
      m = COLS[7:0] - cursor_col;
      k = ROWS[7:0] - cursor_row;
      r1 = cursor_row + 8'd1;
      lin = {1'b0, cursor_col} + {1'b0, n} - 9'd1;
      if      (lin >= 9'd320) begin erow = cursor_row + 8'd4; ecol = lin[7:0] - 8'd64; end  // 320 = 256 + 64
      else if (lin >= 9'd240) begin erow = cursor_row + 8'd3; ecol = lin - 9'd240; end
      else if (lin >= 9'd160) begin erow = cursor_row + 8'd2; ecol = lin - 9'd160; end
      else if (lin >= 9'd80)  begin erow = cursor_row + 8'd1; ecol = lin - 9'd80;  end
      else                    begin erow = cursor_row;        ecol = lin[7:0];     end
      if (erow >= ROWS) begin erow = ROWS[7:0] - 8'd1; ecol = COLS[7:0] - 8'd1; end
      case (fin)
        // The editing functions, finals read from the table at 9 S U93 34B0.
        // The routines' state tests were read for Graphic Rendition SGR
        // (5F24 = 2) on a normal-width and on a double-width line, and
        // for Vertical Editing (5F2E, 0 as booted - MEASURED) Off and On.
        // With Graphic Rendition Attr. the firmware scans for a 1x
        // attribute cell first (38A6 / 3912); that scan is not in the
        // core (BUGS.md T1.13).
        // The cells left behind are erased to 00/00, as the spec shows.
        //
        // @ (3895) inserts n blank cells at the cursor; the rest of the line
        // moves right and what passes column 80 is lost (the region ends at
        // the start of the next row, 38B7). P (389A) deletes n cells; the
        // rest of the line moves left and blanks come in at the end.
        "@": begin
          if (nc >= m) start_clear(cursor_row, cursor_col, cursor_row, COLS[7:0] - 8'd1);
          else start_move(cursor_row, COLS[7:0] - 8'd1 - nc,
                          cursor_row, COLS[7:0] - 8'd1,
                          {3'd0, m - nc}, 1'b1,
                          cursor_row, cursor_col, cursor_row, cursor_col + nc - 8'd1);
          if (dk) begin s_mv_keep <= 1'b1; s_cl_keep <= 1'b1; end
        end
        "P": begin
          if (nc >= m) start_clear(cursor_row, cursor_col, cursor_row, COLS[7:0] - 8'd1);
          else start_move(cursor_row, cursor_col + nc,
                          cursor_row, cursor_col,
                          {3'd0, m - nc}, 1'b0,
                          cursor_row, COLS[7:0] - nc, cursor_row, COLS[7:0] - 8'd1);
          if (dk) begin s_mv_keep <= 1'b1; s_cl_keep <= 1'b1; end
        end
        // On a double-width line (38C2) the count is doubled and the
        // firmware's mode is 1: the cells that come in blank keep their
        // attribute (MEASURED: M-B-dw-ich, M-B-dw-dch). The cells that
        // move are moved whole here, attribute bits 7-6 with the
        // character; whether the firmware moves those bits on a
        // double-width line was not read out and is NOT MEASURED (BUGS.md
        // T1.13).
        // L (3901) inserts n blank lines at the cursor row, the lines below
        // move down and those that pass row 25 are lost; M (3906) deletes n
        // lines and blank lines come in at the bottom. The count is limited
        // to the rows left (39AD). The cursor does not move (spec B-csi-4C,
        // B-csi-4D).
        // With Vertical Editing On (5F2E, 3976) the lines worked on are row
        // 1 down to the cursor row instead (count limited to that many):
        // L moves them UP, the top ones are lost and blank lines come in at
        // the cursor row; M moves them DOWN and blank lines come in at the
        // top. MEASURED: sim/tdv_measured M-B-sm-7h-*.
        "L", "M": s_chk_req <= 1'b1;  // 39C4
        default: ;
      endcase
      case (fin)
        "L": if (s_sw_vedit) begin
               if (n >= r1) start_clear(8'd0, 8'd0, cursor_row, COLS[7:0] - 8'd1);
               else start_move(n, 8'd0, 8'd0, 8'd0,
                               {3'd0, r1 - n} * 11'd80, 1'b0,
                               r1 - n, 8'd0, cursor_row, COLS[7:0] - 8'd1);
             end
             else if (n >= k) start_clear(cursor_row, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
             else start_move(ROWS[7:0] - 8'd1 - n, COLS[7:0] - 8'd1,
                             ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1,
                             {3'd0, k - n} * 11'd80, 1'b1,
                             cursor_row, 8'd0, cursor_row + n - 8'd1, COLS[7:0] - 8'd1);
        "M": if (s_sw_vedit) begin
               if (n >= r1) start_clear(8'd0, 8'd0, cursor_row, COLS[7:0] - 8'd1);
               else start_move(cursor_row - n, COLS[7:0] - 8'd1, cursor_row, COLS[7:0] - 8'd1,
                               {3'd0, r1 - n} * 11'd80, 1'b1,
                               8'd0, 8'd0, n - 8'd1, COLS[7:0] - 8'd1);
             end
             else if (n >= k) start_clear(cursor_row, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
             else start_move(cursor_row + n, 8'd0,
                             cursor_row, 8'd0,
                             {3'd0, k - n} * 11'd80, 1'b0,
                             ROWS[7:0] - n, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
        // X (363E) erases n cells from the cursor on, going on into the next
        // rows and stopping at the end of the screen; the cursor stays.
        // The attribute is written 00 too. MEASURED: after CSI 7 m ABCD CR,
        // CSI 2 X leaves 00/00 in the first two cells (sim/tdv_measured
        // M-B-ech-attr).
        // With Graphic Rendition SGR (3652) the erase goes cell by cell
        // and looks at each new row's first cell: on a double-width row it
        // writes every second cell and keeps the attribute (ST_ECH).
        // MEASURED: M-B-dw-ech.
        "X": if (s_gr == 2'd2) begin
          s_rd_row   <= cursor_row;
          s_rd_col   <= cursor_col;
          s_ech_left <= n;
          s_ech_dbl  <= s_dbl;
          s_ph       <= 2'd0;
          s_state    <= ST_ECH;
        end else start_clear(cursor_row, cursor_col, erow, ecol);
        // Z (3A11) goes back to the tab stop before the cursor, else column
        // 1 (9EB7); it takes no count (CSI 2 Z = CSI Z, spec B-csi-2-5A).
        // On a double-width line (3A1F) the column is halved first and
        // doubled after. MEASURED: M-B-dw-cbt.
        "Z": if (s_dbl) cursor_col <= {tab_prev(s_tabs, {1'b0, cursor_col[7:1]}), 1'b0};
             else cursor_col <= tab_prev(s_tabs, cursor_col);
        // g (3A3C): no parameter or 0 clears the stop at the cursor (9EFE),
        // 3 clears every stop (9F08), any other value does nothing.
        "g": begin
          if (s_par[0] == 8'd0) s_tabs[cursor_col] <= 1'b0;
          else if (s_par[0] == 8'd3) s_tabs <= {COLS{1'b0}};
        end

        "A": begin s_pending<=1'b0; s_ap_kind<=AP_CUU; s_ap_phase<=1'b0; s_state<=ST_APPLY; end
        "B": begin s_pending<=1'b0; s_ap_kind<=AP_CUD; s_ap_phase<=1'b0; s_state<=ST_APPLY; end
        "C": begin s_pending<=1'b0; s_ap_kind<=AP_CUF; s_ap_phase<=1'b0; s_state<=ST_APPLY; end
        "D": begin s_pending<=1'b0; s_ap_kind<=AP_CUB; s_ap_phase<=1'b0; s_state<=ST_APPLY; end
        // G (CHA), d (VPA) and f (HVP) do nothing on the 9 S: final G's slot
        // in the table at 9 S U93 34B0 is 28B5 (nothing), and of the
        // lower-case finals only g n h l m i are handled (9 S U93 350D).
        // Spec B-csi-47, B-csi-64, B-csi-66, B-cup-12-40f. AP_CHA/AP_VPA
        // stay in ST_APPLY but nothing starts them any more.

        "H": begin
          s_pending  <= 1'b0;
          s_ap_kind  <= AP_CUP;
          s_ap_phase <= 1'b0;
          s_state    <= ST_APPLY;
        end

        // m (3B3A): nothing unless Graphic Rendition is SGR. The parameter
        // list is walked one per clock (AP_SGR).
        "m": if (s_gr == 2'd2) begin
          s_ap_kind <= AP_SGR;
          s_ap_idx  <= 3'd0;
          s_sgr_c   <= 4'h0;
          if (s_npar == 3'd0) s_npar <= 3'd1;  // no params = SGR 0 (reset)
          s_state   <= ST_APPLY;
        end

        // J (3735) and K (372F) act on parameter 0, 1 and 2 only (373E).
        // On a double-width line (376F, 37EB) the part on the cursor line is
        // erased with mode 1 - character 00, the attribute kept - and for J
        // the other rows as usual. With 2 the line or the screen is erased
        // whole and the line-width check follows (3874, 3883).
        // MEASURED: M-B-dw-el0, -el1, -el2, -ed2.
        "J": begin
          s_pending <= 1'b0;
          case (s_par[0])
            8'd1: if (dk) begin
              start_clear(cursor_row, 8'd0, cursor_row, cursor_col);
              s_cl_keep <= 1'b1;
              if (cursor_row != 8'd0) begin
                s_cl2_pend <= 1'b1; s_cl2_r1 <= 8'd0; s_cl2_r2 <= cursor_row - 8'd1;
              end
            end else start_clear(8'd0, 8'd0, cursor_row, cursor_col);
            8'd2: begin
              start_clear(8'd0, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
              s_chk_req <= 1'b1;
            end
            8'd0: if (dk) begin
              start_clear(cursor_row, cursor_col, cursor_row, COLS[7:0] - 8'd1);
              s_cl_keep <= 1'b1;
              if (cursor_row != ROWS - 1) begin
                s_cl2_pend <= 1'b1; s_cl2_r1 <= cursor_row + 8'd1; s_cl2_r2 <= ROWS[7:0] - 8'd1;
              end
            end else start_clear(cursor_row, cursor_col,
                                 ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
            default: ;
          endcase
        end

        "K": begin
          s_pending <= 1'b0;
          case (s_par[0])
            8'd1: begin
              start_clear(cursor_row, 8'd0, cursor_row, cursor_col);
              if (dk) s_cl_keep <= 1'b1;
            end
            8'd2: begin
              start_clear(cursor_row, 8'd0, cursor_row, COLS[7:0] - 8'd1);
              s_chk_req <= 1'b1;
            end
            8'd0: begin
              start_clear(cursor_row, cursor_col, cursor_row, COLS[7:0] - 8'd1);
              if (dk) s_cl_keep <= 1'b1;
            end
            default: ;
          endcase
        end

        // h (3AC3) and l (3B30): each parameter is looked up in the table
        // at U32 91BA (see s_sw_vedit for the list): h adds one to that
        // set-up byte unless it is at its last choice, l sets it to 0; a
        // number that is not in the table is passed over. Afterwards (3B03)
        // Extended Control Off and Graphic Rendition SGR together become
        // Attr., and if Graphic Rendition is not what it was before the
        // sequence: the screen is erased and the cursor goes home (0109),
        // the attribute latch goes to its keep state (00A6), the line is
        // normal width (23F1) and the attribute walk starts again (9594).
        // PED starts with CSI 62;62 h: Attr. -> Underline -> SGR.
        // MEASURED: sim/tdv_measured M-B-gr-*, M-B-sm-*.
        "h", "l": begin
          g  = s_gr;
          e  = s_ext;
          ur = s_sw_urep;
          pm = s_sw_prn;
          ff = s_sw_ff;
          for (i = 0; i < 4; i = i + 1) begin
            if (i < s_npar) begin
              case (s_par[i])
                8'd7:  s_sw_vedit   <= (fin == "h");
                8'd31: s_sw_bolwrap <= (fin == "h");
                8'd32: s_sw_crlf    <= (fin == "h");
                8'd36: s_sw_eolwrap <= (fin == "h");
                8'd47: s_sw_page    <= (fin == "h");
                8'd56: ur = (fin == "l") ? 4'd0 : (ur == 4'd13) ? 4'd13 : (ur + 4'd1);
                8'd62: g  = (fin == "l") ? 2'd0 : (g == 2'd2) ? 2'd2 : (g + 2'd1);
                8'd66: e  = (fin == "h");
                8'd69: pm = (fin == "l") ? 2'd0 : (pm == 2'd2) ? 2'd2 : (pm + 2'd1);
                8'd72: ff = (fin == "l") ? 2'd0 : (ff == 2'd3) ? 2'd3 : (ff + 2'd1);
                default: ;
              endcase
            end
          end
          if (!e && g == 2'd2) g = 2'd0;
          s_ext     <= e;
          s_gr      <= g;
          s_sw_urep <= ur;
          s_sw_prn  <= pm;
          s_sw_ff   <= ff;
          if (g != s_gr) begin
            walk_reset;
            s_lat_keep <= 1'b1;
            s_dbl      <= 1'b0;
            cursor_row <= 8'd0;
            cursor_col <= 8'd0;
            s_chk_req  <= 1'b0;
            start_clear(8'd0, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
          end
        end

        // n (3A77): 6 n sends the cursor place, ESC [ rr ; cc R, both
        // counted from 1 and two digits each, through 842A. On a
        // double-width line the column is (column + 1) / 2. Any other
        // parameter does nothing.
        "n": if (s_npar != 3'd0 && s_par[0] == 8'd6) begin
          rr = cursor_row + 8'd1;
          cc = s_dbl ? ((cursor_col + 8'd2) >> 1) : (cursor_col + 8'd1);
          s_oq[0] <= 8'h1B;
          s_oq[1] <= "[";
          s_oq[2] <= "0" + rr / 8'd10;
          s_oq[3] <= "0" + rr % 8'd10;
          s_oq[4] <= ";";
          s_oq[5] <= "0" + cc / 8'd10;
          s_oq[6] <= "0" + cc % 8'd10;
          s_oq[7] <= "R";
          out_start(D_REPLY, 4'd8, ST_RUN);
        end

        // i (3BAC): no parameter or 0 copies the screen to the printer
        // (U32 9923, ST_PS); 5 sends the host bytes to the printer until
        // ESC [ 4 i (P_PRN). Any other parameter does nothing.
        // Nothing at all in Printer mode Log (3BAC, 5F28 = 2). MEASURED:
        // M-B-prn-69hh.
        "i": if (s_sw_prn != 2'd2) begin
          if (s_par[0] == 8'd0) begin
            s_ps_one <= 1'b0;
            s_ps_st <= 3'd0;
            s_state <= ST_PS;
          end else if (s_par[0] == 8'd5) begin
            s_prn_k <= 2'd0;
            p_state <= P_PRN;
          end
        end

        // U (34F0) chooses the national set, the column of the tables at
        // 2A2C and 9A16 (RAM 5821): the first parameter n (none or 0 = 1,
        // 39EF) gives column n - 1 for 1-16, 20 gives back the set the
        // terminal is set up with (5F36), every other value does nothing.
        // Columns 12-15 of the store table hold 00 for every letter.
        // MEASURED: sim/tdv_measured M-B-nat-*.
        "U": begin
          if (n == 8'd20) s_nat <= national ? 4'd0 : 4'd4;
          else if (n < 8'd17) s_nat <= n[3:0] - 4'd1;
        end

        default: ;  // every ND-private final: swallowed

      endcase
    end
  endtask

  //--------------------------------------------------------------------------
  // Main sequencer
  //--------------------------------------------------------------------------

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_state   <= ST_CLEAR;
      s_cl_row  <= 8'd0;
      s_cl_col  <= 8'd0;
      s_cl_erow <= ROWS[7:0] - 8'd1;
      s_cl_ecol <= COLS[7:0] - 8'd1;
      ram_we    <= 1'b0;
      ram_waddr <= {AWIDTH{1'b0}};
      ram_wdata <= BLANK_CELL;
      bell      <= 1'b0;
      s_wr_hold <= 1'b0;
      s_wr_char <= 8'd0;
      s_npar    <= 3'd0;
      s_priv    <= 1'b0;
      s_ign     <= 1'b0;
      s_escint  <= 8'd0;
      s_dle_row <= 7'd0;
      s_ovf     <= 1'b0;
      s_par[0]  <= 8'd0; s_par[1] <= 8'd0; s_par[2] <= 8'd0; s_par[3] <= 8'd0;
      s_cp_dst  <= 8'd0; s_cp_col <= 8'd0; s_cp_down <= 1'b0;
      s_ap_kind <= AP_CUP; s_ap_phase <= 1'b0; s_ap_idx <= 3'd0;
      s_ap_row_q <= 8'd0; s_ap_col_q <= 8'd0;
      dbg_saw_esc6 <= 1'b0;
      s_mv_srow <= 8'd0; s_mv_scol <= 8'd0; s_mv_drow <= 8'd0; s_mv_dcol <= 8'd0;
      s_mv_left <= 11'd0; s_mv_back <= 1'b0;
      s_mv_cr1 <= 8'd0; s_mv_cc1 <= 8'd0; s_mv_cr2 <= 8'd0; s_mv_cc2 <= 8'd0;
      s_tabs    <= {COLS{1'b1}};
      s_ext      <= ext_ctrl;
      s_gr       <= ext_ctrl ? 2'd2 : 2'd0;
      s_nat      <= national ? 4'd0 : 4'd4;
      s_ext_in_q <= ext_ctrl;
      s_nat_in_q <= national;
      s_pv_on    <= 1'b0;
      s_sw_vedit <= 1'b0; s_sw_bolwrap <= 1'b0; s_sw_crlf <= 1'b0;
      s_sw_eolwrap <= 1'b0; s_sw_page <= 1'b0; s_sw_urep <= 4'd2;
      s_sw_prn <= 2'd0; s_sw_ff <= 2'd0; s_pv_page <= 1'b0;
      // U32 9605, called at start-up: the latch in its keep state (00A6),
      // 581D from the Underline representation, 5823 = 0.
      s_lat_keep <= 1'b1; s_keep_q <= 10'd0;
      s_u_so <= urep_attr(4'd2); s_u_cur <= 4'h0;
      s_af_pend <= 1'b0; s_af_row <= 8'd0;
      s_chk_req <= 1'b0; s_chk_bs <= 1'b0; s_chk_pv <= 1'b0;
      s_log_act <= 2'd0; s_ps_one <= 1'b0;
      s_cl_keep <= 1'b0; s_cl_two <= 1'b0; s_cl_data <= BLANK_CELL;
      s_cl2_pend <= 1'b0; s_cl2_r1 <= 8'd0; s_cl2_r2 <= 8'd0;
      s_mv_keep <= 1'b0; s_ech_left <= 8'd0; s_ech_dbl <= 1'b0;
      s_wk_row <= 8'd0; s_wk_col <= 8'd0; s_wk_c <= 6'd0; s_wk_ph <= 1'b0;
      s_rd_row <= 8'd0; s_rd_col <= 8'd0; s_ph <= 2'd0;
      s_dw_e   <= 8'd0; s_dw_cell <= 16'd0;
      s_oq_n <= 4'd0; s_oq_i <= 4'd0; s_oq_dst <= D_REPLY; s_oq_ret <= ST_RUN;
      s_out_valid <= 1'b0; s_out_data <= 8'd0; s_out_dst <= D_REPLY;
      s_prn_k  <= 2'd0;
      s_pv_col <= 8'd0; s_pv_crow <= 8'd0; s_pv_ccol <= 8'd0; s_pv_q <= 16'd0;
      s_ps_st <= 3'd0; s_ps_blank <= 7'd0; s_ps_sp <= 7'd0; s_ps_char <= 8'd0;
      reset_modes;
    end else if (ce) begin
      ram_we  <= 1'b0;
      bell    <= 1'b0;
      s_wk_ph <= 1'b0;  // the walk reads only on two idle clocks in a row
      // A byte of 80h or more is handled by its 7-bit value (U32 2333,
      // 7-bit value to 5814); what that value does depends on Graphic
      // Rendition, see P_GROUND.
      s_b = byte_data[7] ? {1'b0, byte_data[6:0]} : byte_data;
      s_u_once = 1'b0;

      // The operator set the terminal up again: the run-time flags follow.
      if (ext_ctrl != s_ext_in_q) begin
        s_ext_in_q <= ext_ctrl;
        s_ext      <= ext_ctrl;
        s_gr       <= ext_ctrl ? 2'd2 : 2'd0;
        walk_reset;
      end
      if (national != s_nat_in_q) begin
        s_nat_in_q <= national;
        s_nat      <= national ? 4'd0 : 4'd4;
      end

      case (s_state)

        //----------------------------------------------------------------
        ST_CLEAR: begin
          if (s_cl_keep && s_ph == 2'd0) begin
            s_ph <= 2'd1;  // the cell is read first
          end else begin
            s_ph      <= 2'd0;
            ram_we    <= 1'b1;
            ram_waddr <= cell_addr(stored_row(top_row, s_cl_row), s_cl_col);
            ram_wdata <= s_cl_keep ? {2'b00, ram_rdata2[13:8], 8'h00} : s_cl_data;

            if (s_cl_row == s_cl_erow && s_cl_col == s_cl_ecol) begin
              s_state <= ST_RUN;
              if (s_cl2_pend) begin
                s_cl2_pend <= 1'b0;
                start_clear(s_cl2_r1, 8'd0, s_cl2_r2, COLS[7:0] - 8'd1);
              end else if (s_af_pend) begin
                s_af_pend <= 1'b0;
                s_rd_row  <= s_af_row;
                s_rd_col  <= 8'd0;
                s_ph      <= 2'd0;
                s_state   <= ST_AFILL;
              end
            end else if (s_cl_col == COLS - 1) begin
              s_cl_col <= 8'd0;
              s_cl_row <= s_cl_row + 8'd1;
            end else begin
              s_cl_col <= s_cl_col + (s_cl_two ? 8'd2 : 8'd1);
            end
          end
        end

        //----------------------------------------------------------------
        ST_COPY_RD: begin
          s_state <= ST_COPY_WR;
        end

        ST_COPY_WR: begin
          ram_we    <= 1'b1;
          ram_waddr <= cell_addr(stored_row(top_row, s_cp_dst), s_cp_col);
          ram_wdata <= ram_rdata2;

          if (s_cp_col != COLS - 1) begin
            s_cp_col <= s_cp_col + 8'd1;
            s_state  <= ST_COPY_RD;
          end else begin
            s_cp_col <= 8'd0;
            s_cp_dst <= s_cp_dst + 8'd1;
            s_state  <= ST_COPY_RD;
          end
        end

        //----------------------------------------------------------------
        // The cell mover (CSI @ P L M): one cell per two clocks.
        //----------------------------------------------------------------
        ST_MV_RD: begin
          s_state <= ST_MV_WR;
        end

        ST_MV_WR: begin
          ram_we    <= 1'b1;
          ram_waddr <= cell_addr(stored_row(top_row, s_mv_drow), s_mv_dcol);
          ram_wdata <= ram_rdata2;
          if (s_mv_back) begin
            if (s_mv_scol == 8'd0) begin s_mv_scol <= COLS[7:0] - 8'd1; s_mv_srow <= s_mv_srow - 8'd1; end
            else s_mv_scol <= s_mv_scol - 8'd1;
            if (s_mv_dcol == 8'd0) begin s_mv_dcol <= COLS[7:0] - 8'd1; s_mv_drow <= s_mv_drow - 8'd1; end
            else s_mv_dcol <= s_mv_dcol - 8'd1;
          end else begin
            if (s_mv_scol == COLS - 1) begin s_mv_scol <= 8'd0; s_mv_srow <= s_mv_srow + 8'd1; end
            else s_mv_scol <= s_mv_scol + 8'd1;
            if (s_mv_dcol == COLS - 1) begin s_mv_dcol <= 8'd0; s_mv_drow <= s_mv_drow + 8'd1; end
            else s_mv_dcol <= s_mv_dcol + 8'd1;
          end
          s_mv_left <= s_mv_left - 11'd1;
          if (s_mv_left == 11'd1) begin
            start_clear(s_mv_cr1, s_mv_cc1, s_mv_cr2, s_mv_cc2);
            if (s_mv_keep) s_cl_keep <= 1'b1;
          end
          else s_state <= ST_MV_RD;
        end

        //----------------------------------------------------------------
        // Deferred cursor-move commit for AP_CUP/CUU/CUD/CUF/CUB/CHA/VPA
        // (two-phase, see the declaration above for why), OR the SGR
        // parameter walk for AP_SGR (one param per clock, same shape as
        // terminal_ctrl.v's AP_SGR/AP_MODE/AP_LED).
        //----------------------------------------------------------------
        ST_APPLY: begin : apply
          reg [8:0] ap_sum;

          if (s_ap_kind != AP_SGR) begin
            if (!s_ap_phase) begin
              if (s_ap_kind == AP_CUP) begin
                // CUP (9 S U93 3623) takes the LAST parameter as the column
                // and the one before it as the row (row 1 when there is
                // none): CSI 5 H = row 1, column 5. No parameter, or a last
                // parameter of 0, homes. Both held from 1 here.
                if (s_npar == 3'd0 || s_par[s_npar[1:0] - 2'd1] == 8'd0) begin
                  s_ap_row_q <= 8'd1;
                  s_ap_col_q <= 8'd1;
                end else begin
                  s_ap_col_q <= s_par[s_npar[1:0] - 2'd1];
                  s_ap_row_q <= (s_npar >= 3'd2) ? s_par[s_npar[1:0] - 2'd2] : 8'd1;
                end
              end else begin
                s_ap_row_q <= par_or(s_par[0], 8'd1);
                s_ap_col_q <= par_or(s_par[1], 8'd1);
              end
              s_ap_phase <= 1'b1;
            end else begin
              s_state <= ST_RUN;
              // Every move goes through 9 S U93 2442: it moves only to row
              // 1-25 and column 1-80, otherwise the cursor does not move at
              // all - no clamping to the edge (the core clamped until
              // 09-DEC-2026). cursor_row/col here are from 0.
              case (s_ap_kind)
                AP_CUP: begin
                  if (s_ap_row_q != 8'd0 && s_ap_row_q <= ROWS &&
                      s_ap_col_q != 8'd0 && s_ap_col_q <= COLS) begin
                    cursor_row <= s_ap_row_q - 8'd1;
                    cursor_col <= dbl_col(s_dbl, s_ap_col_q - 8'd1);
                    s_chk_req  <= 1'b1;
                  end
                end
                // CUU/CUD (9 S U93 35D3/35E8) refuse a count of 25 or more,
                // CUF/CUB (35FB/360E) 80 or more; a smaller count that
                // would leave the screen is refused by 2442.
                // Each goes through 2442 with the new place: on a
                // double-width line the column is doubled there, also
                // when only the row changed, and the line-width check
                // follows. MEASURED: M-B-dw-cuf3, -cub1, -two-rows.
                AP_CUU: if (s_ap_row_q < 8'd25 && s_ap_row_q <= cursor_row) begin
                  cursor_row <= cursor_row - s_ap_row_q;
                  cursor_col <= dbl_col(s_dbl, cursor_col);
                  s_chk_req  <= 1'b1;
                end
                AP_CUD: begin
                  ap_sum = {1'b0, cursor_row} + {1'b0, s_ap_row_q};
                  if (s_ap_row_q < 8'd25 && ap_sum < ROWS) begin
                    cursor_row <= ap_sum[7:0];
                    cursor_col <= dbl_col(s_dbl, cursor_col);
                    s_chk_req  <= 1'b1;
                  end
                end
                AP_CUF: begin
                  ap_sum = {1'b0, cursor_col} + {1'b0, s_ap_row_q};
                  if (s_ap_row_q < 8'd80 && ap_sum < COLS) begin
                    cursor_col <= dbl_col(s_dbl, ap_sum[7:0]);
                    s_chk_req  <= 1'b1;
                  end
                end
                AP_CUB: if (s_ap_row_q < 8'd80 && s_ap_row_q <= cursor_col) begin
                  cursor_col <= dbl_col(s_dbl, cursor_col - s_ap_row_q);
                  s_chk_req  <= 1'b1;
                end
                AP_CHA: cursor_col <=
                    (s_ap_row_q <= COLS) ? (s_ap_row_q - 8'd1) : (COLS[7:0] - 8'd1);
                AP_VPA: cursor_row <=
                    (s_ap_row_q <= ROWS) ? (s_ap_row_q - 8'd1) : (ROWS[7:0] - 8'd1);
                default: ;
              endcase
            end
          end else if (s_ap_idx >= s_npar) begin
            // The 9 S SGR (U93 3B3A, only with Graphic Rendition SGR): the
            // attribute is built from 0 at EVERY CSI m - each parameter that
            // is in the table at 3BA1 ORs its value in (0: 00, 2 low
            // intensity: 02, 4 underline: 04, 5 blink: 08, 7 inverse: 01),
            // a parameter that is not in it is passed over. So CSI 7 m then
            // CSI 4 m leaves underline alone, CSI 5;0 m is blink, and CSI 22 m
            // (not in the table) gives attribute 00. A result of 0E or 0F is
            // thrown away and the attribute stays as it was (3B62-3B6A;
            // CSI 2;4;5;7 m changes nothing). Otherwise the value goes to
            // 581C and, on a normal-width line (581B = 48), to the attribute
            // latch (00A3); on a double-width line the latch keeps 0E and
            // 581C is put in when the cursor leaves the line (959F).
            // MEASURED: sim/tdv_measured M-B-sgr-*.
            if (s_sgr_c != 4'hE && s_sgr_c != 4'hF) begin
              if (!s_dbl) begin s_attr <= s_sgr_c; s_lat_keep <= 1'b0; end
              s_attr_sv <= {1'b0, s_sgr_c};
            end
            s_state <= ST_RUN;
          end else begin
            // The parameters are read from the LAST one back to the first
            // (39F7: index 5858 counts down), which matters for 8 and 50.
            s_ap_idx <= s_ap_idx + 3'd1;
            case (s_par[s_npar[1:0] - 2'd1 - s_ap_idx[1:0]])
              8'd2:  s_sgr_c <= s_sgr_c | 4'h2;
              8'd4:  s_sgr_c <= s_sgr_c | 4'h4;
              8'd5:  s_sgr_c <= s_sgr_c | 4'h8;
              8'd7:  s_sgr_c <= s_sgr_c | 4'h1;
              // 8 (3B7C): 0F at once, the parameters after it are not read.
              8'd8: begin
                if (!s_dbl) begin s_attr <= 4'hF; s_lat_keep <= 1'b0; end
                s_attr_sv <= 5'h0F;
                s_state   <= ST_RUN;
              end
              // 50 (3B81): the attribute latch goes to its keep state (00A6,
              // see s_lat_keep) and 581C becomes 10; the parameters after it
              // are not read.
              8'd50: begin
                s_lat_keep <= 1'b1;
                s_attr_sv  <= 5'h10;
                s_state   <= ST_RUN;
              end
              default: ;  // 0 is in the table with value 0; the others are not in it
            endcase
          end
        end

        //----------------------------------------------------------------
        // 014E on one row: every cell's attribute bits 5-0 become the latch
        // attribute, bits 7-6 and the character stay.
        //----------------------------------------------------------------
        ST_AFILL: begin
          case (s_ph)
            2'd0: s_ph <= 2'd1;   // the erase's last write lands
            2'd1: s_ph <= 2'd2;   // the RAM takes the address
            default: begin
              ram_we    <= 1'b1;
              ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), s_rd_col);
              ram_wdata <= {ram_rdata2[15:14], 2'b00, s_attr, ram_rdata2[7:0]};
              s_ph      <= 2'd1;
              if (s_rd_col == COLS - 1) s_state <= ST_RUN;
              else s_rd_col <= s_rd_col + 8'd1;
            end
          endcase
        end

        //----------------------------------------------------------------
        // A character written while the latch keeps: the cell's own low six
        // attribute bits, the character's bits 7-6, then the cursor step.
        //----------------------------------------------------------------
        ST_KEEP: begin
          if (s_ph == 2'd0) s_ph <= 2'd1;
          else begin
            s_ph      <= 2'd0;
            ram_we    <= 1'b1;
            ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), s_rd_col);
            ram_wdata <= {s_keep_q[9:8], ram_rdata2[13:8], s_keep_q[7:0]};
            s_state   <= ST_RUN;
            step_cursor;
          end
        end

        //----------------------------------------------------------------
        // Bytes out: s_oq[0 .. s_oq_n-1] to port s_oq_dst, one at a time,
        // each held until its port takes it, then back to s_oq_ret.
        //----------------------------------------------------------------
        ST_OUTQ: begin
          if (!s_out_valid) begin
            s_out_valid <= 1'b1;
            s_out_dst   <= s_oq_dst;
            s_out_data  <= s_oq[s_oq_i[2:0]];
          end else if (s_out_ready) begin
            if (s_oq_i + 4'd1 == s_oq_n) begin
              s_out_valid <= 1'b0;
              s_state     <= s_oq_ret;
            end else begin
              s_oq_i     <= s_oq_i + 4'd1;
              s_out_data <= s_oq[s_oq_i[2:0] + 3'd1];
            end
          end
        end

        //----------------------------------------------------------------
        // The line-width check (U32 959F, Graphic Rendition SGR only).
        // The cursor cell has attribute 0E (bits 5-0):
        //   - the line was normal: the latch gets 0E, column c becomes
        //     2c - 1 (column 1 stays, at most 79), the line is double;
        //   - it was double already: column 80 becomes 79.
        // Otherwise: the latch gets the attribute of the last CSI m back
        // (581C; 10 = its keep state), and if the line was double the
        // column becomes (c + 1) / 2 and the line is normal.
        // MEASURED: M-B-dw-leave-*, M-B-dw-enter-*.
        //----------------------------------------------------------------
        ST_CHK: begin
          if (s_ph == 2'd0) s_ph <= 2'd1;
          else begin
            s_ph      <= 2'd0;
            s_chk_req <= 1'b0;
            s_chk_bs  <= 1'b0;
            s_chk_pv  <= 1'b0;
            s_state   <= ST_RUN;
            if (ram_rdata2[13:8] == 6'h0E) begin
              if (!s_dbl) begin
                if (!s_chk_pv)
                  cursor_col <= (cursor_col >= 8'd39) ? 8'd78 : {cursor_col[6:0], 1'b0};
                s_dbl <= 1'b1;
              end else if (cursor_col == 8'd79) cursor_col <= 8'd78;
            end else begin
              if (s_attr_sv[4]) s_lat_keep <= 1'b1;
              else begin s_attr <= s_attr_sv[3:0]; s_lat_keep <= 1'b0; end
              if (s_dbl) begin
                cursor_col <= s_chk_bs ? 8'd79 : {1'b0, cursor_col[7:1]};
                s_dbl      <= 1'b0;
              end
            end
          end
        end

        //----------------------------------------------------------------
        // CSI X, Graphic Rendition SGR (U93 3652). Cell by cell from the
        // cursor: on a normal row character 00 and attribute 00, the next
        // cell; on a double-width row character 00 with the attribute
        // kept, two cells on. At the end of a row it goes on in column 1 of
        // the next one and reads that cell: attribute 0E means the row is
        // double width (367C). It stops after the count or after row 25.
        //----------------------------------------------------------------
        ST_ECH: begin
          case (s_ph)
            2'd0: s_ph <= 2'd1;
            2'd1: begin
              ram_we    <= 1'b1;
              ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), s_rd_col);
              ram_wdata <= s_ech_dbl ? {2'b00, ram_rdata2[13:8], 8'h00} : 16'h0000;
              s_ech_left <= s_ech_left - 8'd1;
              s_ph       <= 2'd0;
              if (s_ech_left == 8'd1) s_state <= ST_RUN;
              else if (s_rd_col >= (s_ech_dbl ? 8'd78 : 8'd79)) begin
                if (s_rd_row == ROWS - 1) s_state <= ST_RUN;
                else begin
                  s_rd_row <= s_rd_row + 8'd1;
                  s_rd_col <= 8'd0;
                  s_ph     <= 2'd2;
                end
              end else s_rd_col <= s_rd_col + (s_ech_dbl ? 8'd2 : 8'd1);
            end
            2'd2: s_ph <= 2'd3;
            default: begin
              s_ech_dbl <= (ram_rdata2[13:8] == 6'h0E);
              s_ph      <= 2'd1;
            end
          endcase
        end

        //----------------------------------------------------------------
        // ESC # 5 (U93 27AF): cell e (1-40) gets the character and
        // attribute bits 7-6 of cell 2e - 1 with attribute bits 5-0 = 00
        // (the latch is loaded with 00 for it, 27BF), cells 41-80 get
        // 00/00; the cursor column becomes (c + 1) / 2 and the line is
        // normal (95C3). The latch stays 00 until the next line-width
        // check. MEASURED: M-B-dw-esc5, M-B-dw-esc5-cr.
        //----------------------------------------------------------------
        ST_DW5: begin
          if (s_ph == 2'd0) s_ph <= 2'd1;
          else begin
            s_ph      <= 2'd0;
            ram_we    <= 1'b1;
            ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), s_dw_e);
            ram_wdata <= {ram_rdata2[15:14], 6'h00, ram_rdata2[7:0]};
            if (s_dw_e == 8'd39) begin
              cursor_col <= {1'b0, cursor_col[7:1]};
              s_dbl      <= 1'b0;
              s_attr     <= 4'h0;
              s_lat_keep <= 1'b0;
              start_clear(s_rd_row, 8'd40, s_rd_row, COLS[7:0] - 8'd1);
            end else begin
              s_dw_e   <= s_dw_e + 8'd1;
              s_rd_col <= {s_dw_e[6:0] + 7'd1, 1'b0};
            end
          end
        end

        //----------------------------------------------------------------
        // ESC # 6 (U93 27FE): from column 40 down to column 1 (from 1),
        // cell 2e gets a space with bits 7-6 of its attribute 0, and cell
        // 2e-1 the character and bits 7-6 of cell e; then the low bits of
        // the whole row become 0E, bits 7-6 kept (014E keeps them
        // when 0181 was called with B = 1, as it is at 2837; U93 1443). The firmware
        // writes each cell twice (character, then attribute); here each
        // cell is written once with the value it ends with. Then the
        // cursor column is doubled (at most column 79 from 1) and the line
        // is double width (95DB, 581B = 41).
        //----------------------------------------------------------------
        ST_DW: begin
          case (s_ph)
            2'd0: s_ph <= 2'd1;
            2'd1: begin
              s_dw_cell <= ram_rdata2;
              ram_we    <= 1'b1;
              ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), {s_dw_e[6:0], 1'b1});
              ram_wdata <= {8'h0E, 8'h20};
              s_ph      <= 2'd2;
            end
            default: begin
              ram_we    <= 1'b1;
              ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), {s_dw_e[6:0], 1'b0});
              ram_wdata <= {s_dw_cell[15:14], 6'h0E, s_dw_cell[7:0]};
              s_ph      <= 2'd0;
              if (s_dw_e == 8'd0) begin
                cursor_col <= (cursor_col >= 8'd39) ? 8'd78 : {cursor_col[6:0], 1'b0};
                s_dbl      <= 1'b1;
                s_state    <= ST_RUN;
              end else begin
                s_dw_e   <= s_dw_e - 8'd1;
                s_rd_col <= s_dw_e - 8'd1;
              end
            end
          endcase
        end

        //----------------------------------------------------------------
        // ESC ^ (U93 2746): columns 1-79 of row 25 saved (01B7), all 80
        // erased to 00/00 (0106); then the cursor to row 25 column 1 for
        // the message (589E). 5F29 (Roll / Page) is saved and set to Page
        // there too, so that the message cannot roll the screen.
        //----------------------------------------------------------------
        ST_PVS: begin
          if (s_ph == 2'd0) s_ph <= 2'd1;
          else begin
            s_ph <= 2'd0;
            // the cell goes into s_pv_buf here: see the block after this one
            ram_we    <= 1'b1;
            ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), s_rd_col);
            ram_wdata <= 16'h0000;
            if (s_rd_col == COLS - 1) begin
              cursor_row <= ROWS[7:0] - 8'd1;
              cursor_col <= 8'd0;
              s_pending  <= 1'b0;
              s_pv_on    <= 1'b1;
              s_dbl      <= 1'b0;  // 276B
              p_state    <= P_PRIV;
              s_state    <= ST_RUN;
            end else begin
              s_rd_col <= s_rd_col + 8'd1;
            end
          end
        end

        // ESC \ ends the message; the 9 S then waits for keyboard code FB
        // (U93 293E-2946), Ctrl + CLEAR, and handles no host byte.
        ST_PVW: begin
          if (privacy_clear) begin
            s_rd_row <= ROWS[7:0] - 8'd1;
            s_rd_col <= 8'd0;
            s_state  <= ST_PVR;
          end
        end

        // Row 25 columns 1-79 put back (16DF), the cursor too (58A0).
        ST_PVR: begin
          ram_we    <= 1'b1;
          ram_waddr <= cell_addr(stored_row(top_row, s_rd_row), s_rd_col);
          ram_wdata <= s_pv_buf[s_rd_col[6:0]];
          if (s_rd_col == 8'd78) begin
            cursor_row <= s_pv_crow;
            cursor_col <= s_pv_ccol;
            s_sw_page  <= s_pv_page;  // 2992
            // The attribute latch again (2955-298C): Attr. - its keep
            // state (00A6); Underline - 5823; SGR - 581C, or the keep
            // state when 581C is 10, or 0E and a double-width line when
            // the cursor cell has attribute 0E (2960; done in ST_CHK).
            if (s_gr == 2'd0) s_lat_keep <= 1'b1;
            else if (s_gr == 2'd1) begin s_attr <= s_u_cur; s_lat_keep <= 1'b0; end
            else begin s_chk_req <= 1'b1; s_chk_pv <= 1'b1; end
            s_pv_on    <= 1'b0;
            s_state    <= ST_RUN;
          end else begin
            s_rd_col <= s_rd_col + 8'd1;
          end
        end

        //----------------------------------------------------------------
        // CSI i: the screen to the printer (U32 9923 / 994B). CR first;
        // then each row, each cell: a cell is blank when attribute bits 7-6
        // are 2 or 3, or the low six bits are 0F, or (bits 7-6 are 0 and
        // the character is below 21 or 80 and up). Blank cells are counted
        // and sent as spaces only before the next character that is sent,
        // so blanks at the end of a row are never sent. A character with
        // attribute bits 7-6 = 1 goes back through the print table
        // (nat_back). CR LF after each row.
        // Printer form-feed (5F2F, CSI 72 h / l): with its bit 0 set a form
        // feed goes before the CR, with bit 1 one after the last row (992C,
        // 993E). As booted it is 0 (MEASURED, RAM dump). In Log mode the
        // same loop prints the cursor line alone, with no CR before it
        // (9918), and then does the function that waited (s_log_act).
        //----------------------------------------------------------------
        ST_PS: begin : ps
          reg [15:0] c;
          c = ram_rdata2;
          case (s_ps_st)
            3'd0: begin
              s_rd_row   <= 8'd0;
              s_rd_col   <= 8'd0;
              s_ps_blank <= 7'd0;
              s_ps_st    <= 3'd1;
              if (s_sw_ff[0]) begin
                s_oq[0] <= 8'h0C;
                s_oq[1] <= 8'h0D;
                out_start(D_PRN, 4'd2, ST_PS);
              end else begin
                s_oq[0] <= 8'h0D;
                out_start(D_PRN, 4'd1, ST_PS);
              end
            end
            3'd1: s_ps_st <= 3'd2;  // the RAM takes the address
            3'd2: begin
              if (c[15] || c[13:8] == 6'h0F ||
                  (c[15:14] == 2'b00 && (c[7:0] < 8'h21 || c[7]))) begin
                s_ps_blank <= s_ps_blank + 7'd1;
                s_ps_st    <= 3'd4;
              end else begin
                s_ps_char <= (c[15:14] == 2'b01) ? nat_back(c[7:0], s_nat) : c[7:0];
                s_ps_st   <= 3'd3;
              end
            end
            3'd3: begin
              if (s_ps_blank != 7'd0) begin
                s_ps_blank <= s_ps_blank - 7'd1;
                s_oq[0]    <= 8'h20;
              end else begin
                s_oq[0] <= s_ps_char;
                s_ps_st <= 3'd4;
              end
              out_start(D_PRN, 4'd1, ST_PS);
            end
            3'd4: begin
              if (s_rd_col == COLS - 1) begin
                s_rd_col   <= 8'd0;
                s_rd_row   <= s_rd_row + 8'd1;
                s_ps_blank <= 7'd0;
                s_ps_st    <= (s_ps_one || s_rd_row == ROWS - 1) ? 3'd5 : 3'd1;
                s_oq[0]    <= 8'h0D;
                s_oq[1]    <= 8'h0A;
                out_start(D_PRN, 4'd2, ST_PS);
              end else begin
                s_rd_col <= s_rd_col + 8'd1;
                s_ps_st  <= 3'd1;
              end
            end
            3'd5: begin
              s_ps_st <= 3'd6;
              if (!s_ps_one && s_sw_ff[1]) begin
                s_oq[0] <= 8'h0C;
                out_start(D_PRN, 4'd1, ST_PS);
              end
            end
            default: begin
              s_state  <= ST_RUN;
              s_ps_one <= 1'b0;
              if (s_ps_one) begin
                case (s_log_act)
                  2'd1: do_index_now;
                  2'd2: scroll_up;
                  default: step_cursor_do(1'b0);
                endcase
              end
            end
          endcase
        end

        //----------------------------------------------------------------
        ST_RUN: begin
          if (s_wr_hold) begin
            s_wr_hold <= 1'b0;
            put_char(s_wr_char);
          end else if (byte_valid) begin

            //--------------------------------------------------------------
            // RAW-BYTE-CAPTURE states first: P_DLE1/P_DLE2 (the two binary
            // cursor-addressing bytes) and P_DCS (the soft-key programming
            // payload) must see EVERY byte value literally, including ones
            // below 0x20 - a row/column byte or a payload byte is routinely
            // < 0x20 and must NOT be reinterpreted as a C0 control. This is
            // checked before the general C0 dispatch below, which otherwise
            // would steal those bytes (found by the testbench: DLE's own
            // row/col bytes, and the DCS terminator's own ESC, were both
            // being caught here first).
            //--------------------------------------------------------------
            if (p_state == P_DLE1) begin
              // Bit 7 of the row and column bytes is dropped (DLE 83 82 =
              // DLE 03 02); a row or column out of range after that is
              // ignored, no masking to 5 bits and no clamping (9 S U93,
              // research notes 2026-12-09). The row used to be masked to
              // 5 bits, which moved the cursor for DLE 20 20 / 40 40.
              s_dle_row <= byte_data[6:0];
              p_state   <= P_DLE2;
            end else if (p_state == P_DLE2) begin
              p_state    <= P_GROUND;
              s_pending  <= 1'b0;
              // Out of range (row above 24 or column above 79 after the
              // masking): the WHOLE command is ignored and the cursor stays.
              // MEASURED on the 9 S firmware, 2026-12-06 (row 1F, column 60).
              // It used to clamp to the last row/column instead.
              if (s_dle_row < ROWS[6:0] && byte_data[6:0] < COLS[6:0]) begin
                cursor_row <= {1'b0, s_dle_row};
                cursor_col <= dbl_col(s_dbl, {1'b0, byte_data[6:0]});  // 267E -> 2442
                s_chk_req  <= 1'b1;
              end
            end else if (p_state == P_TAKE) begin
              p_state <= P_GROUND;
              // Which bytes are stored is per sequence (see s_ss2_armed,
              // s_ss3_armed, s_lset_armed); put_cell turns the byte into the
              // code. A byte that is dropped clears the choice.
              if (s_lset_armed ||
                  (s_ss2_armed && byte_data >= 8'h20 && byte_data < 8'h7F) ||
                  (s_ss3_armed && (byte_data == 8'h20 ||
                                   (byte_data >= 8'h30 && byte_data < 8'h70)))) begin
                put_char(byte_data);
              end else begin
                s_ss2_armed  <= 1'b0;
                s_ss3_armed  <= 1'b0;
                s_lset_armed <= 1'b0;
              end
            end else if (p_state == P_SO &&
                         !(s_b < 8'h20 && byte_data != 8'h1B)) begin
              // SO with Attr. (U93 25C2): ESC and 7F are passed over, every
              // other byte of 20 and up (bit 7 dropped) is a mark (25F2).
              // A C0 byte falls through to the C0 dispatch below, which
              // ends the SO loop; SI (0F) does nothing else there.
              if (byte_data != 8'h1B && s_b != 8'h7F) put_mark(mark_attr(s_b));
            end else if (p_state == P_ESCOFF && byte_data == "Q") begin
              // ESC Q with Extended Control Off turns it on (U93 26D9).
              // Any other byte after the ESC is handled as a new byte (see
              // P_GROUND, which P_ESCOFF shares).
              p_state <= P_GROUND;
              s_ext   <= 1'b1;
            end else if (p_state == P_HASH) begin
              // The byte after ESC #, read raw (U93 27A4). 6 makes the line
              // double width if it is not already (27FE), 5 makes a
              // double-width line normal again (27AF), every other byte
              // does nothing.
              p_state <= P_GROUND;
              if (byte_data == "6" && !s_dbl) begin
                s_rd_row <= cursor_row;
                s_rd_col <= 8'd39;
                s_dw_e   <= 8'd39;
                s_ph     <= 2'd0;
                s_state  <= ST_DW;
              end
              if (byte_data == "5" && s_dbl) begin
                s_rd_row <= cursor_row;
                s_rd_col <= 8'd0;
                s_dw_e   <= 8'd0;
                s_ph     <= 2'd0;
                s_state  <= ST_DW5;
              end
            end else if (p_state == P_PRIV) begin
              // The privacy message text (U93 28F5): ESC starts the end,
              // bytes below 20 and from 7F up are passed over, the others
              // go through the national table to row 25 (put_cell, with
              // attribute 0 while s_pv_on).
              if (byte_data == 8'h1B) p_state <= P_PRIV_ESC;
              else if (byte_data >= 8'h20 && byte_data < 8'h7F) put_cell(byte_data, 1'b1);
            end else if (p_state == P_PRIV_ESC) begin
              // ESC \ ends the text (U93 2936). After an ESC any other byte
              // is handled as message text again.
              // MEASURED: sim/tdv_measured M-B-pv-esc-c, -esc-esc, -esc-csi.
              if (byte_data == 8'h5C) begin
                p_state <= P_GROUND;
                s_state <= ST_PVW;
              end else if (byte_data == 8'h1B) begin
                p_state <= P_PRIV_ESC;
              end else begin
                p_state <= P_PRIV;
                if (byte_data >= 8'h20 && byte_data < 8'h7F) put_cell(byte_data, 1'b1);
              end
            end else if (p_state == P_PRN) begin
              // CSI 5 i: every host byte to the printer until ESC [ 4 i
              // (U93 3BC6). A part of that end that is not followed by the
              // rest is sent as it came.
              case (s_prn_k)
                2'd0: if (byte_data == 8'h1B) s_prn_k <= 2'd1;
                      else begin s_oq[0] <= byte_data; out_start(D_PRN, 4'd1, ST_RUN); end
                2'd1: if (byte_data == "[") s_prn_k <= 2'd2;
                      else begin
                        s_prn_k <= 2'd0;
                        s_oq[0] <= 8'h1B; s_oq[1] <= byte_data;
                        out_start(D_PRN, 4'd2, ST_RUN);
                      end
                2'd2: if (byte_data == "4") s_prn_k <= 2'd3;
                      else begin
                        s_prn_k <= 2'd0;
                        s_oq[0] <= 8'h1B; s_oq[1] <= "["; s_oq[2] <= byte_data;
                        out_start(D_PRN, 4'd3, ST_RUN);
                      end
                default: if (byte_data == "i") begin
                        s_prn_k <= 2'd0;
                        p_state <= P_GROUND;
                      end else begin
                        s_prn_k <= 2'd0;
                        s_oq[0] <= 8'h1B; s_oq[1] <= "["; s_oq[2] <= "4";
                        s_oq[3] <= byte_data;
                        out_start(D_PRN, 4'd4, ST_RUN);
                      end
              endcase
            end else if (p_state == P_GFX) begin
              // US with the graphics board: every byte goes to it as 82 and
              // the 7-bit byte (U32 97A9), until CAN, which shows the
              // cursor again and returns to text (97B0, 0046).
              if (byte_data == 8'h18) begin
                p_state      <= P_GROUND;
                s_cursor_vis <= 1'b1;
              end else begin
                s_oq[0] <= 8'h82;
                s_oq[1] <= {1'b0, byte_data[6:0]};
                out_start(D_GFX, 4'd2, ST_RUN);
              end
            end else if (p_state == P_DCS) begin
              if (byte_data == 8'h1B) p_state <= P_DCS_ESC;
              // else: still inside the DCS payload, discard the byte.
            end else if (p_state == P_DCS_ESC) begin
              if (byte_data == 8'h5C) p_state <= P_GROUND;  // ST - done (0x5C = backslash; 8'hXX not "\\", which Quartus' lexer rejects)
              else p_state <= P_DCS;  // not the terminator, keep skipping

            //--------------------------------------------------------------
            // C0 controls - TDV-NATIVE meanings, not ASCII ones. This block
            // is the core difference from terminal_ctrl.v. DLE and ESC hand
            // off to their own parser states; everything else executes
            // immediately without disturbing whatever state p_state is in
            // (matching terminal_ctrl.v's "an executable C0 arriving inside
            // a sequence executes without abandoning it" rule - real hosts
            // do this, and nothing here has evidence it does NOT apply to
            // a TDV too).
            //--------------------------------------------------------------
            end else if (s_b < 8'h20) begin
              // A C0 byte ends an SO loop (U93 25C2) and is the "new byte"
              // after ESC with Extended Control Off (26D9).
              if (p_state == P_SO || p_state == P_ESCOFF) p_state <= P_GROUND;
              case (s_b)
                8'h02, 8'h03: ;                                          // STX/ETX video off/on - not modeled
                // The C0 meanings marked MEASURED below were read on the 9 S
                // firmware with its factory set-up (RetroCore,
                // tdv2200-9s-hardware-facts.md, 2026-12-06).
                8'h04: begin                                             // EOT erase line + column 0 (MEASURED)
                  s_pending  <= 1'b0;
                  cursor_col <= 8'd0;
                  start_clear(cursor_row, 8'd0, cursor_row, COLS[7:0]-8'd1);
                  // On a double-width line (24D1) a space goes into every
                  // second cell from column 79 down to 1 instead, through
                  // the latch (0E). MEASURED: M-B-dw-eot.
                  if (s_gr == 2'd2 && s_dbl) begin
                    s_cl_ecol <= 8'd78;
                    s_cl_two  <= 1'b1;
                    s_cl_data <= 16'h0E20;
                  end
                end
                8'h05: leds[0] <= 1'b1;                                  // ENQ LED1 on
                8'h06: leds[1] <= 1'b1;                                  // ACK LED2 on
                8'h07: bell <= 1'b1;                                     // BEL
                // BS (U93 250F): cursor left. In column 1 nothing, unless
                // Begin of Line Wrap is On (5F1F): then the last column of
                // the line above (0082), and nothing on row 1.
                // MEASURED: sim/tdv_measured M-B-sm-31h-*.
                8'h08: begin
                  s_pending <= 1'b0;
                  // On a double-width line (2526): one column left (007F),
                  // then one more with the wrap to the line above (0082).
                  // From column 1 it wraps only with Begin of Line Wrap On,
                  // and then the line-width check follows; a normal line
                  // above leaves the cursor in column 80 (2540).
                  // MEASURED: M-B-dw-bs, M-B-dw-enter-bs-wrap.
                  if (s_dbl && cursor_col >= 8'd2) cursor_col <= cursor_col - 8'd2;
                  else if (s_dbl && cursor_col == 8'd1) begin
                    if (cursor_row != 8'd0) begin
                      cursor_row <= cursor_row - 8'd1;
                      cursor_col <= COLS[7:0] - 8'd1;
                    end else cursor_col <= 8'd0;
                  end
                  else if (cursor_col != 8'd0) cursor_col <= cursor_col - 8'd1;
                  else if (s_sw_bolwrap && cursor_row != 8'd0) begin
                    cursor_row <= cursor_row - 8'd1;
                    cursor_col <= COLS[7:0] - 8'd1;
                    s_chk_req  <= 1'b1;
                    s_chk_bs   <= s_dbl;
                  end
                end
                // HT (9 S U93 2551): nothing with Extended Control Off (5F22
                // = 0, MEASURED); with it On, the next tab stop or the last
                // column (U32 9E99, see s_tabs). On a normal-width line (581B
                // = 48) the column is used as it is; on a double-width line
                // (255E) it is halved first, and the stop found is doubled,
                // at most column 79. MEASURED: M-B-dw-ht, M-B-dw-cr-ht.
                8'h09: if (s_ext) begin
                  s_pending <= 1'b0;
                  if (s_dbl) cursor_col <= dbl_col(1'b1, tab_next(s_tabs, {1'b0, cursor_col[7:1]}));
                  else cursor_col <= tab_next(s_tabs, cursor_col);
                end
                8'h0A: begin s_pending <= 1'b0; do_index; end            // LF cursor down
                8'h0B: begin s_pending <= 1'b0; do_down_stop; end        // VT cursor down, no roll on row 24 (MEASURED)
                // FF: the picture rolls UP one line, the cursor stays in the
                // same place on the screen (MEASURED). It used to move the
                // cursor up. The line rolled in at the bottom is cleared, as
                // before - whether the real terminal clears it was not part
                // of the measurement.
                8'h0C: begin
                  s_pending <= 1'b0;
                  if (s_sw_prn == 2'd2) log_line(2'd2);  // 259A: 9587 first
                  else scroll_up;
                end
                // CR (U93 25A0): column 1, and with Carriage Return set to
                // CR + LF (5F21) the LF as well. MEASURED: M-B-sm-32h-cr.
                8'h0D: begin
                  s_pending  <= 1'b0;
                  cursor_col <= 8'd0;
                  if (s_sw_crlf) do_index;
                end
                // SO (U93 25AB): with Graphic Rendition Attr. the marks
                // loop (P_SO); with SGR nothing. SI (265D) does nothing
                // with Attr. or SGR. (s_shift is not used for drawing.)
                // With Underline: SO loads the latch from the Underline
                // representation (25B4), SI with 00 (2662), see s_u_so.
                8'h0E: begin
                  s_shift <= 1'b1;
                  if (s_gr == 2'd0) p_state <= P_SO;
                  if (s_gr == 2'd1) begin
                    s_attr     <= urep_attr(s_sw_urep);
                    s_lat_keep <= 1'b0;
                    s_u_so     <= urep_attr(s_sw_urep);
                    s_u_cur    <= urep_attr(s_sw_urep);
                  end
                end
                8'h0F: begin
                  s_shift <= 1'b0;
                  if (s_gr == 2'd1) begin
                    s_attr     <= 4'h0;
                    s_lat_keep <= 1'b0;
                    s_u_cur    <= 4'h0;
                  end
                end
                8'h10: p_state <= P_DLE1;                                // DLE - binary cursor addressing
                8'h15: leds[2] <= 1'b1;                                  // NAK LED3 on
                8'h16: leds <= 4'b0000;                                  // SYN all lamps off
                // ETB: the picture rolls DOWN one line, the cursor stays
                // (MEASURED). It used to move the cursor down. The line rolled
                // in at the top is cleared, as for FF.
                8'h17: begin s_pending <= 1'b0; scroll_down; end
                // CAN (26BF) is the cursor step after a stored character
                // (94C8): two cells on a double-width line, and the wrap
                // with End of Line Wrap On. MEASURED: M-B-dw-can.
                8'h18: begin s_pending <= 1'b0; step_cursor; end
                8'h19: begin                                             // EM erase page + cursor home (MEASURED)
                  s_pending  <= 1'b0;
                  walk_reset;                                            // U32 9594
                  cursor_row <= 8'd0;
                  cursor_col <= 8'd0;
                  s_chk_req  <= 1'b1;                                    // 26CC
                  start_clear(8'd0, 8'd0, ROWS[7:0]-8'd1, COLS[7:0]-8'd1);
                end
                8'h1B: begin                                             // ESC
                  // With Extended Control Off the next byte is read raw
                  // (U93 26D9, P_ESCOFF).
                  p_state <= s_ext ? P_ESC : P_ESCOFF;
                  s_npar  <= 3'd0;
                  s_priv  <= 1'b0;
                  s_ign   <= 1'b0;
                  s_par[0] <= 8'd0; s_par[1] <= 8'd0;
                  s_par[2] <= 8'd0; s_par[3] <= 8'd0;
                  s_ovf   <= 1'b0;
                end
                8'h1C: begin s_pending <= 1'b0; do_up_stop; end          // FS cursor up, no roll on row 0 (MEASURED)
                8'h1D: begin                                             // GS cursor home
                  s_pending  <= 1'b0;
                  cursor_row <= 8'd0;
                  cursor_col <= 8'd0;
                  s_chk_req  <= 1'b1;                                    // 26F7
                end
                // US (U93 26FA): only with the TD720 graphics board (RAM
                // 5953 = 'G'): 1F goes to the board, the cursor is hidden
                // (0049) and the host bytes go to the board (P_GFX).
                // Without the board US does nothing.
                8'h1F: if (GFX_BOARD != 0) begin
                  s_cursor_vis <= 1'b0;
                  p_state      <= P_GFX;
                  s_oq[0]      <= 8'h1F;
                  out_start(D_GFX, 4'd1, ST_RUN);
                end
                default: ;  // NUL and anything else: dropped
              endcase

            end else begin
              case (p_state)

                //--------------------------------------------------------
                P_GROUND, P_ESCOFF: begin
                  p_state <= P_GROUND;
                  // A byte of 80h or more arrives here as its 7-bit value
                  // (s_b). With Graphic Rendition Attr. it is an attribute
                  // mark (U93 25F2); with SGR it is printed as the 7-bit
                  // byte (spec B-high-A0 / C1 / E1; DB is 5B, which the
                  // national table makes 02/40 in Norwegian, B-high-DB).
                  // With Underline (2343) attribute 581D goes into the
                  // cursor cell and the 7-bit byte is printed (s_u_so).
                  // 7F (and FF) is dropped in every case.
                  if (byte_data[7] && s_gr == 2'd0) begin
                    if (s_b != 8'h7F) put_mark(mark_attr(s_b));
                  end else if (s_b < 8'h7F) begin
                    s_u_once = byte_data[7] && (s_gr == 2'd1);
                    if (s_pending) begin
                      s_pending  <= 1'b0;
                      cursor_col <= 8'd0;
                      s_wr_hold  <= 1'b1;
                      s_wr_char  <= {1'b0, s_b[6:0]};
                      do_index;
                    end else begin
                      put_char({1'b0, s_b[6:0]});
                    end
                  end
                  // 0x7F DEL as a display byte: dropped.
                end

                // P_DLE1/P_DLE2/P_DCS/P_DCS_ESC are handled in the
                // raw-byte-capture branch above, before this switch is
                // ever reached - they cannot appear here.

                //--------------------------------------------------------
                P_ESC: begin
                  p_state <= P_GROUND;
                  // Extended Control On only: with it Off the ESC goes to
                  // P_ESCOFF instead (U93 26D9) - so ESC [ 2 J stores 02/40
                  // (the national table's '['), "2", "J", as measured
                  // (RetroCore tdv2200-9s-hardware-facts.md, spec A-esc-XX).
                  case (s_b)
                    "[": p_state <= P_CSI;
                    "P": p_state <= P_DCS;             // DCS - see above
                    // Only ESC # takes a third byte. ESC SP, ESC %, ESC (,
                    // ESC ), ESC * and ESC + are two-byte sequences on the
                    // 9 S: the byte after them is printed (spec
                    // host-sequences.json B-esc-20/25/28/29/2A/2B, measured
                    // with Extended Control On). Until 07-DEC-2026 they were
                    // treated as VT100 intermediates and ate that byte.
                    // ESC # (U93 279A) takes a third byte only with Graphic
                    // Rendition SGR; otherwise it ends here and the next
                    // byte is handled as a new byte.
                    "#": if (s_gr == 2'd2) p_state <= P_HASH;
                    // ESC ^ (U93 2746): the privacy message on row 25.
                    "^": begin
                      s_pv_page <= s_sw_page;   // 2760: 5F29 kept in 58A2,
                      s_sw_page <= 1'b1;        // 2768: and set to Page
                      s_pv_crow <= cursor_row;
                      s_pv_ccol <= cursor_col;
                      s_rd_row  <= ROWS[7:0] - 8'd1;
                      s_rd_col  <= 8'd0;
                      s_ph      <= 2'd0;
                      s_state   <= ST_PVS;
                    end
                    "c": begin                          // RIS-equivalent full reset
                      reset_modes;
                      start_clear(8'd0, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
                    end
                    // ESC <digit>: swallowed, the characters after it are
                    // stored plain. MEASURED on the real 9 S firmware
                    // (RetroCore Tdv2200BoxDrawingTests, spec
                    // host-sequences.json B-esc-36 / A-esc-36): in the
                    // factory set-up ESC 6 changes nothing; the frame
                    // lines come from character set 2 through ESC N
                    // (below), one character at a time.
                    "1", "2", "3", "4", "5", "6", "7", "8", "9": begin
                      if (s_b == "6") dbg_saw_esc6 <= 1'b1;
                    end
                    // SS2 (ESC N): single-shift the NEXT character only
                    // through the graphics font - see s_ss2_armed's
                    // declaration for why this, not NDSS6, is PED's real
                    // box-drawing mechanism. ESC O stores the next byte
                    // moved by 50h (see s_ss3_armed); both take the next
                    // byte raw (P_TAKE).
                    "N": begin s_ss2_armed <= 1'b1; p_state <= P_TAKE; end
                    "O": begin s_ss3_armed <= 1'b1; p_state <= P_TAKE; end
                    // ESC A .. ESC L: the next character in another set (see
                    // s_lset_armed). A, E, I give code bits 01; B, F, J 10;
                    // C, G, K 11; D, H, L 00. A-D attribute 40, E-H 80, I-L C0.
                    "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L": begin
                      s_lset_armed <= 1'b1;
                      s_lset_code  <= s_b[1:0] - 2'd1;  // 41 -> 00, 42 -> 01, 43 -> 10, 44 -> 11 ...
                      p_state      <= P_TAKE;
                      s_lset_attr  <= (s_b <= "D") ? 2'b01
                                    : (s_b <= "H") ? 2'b10 : 2'b11;
                    end
                    // "Q" (exit/enable EC switch) and anything else
                    // unrecognised: swallowed.
                    default: ;
                  endcase
                end

                //--------------------------------------------------------
                // ESC + intermediate: "#" (double-height/width lines) and
                // "%" (ISO 646 national variant) are parsed and dropped -
                // deferred, no live capture has shown them used yet. "(" ")"
                // "*" "+" (VT100's G0-G3 designation prefixes) are consumed
                // the same way in case anything ever sends them, but they
                // are not how a TDV designates its own character sets (see
                // the NDSS digit case in P_ESC above) - a byte here never
                // leaks as garbage text either way.
                //--------------------------------------------------------
                P_ESCINT: begin
                  if (s_b >= 8'h20 && s_b <= 8'h2F) begin
                    s_escint <= s_b;
                  end else begin
                    p_state <= P_GROUND;  // final byte consumed, nothing acted on
                  end
                end

                //--------------------------------------------------------
                P_CSI: begin
                  if (s_b >= "0" && s_b <= "9") begin
                    // Over 255 marks the sequence to be dropped (9 S U93 28A6).
                    if (s_npar <= 3'd1) begin
                      if (par_over(s_par[0], s_b)) s_ovf <= 1'b1;
                    end else if (s_npar <= 3'd4) begin
                      if (par_over(s_par[s_npar[1:0] - 2'd1], s_b)) s_ovf <= 1'b1;
                    end
                    if (s_npar == 3'd0) begin
                      s_npar   <= 3'd1;
                      s_par[0] <= dig_acc(s_par[0], s_b);
                    end else if (s_npar <= 3'd4) begin
                      s_par[s_npar[1:0] - 2'd1]
                        <= dig_acc(s_par[s_npar[1:0] - 2'd1], s_b);
                    end
                  end else if (s_b == ";") begin
                    if (s_npar == 3'd0) s_npar <= 3'd2;
                    else if (s_npar < 3'd4) s_npar <= s_npar + 3'd1;
                    else s_ign <= 1'b1;
                  end else if (s_b >= 8'h3C && s_b <= 8'h3F) begin
                    s_priv <= 1'b1;
                  end else if (s_b >= 8'h20 && s_b <= 8'h2F) begin
                    s_ign <= 1'b1;
                  end else if (s_b >= 8'h40 && s_b <= 8'h7E) begin
                    p_state <= P_GROUND;
                    if (!s_ign && !s_ovf) dispatch_csi(s_b);
                  end else begin
                    p_state <= P_GROUND;
                  end
                end

                default: p_state <= P_GROUND;

              endcase
            end
          end else if (s_chk_req) begin
            // The line-width check is owed: done before the next byte.
            if (s_gr != 2'd2) s_chk_req <= 1'b0;
            else if (!ram_we) begin
              s_ph    <= 2'd0;
              s_state <= ST_CHK;
            end
          end else if (s_gr == 2'd0) begin : walk
            // The attribute walk, one cell per three clocks while no host
            // byte waits (see s_wk_row). The read address is the walk's
            // cell all through ST_RUN; it is used only when the clock before
            // was an idle one with no write either.
            reg [15:0] c;
            c = ram_rdata2;
            if (!s_wk_ph) begin
              if (!ram_we) s_wk_ph <= 1'b1;
            end else begin
              if (c[15:14] == 2'b00 && c[7:4] == 4'h1) begin
                s_wk_c <= {2'b00, c[3:0]};
              end else if (c[13:8] != s_wk_c) begin
                ram_we    <= 1'b1;
                ram_waddr <= cell_addr(stored_row(top_row, s_wk_row), s_wk_col);
                ram_wdata <= {c[15:14], s_wk_c, c[7:0]};
              end
              if (s_wk_col != COLS - 1) begin
                s_wk_col <= s_wk_col + 8'd1;
              end else if (s_wk_row != ROWS - 1) begin
                s_wk_col <= 8'd0;
                s_wk_row <= s_wk_row + 8'd1;
              end else begin
                walk_reset;  // U93 2283: the top again, attribute 0
              end
            end
          end
        end

        //----------------------------------------------------------------
        default: s_state <= ST_RUN;

      endcase
    end
  end

  //! ESC ^ saves row 25 columns 1-79: the write of ST_PVS above, on the same
  //! clock and under the same conditions as there (state ST_PVS, its second
  //! clock, not column 80), in a block without reset so that s_pv_buf is
  //! built as memory.
  always @(posedge clk) begin
    if (rst_n && ce && s_state == ST_PVS && s_ph != 2'd0 && s_rd_col != 8'd79)
      s_pv_buf[s_rd_col[6:0]] <= ram_rdata2;
  end

endmodule

`default_nettype wire
