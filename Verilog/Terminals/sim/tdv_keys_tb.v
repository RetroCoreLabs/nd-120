//============================================================================
//! Self-checking testbench: PC key -> ps2_decoder_tdv -> key_tdv2200 ->
//! the bytes on the line to the host, in BOTH settings of the set-up switch
//! Extended Control Mode.
//!
//! Every expected byte below is taken from RetroCore
//! Nuget/_shared/docs/tdv2200-9s-hardware-facts.md, "Every key's host
//! bytes, both modes" and "More keys, Extended Control Off" (MEASURED on the
//! real 9 S firmware with the 4580 keyboard's own codes, 2026-12-06), except
//! where a line says "not measured, kept as before".
//!
//! The scancodes are driven straight into the decoder (code_valid strobes),
//! not as PS/2 serial frames: the framing is tested in ps2_keyboard_tdv_tb.v,
//! and this way every key in both modes runs in milliseconds.
//!
//! Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL".
//!
//! Written 07-DEC-2026.
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module tdv_keys_tb;

  localparam [7:0] ESC = 8'h1B;

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  reg       code_valid = 1'b0;
  reg [7:0] code_data = 8'h00;
  reg       code_release = 1'b0;
  reg       code_extended = 1'b0;
  reg       ext_ctrl = 1'b0;

  wire       key_valid;
  wire [7:0] key_data;
  wire       out_valid;
  wire [7:0] out_data;

  integer errors = 0;
  integer checks = 0;

  always #12.5 clk = ~clk;  // 40 MHz

  ps2_decoder_tdv DEC (
      .clk          (clk),
      .rst_n        (rst_n),
      .code_valid   (code_valid),
      .code_data    (code_data),
      .code_release (code_release),
      .code_extended(code_extended),
      .layout_no    (1'b0),
      .ext_ctrl     (ext_ctrl),
      .ascii_valid  (key_valid),
      .ascii_data   (key_data),
      .shift_active (),
      .ctrl_active  (),
      .caps_active  (),
      .alt_active   (),
      .numlock_active()
  );

  //! A modelled UART: busy for 40 clocks after each byte (key_tdv2200_tb.v).
  reg  [7:0] s_busy_cnt = 8'd0;
  wire       uart_ready = (s_busy_cnt == 8'd0);

  reg [7:0] rx_bytes[0:255];
  integer   rx_count = 0;

  always @(posedge clk) begin
    if (s_busy_cnt != 8'd0) begin
      s_busy_cnt <= s_busy_cnt - 8'd1;
    end else if (out_valid) begin
      rx_bytes[rx_count[7:0]] <= out_data;
      rx_count   <= rx_count + 1;
      s_busy_cnt <= 8'd40;
    end
  end

  key_tdv2200 EXP (
      .clk      (clk),
      .rst_n    (rst_n),
      .key_valid(key_valid),
      .key_data (key_data),
      .out_valid(out_valid),
      .out_data (out_data),
      .out_ready(uart_ready)
  );

  //! One scancode event, driven on the negedge.
  task ev;
    input [7:0] code;
    input       extended;
    input       release_it;
    begin
      @(negedge clk);
      code_data     = code;
      code_extended = extended;
      code_release  = release_it;
      code_valid    = 1'b1;
      @(negedge clk);
      code_valid    = 1'b0;
    end
  endtask

  task drain;
    integer quiet, last;
    begin
      quiet = 0;
      last  = rx_count;
      while (quiet < 300) begin
        @(posedge clk);
        if (rx_count == last) quiet = quiet + 1;
        else begin
          quiet = 0;
          last  = rx_count;
        end
      end
    end
  endtask

  //! Modifier masks for tap(): bit 0 Shift, bit 1 Ctrl, bit 2 Alt.
  localparam [2:0] NONE = 3'b000, SH = 3'b001, CT = 3'b010, AL = 3'b100;

  //! Press and release one key with the given modifiers held, then compare
  //! what reached the host with `seq` (the last `len` bytes of it).
  task tap;
    input [2:0]  mods;
    input [7:0]  code;
    input        extended;
    input [47:0] seq;
    input integer len;
    input [1023:0] what;
    integer start, i;
    reg [7:0] want;
    begin
      checks = checks + 1;
      start = rx_count;
      if (mods[0]) ev(8'h12, 1'b0, 1'b0);
      if (mods[1]) ev(8'h14, 1'b0, 1'b0);
      if (mods[2]) ev(8'h11, 1'b0, 1'b0);
      ev(code, extended, 1'b0);
      ev(code, extended, 1'b1);
      if (mods[2]) ev(8'h11, 1'b0, 1'b1);
      if (mods[1]) ev(8'h14, 1'b0, 1'b1);
      if (mods[0]) ev(8'h12, 1'b0, 1'b1);
      drain;
      if (rx_count - start != len) begin
        $display("FAIL: %0s (mode %0s) - got %0d bytes, expected %0d",
                 what, ext_ctrl ? "On" : "Off", rx_count - start, len);
        for (i = start; i < rx_count; i = i + 1) $display("      byte %02x", rx_bytes[i % 256]);
        errors = errors + 1;
      end else begin
        for (i = 0; i < len; i = i + 1) begin
          want = seq[(len-1-i)*8+:8];
          if (rx_bytes[(start+i) % 256] !== want) begin
            $display("FAIL: %0s (mode %0s) - byte %0d is 0x%02x, expected 0x%02x",
                     what, ext_ctrl ? "On" : "Off", i, rx_bytes[(start+i) % 256], want);
            errors = errors + 1;
          end
        end
      end
    end
  endtask

  //! The bytes ESC [ n n _ as a 40-bit value for tap().
  function [47:0] csi;
    input integer n;
    reg [7:0] tens, ones;
    begin
      tens = 8'h30 + (n / 10);
      ones = 8'h30 + (n % 10);
      csi = {8'h00, ESC, "[", tens, ones, "_"};
    end
  endfunction

  //! A key that follows the common pattern of the facts table: Off and
  //! Off+Shift send `off`, Ctrl sends nothing in both modes, On sends
  //! ESC [ n _, On+Shift ESC [ n+1 _.
  task std_key;
    input [2:0]  base_mods;  //! NONE, or AL for a key reached with Alt
    input [7:0]  code;
    input        extended;
    input [7:0]  off;        //! 00 = sends nothing with the mode Off
    input integer n;
    input [1023:0] what;
    begin
      ext_ctrl = 1'b0;
      tap(base_mods,      code, extended, {40'h0, off}, (off == 8'h00) ? 0 : 1, what);
      tap(base_mods | SH, code, extended, {40'h0, off}, (off == 8'h00) ? 0 : 1, what);
      tap(base_mods | CT, code, extended, 48'h0, 0, what);
      tap(base_mods | CT | SH, code, extended, 48'h0, 0, what);  // Ctrl+Shift = Ctrl
      ext_ctrl = 1'b1;
      tap(base_mods,      code, extended, csi(n),     5, what);
      tap(base_mods | SH, code, extended, csi(n + 1), 5, what);
      tap(base_mods | CT, code, extended, 48'h0, 0, what);
      tap(base_mods | CT | SH, code, extended, 48'h0, 0, what);
      ext_ctrl = 1'b0;
    end
  endtask

  //! A key that sends the same byte in every mode and with every modifier
  //! (arrows, Home, DEL - the facts table's rows A48, B47, B48, B49, C48, E14).
  task same_key;
    input [7:0]  code;
    input        extended;
    input [7:0]  b;
    input [1023:0] what;
    begin
      ext_ctrl = 1'b0;
      tap(NONE, code, extended, {40'h0, b}, 1, what);
      tap(SH,   code, extended, {40'h0, b}, 1, what);
      tap(CT,   code, extended, {40'h0, b}, 1, what);
      ext_ctrl = 1'b1;
      tap(NONE, code, extended, {40'h0, b}, 1, what);
      tap(SH,   code, extended, {40'h0, b}, 1, what);
      tap(CT,   code, extended, {40'h0, b}, 1, what);
      ext_ctrl = 1'b0;
    end
  endtask

  initial begin
    $dumpfile("tdv_keys_tb.vcd");
    $dumpvars(0, tdv_keys_tb);

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (4) @(posedge clk);

    //------------------------------------------------------------------
    // Cursor keys, Home, DEL: one byte, every mode, every modifier.
    // PC Backspace is the TDV left arrow (08), PC Delete is DEL (7F).
    //------------------------------------------------------------------
    same_key(8'h75, 1'b1, 8'h1C, "Up = C48 1C");
    same_key(8'h72, 1'b1, 8'h0B, "Down = A48 0B");
    same_key(8'h6B, 1'b1, 8'h08, "Left = B47 08");
    same_key(8'h74, 1'b1, 8'h18, "Right = B49 18");
    same_key(8'h6C, 1'b1, 8'h1D, "Home = B48 1D");
    same_key(8'h71, 1'b1, 8'h7F, "Delete = E14 7F");
    same_key(8'h66, 1'b0, 8'h7F, "Backspace = E14 DEL 7F");
    // The keypad follows Num Lock (owner's decision 2026-12-07). Num Lock
    // starts ON: the bare codes 75/72/6B are the keypad 8, 2 and 4 and send
    // their digits (spec keys.json D52, B52, C51), nothing with Ctrl. The
    // Nexys USB bridge drops E0 on Up/Down/Left, so there those arrows
    // follow Num Lock as well.
    tap(NONE, 8'h75, 1'b0, {40'h0, 8'h38}, 1, "Num Lock on: keypad 8 = 38");
    tap(NONE, 8'h72, 1'b0, {40'h0, 8'h32}, 1, "Num Lock on: keypad 2 = 32");
    tap(NONE, 8'h6B, 1'b0, {40'h0, 8'h34}, 1, "Num Lock on: keypad 4 = 34");
    tap(SH,   8'h75, 1'b0, {40'h0, 8'h38}, 1, "Num Lock on: Shift+keypad 8 = 38");
    tap(CT,   8'h75, 1'b0, 48'h0, 0, "Num Lock on: Ctrl+keypad 8 = nothing");
    tap(NONE, 8'h74, 1'b0, {40'h0, 8'h36}, 1, "Num Lock on: keypad 6 = 36");
    // The E0 arrows do not follow Num Lock.
    tap(NONE, 8'h75, 1'b1, {40'h0, 8'h1C}, 1, "Num Lock on: E0 Up = 1C");
    // Num Lock off (press and release 77): the pad is the PC's arrows etc.
    ev(8'h77, 1'b0, 1'b0);
    ev(8'h77, 1'b0, 1'b1);
    same_key(8'h75, 1'b0, 8'h1C, "Num Lock off: keypad 8 / bare 75 = Up 1C");
    same_key(8'h72, 1'b0, 8'h0B, "Num Lock off: keypad 2 / bare 72 = Down 0B");
    same_key(8'h6B, 1'b0, 8'h08, "Num Lock off: keypad 4 / bare 6B = Left 08");
    same_key(8'h74, 1'b0, 8'h18, "Num Lock off: keypad 6 = Right 18");
    same_key(8'h6C, 1'b0, 8'h1D, "Num Lock off: keypad 7 = Home 1D");
    same_key(8'h71, 1'b0, 8'h7F, "Num Lock off: keypad . = Delete 7F");
    tap(NONE, 8'h73, 1'b0, {40'h0, 8'h35}, 1, "Num Lock off: keypad 5 stays 35");
    // Back on.
    ev(8'h77, 1'b0, 1'b0);
    ev(8'h77, 1'b0, 1'b1);
    tap(NONE, 8'h75, 1'b0, {40'h0, 8'h38}, 1, "Num Lock on again: keypad 8 = 38");

    //------------------------------------------------------------------
    // Keys with the common pattern.
    //------------------------------------------------------------------
    // PC Tab = A49 tab right; Ctrl+Tab = F47 TAB with Ctrl NOT passed on
    // (owner's decision 2026-12-11, same as RetroCore).
    ext_ctrl = 1'b0;
    tap(NONE,    8'h0D, 1'b0, {40'h0, 8'h09}, 1, "Tab = A49 tab right");
    tap(SH,      8'h0D, 1'b0, {40'h0, 8'h09}, 1, "Shift+Tab = A49 tab right");
    tap(CT,      8'h0D, 1'b0, {40'h0, 8'h09}, 1, "Ctrl+Tab = F47 TAB");
    tap(CT | SH, 8'h0D, 1'b0, {40'h0, 8'h09}, 1, "Ctrl+Shift+Tab = shifted F47");
    ext_ctrl = 1'b1;
    tap(NONE,    8'h0D, 1'b0, csi(40), 5, "Tab = A49 tab right");
    tap(SH,      8'h0D, 1'b0, csi(41), 5, "Shift+Tab = shifted A49");
    tap(CT,      8'h0D, 1'b0, csi(16), 5, "Ctrl+Tab = F47 TAB");
    tap(CT | SH, 8'h0D, 1'b0, csi(17), 5, "Ctrl+Shift+Tab = shifted F47");
    ext_ctrl = 1'b0;
    // The owner's PC map of 07-DEC-2026 (spec pc-keymap.json): F11 = HJELP,
    // F12 = SLUTT, Page Up = D47 RollUp, Page Down = D49 RollDown. Until
    // then F12 was ANGRE, F11 SKRIV and Page Up/Down the other way round.
    std_key(NONE, 8'h07, 1'b0, 8'h00, 48, "F12 = G54 SLUTT");
    std_key(NONE, 8'h78, 1'b0, 8'h00, 46, "F11 = G53 HJELP");
    std_key(NONE, 8'h7D, 1'b1, 8'h06, 28, "Page Up = D47 RollUp");
    std_key(NONE, 8'h7A, 1'b1, 8'h05, 32, "Page Down = D49 RollDown");
    std_key(NONE, 8'h70, 1'b1, 8'h07, 82, "Insert = D99 EKSP INNS");
    std_key(NONE, 8'h1F, 1'b1, 8'h16, 42, "Windows key = G51 FUNK");
    std_key(NONE, 8'h09, 1'b0, 8'h16, 42, "F10 = G51 FUNK");

    //------------------------------------------------------------------
    // Alt + letter: the TDV keys a PC keyboard does not have.
    //------------------------------------------------------------------
    std_key(AL, 8'h1B, 1'b0, 8'h04, 10, "Alt+S = G47 STRYK");
    std_key(AL, 8'h1C, 1'b0, 8'h15, 30, "Alt+A = D48 ANGRE");
    std_key(AL, 8'h3A, 1'b0, 8'h0E,  0, "Alt+M = G9 MERK");
    std_key(AL, 8'h2B, 1'b0, 8'h02,  2, "Alt+F = G10 FELT");
    std_key(AL, 8'h2A, 1'b0, 8'h01,  4, "Alt+V = G11 AVSN");
    std_key(AL, 8'h31, 1'b0, 8'h03,  6, "Alt+N = G12 SETN");
    std_key(AL, 8'h44, 1'b0, 8'h00,  8, "Alt+O = G13 ORD");
    std_key(AL, 8'h3B, 1'b0, 8'h12, 24, "Alt+J = E48 JUST");
    std_key(AL, 8'h42, 1'b0, 8'h10, 12, "Alt+K = G48 KOPI");
    std_key(AL, 8'h35, 1'b0, 8'h19, 14, "Alt+Y = G49 FLYTT");
    std_key(AL, 8'h4D, 1'b0, 8'h00, 44, "Alt+P = G52 SKRIV");
    std_key(AL, 8'h3C, 1'b0, 8'h16, 42, "Alt+U = G51 FUNK");
    std_key(AL, 8'h43, 1'b0, 8'h07, 82, "Alt+I = D99 EKSP INNS");
    std_key(AL, 8'h2C, 1'b0, 8'h09, 40, "Alt+T = A49 tab right");
    std_key(AL, 8'h2D, 1'b0, 8'h15, 38, "Alt+R = A47 tab left");
    std_key(AL, 8'h34, 1'b0, 8'h17, 36, "Alt+G = C49 field right");
    std_key(AL, 8'h23, 1'b0, 8'h0C, 34, "Alt+D = C47 field left");
    std_key(AL, 8'h24, 1'b0, 8'h08, 86, "Alt+E = E13 new paragraph");
    std_key(AL, 8'h32, 1'b0, 8'h1A, 22, "Alt+B = E47 << >>");
    std_key(AL, 8'h21, 1'b0, 8'h13, 26, "Alt+C = E49 <> ><");
    std_key(AL, 8'h1D, 1'b0, 8'h11, 18, "Alt+W = F48 (... ...)");
    std_key(AL, 8'h15, 1'b0, 8'h14, 20, "Alt+Q = F49 /aaa aaa");
    std_key(AL, 8'h1A, 1'b0, 8'h05, 84, "Alt+Z = C99 squiggle");

    //------------------------------------------------------------------
    // Keys with their own pattern.
    //------------------------------------------------------------------
    // PC F1-F8 = the programmable keys P1-P8 (G1-G8), owner's map of
    // 07-DEC-2026 (spec pc-keymap.json). Empty after power-on: nothing in
    // both modes with every modifier (spec keys.json G1-G8). Until then PC
    // F1-F8 were the 4580's F1-F8 (F51-F54, E51-E54), which no PC key
    // reaches now.
    ext_ctrl = 1'b0;
    tap(NONE, 8'h05, 1'b0, 48'h0, 0, "F1 = P1 mode Off");
    tap(SH,   8'h05, 1'b0, 48'h0, 0, "Shift+F1 = P1 mode Off");
    tap(NONE, 8'h06, 1'b0, 48'h0, 0, "F2 = P2 mode Off");
    tap(SH,   8'h06, 1'b0, 48'h0, 0, "Shift+F2 = P2 mode Off");
    tap(NONE, 8'h04, 1'b0, 48'h0, 0, "F3 = P3 mode Off");
    tap(SH,   8'h04, 1'b0, 48'h0, 0, "Shift+F3 = P3 mode Off");
    tap(NONE, 8'h0C, 1'b0, 48'h0, 0, "F4 = P4 mode Off");
    tap(SH,   8'h0C, 1'b0, 48'h0, 0, "Shift+F4 = P4 mode Off");
    tap(NONE, 8'h03, 1'b0, 48'h0, 0, "F5 = P5 mode Off");
    tap(SH,   8'h03, 1'b0, 48'h0, 0, "Shift+F5 = P5 mode Off");
    tap(NONE, 8'h0B, 1'b0, 48'h0, 0, "F6 = P6 mode Off");
    tap(SH,   8'h0B, 1'b0, 48'h0, 0, "Shift+F6 = P6 mode Off");
    tap(NONE, 8'h83, 1'b0, 48'h0, 0, "F7 = P7 mode Off");
    tap(SH,   8'h83, 1'b0, 48'h0, 0, "Shift+F7 = P7 mode Off");
    tap(NONE, 8'h0A, 1'b0, 48'h0, 0, "F8 = P8 mode Off");
    tap(SH,   8'h0A, 1'b0, 48'h0, 0, "Shift+F8 = P8 mode Off");
    ext_ctrl = 1'b1;
    tap(NONE, 8'h05, 1'b0, 48'h0, 0, "F1 = P1 mode On");
    tap(SH,   8'h05, 1'b0, 48'h0, 0, "Shift+F1 = P1 mode On");
    tap(NONE, 8'h06, 1'b0, 48'h0, 0, "F2 = P2 mode On");
    tap(SH,   8'h06, 1'b0, 48'h0, 0, "Shift+F2 = P2 mode On");
    tap(NONE, 8'h04, 1'b0, 48'h0, 0, "F3 = P3 mode On");
    tap(SH,   8'h04, 1'b0, 48'h0, 0, "Shift+F3 = P3 mode On");
    tap(NONE, 8'h0C, 1'b0, 48'h0, 0, "F4 = P4 mode On");
    tap(SH,   8'h0C, 1'b0, 48'h0, 0, "Shift+F4 = P4 mode On");
    tap(NONE, 8'h03, 1'b0, 48'h0, 0, "F5 = P5 mode On");
    tap(SH,   8'h03, 1'b0, 48'h0, 0, "Shift+F5 = P5 mode On");
    tap(NONE, 8'h0B, 1'b0, 48'h0, 0, "F6 = P6 mode On");
    tap(SH,   8'h0B, 1'b0, 48'h0, 0, "Shift+F6 = P6 mode On");
    tap(NONE, 8'h83, 1'b0, 48'h0, 0, "F7 = P7 mode On");
    tap(SH,   8'h83, 1'b0, 48'h0, 0, "Shift+F7 = P7 mode On");
    tap(NONE, 8'h0A, 1'b0, 48'h0, 0, "F8 = P8 mode On");
    tap(SH,   8'h0A, 1'b0, 48'h0, 0, "Shift+F8 = P8 mode On");

    // ESC (G0): 1B both modes, nothing with Ctrl.
    ext_ctrl = 1'b0;
    tap(NONE, 8'h76, 1'b0, {40'h0, ESC}, 1, "Esc Off");
    tap(SH,   8'h76, 1'b0, {40'h0, ESC}, 1, "Esc Off+Shift");
    tap(CT,   8'h76, 1'b0, 48'h0, 0, "Esc Off+Ctrl");
    ext_ctrl = 1'b1;
    tap(NONE, 8'h76, 1'b0, {40'h0, ESC}, 1, "Esc On");
    tap(CT,   8'h76, 1'b0, 48'h0, 0, "Esc On+Ctrl");

    // Keypad Enter (B54): 0D both modes, nothing with Ctrl.
    ext_ctrl = 1'b0;
    tap(NONE, 8'h5A, 1'b1, {40'h0, 8'h0D}, 1, "keypad Enter Off");
    tap(CT,   8'h5A, 1'b1, 48'h0, 0, "keypad Enter Off+Ctrl");
    ext_ctrl = 1'b1;
    tap(NONE, 8'h5A, 1'b1, {40'h0, 8'h0D}, 1, "keypad Enter On");

    // HJELP (G53, F9 and Alt+H): nothing with the mode Off ("local"),
    // nothing with Ctrl (Ctrl+HJELP is MODE, the set-up key). Mode On is
    // not in the facts tables: kept as before, ESC [ 46 _ / 47 _.
    ext_ctrl = 1'b0;
    tap(NONE, 8'h01, 1'b0, 48'h0, 0, "F9 HJELP Off");
    tap(SH,   8'h01, 1'b0, 48'h0, 0, "F9 HJELP Off+Shift");
    tap(AL,   8'h33, 1'b0, 48'h0, 0, "Alt+H HJELP Off");
    ext_ctrl = 1'b1;
    tap(NONE, 8'h01, 1'b0, csi(46), 5, "F9 HJELP On (not measured, as before)");
    tap(SH,   8'h01, 1'b0, csi(47), 5, "F9 HJELP On+Shift (not measured, as before)");
    tap(CT,   8'h01, 1'b0, 48'h0, 0, "F9 HJELP On+Ctrl (MODE, local)");
    tap(AL,   8'h33, 1'b0, csi(46), 5, "Alt+H HJELP On");

    // SLUTT (G54, End and Alt+X): nothing with the mode Off. Mode On is
    // not in the facts tables: kept as before, ESC [ 48 _ with or without
    // Shift.
    ext_ctrl = 1'b0;
    tap(NONE, 8'h69, 1'b1, 48'h0, 0, "End SLUTT Off");
    tap(AL,   8'h22, 1'b0, 48'h0, 0, "Alt+X SLUTT Off");
    ext_ctrl = 1'b1;
    tap(NONE, 8'h69, 1'b1, csi(48), 5, "End SLUTT On (not measured, as before)");
    // MEASURED since: the spec (keys.json G54) gives ESC [ 49 _ with Shift.
    tap(SH,   8'h69, 1'b1, csi(49), 5, "End SLUTT On+Shift (spec keys.json G54)");
    tap(AL,   8'h22, 1'b0, csi(48), 5, "Alt+X SLUTT On");
    tap(CT,   8'h69, 1'b1, 48'h0, 0, "End SLUTT On+Ctrl");

    //------------------------------------------------------------------
    // The old VT220 Alt codes are gone, Alt on an unbound key sends
    // nothing, and typewriter keys are untouched.
    //------------------------------------------------------------------
    ext_ctrl = 1'b0;
    tap(AL,   8'h16, 1'b0, 48'h0, 0, "Alt+1 (was ESC P N1 ESC \\) sends nothing");
    tap(AL,   8'h4B, 1'b0, 48'h0, 0, "Alt+L sends nothing");
    tap(NONE, 8'h1C, 1'b0, {40'h0, "a"}, 1, "a");
    tap(SH,   8'h1C, 1'b0, {40'h0, "A"}, 1, "A");
    tap(CT,   8'h21, 1'b0, {40'h0, 8'h03}, 1, "Ctrl+C = 03");
    tap(CT|SH,8'h21, 1'b0, {40'h0, 8'h03}, 1, "Ctrl+Shift+C = Ctrl+C");
    tap(NONE, 8'h5A, 1'b0, {40'h0, 8'h0D}, 1, "Return = 0D");
    ext_ctrl = 1'b1;
    tap(NONE, 8'h1C, 1'b0, {40'h0, "a"}, 1, "a, mode On");

    if (errors == 0) $display("TB_RESULT: PASS (%0d keys checked, both modes)", checks);
    else $display("TB_RESULT: FAIL (%0d errors in %0d checks)", errors, checks);
    $finish;
  end

  initial begin
    #500_000_000;
    $display("FAIL: timeout");
    $display("TB_RESULT: FAIL (timeout)");
    $finish;
  end

endmodule

`default_nettype wire
