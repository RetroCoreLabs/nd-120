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
    parameter integer BLINK_HIGH_COUNT = 8
) (
    input wire clk,  //! pixel clock (from nd120_console_mega65.clk and others)
    input wire rst_n,  //! async reset, active low (from nd120_console_mega65.rst_n and others)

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
    //! Not modelled: the host switching it (CSI 66 l turns it off, ESC Q
    //! turns it on when Graphic Rendition is SGR) - this input is the
    //! switch as set up, nothing changes it at run time.
    input  wire       ext_ctrl,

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
    output reg  [3:0] leds,  //! DECLL (CSI Ps q) - the VT100 keyboard lamps L1-L4 (to terminal_top.leds)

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
  localparam [2:0] ST_RUN     = 3'd0;
  localparam [2:0] ST_CLEAR   = 3'd1;
  localparam [2:0] ST_COPY_RD = 3'd2;
  localparam [2:0] ST_COPY_WR = 3'd3;
  localparam [2:0] ST_APPLY   = 3'd4;
  //! The cell mover for the CSI editing functions @ P L M (insert/delete
  //! characters and lines): read one cell, then write it to its new place.
  //! When the move is done the cells left behind are erased (ST_CLEAR).
  localparam [2:0] ST_MV_RD   = 3'd5;
  localparam [2:0] ST_MV_WR   = 3'd6;

  reg [2:0] s_state;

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

  reg [3:0] p_state;

  //! The byte the parser acts on (outside the raw-byte states). With
  //! Extended Control On a byte of 80h or more has bit 7 dropped and is then
  //! handled as that 7-bit byte - 9B is ESC, 8E is SO, C1 is "A" - and 7F
  //! that way is dropped (9 S U93 2333-236D, the branch for Graphic
  //! Rendition SGR, 5F24 = 2). The core ties that branch to ext_ctrl: in the
  //! spec's state B both come from set-up byte 6 = 0A (facts file); a board
  //! with Extended Control On and another Graphic Rendition is not
  //! modelled. With Extended Control Off (state A, 5F24 = 0) the 9 S goes
  //! through 25F2 instead, which is not modelled (BUGS.md T1.3); those bytes
  //! are dropped here.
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
  //! table - GUESS, NOT VALIDATED (9E6F is only known to run at power-on).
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

  assign ready = (s_state == ST_RUN) && !s_wr_hold;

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
  assign ram_raddr2 = (s_state == ST_MV_RD || s_state == ST_MV_WR)
                    ? cell_addr(stored_row(top_row, s_mv_srow), s_mv_scol)
                    : cell_addr(stored_row(top_row, s_cp_src), s_cp_col);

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
    end else if (frame_end) begin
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
      if (count == 11'd0) start_clear(r1, c1, r2, c2);
      else s_state <= ST_MV_RD;
    end
  endtask

  task automatic scroll_up;
    begin
      top_row <= (top_row == ROWS - 1) ? 8'd0 : (top_row + 8'd1);
      start_clear(ROWS[7:0] - 8'd1, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
    end
  endtask

  task automatic scroll_down;
    begin
      top_row <= (top_row == 8'd0) ? (ROWS[7:0] - 8'd1) : (top_row - 8'd1);
      start_clear(8'd0, 8'd0, 8'd0, COLS[7:0] - 8'd1);
    end
  endtask

  //! Cursor down (LF); scrolls at the bottom row.
  task automatic do_index;
    begin
      if (cursor_row == ROWS - 1) scroll_up;
      else cursor_row <= cursor_row + 8'd1;
    end
  endtask

  //! Cursor down (VT) and cursor up (FS) do NOT roll the picture at the
  //! edge. MEASURED on the 9 S firmware, factory set-up (RetroCore,
  //! tdv2200-9s-hardware-facts.md "Control codes from the host",
  //! 2026-12-06): VT on row 24 and FS on row 0 do nothing at all.
  task automatic do_down_stop;
    begin
      if (cursor_row != ROWS - 1) cursor_row <= cursor_row + 8'd1;
    end
  endtask

  task automatic do_up_stop;
    begin
      if (cursor_row != 8'd0) cursor_row <= cursor_row - 8'd1;
    end
  endtask

  task automatic put_char;
    input [7:0] ch;
    begin
      put_cell(ch, 1'b0);
    end
  endtask

  //! put_char with the upper attribute value 40 as a choice: the 9 S,
  //! Extended Control Off, stores ESC [ as character 02 with attribute 40,
  //! ESC ^ as 36/40, ESC \ as 03/40 and ESC # as 00/40 (MEASURED, RetroCore
  //! tdv2200-9s-hardware-facts.md, 2026-12-06).
  //!
  //! THE CELL (since 07-DEC-2026) is the 9 S's own two bytes,
  //! {attribute[7:0], character[7:0]}, as the real terminal stores them
  //! (spec host-sequences.json; the 9 S attribute RAM is 8 bits wide, facts
  //! file). text_screen.v draws the character from U63 (bit 7 = character
  //! set 2) and the attribute's low four bits through the U55 PROM.
  task automatic put_cell;
    input [7:0] ch;
    input       upper40;
    reg   [7:0] code;
    reg   [7:0] attr;
    begin
      ram_we    <= 1'b1;
      ram_waddr <= cell_addr(stored_row(top_row, cursor_row), cursor_col);
      // The character code:
      //   - SS2 (ESC N): character set 2 = bit 7 set, for exactly THIS
      //     character (spec B-esc-4E: ESC N a stores E1/00);
      //   - ESC A .. ESC L: the top two bits replaced (s_lset_code);
      //   - otherwise the character as received (ESC 6 does not change it:
      //     spec B-esc-36, ESC 6 a stores plain 61/00).
      code = s_ss2_armed  ? ((ch == 8'h20) ? ch : (ch | 8'h80))   // U93 28C3: 20 stays 20
           : s_ss3_armed  ? ((ch == 8'h20) ? ch : (ch < 8'h50) ? (ch + 8'h50) : (ch - 8'h50))
           : s_lset_armed ? (ch - 8'h20 + {s_lset_code, 6'b0})
           : ch;
      // The attribute: the SGR code in bits 3-0; bits 7-6 from ESC A .. L;
      // 40 for the Extended Control Off ESC pairs.
      attr = {(s_lset_armed ? s_lset_attr : 2'b00), 2'b00, s_attr}
           | (upper40 ? 8'h40 : 8'h00);
      ram_wdata    <= {attr, code};
      s_ss2_armed  <= 1'b0;
      s_ss3_armed  <= 1'b0;
      s_lset_armed <= 1'b0;
      // No wrap: in the last column the cursor stays, and the next character
      // overwrites column 79. MEASURED on the 9 S firmware, factory set-up
      // (End of Line Wrap = Stop), 2026-12-06.
      if (cursor_col != COLS - 1) cursor_col <= cursor_col + 8'd1;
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
      s_lset_armed <= 1'b0;
      s_lset_code  <= 2'b00;
      s_lset_attr  <= 2'b00;
      s_shift      <= 1'b0;
      s_ss2_armed  <= 1'b0;
      s_ss3_armed  <= 1'b0;
      s_pending    <= 1'b0;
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
    begin
      n = par_or(s_par[0], 8'd1);
      m = COLS[7:0] - cursor_col;
      k = ROWS[7:0] - cursor_row;
      lin = {1'b0, cursor_col} + {1'b0, n} - 9'd1;
      if      (lin >= 9'd320) begin erow = cursor_row + 8'd4; ecol = lin[7:0] - 8'd64; end  // 320 = 256 + 64
      else if (lin >= 9'd240) begin erow = cursor_row + 8'd3; ecol = lin - 9'd240; end
      else if (lin >= 9'd160) begin erow = cursor_row + 8'd2; ecol = lin - 9'd160; end
      else if (lin >= 9'd80)  begin erow = cursor_row + 8'd1; ecol = lin - 9'd80;  end
      else                    begin erow = cursor_row;        ecol = lin[7:0];     end
      if (erow >= ROWS) begin erow = ROWS[7:0] - 8'd1; ecol = COLS[7:0] - 8'd1; end
      case (fin)
        // The editing functions, finals read from the table at 9 S U93 34B0.
        // The routines' state tests were read for the state the core
        // models: Graphic Rendition SGR (5F24 = 2), a normal-width line
        // (581B = 48), and 5F2E = 0. GUESS, NOT VALIDATED: that 5F2E is 0 in
        // the spec state - the spec's L and M results (lines move down / up
        // to the bottom row) are the 5F2E = 0 branch (392F); the other
        // branch moves the lines above the cursor. The other 5F24 values
        // (scan for a 1x attribute cell, 38A6 / 3912) are not modelled.
        // The cells left behind are erased to 00/00, as the spec shows.
        //
        // @ (3895) inserts n blank cells at the cursor; the rest of the line
        // moves right and what passes column 80 is lost (the region ends at
        // the start of the next row, 38B7). P (389A) deletes n cells; the
        // rest of the line moves left and blanks come in at the end.
        "@": if (n >= m) start_clear(cursor_row, cursor_col, cursor_row, COLS[7:0] - 8'd1);
             else start_move(cursor_row, COLS[7:0] - 8'd1 - n,
                             cursor_row, COLS[7:0] - 8'd1,
                             {3'd0, m - n}, 1'b1,
                             cursor_row, cursor_col, cursor_row, cursor_col + n - 8'd1);
        "P": if (n >= m) start_clear(cursor_row, cursor_col, cursor_row, COLS[7:0] - 8'd1);
             else start_move(cursor_row, cursor_col + n,
                             cursor_row, cursor_col,
                             {3'd0, m - n}, 1'b0,
                             cursor_row, COLS[7:0] - n, cursor_row, COLS[7:0] - 8'd1);
        // L (3901) inserts n blank lines at the cursor row, the lines below
        // move down and those that pass row 25 are lost; M (3906) deletes n
        // lines and blank lines come in at the bottom. The count is limited
        // to the rows left (39AD). The cursor does not move (spec B-csi-4C,
        // B-csi-4D).
        "L": if (n >= k) start_clear(cursor_row, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
             else start_move(ROWS[7:0] - 8'd1 - n, COLS[7:0] - 8'd1,
                             ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1,
                             {3'd0, k - n} * 11'd80, 1'b1,
                             cursor_row, 8'd0, cursor_row + n - 8'd1, COLS[7:0] - 8'd1);
        "M": if (n >= k) start_clear(cursor_row, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
             else start_move(cursor_row + n, 8'd0,
                             cursor_row, 8'd0,
                             {3'd0, k - n} * 11'd80, 1'b0,
                             ROWS[7:0] - n, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
        // X (363E) erases n cells from the cursor on, going on into the next
        // rows and stopping at the end of the screen; the cursor stays.
        // GUESS, NOT VALIDATED: that the attribute is written 00 too - the
        // routine writes 0 through 0145 after selecting with 00A3, and the
        // spec's cells had attribute 00 already.
        "X": start_clear(cursor_row, cursor_col, erow, ecol);
        // Z (3A11) goes back to the tab stop before the cursor, else column
        // 1 (9EB7); it takes no count (CSI 2 Z = CSI Z, spec B-csi-2-5A).
        "Z": cursor_col <= tab_prev(s_tabs, cursor_col);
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

        "m": begin  // SGR - walk the parameter list, one per clock
          s_ap_kind <= AP_SGR;
          s_ap_idx  <= 3'd0;
          if (s_npar == 3'd0) s_npar <= 3'd1;  // no params = SGR 0 (reset)
          s_state   <= ST_APPLY;
        end

        "J": begin
          s_pending <= 1'b0;
          case (s_par[0])
            8'd1: start_clear(8'd0, 8'd0, cursor_row, cursor_col);
            8'd2: start_clear(8'd0, 8'd0, ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
            default: start_clear(cursor_row, cursor_col,
                                 ROWS[7:0] - 8'd1, COLS[7:0] - 8'd1);
          endcase
        end

        "K": begin
          s_pending <= 1'b0;
          case (s_par[0])
            8'd1: start_clear(cursor_row, 8'd0, cursor_row, cursor_col);
            8'd2: start_clear(cursor_row, 8'd0, cursor_row, COLS[7:0] - 8'd1);
            default: start_clear(cursor_row, cursor_col,
                                 cursor_row, COLS[7:0] - 8'd1);
          endcase
        end

        default: ;  // every h/l mode, every ND-private final: swallowed

      endcase
    end
  endtask

  //--------------------------------------------------------------------------
  // ESC with Extended Control Mode Off - which second byte is stored as one
  // cell, and which is printed with the ESC dropped. See the P_ESC case.
  //--------------------------------------------------------------------------
  // Functions of the byte, called inside the sequencer on byte_data itself
  // (as every other parser decision is), not continuous wires.
  //! Extended Control Mode Off: the ESC pairs the 9 S stores as ONE cell
  //! with attribute 40, and the character code it stores (spec
  //! host-sequences.json, every A-esc-XX case, measured on the firmware).
  function automatic esc_off_stored;
    input [7:0] b;
    begin
      case (b)
        "#", "$", "%", "&", 8'h27, "@", "[", 8'h5C, "]", "^", "_", 8'h60,
        "{", "|", "}", "~": esc_off_stored = 1'b1;
        default:            esc_off_stored = 1'b0;
      endcase
    end
  endfunction

  function automatic [7:0] esc_off_code;
    input [7:0] b;
    begin
      case (b)
        "$":     esc_off_code = 8'h2B;
        "%":     esc_off_code = 8'h33;
        "&":     esc_off_code = 8'h34;
        8'h27:   esc_off_code = 8'h35;  // '
        "@":     esc_off_code = 8'h01;
        "[":     esc_off_code = 8'h02;
        8'h5C:   esc_off_code = 8'h03;  // backslash (8'hXX, not "\\" - Quartus lexer)
        "]":     esc_off_code = 8'h04;
        "^":     esc_off_code = 8'h36;
        "_":     esc_off_code = 8'h37;
        8'h60:   esc_off_code = 8'h05;  // `
        "{":     esc_off_code = 8'h06;
        "|":     esc_off_code = 8'h07;
        "}":     esc_off_code = 8'h08;
        "~":     esc_off_code = 8'h09;
        default: esc_off_code = 8'h00;  // "#"
      endcase
    end
  endfunction

  //! Extended Control Mode Off: every other ESC pair from 20 to 7E drops the
  //! ESC and prints the second byte, except ESC Q, which is swallowed (spec
  //! host-sequences.json A-esc-XX; until 07-DEC-2026 only A-L, 1-9, c, H
  //! and O were known to do this).
  function automatic esc_off_dropped;
    input [7:0] b;
    begin
      esc_off_dropped = (b >= 8'h20) && (b <= 8'h7E) && (b != "Q") && !esc_off_stored(b);
    end
  endfunction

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
      reset_modes;
    end else begin
      ram_we <= 1'b0;
      bell   <= 1'b0;
      s_b = (ext_ctrl && byte_data[7]) ? {1'b0, byte_data[6:0]} : byte_data;

      case (s_state)

        //----------------------------------------------------------------
        ST_CLEAR: begin
          ram_we    <= 1'b1;
          ram_waddr <= cell_addr(stored_row(top_row, s_cl_row), s_cl_col);
          ram_wdata <= BLANK_CELL;

          if (s_cl_row == s_cl_erow && s_cl_col == s_cl_ecol) begin
            s_state <= ST_RUN;
          end else if (s_cl_col == COLS - 1) begin
            s_cl_col <= 8'd0;
            s_cl_row <= s_cl_row + 8'd1;
          end else begin
            s_cl_col <= s_cl_col + 8'd1;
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
          if (s_mv_left == 11'd1) start_clear(s_mv_cr1, s_mv_cc1, s_mv_cr2, s_mv_cc2);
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
                    cursor_col <= s_ap_col_q - 8'd1;
                  end
                end
                // CUU/CUD (9 S U93 35D3/35E8) refuse a count of 25 or more,
                // CUF/CUB (35FB/360E) 80 or more; a smaller count that
                // would leave the screen is refused by 2442.
                AP_CUU: if (s_ap_row_q < 8'd25 && s_ap_row_q <= cursor_row)
                  cursor_row <= cursor_row - s_ap_row_q;
                AP_CUD: begin
                  ap_sum = {1'b0, cursor_row} + {1'b0, s_ap_row_q};
                  if (s_ap_row_q < 8'd25 && ap_sum < ROWS) cursor_row <= ap_sum[7:0];
                end
                AP_CUF: begin
                  ap_sum = {1'b0, cursor_col} + {1'b0, s_ap_row_q};
                  if (s_ap_row_q < 8'd80 && ap_sum < COLS) cursor_col <= ap_sum[7:0];
                end
                AP_CUB: if (s_ap_row_q < 8'd80 && s_ap_row_q <= cursor_col)
                  cursor_col <= cursor_col - s_ap_row_q;
                AP_CHA: cursor_col <=
                    (s_ap_row_q <= COLS) ? (s_ap_row_q - 8'd1) : (COLS[7:0] - 8'd1);
                AP_VPA: cursor_row <=
                    (s_ap_row_q <= ROWS) ? (s_ap_row_q - 8'd1) : (ROWS[7:0] - 8'd1);
                default: ;
              endcase
            end
          end else if (s_ap_idx >= s_npar) begin
            s_state <= ST_RUN;
          end else begin
            s_ap_idx <= s_ap_idx + 3'd1;
            // The 9 S SGR, from the spec (host-sequences.json B-sgr-*, and the
            // facts file "CSI 2 m / 8 m ..."): each parameter ORs its U55 code
            // into the attribute - 2 low intensity 02, 4 underline 04, 5 blink
            // 08, 7 inverse 01, 8 invisible 0F; 1, 3, 6, 9, 10-12, 21, 28, 50
            // store nothing. 0 resets - but only as the FIRST parameter:
            // CSI 5;0 m leaves blink on (B-sgr-pair-5-0). That rule is read
            // off the data; the firmware's reason is NOT known.
            // 22/24/25/27 clear 02/04/08/01 - GUESS, NOT VALIDATED: the spec
            // only shows that alone they store nothing, which this also does.
            case (s_par[s_ap_idx[1:0]])
              8'd0:  if (s_ap_idx == 3'd0) s_attr <= 4'h0;
              8'd2:  s_attr <= s_attr | 4'h2;
              8'd4:  s_attr <= s_attr | 4'h4;
              8'd5:  s_attr <= s_attr | 4'h8;
              8'd7:  s_attr <= s_attr | 4'h1;
              8'd8:  s_attr <= 4'hF;
              8'd22: s_attr <= s_attr & ~4'h2;
              8'd24: s_attr <= s_attr & ~4'h4;
              8'd25: s_attr <= s_attr & ~4'h8;
              8'd27: s_attr <= s_attr & ~4'h1;
              default: ;
            endcase
          end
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
                cursor_col <= {1'b0, byte_data[6:0]};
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
              case (s_b)
                8'h02, 8'h03: ;                                          // STX/ETX video off/on - not modeled
                // The C0 meanings marked MEASURED below were read on the 9 S
                // firmware with its factory set-up (RetroCore,
                // tdv2200-9s-hardware-facts.md, 2026-12-06).
                8'h04: begin                                             // EOT erase line + column 0 (MEASURED)
                  s_pending  <= 1'b0;
                  cursor_col <= 8'd0;
                  start_clear(cursor_row, 8'd0, cursor_row, COLS[7:0]-8'd1);
                end
                8'h05: leds[0] <= 1'b1;                                  // ENQ LED1 on
                8'h06: leds[1] <= 1'b1;                                  // ACK LED2 on
                8'h07: bell <= 1'b1;                                     // BEL
                8'h08: begin s_pending <= 1'b0; if (cursor_col != 0) cursor_col <= cursor_col - 8'd1; end  // BS cursor left
                // HT (9 S U93 2551): nothing with Extended Control Off (5F22
                // = 0, MEASURED); with it On, the next tab stop or the last
                // column (U32 9E99, see s_tabs). On a normal-width line (581B
                // = 48) the column is used as it is; the double-width path
                // (255E) is not modelled.
                8'h09: if (ext_ctrl) begin s_pending <= 1'b0; cursor_col <= tab_next(s_tabs, cursor_col); end
                8'h0A: begin s_pending <= 1'b0; do_index; end            // LF cursor down
                8'h0B: begin s_pending <= 1'b0; do_down_stop; end        // VT cursor down, no roll on row 24 (MEASURED)
                // FF: the picture rolls UP one line, the cursor stays in the
                // same place on the screen (MEASURED). It used to move the
                // cursor up. The line rolled in at the bottom is cleared, as
                // before - whether the real terminal clears it was not part
                // of the measurement.
                8'h0C: begin s_pending <= 1'b0; scroll_up; end
                8'h0D: begin s_pending <= 1'b0; cursor_col <= 8'd0; end  // CR
                8'h0E: s_shift <= 1'b1;                                  // SO -> G1
                8'h0F: s_shift <= 1'b0;                                  // SI -> G0
                8'h10: p_state <= P_DLE1;                                // DLE - binary cursor addressing
                8'h15: leds[2] <= 1'b1;                                  // NAK LED3 on
                8'h16: leds <= 4'b0000;                                  // SYN all lamps off
                // ETB: the picture rolls DOWN one line, the cursor stays
                // (MEASURED). It used to move the cursor down. The line rolled
                // in at the top is cleared, as for FF.
                8'h17: begin s_pending <= 1'b0; scroll_down; end
                8'h18: begin s_pending <= 1'b0; if (cursor_col != COLS-1) cursor_col <= cursor_col + 8'd1; end  // CAN cursor right
                8'h19: begin                                             // EM erase page + cursor home (MEASURED)
                  s_pending  <= 1'b0;
                  cursor_row <= 8'd0;
                  cursor_col <= 8'd0;
                  start_clear(8'd0, 8'd0, ROWS[7:0]-8'd1, COLS[7:0]-8'd1);
                end
                8'h1B: begin                                             // ESC
                  p_state <= P_ESC;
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
                end
                default: ;  // NUL and anything else: dropped
              endcase

            end else begin
              case (p_state)

                //--------------------------------------------------------
                P_GROUND: begin
                  // A0-FE with Extended Control On arrive here as 20-7E
                  // (s_b, bit 7 dropped; spec B-high-A0 / C1 / E1). DB is
                  // 5B, which the 9 S prints through its national table
                  // (02/40 in Norwegian, B-high-DB) - not modelled, BUGS.md
                  // T1.3.
                  if (s_b < 8'h7F) begin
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
                  // 0x7F DEL as a display byte (and FF with Extended
                  // Control On), and with it Off all of 0x80-0xFF: dropped.
                end

                // P_DLE1/P_DLE2/P_DCS/P_DCS_ESC are handled in the
                // raw-byte-capture branch above, before this switch is
                // ever reached - they cannot appear here.

                //--------------------------------------------------------
                P_ESC: begin
                  p_state <= P_GROUND;
                  // Extended Control Mode Off (the factory set-up): ESC is
                  // not acted on. MEASURED on the 9 S firmware, 2026-12-06
                  // (RetroCore tdv2200-9s-hardware-facts.md, "Control codes
                  // from the host"): ESC [ is stored as ONE cell, character
                  // 02 with attribute 40, and the rest is printed - so
                  // ESC [ 2 J shows 02, "2", "J". ESC ^ stores 36/40, ESC (backslash)
                  // 03/40, ESC # 00/40. The full list (16 stored pairs,
                  // ESC Q swallowed, every other pair printed without the
                  // ESC) is in the spec, host-sequences.json A-esc-XX - see
                  // esc_off_stored / esc_off_dropped.
                  if (!ext_ctrl && esc_off_stored(s_b)) begin
                    put_cell(esc_off_code(s_b), 1'b1);
                  end else if (!ext_ctrl && esc_off_dropped(s_b)) begin
                    put_char(s_b);
                  end else
                  case (s_b)
                    "[": p_state <= P_CSI;
                    "P": p_state <= P_DCS;             // DCS - see above
                    // Only ESC # takes a third byte. ESC SP, ESC %, ESC (,
                    // ESC ), ESC * and ESC + are two-byte sequences on the
                    // 9 S: the byte after them is printed (spec
                    // host-sequences.json B-esc-20/25/28/29/2A/2B, measured
                    // with Extended Control On). Until 07-DEC-2026 they were
                    // treated as VT100 intermediates and ate that byte.
                    "#": begin
                      s_escint <= s_b;
                      p_state  <= P_ESCINT;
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
          end
        end

        //----------------------------------------------------------------
        default: s_state <= ST_RUN;

      endcase
    end
  end

endmodule

`default_nettype wire
