//============================================================================
//! Self-checking testbench for terminal_ctrl_tdv.v + char_ram.v
//!
//! Sibling of terminal_ctrl_tb.v (VT100). Covers the TDV-specific parser
//! surface terminal_ctrl.v's tests do not exercise:
//!
//!   - power-up clear (identical mechanism, re-checked at 80x25 geometry)
//!   - C0 cursor moves: GS home, FS up, VT down, BS left, CAN right
//!   - DLE binary cursor addressing, BOTH encodings (raw 0-based and
//!     SINTRAN's 0x7F+n biased) landing on the SAME cell
//!   - EOT erase line, EM erase page
//!   - ESC 6 is swallowed and changes nothing (measured on the real 9 S
//!     firmware); ESC N puts the next character in character set 2
//!   - THE REAL CAPTURED PED-AT-TYPE-93 STARTUP, byte-exact
//!     (Verilog/Terminals/docs/SPEC-tdv2200.md / FINDINGS-2026-08-20.md):
//!     ESC Q, two unmarked mode set/reset lists (incl. mode 62, function
//!     unknown), FOUR DCS soft-key blocks that must be skipped as a unit
//!     and never rendered, a zero-padded CUP, and ED. Asserts cell (0,0)
//!     stays blank through the DCS blocks (proving nothing leaked as text)
//!     and that the parser is back in ground state afterwards (a plain
//!     byte sent right after lands normally, proving it is not stuck
//!     skipping forever).
//!   - the 9 S control codes MEASURED on its real firmware with the factory
//!     set-up (RetroCore, 2026-12-06): FF/ETB roll the picture with the
//!     cursor still, VT/FS stop at the edge, EOT and EM move the cursor,
//!     DLE out of range is ignored, no wrap after column 79, HT and DEL do
//!     nothing; and the board's blink phase (20 frames, 8-15 high)
//!
//! Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL".
//!
//! Written 31-AUG-2026.
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module terminal_ctrl_tdv_tb;

  localparam integer COLS   = 80;
  localparam integer ROWS   = 25;
  localparam integer AWIDTH = 11;

  localparam [7:0] ESC = 8'h1B;

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  reg        byte_valid = 1'b0;
  reg  [7:0] byte_data = 8'h00;
  wire       ready;

  wire              we;
  wire [AWIDTH-1:0] waddr;
  wire [      15:0] wdata;
  wire [AWIDTH-1:0] raddr2;
  wire [      15:0] rdata2;
  reg  [AWIDTH-1:0] raddr;
  wire [      15:0] rdata;

  wire [7:0] top_row, cursor_col, cursor_row;
  wire       cursor_enable, bell, rev_screen, blink_on;
  wire [3:0] leds;

  reg frame_end = 1'b0;  //! one-clock pulses from the blink test (section 7)

  //! The set-up switch Extended Control Mode. On for sections 1-6: they
  //! check CSI sequences (the PED startup), which the real 9 S only acts on
  //! with the mode On. Section 6b turns it Off.
  reg ext_ctrl = 1'b1;

  integer errors = 0;
  integer checks = 0;  //! every check() call - the summary line used to print a
                       //! hard-coded 0 here, which hid nothing but proved nothing

  always #12.5 clk = ~clk;  // 40 MHz

  wire ext_ctrl_now_w;

  terminal_ctrl_tdv #(
      .COLS  (COLS),
      .ROWS  (ROWS),
      .AWIDTH(AWIDTH)
  ) DUT (
      .clk  (clk),
      .rst_n(rst_n),
      .ce(1'b1),

      .byte_valid(byte_valid),
      .byte_data (byte_data),
      .ready     (ready),
      .ext_ctrl  (ext_ctrl),
      .ext_ctrl_now (ext_ctrl_now_w),
      .national     (1'b1),   // Norwegian, as the spec's machine
      .reply_valid  (),
      .reply_data   (),
      .reply_ready  (1'b1),
      .prn_valid    (),
      .prn_data     (),
      .prn_ready    (1'b1),
      .gfx_valid    (),
      .gfx_data     (),
      .gfx_ready    (1'b1),
      .privacy_clear(1'b0),

      .ram_we    (we),
      .ram_waddr (waddr),
      .ram_wdata (wdata),
      .ram_raddr2(raddr2),
      .ram_rdata2(rdata2),

      .top_row      (top_row),
      .cursor_col   (cursor_col),
      .cursor_row   (cursor_row),
      .cursor_enable(cursor_enable),
      .rev_screen   (rev_screen),
      .blink_on     (blink_on),

      .frame_end(frame_end),
      .bell     (bell),
      .leds     (leds)
  );

  char_ram #(
      .COLS  (COLS),
      .ROWS  (ROWS),
      .AWIDTH(AWIDTH)
  ) RAM (
      .clk   (clk),
      .we    (we),
      .waddr (waddr),
      .wdata (wdata),
      .raddr2(raddr2),
      .re2(1'b1),
      .rdata2(rdata2),
      .raddr (raddr),
      .rdata (rdata)
  );

  function automatic [AWIDTH-1:0] addr_of;
    input [7:0] row;
    input [7:0] col;
    begin
      addr_of = row * COLS + col;
    end
  endfunction

  task automatic read_cell;
    input  [7:0] row;
    input  [7:0] col;
    output [15:0] s_cell;
    begin
      raddr = addr_of(row, col);
      @(posedge clk);
      @(posedge clk);
      s_cell = rdata;
    end
  endtask

  //! Read a cell by SCREEN row: screen row r is stored row (top_row + r) mod
  //! ROWS, so a test of a roll has to go through top_row.
  task automatic read_screen;
    input  [7:0] row;
    input  [7:0] col;
    output [15:0] s_cell;
    begin
      read_cell((top_row + row) % ROWS, col, s_cell);
    end
  endtask

  task check;
    input condition;
    input [1023:0] what;
    begin
      checks = checks + 1;
      if (!condition) begin
        $display("FAIL: %0s (time %0t)", what, $time);
        errors = errors + 1;
      end
    end
  endtask

  task send;
    input [7:0] value;
    begin
      @(posedge clk);
      while (!ready) @(posedge clk);
      byte_data  = value;
      byte_valid = 1'b1;
      @(posedge clk);
      byte_valid = 1'b0;
      // A character can take more than one clock now: with the attribute
      // latch in its keep state (as the 9 S leaves it at start-up, U32
      // 9605) the core reads the cell before it writes it, and the cursor
      // steps when that is done. Wait until the core is ready again.
      @(posedge clk);
      while (!ready) @(posedge clk);
    end
  endtask

  task wait_ready;
    begin
      @(posedge clk);
      while (!ready) @(posedge clk);
    end
  endtask

  reg [15:0] s_cell;

  initial begin
    $dumpfile("terminal_ctrl_tdv_tb.vcd");
    $dumpvars(0, terminal_ctrl_tdv_tb);

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    wait_ready;

    //------------------------------------------------------------------
    // 1. Power-up: screen is blank - character 00, attribute 00, the 9 S
    // erased cell (spec host-sequences.json clearedScreen); a space until
    // 07-DEC-2026
    //------------------------------------------------------------------
    read_cell(8'd0, 8'd0, s_cell);
    check(s_cell == {8'h00, 8'h00}, "power-up s_cell (0,0) is not blank");
    check(cursor_row == 0 && cursor_col == 0, "power-up cursor not at (0,0)");

    //------------------------------------------------------------------
    // 2. C0 cursor moves - bare bytes, TDV meanings
    //------------------------------------------------------------------
    send("X");                                    // (0,0) -> cursor at (0,1)
    check(cursor_col == 1, "printable did not advance cursor");
    send(8'h0B); check(cursor_row == 1 && cursor_col == 1, "VT (down) wrong");
    send(8'h0B); check(cursor_row == 2, "VT (down) #2 wrong");
    send(8'h1C); check(cursor_row == 1, "FS (up) wrong");
    send(8'h18); check(cursor_col == 2, "CAN (right) wrong");
    send(8'h08); check(cursor_col == 1, "BS (left) wrong");
    send(8'h1D); check(cursor_row == 0 && cursor_col == 0, "GS (home) wrong - real PED confirms bare GS 0x1D");

    //------------------------------------------------------------------
    // 2b. ESC 6 - MEASURED on the real 9 S firmware (RetroCore
    // Tdv2200BoxDrawingTests, spec host-sequences.json B-esc-36): in the
    // factory set-up ESC 6 is swallowed and the characters after it are
    // stored plain (ESC 6 a = 61/00). Frame lines come from character
    // set 2 through ESC N before each character (2b-2 below).
    //------------------------------------------------------------------
    send(ESC); send("6");                          // swallowed
    // 61, not 60: 60 is one of the national bytes, which the national
    // table stores as a block-1 code (U93 2A2C), ESC 6 or not.
    send(8'h61);
    wait_ready;
    read_cell(cursor_row, 8'd0, s_cell);
    check(s_cell[15:0] == 16'h0061, "ESC 6 changed the next character - the 9 S stores 61 as plain 61/00");

    send(8'h61);
    wait_ready;
    read_cell(cursor_row, 8'd1, s_cell);
    check(s_cell[15:0] == 16'h0061, "the character after ESC 6 60 is not plain 61/00");

    //------------------------------------------------------------------
    // 2b-2. SS2 (ESC N) - the box-drawing mechanism PED uses (found
    // 01-SEP-2026, confirmed live: PED repeats ESC N per cell). ESC N
    // shifts the very NEXT character only into character set 2 (code
    // bit 7). Set 2 is NOT the DEC alphabet: E0 is the horizontal line
    // (DEC: a diamond), which is why an earlier cut that pointed SS2 at
    // the DEC page drew PED's frames as diamonds.
    //------------------------------------------------------------------
    send(ESC); send("N");                           // SS2 - next char only
    send(8'h60);                                    // graphics cell
    wait_ready;
    read_cell(cursor_row, 8'd2, s_cell);
    check(s_cell[7] == 1'b1, "ESC N (SS2) did not store the shifted character in set 2 (code bit 7)");
    check(s_cell[7:0] == 8'hE0 && s_cell[15:8] == 8'h00, "ESC N cell is not E0/00 (60 with bit 7, as the 9 S stores ESC N a = E1/00)");

    send(8'h60);                                    // NOT preceded by ESC N this time
    wait_ready;
    read_cell(cursor_row, 8'd3, s_cell);
    check(s_cell[7] == 1'b0, "SS2 leaked past one character - it must be single-shift only");

    // ESC 6 followed by ESC N: only the ESC N character is in set 2.
    send(ESC); send("6");
    send(ESC); send("N");
    send(8'h67);
    wait_ready;
    read_cell(cursor_row, 8'd4, s_cell);
    check(s_cell[7:0] == 8'hE7, "ESC 6 ESC N 67 did not store E7");
    send(8'h67);
    wait_ready;
    read_cell(cursor_row, 8'd5, s_cell);
    check(s_cell[7:0] == 8'h67, "the character after ESC 6 ESC N 67 is not plain 67");

    //------------------------------------------------------------------
    // 2c. CSI A/B/C/D (cursor moves) and SGR (m) - the real bug, found
    // 31-AUG-2026 from a live RetroCore trace: SINTRAN echoes a TDV
    // keypress's cursor move back as STANDARD VT100 CSI (ESC[A/B/C/D),
    // not another bare TDV byte, and this parser did not implement them
    // at all - arrows looked completely dead in PED even though the
    // keyboard side was correct and SINTRAN was receiving every keypress.
    //------------------------------------------------------------------
    send(8'h10); send(8'd10); send(8'd10);           // DLE to a known start: row 10, col 10
    send(ESC); send("["); send("A"); wait_ready;      // CUU, no param = 1
    check(cursor_row == 9 && cursor_col == 10, "ESC[A (CUU) did not move up 1");
    send(ESC); send("["); send("B"); wait_ready;      // CUD, no param = 1
    check(cursor_row == 10, "ESC[B (CUD) did not move down 1");
    send(ESC); send("["); send("C"); wait_ready;      // CUF, no param = 1
    check(cursor_col == 11, "ESC[C (CUF) did not move right 1");
    send(ESC); send("["); send("D"); wait_ready;      // CUB, no param = 1
    check(cursor_col == 10, "ESC[D (CUB) did not move left 1");
    send(ESC); send("["); send("3"); send("A"); wait_ready; // CUU with an explicit count
    check(cursor_row == 7, "ESC[3A (CUU n=3) did not move up 3");
    // A move that would leave the screen is refused, the cursor stays: no
    // clamp to row 0 and no wrap (9 S U93 35D3 and 2442; spec B-move-30B).
    // This check expected a clamp to row 0 until 09-DEC-2026.
    send(ESC); send("["); send("2"); send("0"); send("A"); wait_ready;
    check(cursor_row == 7, "ESC[20A from row 7 did not leave the cursor where it was");

    begin : sgr_probe
      reg [7:0] pr, pc;
      send(ESC); send("["); send("7"); send("m"); wait_ready; // SGR reverse video
      pr = cursor_row; pc = cursor_col;
      send("R");                                       // 'R' with reverse set
      wait_ready;
      read_cell(pr, pc, s_cell);
      check(s_cell[15:8] == 8'h01, "ESC[7m (SGR inverse) did not store attribute 01");

      send(ESC); send("["); send("0"); send("m"); wait_ready; // SGR reset
      pr = cursor_row; pc = cursor_col;
      send("N");                                       // 'N' with attributes cleared
      wait_ready;
      read_cell(pr, pc, s_cell);
      check(s_cell[15:8] == 8'h00, "ESC[0m (SGR reset) did not store attribute 00");
    end

    //------------------------------------------------------------------
    // 3. DLE binary cursor addressing - both encodings land the same place
    //------------------------------------------------------------------
    send(8'h10); send(8'd5); send(8'd10);          // raw 0-based: row 5, col 10
    check(cursor_row == 5 && cursor_col == 10, "DLE raw encoding wrong");

    send(8'h10); send(8'h83); send(8'h82);          // biased: row "4" 1-based (0x7F+4), col "3" 1-based (0x7F+3)
    check(cursor_row == 3 && cursor_col == 2, "DLE biased 0x7F+n encoding wrong (should be row3,col2)");

    //------------------------------------------------------------------
    // 4. EOT erase line, EM erase page
    //------------------------------------------------------------------
    send(8'h10); send(8'd2); send(8'd0);            // row 2, col 0
    send("Y"); send("Z");                           // (2,0)="Y" (2,1)="Z"
    send(8'h10); send(8'd2); send(8'd0);
    send(8'h04);                                     // EOT - erase current line
    wait_ready;
    read_cell(8'd2, 8'd0, s_cell);
    check(s_cell == {8'h00, 8'h00}, "EOT did not erase (2,0)");
    read_cell(8'd2, 8'd1, s_cell);
    check(s_cell == {8'h00, 8'h00}, "EOT did not erase (2,1)");

    send(8'h10); send(8'd7); send(8'd0);
    send("W");
    send(8'h19);                                     // EM - erase page
    wait_ready;
    read_cell(8'd7, 8'd0, s_cell);
    check(s_cell == {8'h00, 8'h00}, "EM did not erase the page");

    //------------------------------------------------------------------
    // 5. THE REAL CAPTURED PED-AT-TYPE-93 STARTUP, byte-exact.
    //------------------------------------------------------------------
    send(ESC); send("Q");                                    // ESC Q
    send(ESC); send("["); send("3"); send("0"); send(";");
    send("7"); send(";"); send("8"); send("0"); send("l");   // ESC[30;7;80l
    send(ESC); send("["); send("6"); send("2"); send(";");
    send("6"); send("2"); send("h");                          // ESC[62;62h

    // Four DCS soft-key blocks: ESC P L10 ESC\ .. L40 ESC\
    send(ESC); send("P"); send("L"); send("1"); send("0"); send(ESC); send("\\");
    send(ESC); send("P"); send("L"); send("2"); send("0"); send(ESC); send("\\");
    send(ESC); send("P"); send("L"); send("3"); send("0"); send(ESC); send("\\");
    send(ESC); send("P"); send("L"); send("4"); send("0"); send(ESC); send("\\");
    wait_ready;

    // Nothing from the DCS payloads leaked to the screen - s_cell (0,0) is
    // still whatever it was before this block started (it was cleared by
    // EM just above, so still blank).
    read_cell(8'd0, 8'd0, s_cell);
    check(s_cell == {8'h00, 8'h00}, "DCS payload leaked onto the screen (s_cell 0,0 not blank)");

    // Parser is back in ground state, not stuck skipping - a plain byte
    // right after must print normally, at wherever the cursor actually is
    // (row 7 col 1, left there by the EM test above - nothing in this
    // capture segment moves the cursor before CUP arrives).
    begin : probe
      reg [7:0] probe_row, probe_col;
      probe_row = cursor_row;
      probe_col = cursor_col;
      send("Q");
      wait_ready;
      read_cell(probe_row, probe_col, s_cell);
      check(s_cell == {8'h00, "Q"}, "parser stuck after DCS blocks - 'Q' did not print where expected");
    end

    // Zero-padded CUP.
    send(ESC); send("["); send("0"); send("0"); send("1"); send(";");
    send("0"); send("0"); send("1"); send("H");               // ESC[001;001H
    wait_ready;
    check(cursor_row == 0 && cursor_col == 0, "zero-padded CUP did not land at (0,0)");

    // ED - full clear.
    send(ESC); send("["); send("2"); send("J");                // ESC[2J
    wait_ready;
    read_cell(8'd0, 8'd0, s_cell);
    check(s_cell == {8'h00, 8'h00}, "ED[2J did not clear s_cell (0,0)");
    read_cell(ROWS[7:0]-8'd1, COLS[7:0]-8'd1, s_cell);
    check(s_cell == {8'h00, 8'h00}, "ED[2J did not clear the last s_cell");


    //------------------------------------------------------------------
    // 6. The 9 S control codes MEASURED on its real firmware, factory
    // set-up (RetroCore, tdv2200-9s-hardware-facts.md "Control codes from
    // the host", 2026-12-06). Each of these failed on the old parser.
    //------------------------------------------------------------------
    send(8'h19); wait_ready;                         // EM: erase page ...
    check(cursor_row == 0 && cursor_col == 0, "EM did not move the cursor home");

    begin : roll_tests
      reg [7:0] t0;
      // FF (0C): the picture rolls UP one line, the cursor stays.
      send(8'h10); send(8'd3); send(8'd0); send("A"); wait_ready;  // 'A' at screen (3,0), cursor (3,1)
      t0 = top_row;
      send(8'h0C); wait_ready;
      check(cursor_row == 3 && cursor_col == 1, "FF moved the cursor - it must stay");
      check(top_row != t0, "FF did not roll the picture");
      read_screen(8'd2, 8'd0, s_cell);
      check(s_cell[7:0] == "A", "FF: the picture did not roll UP one line ('A' not on screen row 2)");
      read_screen(8'd24, 8'd0, s_cell);
      check(s_cell == {8'h00, 8'h00}, "FF: the line rolled in at the bottom is not blank");

      // ETB (17): the picture rolls DOWN one line, the cursor stays.
      send(8'h17); wait_ready;
      check(cursor_row == 3 && cursor_col == 1, "ETB moved the cursor - it must stay");
      read_screen(8'd3, 8'd0, s_cell);
      check(s_cell[7:0] == "A", "ETB: the picture did not roll DOWN one line ('A' not back on screen row 3)");

      // VT (0B) on the bottom row: nothing - no roll, cursor stays.
      send(8'h10); send(8'd24); send(8'd5); wait_ready;
      t0 = top_row;
      send(8'h0B); wait_ready;
      check(cursor_row == 24 && cursor_col == 5, "VT on row 24 moved the cursor");
      check(top_row == t0, "VT on row 24 rolled the picture");

      // FS (1C) on the top row: nothing.
      send(8'h10); send(8'd0); send(8'd5); wait_ready;
      t0 = top_row;
      send(8'h1C); wait_ready;
      check(cursor_row == 0 && cursor_col == 5, "FS on row 0 moved the cursor");
      check(top_row == t0, "FS on row 0 rolled the picture");
    end

    // EOT (04): erase the line AND cursor to column 0.
    send(8'h10); send(8'd6); send(8'd7); send("E"); wait_ready;
    send(8'h04); wait_ready;
    check(cursor_row == 6 && cursor_col == 0, "EOT did not move the cursor to column 0");
    read_screen(8'd6, 8'd7, s_cell);
    check(s_cell == {8'h00, 8'h00}, "EOT did not erase the line");

    // EM (19): erase the page AND cursor home.
    send(8'h10); send(8'd9); send(8'd9); send("M"); wait_ready;
    send(8'h19); wait_ready;
    check(cursor_row == 0 && cursor_col == 0, "EM did not move the cursor home");
    read_screen(8'd9, 8'd9, s_cell);
    check(s_cell == {8'h00, 8'h00}, "EM did not erase the page");

    // DLE out of range: the whole command is ignored, the cursor stays.
    send(8'h10); send(8'd8); send(8'd8); wait_ready;
    send(8'h10); send(8'h1F); send(8'd5); wait_ready;           // row 1F (31)
    check(cursor_row == 8 && cursor_col == 8, "DLE with row 1F was not ignored");
    send(8'h10); send(8'd5); send(8'h60); wait_ready;           // column 60 (96)
    check(cursor_row == 8 && cursor_col == 8, "DLE with column 60 was not ignored");
    send(8'h10); send(8'd25); send(8'd79); wait_ready;          // row 25: first row past the edge
    check(cursor_row == 8 && cursor_col == 8, "DLE with row 25 was not ignored");
    send(8'h10); send(8'd24); send(8'd79); wait_ready;          // the last cell is still reachable
    check(cursor_row == 24 && cursor_col == 79, "DLE to (24,79) did not land");

    // Column 79, then another character: the second overwrites column 79.
    send(8'h10); send(8'd4); send(8'd79);
    send("P"); send("Q"); wait_ready;
    check(cursor_row == 4 && cursor_col == 79, "the cursor left column 79 (End of Line Wrap is Stop)");
    read_screen(8'd4, 8'd79, s_cell);
    check(s_cell[7:0] == "Q", "the second character did not overwrite column 79");
    read_screen(8'd5, 8'd0, s_cell);
    check(s_cell == {8'h00, 8'h00}, "a character wrapped to the next line");

    // HT (09) with Extended Control On (this section): the next tab stop.
    // At power-on every column is a stop (the erased set-up store; spec
    // B-c0-top-09, 9 S U93 2551 / U32 9E99), so HT goes one column right.
    send(8'h10); send(8'd4); send(8'd10); wait_ready;
    send(8'h09); wait_ready;
    check(cursor_row == 4 && cursor_col == 11, "HT with Extended Control On did not go to the next stop");

    // DEL (7F) from the host: ignored.
    send(8'h7F); wait_ready;
    check(cursor_row == 4 && cursor_col == 11, "DEL moved the cursor");
    read_screen(8'd4, 8'd11, s_cell);
    check(s_cell == {8'h00, 8'h00}, "DEL wrote a cell");

    //------------------------------------------------------------------
    // 6b. Extended Control Mode Off (the factory set-up). MEASURED on the
    // 9 S firmware (RetroCore tdv2200-9s-hardware-facts.md, "Control codes
    // from the host", 2026-12-06): ESC is not acted on. ESC [ is ONE cell,
    // character 02 with attribute 40 (cell bit 14 here, so the attribute byte reads 40), and the rest is
    // printed; ESC ^ = 36/40, ESC \ = 03/40, ESC # = 00/40; ESC before
    // A-L, 1-9, c, H, O is dropped and the letter printed; ESC Q does not
    // turn the mode on (a following ESC [ A is still printed).
    //------------------------------------------------------------------
    ext_ctrl = 1'b0;
    send(8'h10); send(8'd12); send(8'd40); send("Z"); wait_ready;   // a mark ESC [ 2 J must not erase
    send(8'h10); send(8'd10); send(8'd0); wait_ready;
    send(ESC); send("["); send("2"); send("J"); wait_ready;
    check(cursor_row == 10 && cursor_col == 3, "mode Off: ESC [ 2 J did not take three cells");
    read_screen(8'd10, 8'd0, s_cell);
    check(s_cell[7:0] == 8'h02 && s_cell[15:8] == 8'h40, "mode Off: ESC [ is not stored as character 02 with attribute 40");
    read_screen(8'd10, 8'd1, s_cell);
    check(s_cell[7:0] == "2" && s_cell[13] == 1'b0, "mode Off: the 2 after ESC [ was not printed");
    read_screen(8'd10, 8'd2, s_cell);
    check(s_cell[7:0] == "J", "mode Off: the J after ESC [ 2 was not printed");
    read_screen(8'd12, 8'd40, s_cell);
    check(s_cell[7:0] == "Z", "mode Off: ESC [ 2 J erased the screen");

    send(ESC); send("^"); send(ESC); send(8'h5C); send(ESC); send("#"); wait_ready;
    read_screen(8'd10, 8'd3, s_cell);
    check(s_cell[7:0] == 8'h36 && s_cell[15:8] == 8'h40, "mode Off: ESC ^ is not 36 with attribute 40");
    read_screen(8'd10, 8'd4, s_cell);
    check(s_cell[7:0] == 8'h03 && s_cell[15:8] == 8'h40, "mode Off: ESC \\ is not 03 with attribute 40");
    read_screen(8'd10, 8'd5, s_cell);
    check(s_cell[7:0] == 8'h00 && s_cell[15:8] == 8'h40, "mode Off: ESC # is not 00 with attribute 40");

    send(ESC); send("A"); send(ESC); send("6"); send(ESC); send("c");
    send(ESC); send("H"); send(ESC); send("O"); send(ESC); send("L"); wait_ready;
    check(cursor_row == 10 && cursor_col == 12, "mode Off: ESC + letter did not print exactly the letter (or ESC c reset)");
    read_screen(8'd10, 8'd6, s_cell);
    check(s_cell[7:0] == "A" && s_cell[13] == 1'b0, "mode Off: ESC A did not print A");
    read_screen(8'd10, 8'd7, s_cell);
    check(s_cell[7:0] == "6" && s_cell[15:8] == 8'h00, "mode Off: ESC 6 did not print 6 (or switched to the box set)");
    read_screen(8'd10, 8'd8, s_cell);
    check(s_cell[7:0] == "c", "mode Off: ESC c did not print c");
    read_screen(8'd10, 8'd9, s_cell);
    check(s_cell[7:0] == "H", "mode Off: ESC H did not print H");
    read_screen(8'd12, 8'd40, s_cell);
    check(s_cell[7:0] == "Z", "mode Off: ESC c reset the screen");

    // ESC Q with Extended Control Off turns it ON (U93 26D9; spec
    // A-esc-q-then-csi-c): the ESC [ A after it moves the cursor up.
    send(ESC); send("Q"); send(ESC); send("["); send("A"); wait_ready;
    check(cursor_row == 9 && cursor_col == 12, "mode Off: ESC Q did not turn CSI on (ESC [ A did not move the cursor up)");
    check(ext_ctrl_now_w == 1'b1, "mode Off: ESC Q did not set ext_ctrl_now");

    // Back On: the same ESC [ 2 J erases the page.
    ext_ctrl = 1'b1;
    send(ESC); send("["); send("2"); send("J"); wait_ready;
    read_screen(8'd12, 8'd40, s_cell);
    check(s_cell == {8'h00, 8'h00}, "mode On: ESC [ 2 J did not erase the page");

    //------------------------------------------------------------------
    // 7. The blink phase: 20 frames a period, high for frames 8-15
    // (RetroCore TdvDisplay.cs). cursor_enable does not blink - the shape
    // in text_screen.v decides that.
    //------------------------------------------------------------------
    begin : blink_test
      integer f, highs, first_high, blink_errors;
      // Bring the divider back to frame 0 the only way it goes there: reset.
      rst_n = 1'b0; repeat (2) @(posedge clk); rst_n = 1'b1; wait_ready;
      highs = 0; first_high = -1; blink_errors = 0;
      for (f = 0; f < 40; f = f + 1) begin
        if (blink_on !== (((f % 20) >= 8) && ((f % 20) < 16))) blink_errors = blink_errors + 1;
        if (blink_on && first_high < 0) first_high = f;
        if (blink_on) highs = highs + 1;
        if (cursor_enable !== 1'b1) blink_errors = blink_errors + 1;
        // The pulse changes on the falling edge: set on the rising edge it
        // raced the controller's own rising-edge block, and which of the two
        // ran first (so whether blink_on above was read before or after the
        // count moved) depended on the order of the blocks in the source.
        @(negedge clk); frame_end = 1'b1; @(negedge clk); frame_end = 1'b0;
      end
      check(blink_errors == 0, "blink phase is not 20 frames with frames 8-15 high, or the cursor blinks in the controller");
      check(highs == 16 && first_high == 8, "blink phase: wrong number of high frames or wrong first high frame");
    end

    if (errors == 0) $display("TB_RESULT: PASS (%0d checks, incl. real captured PED startup)", checks);
    else $display("TB_RESULT: FAIL (%0d of %0d checks)", errors, checks);
    $finish;
  end

  initial begin
    #50_000_000;
    $display("FAIL: timeout");
    $display("TB_RESULT: FAIL (timeout)");
    $finish;
  end

endmodule

`default_nettype wire
