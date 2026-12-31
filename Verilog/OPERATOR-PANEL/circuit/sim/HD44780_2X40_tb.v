/**************************************************************************
** HD44780_2X40_tb                                                       **
** The LCD controller model against the Hitachi HD44780U data sheet      **
** (ADE-207-272). Every case names the page it comes from.               **
** Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL (n errors)".             **
***************************************************************************/
`timescale 1ns / 1ps
`default_nettype none

module HD44780_2X40_tb;
  reg        clk = 0;
  reg        reset_n = 0;
  reg        e = 0, rs = 0, rw = 0;
  reg  [7:0] db = 0;
  reg        rd_line = 0;
  reg  [5:0] rd_column = 0;
  reg  [5:0] rd_cg_addr = 0;
  wire [7:0] rd_char;
  wire       rd_cursor;
  wire [4:0] rd_cg_data;
  wire       display_on, cursor_on, blink_on, not_modelled;

  HD44780_2X40 DUT (
      .clk(clk), .reset_n(reset_n), .e(e), .rs(rs), .rw(rw), .db(db),
      .rd_line(rd_line), .rd_column(rd_column), .rd_char(rd_char), .rd_cursor(rd_cursor),
      .rd_cg_addr(rd_cg_addr), .rd_cg_data(rd_cg_data),
      .display_on(display_on), .cursor_on(cursor_on), .blink_on(blink_on), .not_modelled(not_modelled)
  );

  always #5 clk = ~clk;

  integer errors = 0;
  integer i;

  task strobe(input reg t_rs, input reg t_rw, input [7:0] t_db);
    begin
      @(negedge clk); rs = t_rs; rw = t_rw; db = t_db;
      @(negedge clk); e = 1;
      @(negedge clk); e = 0;
      @(negedge clk); @(negedge clk);
    end
  endtask
  task instr(input [7:0] v); strobe(1'b0, 1'b0, v); endtask
  task data(input [7:0] v);  strobe(1'b1, 1'b0, v); endtask

  // what the glass shows at (line, column)
  task look(input reg t_line, input [5:0] t_col);
    begin
      @(negedge clk); rd_line = t_line; rd_column = t_col;
      @(negedge clk);
    end
  endtask

  task expect_char(input reg t_line, input [5:0] t_col, input [7:0] want, input [8*40-1:0] what);
    begin
      look(t_line, t_col);
      if (rd_char !== want) begin
        errors = errors + 1;
        $display("FAIL %0s: line %0d column %0d shows %h, want %h", what, t_line, t_col, rd_char, want);
      end
    end
  endtask

  task expect_cursor(input reg t_line, input [5:0] t_col, input [8*40-1:0] what);
    begin
      look(t_line, t_col);
      if (rd_cursor !== 1'b1) begin
        errors = errors + 1;
        $display("FAIL %0s: the address counter is not at line %0d column %0d", what, t_line, t_col);
      end
    end
  endtask

  task expect_bit(input reg got, input reg want, input [8*40-1:0] what);
    begin
      if (got !== want) begin
        errors = errors + 1;
        $display("FAIL %0s: %b, want %b", what, got, want);
      end
    end
  endtask

  initial begin
    repeat (4) @(negedge clk);
    reset_n = 1;
    repeat (2) @(negedge clk);

    // ---- p. 23: state after the internal reset ------------------------------
    expect_bit(display_on, 1'b0, "reset: D = 0");
    expect_bit(cursor_on,  1'b0, "reset: C = 0");
    expect_bit(blink_on,   1'b0, "reset: B = 0");
    expect_char(1'b0, 6'd0,  8'h20, "reset: display clear");
    expect_char(1'b1, 6'd39, 8'h20, "reset: display clear");
    expect_cursor(1'b0, 6'd0, "reset: address 0");

    // ---- the panel's own start: 38, 0C, 06, 01 (p. 24, Table 6) --------------
    instr(8'h38);
    expect_bit(not_modelled, 1'b0, "function set 8 bit, 2 lines");
    instr(8'h0C);
    expect_bit(display_on, 1'b1, "0C: D = 1");
    expect_bit(cursor_on,  1'b0, "0C: C = 0");
    expect_bit(blink_on,   1'b0, "0C: B = 0");
    instr(8'h06);
    instr(8'h01);

    // ---- I/D = 1: a write counts the address up (p. 26) -----------------------
    data(8'h41); data(8'h42); data(8'h43);
    expect_char(1'b0, 6'd0, 8'h41, "write A");
    expect_char(1'b0, 6'd1, 8'h42, "write B");
    expect_char(1'b0, 6'd2, 8'h43, "write C");
    expect_cursor(1'b0, 6'd3, "after three writes");

    // ---- set DDRAM address: 40H is the start of line 2 (p. 29) ----------------
    instr(8'hC0);
    data(8'h61);
    expect_char(1'b1, 6'd0, 8'h61, "address 40H = line 2 column 0");
    instr(8'hA7);                       // address 27H = line 1, column 39
    data(8'h5A);
    expect_char(1'b0, 6'd39, 8'h5A, "address 27H = line 1 column 39");
    // p. 27: past the 40th digit of line 1 the cursor is on line 2
    expect_cursor(1'b1, 6'd0, "27H + 1 = 40H");
    instr(8'hE7);                       // address 67H = line 2, column 39
    data(8'h7A);
    expect_char(1'b1, 6'd39, 8'h7A, "address 67H = line 2 column 39");

    // ---- an address with no cell: the write is dropped -------------------------
    instr(8'hB0);                       // 30H
    data(8'h58);
    for (i = 0; i < 40; i = i + 1) begin
      look(1'b0, i[5:0]);
      if (rd_char === 8'h58) begin errors = errors + 1; $display("FAIL: write to 30H landed on line 1 column %0d", i); end
      look(1'b1, i[5:0]);
      if (rd_char === 8'h58) begin errors = errors + 1; $display("FAIL: write to 30H landed on line 2 column %0d", i); end
    end

    // ---- display shift, Figure 5 (p. 11) and p. 27 ------------------------------
    // one shift left: position 1 shows address 01H / 41H
    instr(8'h80); data(8'h30); data(8'h31);     // 00H = '0', 01H = '1'
    instr(8'hC0); data(8'h34); data(8'h35);     // 40H = '4', 41H = '5'
    instr(8'h82);                               // address counter = 02H
    instr(8'h18);                               // S/C = 1, R/L = 0: display left
    expect_char(1'b0, 6'd0,  8'h31, "shift left: position 1 = 01H");
    expect_char(1'b1, 6'd0,  8'h35, "shift left: position 1 = 41H");
    expect_char(1'b0, 6'd39, 8'h30, "shift left: position 40 = 00H");
    expect_char(1'b1, 6'd39, 8'h34, "shift left: line 2 stays on line 2");
    // "The address counter contents will not change if the only action is a display shift"
    expect_cursor(1'b0, 6'd1, "shift left: AC still 02H");
    // two shifts right from there: position 1 shows 27H / 67H
    instr(8'h1C); instr(8'h1C);
    expect_char(1'b0, 6'd0, 8'h5A, "shift right: position 1 = 27H");
    expect_char(1'b1, 6'd0, 8'h7A, "shift right: position 1 = 67H");
    expect_char(1'b0, 6'd1, 8'h30, "shift right: position 2 = 00H");

    // ---- return home: address 0, the shift undone, DDRAM kept (p. 26) -----------
    instr(8'h02);
    expect_char(1'b0, 6'd0, 8'h30, "home: position 1 = 00H again");
    expect_char(1'b1, 6'd1, 8'h35, "home: DDRAM unchanged");
    expect_cursor(1'b0, 6'd0, "home: address 0");

    // ---- cursor move, Table 7 (p. 29): AC + 1, AC - 1 -----------------------------
    instr(8'h14);
    expect_cursor(1'b0, 6'd1, "cursor right");
    instr(8'h10); instr(8'h10);
    look(1'b1, 6'd39);
    expect_bit(rd_cursor, 1'b1, "cursor left from 00H (ring: 67H)");

    // ---- entry mode I/D = 0: a write counts down (p. 26) ---------------------------
    instr(8'h04);
    instr(8'h85);
    data(8'h51);
    expect_char(1'b0, 6'd5, 8'h51, "I/D = 0: write at 05H");
    expect_cursor(1'b0, 6'd4, "I/D = 0: address 04H after");

    // ---- entry mode S = 1, I/D = 1: the display moves left with each write (p. 26) --
    instr(8'h07);
    instr(8'h8A);
    data(8'h52);                        // written at 0AH, then shift left by one
    expect_char(1'b0, 6'd9, 8'h52, "S = 1: the character at 0AH is seen one place left");
    expect_cursor(1'b0, 6'd10, "S = 1: the cursor seems not to move");

    // ---- clear display (p. 26): 20H everywhere, address 0, shift undone, I/D = 1 ---
    instr(8'h04);                       // I/D = 0, to see clear set it back
    instr(8'h01);
    for (i = 0; i < 40; i = i + 1) begin
      look(1'b0, i[5:0]);
      if (rd_char !== 8'h20) begin errors = errors + 1; $display("FAIL clear: line 1 column %0d = %h", i, rd_char); end
      look(1'b1, i[5:0]);
      if (rd_char !== 8'h20) begin errors = errors + 1; $display("FAIL clear: line 2 column %0d = %h", i, rd_char); end
    end
    expect_cursor(1'b0, 6'd0, "clear: address 0");
    data(8'h47);
    expect_char(1'b0, 6'd0, 8'h47, "clear: position 1 = 00H (shift undone)");
    expect_cursor(1'b0, 6'd1, "clear: I/D = 1 again");

    // ---- CGRAM (p. 27): address, data, the address counts on -----------------------
    instr(8'h48);                       // CGRAM address 08H: character 1, row 0
    data(8'h15); data(8'h0A);
    @(negedge clk); rd_cg_addr = 6'h08; @(negedge clk);
    if (rd_cg_data !== 5'h15) begin errors = errors + 1; $display("FAIL CGRAM 08H = %h", rd_cg_data); end
    @(negedge clk); rd_cg_addr = 6'h09; @(negedge clk);
    if (rd_cg_data !== 5'h0A) begin errors = errors + 1; $display("FAIL CGRAM 09H = %h", rd_cg_data); end
    expect_char(1'b0, 6'd0, 8'h47, "CGRAM writes leave DDRAM alone");

    // ---- R/W = 1 does nothing; display off keeps DDRAM (p. 26) ----------------------
    instr(8'h80);
    strobe(1'b1, 1'b1, 8'h99);
    expect_char(1'b0, 6'd0, 8'h47, "a read strobe writes nothing");
    instr(8'h08);
    expect_bit(display_on, 1'b0, "08: D = 0");
    expect_char(1'b0, 6'd0, 8'h47, "display off: DDRAM kept");

    // ---- what this model does not cover says so ---------------------------------------
    instr(8'h30);                       // function set, N = 0
    expect_bit(not_modelled, 1'b1, "function set with one line");

    if (errors == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL (%0d errors)", errors);
    $finish;
  end
endmodule

`default_nettype wire
