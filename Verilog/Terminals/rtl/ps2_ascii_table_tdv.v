//============================================================================
//! PS/2 scancode set 2 -> ASCII / TDV2200 marker, unshifted and shifted
//!
//! Part of the board-independent terminal core (Verilog/Terminals/).
//! Pure combinational lookup; 0x00 out means "this key has no character".
//! Sibling of ps2_ascii_table.v (the VT100 table) - same letter/digit/
//! punctuation/Norwegian data (a keycap sends the same character on either
//! terminal), different EXTENDED and FUNCTION-KEY columns, because a TDV's
//! special keys are not VT100's.
//!
//! TERMINAL TYPE 93 (Tandberg TDV-2200/9S ND-NOTIS), not type 53 (TDV 2200/9,
//! no S) - these are different real hardware models. Ground truth, in order
//! of trust:
//!   1. RetroTerm src/RetroTerm.Core/Terminal/Emulators/TDV/TDV2200KeyRegistry.cs
//!      - the project's own corrected table (its sibling TDVKeyboardMapper.cs
//!        is legacy/VT220-shaped and explicitly disowned - do not use it).
//!   2. NDInsight Developer/Languages/Application/VTM-KEY-CODES.md section 3
//!      - measured on a live D100, terminal type 53.
//!   3. RetroTerm docs/manual-tests/FINDINGS-2026-08-20.md, "25 August 2026 -
//!      the TDV key registry checked end to end against a real ND host" - a
//!      live ND-100 check via VTM AT TYPE 93 SPECIFICALLY, 13/13 exact
//!      matches (HJELP=ESC[46_, ANGRE=ESC[30_, F3=ESC[55_, VTM codes agree).
//! All three agree exactly on the ESC[nn_ / ESC[(nn+1)_ family (shift = base
//! plus one - there is no separate modifier byte, unlike VT100's marker
//! scheme). Also confirmed on real hardware (same FINDINGS file, "M4.2d"):
//! Home really is bare GS 0x1D, not an escape sequence - SENDKEY HOME
//! transmitted GS and the cursor landed on the PED: line, "exactly the
//! documented behaviour."
//!
//! Written 31-AUG-2026.
//!
//! REWORKED 07-DEC-2026 to the REAL 9 S with its 4580 keyboard. The source
//! of truth for every special key is now RetroCore
//! Nuget/_shared/docs/tdv2200-9s-hardware-facts.md, "Every key's host bytes,
//! both modes" and "More keys, Extended Control Off": each 4580 key's own
//! ROM code fed to the real 9 S firmware and the host-line bytes read back.
//! What a special key sends depends on the set-up switch Extended Control
//! Mode (input ext_ctrl): Off (the factory setting) sends one byte (STRYK
//! 04, ANGRE 15, F1 1E ...), On sends ESC [ nn _ (Shift nn+1). Ctrl+Shift is
//! Ctrl. The ESC [ nn _ numbers agree with the RetroTerm registry the text
//! above names; the single bytes of the Off mode were not in it.
//============================================================================

`default_nettype none

module ps2_ascii_table_tdv (
    input  wire [7:0] code,  //! the scancode itself (from ps2_decoder_tdv.code_data)

    //! 0 = US ANSI, 1 = Norwegian (NS 4551-1). Same table as ps2_ascii_table.v.
    input  wire       layout_no,

    //! Modifier state and the set-up switch, for the special keys only.
    input  wire       shift,     //! a Shift key is held (caps lock does not count)
    input  wire       ctrl,      //! a Ctrl key is held; Ctrl+Shift = Ctrl
    input  wire       ext_ctrl,  //! Extended Control Mode: 0 Off (factory), 1 On
    //! The 4580's LOCK key is latched (PC Scroll Lock). Under LOCK a special
    //! key with the standard pattern sends NOTHING (spec keys.json: lock = no
    //! code for every such key); arrows, Home, Del, ESC and the keypad send
    //! what they send plain.
    input  wire       lock,

    //! PC Num Lock (owner's decision 2026-12-07). 1 = the keypad without E0
    //! sends the 4580 keypad digits (spec keys.json); 0 = it acts as the PC's
    //! arrows, Home, End, Insert, Delete, Page Up and Page Down.
    input  wire       numlock,

    //! Typewriter keys: the character with and without Shift. 0x00 = this
    //! scancode is not a typewriter key.
    output wire [7:0] unshifted,
    output wire [7:0] shifted,

    //! Special keys (the TDV keys outside the typewriter block). Each is the
    //! byte or marker the key sends with the modifiers and mode given above;
    //! 0x00 = sends nothing. Markers (bit 7 set) are expanded by
    //! key_tdv2200.v: 0x80-0xDF = ESC [ nn _ with nn = bits 6:0, 0xE0 = the
    //! three bytes "000", 0xE1 = the two bytes "00".
    output wire       main_is_key,  //! this scancode (no E0) is a special key
    output wire [7:0] main_code,    //! ... and what it sends
    output wire [7:0] ext_code,     //! the same scancode with the E0 prefix
    output wire [7:0] alt_code      //! the same scancode with Alt held (no E0)
);

  //--------------------------------------------------------------------------
  // The TDV special keys, by their 4580 position, and what each one sends.
  // MEASURED unless a line says otherwise (facts file named in the header).
  //--------------------------------------------------------------------------
  localparam [5:0] K_NONE  = 6'd0;
  localparam [5:0] K_UP    = 6'd1;   // C48
  localparam [5:0] K_DOWN  = 6'd2;   // A48
  localparam [5:0] K_LEFT  = 6'd3;   // B47
  localparam [5:0] K_RIGHT = 6'd4;   // B49
  localparam [5:0] K_HOME  = 6'd5;   // B48
  localparam [5:0] K_DEL   = 6'd6;   // E14
  localparam [5:0] K_ESC   = 6'd7;   // G0
  localparam [5:0] K_KPENT = 6'd8;   // B54 ENTER on the numeric pad
  localparam [5:0] K_TAB   = 6'd9;   // F47 TAB+ TAB-
  localparam [5:0] K_F1    = 6'd10;  // F51
  localparam [5:0] K_F2    = 6'd11;  // F52
  localparam [5:0] K_F3    = 6'd12;  // F53
  localparam [5:0] K_F4    = 6'd13;  // F54
  localparam [5:0] K_F5    = 6'd14;  // E51
  localparam [5:0] K_F6    = 6'd15;  // E52
  localparam [5:0] K_F7    = 6'd16;  // E53
  localparam [5:0] K_F8    = 6'd17;  // E54
  localparam [5:0] K_HJELP = 6'd18;  // G53
  localparam [5:0] K_FUNK  = 6'd19;  // G51
  localparam [5:0] K_SKRIV = 6'd20;  // G52
  localparam [5:0] K_ANGRE = 6'd21;  // D48
  localparam [5:0] K_SLUTT = 6'd22;  // G54
  localparam [5:0] K_ROLLD = 6'd23;  // D49 RollDown RollRight
  localparam [5:0] K_ROLLU = 6'd24;  // D47 RollUp RollLeft
  localparam [5:0] K_INNS  = 6'd25;  // D99 EKSP INNS
  localparam [5:0] K_STRYK = 6'd26;  // G47
  localparam [5:0] K_MERK  = 6'd27;  // G9
  localparam [5:0] K_FELT  = 6'd28;  // G10
  localparam [5:0] K_AVSN  = 6'd29;  // G11
  localparam [5:0] K_SETN  = 6'd30;  // G12
  localparam [5:0] K_ORD   = 6'd31;  // G13
  localparam [5:0] K_JUST  = 6'd32;  // E48
  localparam [5:0] K_KOPI  = 6'd33;  // G48
  localparam [5:0] K_FLYTT = 6'd34;  // G49
  localparam [5:0] K_TABR  = 6'd35;  // A49 tab right
  localparam [5:0] K_TABL  = 6'd36;  // A47 tab left
  localparam [5:0] K_FLDR  = 6'd37;  // C49 field right
  localparam [5:0] K_FLDL  = 6'd38;  // C47 field left
  localparam [5:0] K_NEWP  = 6'd39;  // E13 new paragraph
  localparam [5:0] K_E47   = 6'd40;  // E47 << >>
  localparam [5:0] K_E49   = 6'd41;  // E49 <> ><
  localparam [5:0] K_F48   = 6'd42;  // F48 (... ...)
  localparam [5:0] K_F49   = 6'd43;  // F49 /aaa aaa
  localparam [5:0] K_C99   = 6'd44;  // C99 squiggle
  localparam [5:0] K_PKEY  = 6'd45;  // G1-G8 the programmable keys P1-P8
  localparam [5:0] K_NP0   = 6'd46;  // A51 keypad 0
  localparam [5:0] K_NP1   = 6'd47;  // B51
  localparam [5:0] K_NP3   = 6'd48;  // B53
  localparam [5:0] K_NP5   = 6'd49;  // C52
  localparam [5:0] K_NP6   = 6'd50;  // C53
  localparam [5:0] K_NP7   = 6'd51;  // D51
  localparam [5:0] K_NP9   = 6'd52;  // D53
  localparam [5:0] K_NPMIN = 6'd53;  // C54 keypad -
  localparam [5:0] K_NPDOT = 6'd54;  // A53 keypad .
  localparam [5:0] K_NP2   = 6'd55;  // B52 keypad 2
  localparam [5:0] K_NP4   = 6'd56;  // C51 keypad 4
  localparam [5:0] K_NP8   = 6'd57;  // D52 keypad 8

  localparam [7:0] S000 = 8'hE0;  //! marker for the three bytes "000" (F5, mode Off)
  localparam [7:0] S00  = 8'hE1;  //! marker for the two bytes "00" (F6, mode Off)

  //! ESC [ nn _ marker.
  function automatic [7:0] csi;
    input [6:0] n;
    begin
      csi = {1'b1, n};
    end
  endfunction

  //! The pattern most keys follow in the facts table: Off and Off+Shift
  //! send `off` (00 = nothing), On sends ESC [ n _, On+Shift ESC [ n+1 _,
  //! Ctrl sends nothing in both modes ("no code"), and so does LOCK
  //! (spec keys.json, every such key: lock = no code).
  function automatic [7:0] std;
    input [7:0] off;
    input [6:0] n;
    input       sh, ct, ec, lk;
    begin
      std = (ct || lk) ? 8'h00 : ec ? csi(n + {6'd0, sh}) : off;
    end
  endfunction

  function automatic [7:0] key_code;
    input [5:0] id;
    input       sh, ct, ec, lk;
    begin
      case (id)
        // Same byte in both modes and with every modifier.
        K_UP:    key_code = 8'h1C;
        K_DOWN:  key_code = 8'h0B;
        K_LEFT:  key_code = 8'h08;
        K_RIGHT: key_code = 8'h18;
        K_HOME:  key_code = 8'h1D;
        K_DEL:   key_code = 8'h7F;
        // Same byte in both modes, nothing with Ctrl.
        K_ESC:   key_code = ct ? 8'h00 : 8'h1B;
        K_KPENT: key_code = ct ? 8'h00 : 8'h0D;
        K_TAB:   key_code = std(8'h09, 7'd16, sh, ct, ec, lk);
        K_F1:    key_code = std(8'h1E, 7'd50, sh, ct, ec, lk);
        // F2, F3: Ctrl sends nothing Off, ESC [ 54 _ / 57 _ On.
        K_F2:    key_code = ct ? (ec ? csi(7'd54) : 8'h00) : std(8'h1F, 7'd52, sh, 1'b0, ec, lk);
        K_F3:    key_code = ct ? (ec ? csi(7'd57) : 8'h00) : std(8'h1B, 7'd55, sh, 1'b0, ec, lk);
        K_F4:    key_code = std(8'h00, 7'd58, sh, ct, ec, lk);  // Off: nothing
        K_F5:    key_code = std(S000,  7'd60, sh, ct, ec, lk);  // Off: 30 30 30
        K_F6:    key_code = std(S00,   7'd62, sh, ct, ec, lk);  // Off: 30 30
        K_F7:    key_code = std(8'h3D, 7'd64, sh, ct, ec, lk);
        K_F8:    key_code = std(8'h2B, 7'd66, sh, ct, ec, lk);
        // HJELP: nothing Off (a local key); Ctrl+HJELP is MODE (local,
        // opens set-up), nothing to the host. On is NOT in the facts
        // tables: kept as it was, ESC [ 46 _ / 47 _.
        K_HJELP: key_code = std(8'h00, 7'd46, sh, ct, ec, lk);
        K_FUNK:  key_code = std(8'h16, 7'd42, sh, ct, ec, lk);
        K_SKRIV: key_code = std(8'h00, 7'd44, sh, ct, ec, lk);  // Off: nothing
        K_ANGRE: key_code = std(8'h15, 7'd30, sh, ct, ec, lk);
        // SLUTT: nothing Off, with or without Shift or Ctrl (it is BREAK on
        // the real terminal, not a byte - not modelled). On: ESC [ 48 _,
        // Shift ESC [ 49 _ - MEASURED, spec keys.json G54 (it was 48 with
        // or without Shift here before, not measured then).
        K_SLUTT: key_code = std(8'h00, 7'd48, sh, ct, ec, lk);
        // P1-P8: empty after power-on, they send nothing in both modes with
        // every modifier (spec keys.json G1-G8). Programming them over the
        // host line is not modelled.
        K_PKEY:  key_code = 8'h00;
        // The numeric pad: its digit with or without Shift, under LOCK and
        // CAPS, in both modes; nothing with Ctrl (spec keys.json, flags 07).
        K_NP0:   key_code = ct ? 8'h00 : 8'h30;
        K_NP1:   key_code = ct ? 8'h00 : 8'h31;
        K_NP2:   key_code = ct ? 8'h00 : 8'h32;
        K_NP3:   key_code = ct ? 8'h00 : 8'h33;
        K_NP4:   key_code = ct ? 8'h00 : 8'h34;
        K_NP5:   key_code = ct ? 8'h00 : 8'h35;
        K_NP6:   key_code = ct ? 8'h00 : 8'h36;
        K_NP7:   key_code = ct ? 8'h00 : 8'h37;
        K_NP8:   key_code = ct ? 8'h00 : 8'h38;
        K_NP9:   key_code = ct ? 8'h00 : 8'h39;
        K_NPMIN: key_code = ct ? 8'h00 : 8'h2D;
        K_NPDOT: key_code = ct ? 8'h00 : 8'h2E;
        K_ROLLD: key_code = std(8'h05, 7'd32, sh, ct, ec, lk);
        K_ROLLU: key_code = std(8'h06, 7'd28, sh, ct, ec, lk);
        K_INNS:  key_code = std(8'h07, 7'd82, sh, ct, ec, lk);
        K_STRYK: key_code = std(8'h04, 7'd10, sh, ct, ec, lk);
        K_MERK:  key_code = std(8'h0E, 7'd0,  sh, ct, ec, lk);
        K_FELT:  key_code = std(8'h02, 7'd2,  sh, ct, ec, lk);
        K_AVSN:  key_code = std(8'h01, 7'd4,  sh, ct, ec, lk);
        K_SETN:  key_code = std(8'h03, 7'd6,  sh, ct, ec, lk);
        K_ORD:   key_code = std(8'h00, 7'd8,  sh, ct, ec, lk);  // Off: nothing
        K_JUST:  key_code = std(8'h12, 7'd24, sh, ct, ec, lk);
        // KOPI Off: 10 ("arriving late" on the real terminal - the delay is
        // not modelled, the byte is sent at once).
        K_KOPI:  key_code = std(8'h10, 7'd12, sh, ct, ec, lk);
        K_FLYTT: key_code = std(8'h19, 7'd14, sh, ct, ec, lk);
        K_TABR:  key_code = std(8'h09, 7'd40, sh, ct, ec, lk);
        K_TABL:  key_code = std(8'h15, 7'd38, sh, ct, ec, lk);
        K_FLDR:  key_code = std(8'h17, 7'd36, sh, ct, ec, lk);
        K_FLDL:  key_code = std(8'h0C, 7'd34, sh, ct, ec, lk);
        K_NEWP:  key_code = std(8'h08, 7'd86, sh, ct, ec, lk);
        K_E47:   key_code = std(8'h1A, 7'd22, sh, ct, ec, lk);
        K_E49:   key_code = std(8'h13, 7'd26, sh, ct, ec, lk);
        K_F48:   key_code = std(8'h11, 7'd18, sh, ct, ec, lk);
        K_F49:   key_code = std(8'h14, 7'd20, sh, ct, ec, lk);
        K_C99:   key_code = std(8'h05, 7'd84, sh, ct, ec, lk);
        default: key_code = 8'h00;
      endcase
    end
  endfunction

  reg [5:0] s_main_id, s_ext_id, s_alt_id;

  assign main_is_key = (s_main_id != K_NONE);
  // Ctrl + Tab reaches F47: there Ctrl is the way to the key, not the 4580
  // CTRL modifier (as RetroCore's Tdv4580Keyboard does), so it is not passed on.
  wire s_ctrl_tab = ctrl && (code == 8'h0D);
  assign main_code   = key_code(s_main_id, shift, ctrl && !s_ctrl_tab, ext_ctrl, lock);
  assign ext_code    = key_code(s_ext_id,  shift, ctrl, ext_ctrl, lock);
  assign alt_code    = key_code(s_alt_id,  shift, ctrl, ext_ctrl, lock);

  //--------------------------------------------------------------------------
  // Extended (E0-prefixed) keys.
  //
  // Arrows, Home, Delete, keypad Enter: BARE C0 BYTES on a TDV, never an
  // escape sequence, the same in both modes (facts table rows A48 B47 B48
  // B49 C48 E14 B54).
  //
  // PageUp -> D47 RollUp, PageDown -> D49 RollDown: the owner's PC key map
  // (spec pc-keymap.json, 2026-12-07, the clash with nd-120 decided for
  // RetroCore). Until 07-DEC-2026 the Verilog had them the other way round
  // (the RetroTerm registry: "D49 ROLLDN (Page Up, physically)"). Measured
  // live against PED back then: ROLLDN scrolls to LATER lines and ROLLUP to
  // EARLIER ones - the names describe which way the paper rolls.
  //   Insert   -> D99 EKSP INNS, the TDV's own Insert-mode toggle
  //   End      -> G54 SLUTT ("slutt" is Norwegian for "end")
  //   Windows  -> G51 FUNK (01-SEP-2026 second entry point beside F10).
  //     FUNK is a prefix on the real keyboard: press it, then the NEXT key
  //     is what it modifies (FINDINGS-2026-08-20.md) - a stray press
  //     swallowing the next key is expected, not a bug.
  //--------------------------------------------------------------------------

  always @(*) begin
    case (code)
      8'h75:   s_ext_id = K_UP;
      8'h72:   s_ext_id = K_DOWN;
      8'h6B:   s_ext_id = K_LEFT;
      8'h74:   s_ext_id = K_RIGHT;
      8'h6C:   s_ext_id = K_HOME;
      8'h71:   s_ext_id = K_DEL;
      8'h5A:   s_ext_id = K_KPENT;
      8'h7D:   s_ext_id = K_ROLLU;   // Page Up   -> D47 RollUp
      8'h7A:   s_ext_id = K_ROLLD;   // Page Down -> D49 RollDown
      8'h70:   s_ext_id = K_INNS;    // Insert
      8'h69:   s_ext_id = K_SLUTT;   // End
      8'h1F:   s_ext_id = K_FUNK;    // Windows key
      default: s_ext_id = K_NONE;    // no TDV equivalent: send NOTHING
    endcase
  end

  //--------------------------------------------------------------------------
  // Special keys without the E0 prefix.
  //
  // PC Backspace = E14 DEL (7F), the 4580 key in Backspace's place; the PC
  // Left arrow alone is B47 cursor left (owner's decision 2026-12-11, "make
  // sure ALL emulators agree"). From 2026-12-07 it was B47 (08), and before
  // that DEL (7F) from 31-AUG-2026. PC Delete sends 7F (E14 DEL) too.
  // PC Tab = A49 tab right, the same key as Alt+T (owner's decision
  // 2026-12-11, "make all emulators the same": NOTIS-BG moves to the next
  // form field only on A49, measured on nd100x). Ctrl+Tab = F47 TAB+ TAB-
  // (09 Off, ESC [ 16 _ On), the key NOTIS-WP sets and removes tab stops
  // with (reference card ND-99.007.2-NO). Until then PC Tab was F47. Esc = G0.
  //
  // The owner's PC key map (spec pc-keymap.json, 2026-12-07: "RetroCore's
  // map + nd-120's Alt keys", every clash decided for RetroCore):
  // F1-F8 = the programmable keys P1-P8 (G1-G8), which send nothing after
  // power-on; F11 = HJELP G53; F12 = SLUTT G54. F9 = HJELP and F10 = FUNK
  // stay (nd-120 keys that clash with nothing). Until 07-DEC-2026 F1-F8 were
  // the 4580's F1-F8 (F51-F54, E51-E54), F11 SKRIV and F12 ANGRE; no PC key
  // reaches the 4580's F1-F8 now (their entries in key_code stay). SKRIV
  // and ANGRE are still on Alt+P and Alt+A.
  //
  // The numeric pad without E0 follows Num Lock (owner's decision
  // 2026-12-07). Num Lock on: the 4580's pad (A51 ...), every digit
  // including 8, 2 and 4 (spec keys.json). Num Lock off: the pad keys are
  // what a PC makes of them - the same TDV keys as the E0 arrows, Home, End,
  // Insert, Delete, Page Up and Page Down (s_ext_id of the same scancode);
  // pad 5 and pad - keep their digit/minus, as a PC has no other meaning
  // for them. Keypad Enter always has E0.
  //
  // Up/Down/Left without E0 (75/72/6B): measured live on the Nexys 4 DDR
  // 01/02-SEP-2026 via the 7-seg scancode tap (nd120_nexys4ddr_top.v sw[5]):
  // its onboard USB-to-PS/2 bridge DROPS THE E0 PREFIX for the Up, Down and
  // Left arrows (Right keeps it) - a documented Digilent quirk (forum
  // .digilent.com topic 16515). A PC reading the same keyboard sees proper
  // extended keys. On the Nexys those three arrows therefore arrive exactly
  // as the keypad 8, 2 and 4 and FOLLOW NUM LOCK too: with Num Lock on they
  // send 8, 2 and 4. Until 07-DEC-2026 the bare codes were always arrows and
  // the pad 8, 2 and 4 never sent their digits. (An earlier note said Left came back as 0x66, Backspace's code -
  // that was a 6B/66 misread on the 7-seg, corrected 02-SEP-2026.)
  //--------------------------------------------------------------------------

  always @(*) begin
    case (code)
      8'h75:   s_main_id = numlock ? K_NP8 : K_UP;     // keypad 8 (Nexys: also Up)
      8'h72:   s_main_id = numlock ? K_NP2 : K_DOWN;   // keypad 2 (Nexys: also Down)
      8'h6B:   s_main_id = numlock ? K_NP4 : K_LEFT;   // keypad 4 (Nexys: also Left)
      8'h66:   s_main_id = K_DEL;    // Backspace = E14 DEL
      8'h0D:   s_main_id = ctrl ? K_TAB : K_TABR;  // Tab = A49, Ctrl+Tab = F47
      8'h76:   s_main_id = K_ESC;    // Esc
      8'h05:   s_main_id = K_PKEY;   // F1 -> P1
      8'h06:   s_main_id = K_PKEY;   // F2 -> P2
      8'h04:   s_main_id = K_PKEY;   // F3 -> P3
      8'h0C:   s_main_id = K_PKEY;   // F4 -> P4
      8'h03:   s_main_id = K_PKEY;   // F5 -> P5
      8'h0B:   s_main_id = K_PKEY;   // F6 -> P6
      8'h83:   s_main_id = K_PKEY;   // F7 -> P7
      8'h0A:   s_main_id = K_PKEY;   // F8 -> P8
      8'h01:   s_main_id = K_HJELP;  // F9
      8'h09:   s_main_id = K_FUNK;   // F10
      8'h78:   s_main_id = K_HJELP;  // F11
      8'h07:   s_main_id = K_SLUTT;  // F12
      8'h70:   s_main_id = numlock ? K_NP0   : K_INNS;   // keypad 0 / Insert
      8'h69:   s_main_id = numlock ? K_NP1   : K_SLUTT;  // keypad 1 / End
      8'h7A:   s_main_id = numlock ? K_NP3   : K_ROLLD;  // keypad 3 / Page Down
      8'h73:   s_main_id = K_NP5;                        // keypad 5
      8'h74:   s_main_id = numlock ? K_NP6   : K_RIGHT;  // keypad 6 / Right
      8'h6C:   s_main_id = numlock ? K_NP7   : K_HOME;   // keypad 7 / Home
      8'h7D:   s_main_id = numlock ? K_NP9   : K_ROLLU;  // keypad 9 / Page Up
      8'h7B:   s_main_id = K_NPMIN;                      // keypad -
      8'h71:   s_main_id = numlock ? K_NPDOT : K_DEL;    // keypad . / Delete
      default: s_main_id = K_NONE;
    endcase
  end

  //--------------------------------------------------------------------------
  // ALT + letter: the TDV keys a PC keyboard does not have (owner's decision
  // 2026-12-07). Each sends exactly what the real key sends in the current
  // mode, with Shift and Ctrl as on the real key. Letters picked from the
  // key's Norwegian name where free, else from its place; the same table is
  // in Verilog/Terminals/README.md. Alt on any other key sends NOTHING (no
  // stray text). The old Alt codes that matched no TDV key (DO, COMMAND,
  // FIND, SELECT, PUSH1-8 as ESC P N<n> ESC \) are gone.
  //--------------------------------------------------------------------------

  always @(*) begin
    case (code)
      8'h1B:   s_alt_id = K_STRYK;  // Alt+S  STRYK
      8'h1C:   s_alt_id = K_ANGRE;  // Alt+A  ANGRE
      8'h3A:   s_alt_id = K_MERK;   // Alt+M  MERK
      8'h2B:   s_alt_id = K_FELT;   // Alt+F  FELT
      8'h2A:   s_alt_id = K_AVSN;   // Alt+V  AVSN (aVsnitt)
      8'h31:   s_alt_id = K_SETN;   // Alt+N  SETN (setNing)
      8'h44:   s_alt_id = K_ORD;    // Alt+O  ORD
      8'h3B:   s_alt_id = K_JUST;   // Alt+J  JUST
      8'h42:   s_alt_id = K_KOPI;   // Alt+K  KOPI
      8'h35:   s_alt_id = K_FLYTT;  // Alt+Y  FLYTT
      8'h4D:   s_alt_id = K_SKRIV;  // Alt+P  SKRIV (print)
      8'h3C:   s_alt_id = K_FUNK;   // Alt+U  FUNK
      8'h33:   s_alt_id = K_HJELP;  // Alt+H  HJELP
      8'h22:   s_alt_id = K_SLUTT;  // Alt+X  SLUTT (eXit; the MEGA65 build uses it)
      8'h43:   s_alt_id = K_INNS;   // Alt+I  EKSP INNS
      8'h2C:   s_alt_id = K_TABR;   // Alt+T  A49 tab right
      8'h2D:   s_alt_id = K_TABL;   // Alt+R  A47 tab left
      8'h34:   s_alt_id = K_FLDR;   // Alt+G  C49 field right
      8'h23:   s_alt_id = K_FLDL;   // Alt+D  C47 field left
      8'h24:   s_alt_id = K_NEWP;   // Alt+E  E13 new paragraph
      8'h32:   s_alt_id = K_E47;    // Alt+B  E47 << >>
      8'h21:   s_alt_id = K_E49;    // Alt+C  E49 <> ><
      8'h1D:   s_alt_id = K_F48;    // Alt+W  F48 (... ...)
      8'h15:   s_alt_id = K_F49;    // Alt+Q  F49 /aaa aaa
      8'h1A:   s_alt_id = K_C99;    // Alt+Z  C99 squiggle
      default: s_alt_id = K_NONE;
    endcase
  end


  //--------------------------------------------------------------------------
  // Norwegian (NS 4551-1) override - identical data to ps2_ascii_table.v.
  // See that file's header for the full rationale (position source, 7-bit
  // ISO 646 byte values, no dead-key composition).
  //--------------------------------------------------------------------------

  reg [7:0] no_unshifted, no_shifted;
  reg       no_override;

  always @(*) begin
    no_override  = 1'b1;
    no_unshifted = 8'h00;
    no_shifted   = 8'h00;
    case (code)
      8'h1E: begin no_unshifted = "2"; no_shifted = 8'h22; end
      8'h25: begin no_unshifted = "4"; no_shifted = 8'h24; end
      8'h36: begin no_unshifted = "6"; no_shifted = "&";   end
      8'h3D: begin no_unshifted = "7"; no_shifted = "/";   end
      8'h3E: begin no_unshifted = "8"; no_shifted = "(";   end
      8'h46: begin no_unshifted = "9"; no_shifted = ")";   end
      8'h45: begin no_unshifted = "0"; no_shifted = "=";   end

      8'h54: begin no_unshifted = 8'h7D; no_shifted = 8'h5D; end  // D11  aa / AA
      8'h4C: begin no_unshifted = 8'h7C; no_shifted = 8'h5C; end  // C10  oe / OE
      8'h52: begin no_unshifted = 8'h7B; no_shifted = 8'h5B; end  // C11  ae / AE

      8'h4E: begin no_unshifted = "+";   no_shifted = "?";   end
      8'h55: begin no_unshifted = 8'h5C; no_shifted = 8'h60; end
      8'h5D: begin no_unshifted = 8'h27; no_shifted = "*";   end
      8'h41: begin no_unshifted = ",";   no_shifted = ";";   end
      8'h49: begin no_unshifted = ".";   no_shifted = ":";   end
      8'h4A: begin no_unshifted = "-";   no_shifted = 8'h5F; end
      8'h61: begin no_unshifted = "<";   no_shifted = ">";   end

      // D12 "^ ~": ^ plain, ~ with Shift (spec keys.json D12). It was a dead
      // key here (nothing plain) until 07-DEC-2026.
      8'h5B: begin no_unshifted = 8'h5E; no_shifted = 8'h7E; end
      // E12 "@ `", the key left of 1 (spec keys.json E12, pc-keymap
      // NordicPipeSection).
      8'h0E: begin no_unshifted = 8'h40; no_shifted = 8'h60; end

      default: no_override = 1'b0;
    endcase
  end

  reg [7:0] us_unshifted, us_shifted;

  assign unshifted = (layout_no && no_override) ? no_unshifted : us_unshifted;
  assign shifted   = (layout_no && no_override) ? no_shifted   : us_shifted;

  //--------------------------------------------------------------------------
  // Main table: letters/digits/punctuation identical to ps2_ascii_table.v.
  // Only the typewriter block: every special key is in the key tables above.
  //--------------------------------------------------------------------------
  always @(*) begin
    case (code)
      // --- letters ---------------------------------------------------------
      8'h1C: begin us_unshifted = "a"; us_shifted = "A"; end
      8'h32: begin us_unshifted = "b"; us_shifted = "B"; end
      8'h21: begin us_unshifted = "c"; us_shifted = "C"; end
      8'h23: begin us_unshifted = "d"; us_shifted = "D"; end
      8'h24: begin us_unshifted = "e"; us_shifted = "E"; end
      8'h2B: begin us_unshifted = "f"; us_shifted = "F"; end
      8'h34: begin us_unshifted = "g"; us_shifted = "G"; end
      8'h33: begin us_unshifted = "h"; us_shifted = "H"; end
      8'h43: begin us_unshifted = "i"; us_shifted = "I"; end
      8'h3B: begin us_unshifted = "j"; us_shifted = "J"; end
      8'h42: begin us_unshifted = "k"; us_shifted = "K"; end
      8'h4B: begin us_unshifted = "l"; us_shifted = "L"; end
      8'h3A: begin us_unshifted = "m"; us_shifted = "M"; end
      8'h31: begin us_unshifted = "n"; us_shifted = "N"; end
      8'h44: begin us_unshifted = "o"; us_shifted = "O"; end
      8'h4D: begin us_unshifted = "p"; us_shifted = "P"; end
      8'h15: begin us_unshifted = "q"; us_shifted = "Q"; end
      8'h2D: begin us_unshifted = "r"; us_shifted = "R"; end
      8'h1B: begin us_unshifted = "s"; us_shifted = "S"; end
      8'h2C: begin us_unshifted = "t"; us_shifted = "T"; end
      8'h3C: begin us_unshifted = "u"; us_shifted = "U"; end
      8'h2A: begin us_unshifted = "v"; us_shifted = "V"; end
      8'h1D: begin us_unshifted = "w"; us_shifted = "W"; end
      8'h22: begin us_unshifted = "x"; us_shifted = "X"; end
      8'h35: begin us_unshifted = "y"; us_shifted = "Y"; end
      8'h1A: begin us_unshifted = "z"; us_shifted = "Z"; end

      // --- digits and their shifted symbols (US layout) --------------------
      8'h45: begin us_unshifted = "0"; us_shifted = ")"; end
      8'h16: begin us_unshifted = "1"; us_shifted = "!"; end
      8'h1E: begin us_unshifted = "2"; us_shifted = "@"; end
      8'h26: begin us_unshifted = "3"; us_shifted = "#"; end
      8'h25: begin us_unshifted = "4"; us_shifted = "$"; end
      8'h2E: begin us_unshifted = "5"; us_shifted = "%"; end
      8'h36: begin us_unshifted = "6"; us_shifted = "^"; end
      8'h3D: begin us_unshifted = "7"; us_shifted = "&"; end
      8'h3E: begin us_unshifted = "8"; us_shifted = "*"; end
      8'h46: begin us_unshifted = "9"; us_shifted = "("; end

      // --- punctuation -----------------------------------------------------
      8'h0E: begin us_unshifted = "`";  us_shifted = "~"; end
      8'h4E: begin us_unshifted = "-";  us_shifted = "_"; end
      8'h55: begin us_unshifted = "=";  us_shifted = "+"; end
      8'h54: begin us_unshifted = "[";  us_shifted = "{"; end
      8'h5B: begin us_unshifted = "]";  us_shifted = "}"; end
      8'h5D: begin us_unshifted = 8'h5C; us_shifted = "|"; end  // 0x5C backslash (8'hXX, not "\\" - Quartus lexer)
      8'h4C: begin us_unshifted = ";";  us_shifted = ":"; end
      8'h52: begin us_unshifted = "'";  us_shifted = 8'h22; end
      8'h41: begin us_unshifted = ",";  us_shifted = "<"; end
      8'h49: begin us_unshifted = ".";  us_shifted = ">"; end
      8'h4A: begin us_unshifted = "/";  us_shifted = "?"; end

      // --- the control keys a console needs --------------------------------
      8'h29: begin us_unshifted = 8'h20; us_shifted = 8'h20; end  // space
      8'h5A: begin us_unshifted = 8'h0D; us_shifted = 8'h0D; end  // Enter -> CR

      default: begin us_unshifted = 8'h00; us_shifted = 8'h00; end
    endcase
  end

endmodule

`default_nettype wire
