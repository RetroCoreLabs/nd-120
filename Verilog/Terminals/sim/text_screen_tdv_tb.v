//============================================================================
//! Self-checking testbench for text_screen.v drawn as the TDV 2200/9 S
//!
//! Sibling of text_screen_tb.v (which covers the VT100 build's 8x16 cells).
//! Same method: EVERY visible pixel of every frame is compared with a model
//! that recovers the position from the output stream (de, vsync) and works
//! out the answer from first principles - here from the real character ROM
//! U63 (font/font_tdv_u63.hex, all four 4 KB blocks byte for byte) and the
//! TDV rules
//! (RetroCore TdvDisplay.cs and tdv2200-9s-hardware-facts.md).
//!
//! THREE DUTs run side by side, each with its own character RAM written
//! with the same cells:
//!   A  9x14 cells (8 dots + blank ninth column), grid centred, line cursor
//!   B  the same with the block cursor
//!   C  8x14 cells with the grid in the very corner (origin 0,0) - the shape
//!      a 640-wide board (the MEGA65) gets, and the case where the cell
//!      counters must start on the first pixel of a line and of a frame
//!
//! Covered: U63 glyphs dot for dot, the blank ninth column, 14 scan lines,
//! the U63 block picked by attribute bits 7-6 (the national letters are
//! stored as block-1 codes by terminal_ctrl_tdv; the `national` input must
//! change nothing in the picture any more), character set 2 (character
//! bit 7), every
//! attribute code 0-F through the U55 PROM read from its own dump
//! (font/tdv_u55.hex) - inverse, low intensity (the dim output), underline,
//! blink, invisible, double width (as the spec picture
//! attr-double-width.png, checked dot for dot on row 6) - with and
//! without the line and block cursor, and hardware scroll. Reworked 07-DEC-2026 for the 9 S cell format.
//!
//! Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL".
//!
//! Written 06-DEC-2026.
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module text_screen_tdv_tb;

  localparam integer COLS   = 80;
  localparam integer ROWS   = 25;
  localparam integer CELL_H = 14;
  localparam integer AWIDTH = 11;

  localparam integer H_VISIBLE = 800;
  localparam integer V_VISIBLE = 600;

  // DUT A and B: 9-dot cells, centred as terminal_top centres them.
  localparam integer W9  = 9;
  localparam integer OX9 = (H_VISIBLE - COLS * W9) / 2;      // 40
  localparam integer OY9 = (V_VISIBLE - ROWS * CELL_H) / 2;  // 125
  // DUT C: 8-dot cells in the corner.
  localparam integer W8  = 8;

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  integer errors = 0;
  integer checked = 0;

  always #12.5 clk = ~clk;  // 40 MHz

  reg               we = 1'b0;
  reg  [AWIDTH-1:0] waddr = {AWIDTH{1'b0}};
  reg  [      15:0] wdata = 16'h0000;

  reg [7:0] top_row = 8'd0;
  reg [7:0] cursor_col = 8'd0;
  reg [7:0] cursor_row = 8'd0;
  reg       cursor_enable = 1'b0;
  reg       national = 1'b0;
  reg       blink_on = 1'b1;

  wire [AWIDTH-1:0] raddr_a, raddr_b, raddr_c;
  wire [      15:0] rdata_a, rdata_b, rdata_c;
  wire pixel_a, pixel_b, pixel_c;
  wire dim_a, dim_b, dim_c;
  wire de, vsync, frame_end;
  wire de_b, de_c;

  char_ram #(.COLS(COLS), .ROWS(ROWS), .AWIDTH(AWIDTH)) RAM_A (
      .clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
      .raddr2({AWIDTH{1'b0}}), .re2(1'b1), .rdata2(), .raddr(raddr_a), .rdata(rdata_a));
  char_ram #(.COLS(COLS), .ROWS(ROWS), .AWIDTH(AWIDTH)) RAM_B (
      .clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
      .raddr2({AWIDTH{1'b0}}), .re2(1'b1), .rdata2(), .raddr(raddr_b), .rdata(rdata_b));
  char_ram #(.COLS(COLS), .ROWS(ROWS), .AWIDTH(AWIDTH)) RAM_C (
      .clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
      .raddr2({AWIDTH{1'b0}}), .re2(1'b1), .rdata2(), .raddr(raddr_c), .rdata(rdata_c));

  text_screen #(
      .COLS(COLS), .ROWS(ROWS), .CELL_W(W9), .CELL_H(CELL_H), .AWIDTH(AWIDTH),
      .ORIGIN_X(OX9), .ORIGIN_Y(OY9), .TDV(1), .CURSOR_BLOCK(0)
  ) DUT_A (
      .clk(clk), .rst_n(rst_n), .ram_raddr(raddr_a), .ram_rdata(rdata_a),
      .national(national), .rev_screen(1'b0), .blink_on(blink_on), .mode(1'b0),
      .top_row(top_row), .cursor_col(cursor_col), .cursor_row(cursor_row),
      .cursor_enable(cursor_enable),
      .pixel(pixel_a), .dim(dim_a), .hsync(), .vsync(vsync), .de(de), .frame_end(frame_end));

  text_screen #(
      .COLS(COLS), .ROWS(ROWS), .CELL_W(W9), .CELL_H(CELL_H), .AWIDTH(AWIDTH),
      .ORIGIN_X(OX9), .ORIGIN_Y(OY9), .TDV(1), .CURSOR_BLOCK(1)
  ) DUT_B (
      .clk(clk), .rst_n(rst_n), .ram_raddr(raddr_b), .ram_rdata(rdata_b),
      .national(national), .rev_screen(1'b0), .blink_on(blink_on), .mode(1'b0),
      .top_row(top_row), .cursor_col(cursor_col), .cursor_row(cursor_row),
      .cursor_enable(cursor_enable),
      .pixel(pixel_b), .dim(dim_b), .hsync(), .vsync(), .de(de_b), .frame_end());

  text_screen #(
      .COLS(COLS), .ROWS(ROWS), .CELL_W(W8), .CELL_H(CELL_H), .AWIDTH(AWIDTH),
      .ORIGIN_X(0), .ORIGIN_Y(0), .TDV(1), .CURSOR_BLOCK(0)
  ) DUT_C (
      .clk(clk), .rst_n(rst_n), .ram_raddr(raddr_c), .ram_rdata(rdata_c),
      .national(national), .rev_screen(1'b0), .blink_on(blink_on), .mode(1'b0),
      .top_row(top_row), .cursor_col(cursor_col), .cursor_row(cursor_row),
      .cursor_enable(cursor_enable),
      .pixel(pixel_c), .dim(dim_c), .hsync(), .vsync(), .de(de_c), .frame_end());

  //--------------------------------------------------------------------------
  // The model
  //--------------------------------------------------------------------------

  reg [15:0] model_cells[0:COLS*ROWS-1];
  reg [ 7:0] u63[0:16383];  //! U63, byte (block * 4096 + code * 16 + scan line)

  reg [ 3:0] u55[0:511];   //! the attribute PROM U55, from its own dump
  initial $readmemh("../font/font_tdv_u63.hex", u63);
  initial $readmemh("../font/tdv_u55.hex", u55);

  //! The shared TDV 2200/9 S spec's picture font/png/attr-double-width.png
  //! (RetroTermWeb spec/tdv2200, made by RetroCore's text display): 48 x 14,
  //! cells 41/0E 20/0E 67/0E 20/0E 37/4E 20/0E, blink phase high, no cursor.
  //! One 48-bit word per scan line, bit 47 = the leftmost dot.
  reg [47:0] pic_dw[0:13];
  integer    pic_checked;
  initial begin
    pic_checked = 0;
    pic_dw[ 0] = 48'b000000000000000000000000000000000000000000000000;
    pic_dw[ 1] = 48'b000011111100000000000000000000001111111111111100;
    pic_dw[ 2] = 48'b001100000011000000000000000000001100000000001100;
    pic_dw[ 3] = 48'b110000000000110000000000000000000000000000110000;
    pic_dw[ 4] = 48'b110000000000110000111111001100000000000011000000;
    pic_dw[ 5] = 48'b110000000000110011000000111100000000001100000000;
    pic_dw[ 6] = 48'b111111111111110011000000001100000000110000000000;
    pic_dw[ 7] = 48'b110000000000110011000000001100000000110000000000;
    pic_dw[ 8] = 48'b110000000000110011000000111100000000110000000000;
    pic_dw[ 9] = 48'b110000000000110000111111001100000000110000000000;
    pic_dw[10] = 48'b000000000000000000000000001100000000000000000000;
    pic_dw[11] = 48'b000000000000000011000000001100000000000000000000;
    pic_dw[12] = 48'b000000000000000000111111110000000000000000000000;
    pic_dw[13] = 48'b000000000000000000000000000000000000000000000000;
  end

  //! Cell layout as terminal_ctrl_tdv writes it since 07-DEC-2026: the 9 S's
  //! own bytes, {attribute, character}. The attribute's low four bits are
  //! the U55 code (1 inverse, 2 low intensity, 4 underline, 8 blink, E
  //! double width, F invisible); character bit 7 is character set 2.
  //! rev/ul/blink are ORed into that code; xtra ORs in any further code
  //! bits and the stored-only upper bits.
  task put_cell_x;
    input [7:0] srow;  //! STORED row
    input [7:0] scol;
    input [7:0] ch;
    input       rev;
    input       ul;
    input       blink;
    input       gfx;
    input [7:0] extra;
    reg [AWIDTH-1:0] addr;
    reg [15:0] v;
    begin
      addr = srow * COLS + scol;
      v = {({4'b0, blink, ul, 1'b0, rev} | extra), (gfx ? (ch | 8'h80) : ch)};
      @(posedge clk);
      we    = 1'b1;
      waddr = addr;
      wdata = v;
      @(posedge clk);
      we = 1'b0;
      model_cells[addr] = v;
    end
  endtask

  task put_cell;
    input [7:0] srow;
    input [7:0] scol;
    input [7:0] ch;
    input       rev;
    input       ul;
    input       blink;
    input       gfx;
    begin
      put_cell_x(srow, scol, ch, rev, ul, blink, gfx, 8'h00);
    end
  endtask


  //! What the board shows for a pixel, as RetroCore's TdvDisplay draws it
  //! (Render / PaintDots): U63 gives the dots, U55 - addressed with the
  //! block-cursor switch, video on, /cursor-here, the underline scan, the
  //! attribute's low four bits and the blink phase - says whether they are
  //! shown (bit 2), inverted (bit 1) and at normal intensity (bit 3).
  //! Returns {dim, pixel}.
  function [1:0] expected_pixel;
    input integer x;
    input integer y;
    input integer cw;     //! cell width
    input integer ox;
    input integer oy;
    input integer block;  //! 1 = block cursor
    integer gx, gy, col, row_on_screen, prow, pcol, sum, stored;
    reg [15:0] cellv, leftv;
    reg [7:0]  glyph_row, left_row;
    reg        ink, is_cursor;
    reg [3:0]  mode;
    integer    wd;
    begin
      gx = x - ox;
      gy = y - oy;
      if (gx < 0 || gx >= COLS * cw || gy < 0 || gy >= ROWS * CELL_H) begin
        expected_pixel = 2'b00;
      end else begin
        col           = gx / cw;
        pcol          = gx % cw;
        row_on_screen = gy / CELL_H;
        prow          = gy % CELL_H;
        sum    = top_row + row_on_screen;
        stored = (sum >= ROWS) ? (sum - ROWS) : sum;
        cellv  = model_cells[stored * COLS + col];

        // Attribute bits 7-6 = the U63 block, character bit 7 = set 2.
        glyph_row = u63[cellv[15:14] * 4096 + cellv[7:0] * 16 + prow];
        ink       = (pcol < 8) ? glyph_row[7 - pcol] : 1'b0;  // ninth dot blank

        is_cursor = cursor_enable && (col == cursor_col) && (row_on_screen == cursor_row);
        mode = u55[{(block != 0), 1'b1, !is_cursor, (prow == 11), cellv[11:8], blink_on}];

        // Double width (U55 bit 0, attribute 0E): the cells go in pairs,
        // even column then odd; the even cell's character over both, each
        // dot twice (RetroCore's picture, attr-double-width.png).
        if (mode[0]) begin
          leftv    = model_cells[stored * COLS + col - (col % 2)];
          left_row = u63[leftv[15:14] * 4096 + leftv[7:0] * 16 + prow];
          wd       = (((col % 2) != 0 ? cw : 0) + pcol) / 2;
          ink      = (wd < 8) ? left_row[7 - wd] : 1'b0;
        end

        expected_pixel = {!mode[3], (ink && mode[2]) ^ mode[1]};
      end
    end
  endfunction

  //--------------------------------------------------------------------------
  // Compare every visible pixel, all three DUTs (they share one timing)
  //--------------------------------------------------------------------------

  integer px = 0;
  integer py = 0;
  reg     de_d = 1'b0;
  reg     vsync_d = 1'b0;
  integer scanning = 0;
  integer reported = 0;

  task compare;
    input [1:0] got;   //! {dim, pixel}
    input [1:0] want;
    input [7:0] name;
    begin
      if (got !== want) begin
        if (reported < 12) begin
          $display("FAIL: DUT %0s {dim,pixel}(x=%0d,y=%0d) = %b, expected %b (time %0t)",
                   name, px, py, got, want, $time);
          reported = reported + 1;
        end
        errors = errors + 1;
      end
      checked = checked + 1;
    end
  endtask

  always @(posedge clk) begin
    de_d    <= de;
    vsync_d <= vsync;
    if (scanning) begin
      if (de) begin
        if (!de_d) px = 0;
        else px = px + 1;
        compare({dim_a, pixel_a}, expected_pixel(px, py, W9, OX9, OY9, 0), "A");
        compare({dim_b, pixel_b}, expected_pixel(px, py, W9, OX9, OY9, 1), "B");
        compare({dim_c, pixel_c}, expected_pixel(px, py, W8, 0, 0, 0), "C");
        // The spec picture, on the 8-dot screen: row 6. Only the first two
        // pairs (A and g, 32 dots) are compared: for the third pair, cell
        // 37/4E, the picture shows the block-0 glyph of code 37 (a "7"),
        // although attribute bits 7-6 = 1 pick U63 block 1, where code 37
        // is a low line. The spec's own attr-normal.png shows the same "7"
        // for 37/40. Why the picture ignores the block is NOT KNOWN
        // (BUGS.md T1.13); the core draws block 1, as rows 3 and 5 check.
        if (top_row == 0 && px < 32 && py >= 6 * CELL_H && py < 7 * CELL_H &&
            !(cursor_enable && cursor_row == 6 && cursor_col < 6)) begin
          pic_checked = pic_checked + 1;
          if (pixel_c !== pic_dw[py - 6 * CELL_H][47 - px] || dim_c !== 1'b0) begin
            errors = errors + 1;
            if (errors <= 20)
              $display("FAIL: double width picture (x=%0d, scan %0d): pixel %b dim %b, picture %b",
                       px, py - 6 * CELL_H, pixel_c, dim_c, pic_dw[py - 6 * CELL_H][47 - px]);
          end
        end
        if (de_b !== de || de_c !== de) begin
          $display("FAIL: the three DUTs' de differ");
          errors = errors + 1;
        end
      end else if (de_d) begin
        py = py + 1;
      end
      if (vsync && !vsync_d) py = 0;
    end
  end

  task scan_frame;
    begin
      @(posedge frame_end);
      @(posedge clk);
      py       = 0;
      px       = 0;
      scanning = 1;
      @(posedge frame_end);
      @(posedge clk);
      scanning = 0;
    end
  endtask

  integer r, c, frames, before_errors;

  task frame;
    input [8*48-1:0] what;
    begin
      before_errors = errors;
      scan_frame;
      frames = frames + 1;
      $display("-- frame %0d (%0s): %0d wrong", frames, what, errors - before_errors);
    end
  endtask

  initial begin
    $dumpfile("text_screen_tdv_tb.vcd");
    $dumpvars(1, text_screen_tdv_tb);
    frames = 0;

    for (r = 0; r < COLS*ROWS; r = r + 1) model_cells[r] = {8'h00, 8'h20};

    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    // Every printable code, with reverse, underline and blink scattered.
    for (r = 0; r < ROWS; r = r + 1)
      for (c = 0; c < COLS; c = c + 1)
        put_cell(r[7:0], c[7:0], 8'h20 + ((r*COLS + c) % 95),
                 ((r + c) % 7) == 0, ((r + 2*c) % 5) == 0, ((3*r + c) % 11) == 0, 1'b0);
    // Row 3: the six 7-bit codes that the old draw-side swap changed (they
    // must draw as themselves now), then the Norwegian letters as the store
    // side writes them: block 1 (attribute 40) codes 02 03 04 06 07 08 (the
    // national table's column 0 for 5B 5C 5D 7B 7C 7D, U93 2A2C).
    put_cell(8'd3, 8'd10, 8'h5B, 0, 0, 0, 0); put_cell(8'd3, 8'd11, 8'h5C, 0, 0, 0, 0);
    put_cell(8'd3, 8'd12, 8'h5D, 0, 0, 0, 0); put_cell(8'd3, 8'd13, 8'h7B, 0, 0, 0, 0);
    put_cell(8'd3, 8'd14, 8'h7C, 0, 0, 0, 0); put_cell(8'd3, 8'd15, 8'h7D, 0, 0, 0, 0);
    put_cell(8'd3, 8'd20, 8'h5B, 1, 0, 0, 0); put_cell(8'd3, 8'd21, 8'h7D, 1, 0, 0, 0);
    for (c = 0; c < 6; c = c + 1)
      put_cell_x(8'd3, 8'd30 + c[7:0], (c < 3) ? (8'h02 + c) : (8'h03 + c), c[0], 0, 0, 0, 8'h40);
    // Row 4: character set 2 (code bit 7), including the same codes - never mapped.
    for (c = 0; c < COLS; c = c + 1)
      put_cell(8'd4, c[7:0], 8'h20 + c, 0, 0, 0, 1'b1);
    // Row 5: every attribute code 0-F (low intensity 2, double width E,
    // invisible F among them), five times across, and the upper bits
    // 40/80/C0 on some - they pick U63 block 1/2/3.
    for (c = 0; c < COLS; c = c + 1)
      put_cell_x(8'd5, c[7:0], 8'h41 + (c % 26), 0, 0, 0, 1'b0,
                 {c[5:4], 2'b00, c[3:0]});

    // Row 6, first six cells: the spec picture's double-width line.
    put_cell_x(8'd6, 8'd0, 8'h41, 0, 0, 0, 1'b0, 8'h0E);
    put_cell_x(8'd6, 8'd1, 8'h20, 0, 0, 0, 1'b0, 8'h0E);
    put_cell_x(8'd6, 8'd2, 8'h67, 0, 0, 0, 1'b0, 8'h0E);
    put_cell_x(8'd6, 8'd3, 8'h20, 0, 0, 0, 1'b0, 8'h0E);
    put_cell_x(8'd6, 8'd4, 8'h37, 0, 0, 0, 1'b0, 8'h4E);
    put_cell_x(8'd6, 8'd5, 8'h20, 0, 0, 0, 1'b0, 8'h0E);

    cursor_enable = 1'b1;
    cursor_row    = 8'd9;
    cursor_col    = 8'd17;

    blink_on = 1'b1; national = 1'b0;
    frame("plain, national off, blink phase high");
    blink_on = 1'b0;
    frame("blink phase low: blink hides, line cursor shows");
    national = 1'b1;
    frame("national on: changes nothing in the picture");
    top_row = 8'd7; cursor_col = 8'd79; cursor_row = 8'd24;
    frame("top_row 7, cursor in the last cell");
    top_row = 8'd24; blink_on = 1'b1; cursor_col = 8'd0; cursor_row = 8'd0;
    frame("top_row 24 (wraps), cursor home");

    $display("total pixels checked: %0d", checked);
    if (checked != frames * 3 * H_VISIBLE * V_VISIBLE) begin
      $display("FAIL: checked %0d pixels, expected %0d - the scan is wrong, not the DUT",
               checked, frames * 3 * H_VISIBLE * V_VISIBLE);
      errors = errors + 1;
    end

    if (pic_checked == 0) begin
      $display("FAIL: the double width picture was never compared");
      errors = errors + 1;
    end
    if (errors == 0) $display("TB_RESULT: PASS (%0d pixels, %0d frames, 3 DUTs, %0d picture dots)", checked, frames, pic_checked);
    else $display("TB_RESULT: FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #600_000_000;
    $display("FAIL: timeout");
    $display("TB_RESULT: FAIL (timeout)");
    $finish;
  end

endmodule

`default_nettype wire
