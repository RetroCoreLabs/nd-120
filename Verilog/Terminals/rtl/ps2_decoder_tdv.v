//============================================================================
//! PS/2 scancode stream -> terminal bytes, TDV2200 table. Modifier state
//! and lookup only.
//!
//! Part of the board-independent terminal core (Verilog/Terminals/).
//! Thin sibling of ps2_decoder.v (VT100) - IDENTICAL logic, the only
//! difference is which ascii table it instantiates. ps2_decoder.v hardcodes
//! the instance name `ps2_ascii_table`, so it cannot be reused directly for
//! a second table without either a compile-time table-select inside that
//! file (risking the tested VT100 path) or this sibling. Per the decision
//! to keep VT100 and TDV2200 as two separate, compile-time-selected
//! modules (not a shared/branching implementation), this is the sibling.
//!
//! 07-DEC-2026: no longer identical to ps2_decoder.v - the special keys
//! take Shift, Ctrl and the Extended Control Mode setting from the table
//! (ps2_ascii_table_tdv.v), and Alt reaches TDV keys only.
//!
//! Written 31-AUG-2026.
//============================================================================

`default_nettype none

module ps2_decoder_tdv (
    input wire clk,
    input wire rst_n,  //! async reset, active low

    //! One scancode, already framed and stripped of its E0/F0 prefixes.
    input wire       code_valid,     //! strobe, one clock
    input wire [7:0] code_data,      //! the scancode itself
    input wire       code_release,   //! this was a key RELEASE (F0 seen)
    input wire       code_extended,  //! this had the E0 prefix

    //! 0 = US ANSI, 1 = Norwegian. See ps2_ascii_table_tdv.v.
    input wire       layout_no,

    //! The set-up switch Extended Control Mode: 0 = Off (the factory
    //! setting), 1 = On. Decides what the special keys send - one byte Off,
    //! ESC [ nn _ On (see ps2_ascii_table_tdv.v). A board setting; drive it
    //! from the same source as terminal_top.ext_ctrl.
    input wire       ext_ctrl,

    output reg       ascii_valid,  //! one clock per character produced
    output reg [7:0] ascii_data,

    //! Modifier state, exposed because a board may want to light a lamp.
    output wire shift_active,
    output wire ctrl_active,
    output wire caps_active,
    output wire alt_active,
    //! PC Num Lock. Toggled by the Num Lock key (77, no E0); starts ON. A
    //! board may light a lamp with it. The keyboard's own Num Lock LED is
    //! not driven: ps2_keyboard_tdv.v only receives, it has no host-to-
    //! keyboard sender for the ED command.
    output wire numlock_active
);

  localparam [7:0] SC_LSHIFT = 8'h12;
  localparam [7:0] SC_RSHIFT = 8'h59;
  localparam [7:0] SC_CTRL   = 8'h14;
  localparam [7:0] SC_CAPS   = 8'h58;
  //! Left Alt is a plain (non-extended) 0x11; Right Alt arrives as E0 11.
  //! Both held to the same modifier bit - there is no separate AltGr
  //! behaviour implemented, matching Ctrl's single bit above.
  localparam [7:0] SC_ALT    = 8'h11;
  //! Scroll Lock = the 4580's LOCK key (spec pc-keymap.json "Scroll" -> C0).
  //! LOCK latches Shift and sends nothing; a Shift key going down releases
  //! it (spec keys.json specialKeys C0, 4580 ROM L0197 / L018D).
  localparam [7:0] SC_SCROLL = 8'h7E;
  //! Num Lock: the keypad sends digits (on) or acts as arrows (off) - owner's
  //! decision 2026-12-07, see ps2_ascii_table_tdv.v. STARTS ON: the spec's
  //! keypad cases (keys.json) are the 4580 digits, and a PC boots with Num
  //! Lock on too. Choice, not a measurement of anything.
  localparam [7:0] SC_NUMLOCK = 8'h77;

  reg s_lshift, s_rshift, s_ctrl, s_caps, s_lalt, s_ralt, s_lock;
  reg s_numlock;

  assign numlock_active = s_numlock;

  assign shift_active = s_lshift | s_rshift;
  assign ctrl_active  = s_ctrl;
  assign caps_active  = s_caps;
  assign alt_active   = s_lalt | s_ralt;

  wire s_shifted = s_lshift | s_rshift;

  wire [7:0] s_ascii_unshifted;
  wire [7:0] s_ascii_shifted;
  wire       s_main_is_key;
  wire [7:0] s_main_code;
  wire [7:0] s_ext_code;
  wire [7:0] s_alt_code;

  ps2_ascii_table_tdv TABLE (
      .code       (code_data),
      .layout_no  (layout_no),
      .shift      (s_shifted),
      .ctrl       (s_ctrl),
      .ext_ctrl   (ext_ctrl),
      .lock       (s_lock),
      .numlock    (s_numlock),
      .unshifted  (s_ascii_unshifted),
      .shifted    (s_ascii_shifted),
      .main_is_key(s_main_is_key),
      .main_code  (s_main_code),
      .ext_code   (s_ext_code),
      .alt_code   (s_alt_code)
  );

  //! Caps lock affects letters only - not digits, not punctuation. On the
  //! Norwegian layout the letters include ae, o-slash and a-ring (7B-7D),
  //! which CAPS turns into 5B-5D (spec keys.json C10, C11, D11: caps).
  wire s_is_letter   = ((s_ascii_unshifted >= "a") && (s_ascii_unshifted <= "z"))
                     || (layout_no && (s_ascii_unshifted >= 8'h7B) && (s_ascii_unshifted <= 8'h7D));
  //! LOCK gives the shifted character on every typewriter key (spec
  //! keys.json, lock = the shift column on every one of them).
  wire s_use_shifted = (s_shifted | s_lock) ^ (s_caps && s_is_letter);

  wire [7:0] s_ascii_plain = s_use_shifted ? s_ascii_shifted : s_ascii_unshifted;

  //! Control characters, as the 4580 sends them (spec keys.json, the ctrl
  //! column of every typewriter key): a key whose plain character is in
  //! 40-7F sends that character's low five bits (letters 01-1A, @ 00, ^ 1E,
  //! ae/o-slash/a-ring 1B-1D); otherwise a key whose SHIFTED character is in
  //! 40-7F sends the shifted one's low five bits (- _ gives 1F); every other
  //! typewriter key sends 00 (digits, + , . ' <). Space and Enter (20 and
  //! below) send what they send plain. Ctrl+Shift is Ctrl.
  wire [7:0] s_ascii_ctrl = (s_ascii_unshifted <= 8'h20) ? s_ascii_unshifted
                          : s_ascii_unshifted[6] ? {3'b000, s_ascii_unshifted[4:0]}
                          : s_ascii_shifted[6]   ? {3'b000, s_ascii_shifted[4:0]}
                          : 8'h00;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_lshift    <= 1'b0;
      s_rshift    <= 1'b0;
      s_ctrl      <= 1'b0;
      s_caps      <= 1'b0;
      s_lalt      <= 1'b0;
      s_ralt      <= 1'b0;
      s_lock      <= 1'b0;
      s_numlock   <= 1'b1;
      ascii_valid <= 1'b0;
      ascii_data  <= 8'h00;
    end else begin
      ascii_valid <= 1'b0;

      if (code_valid) begin
        case (code_data)
          SC_LSHIFT: begin
            s_lshift <= !code_release;
            if (!code_release) s_lock <= 1'b0;
          end
          SC_RSHIFT: begin
            s_rshift <= !code_release;
            if (!code_release) s_lock <= 1'b0;
          end
          SC_SCROLL: if (!code_release && !code_extended) s_lock <= 1'b1;
          SC_NUMLOCK: if (!code_release && !code_extended) s_numlock <= !s_numlock;
          SC_CTRL:   s_ctrl   <= !code_release;
          SC_CAPS:   if (!code_release) s_caps <= !s_caps;
          SC_ALT: if (code_extended) s_ralt <= !code_release;
                  else               s_lalt <= !code_release;

          default: begin
            if (!code_release) begin
              // E0 keys first (arrows, Home, Delete, keypad Enter, Page
              // Up/Down, Insert, End, Windows), with or without Alt.
              // Then Alt+key: a TDV key a PC keyboard lacks (STRYK, MERK
              // ...), never the plain letter underneath. A key with no
              // Alt binding sends NOTHING while Alt is held, rather than
              // falling through to the plain character - holding Alt and
              // typing should not leak stray text. Then the special keys
              // without E0 (F-keys, Tab, Esc, Backspace), then the
              // typewriter keys. For special keys the table has already
              // applied Shift, Ctrl and the mode; 0x00 = sends nothing.
              if (code_extended) begin
                if (s_ext_code != 8'h00) begin
                  ascii_valid <= 1'b1;
                  ascii_data  <= s_ext_code;
                end
              end else if (alt_active) begin
                if (s_alt_code != 8'h00) begin
                  ascii_valid <= 1'b1;
                  ascii_data  <= s_alt_code;
                end
              end else if (s_main_is_key) begin
                if (s_main_code != 8'h00) begin
                  ascii_valid <= 1'b1;
                  ascii_data  <= s_main_code;
                end
              end else if (s_ascii_plain != 8'h00) begin
                ascii_valid <= 1'b1;
                ascii_data  <= s_ctrl ? s_ascii_ctrl : s_ascii_plain;
              end
            end
          end
        endcase
      end
    end
  end

endmodule

`default_nettype wire
