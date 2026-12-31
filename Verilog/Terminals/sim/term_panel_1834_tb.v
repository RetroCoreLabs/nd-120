//============================================================================
//! Self-checking test bench for term_panel_1834.v, the picture of the ND
//! operator panel with the LCD.
//!
//! The LCD's characters come through PANEL_LCD_SHADOW from a small model of
//! the LCD read port, on a second clock, as on a board.
//!
//!   1. enable low: no pixel is claimed.
//!   2. enable high: exactly the 640 x 80 pixels at the origin are claimed.
//!   3. Every LCD cell shows the glyph of the character the LCD holds there:
//!      a letter from the font ROM, code DBh as the hollow box, a code the
//!      font does not have as the chequered cell. LCD colours only.
//!   4. The print of the front is where it belongs (cells checked against
//!      the font ROM).
//!   5. The bright legend follows the output byte (service mode, LOCAL,
//!      LISTEN OFF, LOCK) and the run line; a held key's cap is reversed.
//!   6. LCD display off: the LCD window is empty.
//!
//! +PPM=<file> writes the first picture as a PPM image, to be looked at.
//!
//! Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL (n errors)".
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module term_panel_1834_tb;
  localparam integer ORIGIN_X = 80;
  localparam integer ORIGIN_Y = 420;
  localparam integer W = 640, H = 80;
  localparam integer LATENCY = 3;       // clocks from x,y to the pixel

  reg clk = 0, bclk = 0, rst_n = 0;
  always #3 clk = ~clk;                 // pixel clock
  always #10 bclk = ~bclk;              // the panel board's clock

  reg [11:0] x = 0, y = 0;
  reg        enable = 0, frame_tick = 0;
  reg        lcd_on = 1, running = 0;
  reg [7:0]  out_byte = 8'h60;
  reg [5:0]  keys = 6'd0;

  // the LCD: what the panel program shows for the statistics picture, with one
  // code the font does not have (7Fh) at the end of line 2
  reg [7:0] glass[0:79];
  reg [40*8-1:0] line1 = "######__    ________    ____   OFF  OFF ";
  reg [40*8-1:0] line2 = "DAY:00  TIME:00:00:01   .......||.......";
  integer i;
  initial begin
    for (i = 0; i < 40; i = i + 1) begin
      glass[i]      = line1[(39-i)*8 +: 8];
      glass[40 + i] = line2[(39-i)*8 +: 8];
      if (glass[i] == "#") glass[i] = 8'hDB;
    end
    glass[79] = 8'h7F;
  end

  wire       lcd_line;
  wire [5:0] lcd_column;
  reg  [7:0] lcd_char_b;
  always @(posedge bclk) lcd_char_b <= glass[lcd_line * 40 + lcd_column];

  wire [6:0] lcd_addr;
  wire [7:0] lcd_char;
  PANEL_LCD_SHADOW SHADOW (
      .clk(bclk), .reset_n(rst_n),
      .lcd_line(lcd_line), .lcd_column(lcd_column), .lcd_char(lcd_char_b),
      .rd_clk(clk), .rd_addr(lcd_addr), .rd_char(lcd_char)
  );

  wire       active;
  wire [2:0] colour;
  term_panel_1834 #(.ORIGIN_X(ORIGIN_X), .ORIGIN_Y(ORIGIN_Y)) DUT (
      .clk(clk), .rst_n(rst_n), .x(x), .y(y), .mode(1'b0), .enable(enable), .frame_tick(frame_tick),
      .lcd_addr(lcd_addr), .lcd_char(lcd_char), .lcd_on(lcd_on),
      .out_byte(out_byte), .keys(keys), .running(running),
      .active(active), .colour(colour)
  );

  // the font, for the wanted glyphs
  reg  [8:0] f_code = 0;
  reg  [3:0] f_row = 0;
  wire [7:0] f_pixels;
  font_rom FONT (.clk(clk), .char_code(f_code), .row(f_row), .pixels(f_pixels));
  reg [7:0] font[0:127][0:15];

  integer errors = 0;
  integer claimed, outside;
  reg [2:0] pic[0:H-1][0:W-1];

  // one whole screen area around the panel; fills pic[] and the counts
  task scan;
    integer sx, sy;
    begin
      claimed = 0; outside = 0;
      for (sy = ORIGIN_Y - 4; sy < ORIGIN_Y + H + 4; sy = sy + 1)
        for (sx = ORIGIN_X - 8; sx < ORIGIN_X + W + 8 + LATENCY; sx = sx + 1) begin
          @(negedge clk);
          x = sx[11:0]; y = sy[11:0];
          // the pixel for (sx - LATENCY, sy) is out now
          if (active) begin
            claimed = claimed + 1;
            if (sx - LATENCY < ORIGIN_X || sx - LATENCY >= ORIGIN_X + W || sy < ORIGIN_Y || sy >= ORIGIN_Y + H) outside = outside + 1;
            else pic[sy - ORIGIN_Y][sx - LATENCY - ORIGIN_X] = colour;
          end
        end
    end
  endtask

  task new_frame;
    begin
      repeat (4) @(negedge clk);        // the two synchroniser stages
      frame_tick = 1; @(negedge clk); frame_tick = 0;
      @(negedge clk);
    end
  endtask

  // One cell against the wanted glyph: every pixel must be the wanted ink colour
  // where the glyph has a dot and the wanted ground colour where it has none.
  task want_glyph(input integer row, input integer col, input [7:0] code, input [2:0] ink, input [2:0] ground, input [8*24-1:0] what);
    integer r, c;
    reg [7:0] want;
    reg [2:0] p;
    reg bad;
    begin
      bad = 0;
      for (r = 0; r < 16; r = r + 1) begin
        if (code == 8'hDB) want = (r == 3 || r == 11) ? 8'h7E : (r >= 4 && r <= 10) ? 8'h42 : 8'h00;
        else if (code < 8'h20 || code == 8'h5C || code >= 8'h7E) want = r[0] ? 8'h55 : 8'hAA;
        else want = font[code[6:0]][r];
        for (c = 0; c < 8; c = c + 1) begin
          p = pic[row*16 + r][col*8 + c];
          if (p !== (want[7 - c] ? ink : ground)) bad = 1;
        end
      end
      if (bad) begin
        errors = errors + 1;
        if (errors < 20) $display("FAIL %0s: row %0d col %0d code %h: not that glyph in colour %0d on %0d", what, row, col, code, ink, ground);
      end
    end
  endtask

  task want_text(input integer row, input integer col, input [8*24-1:0] text, input integer length, input [2:0] ink, input [2:0] ground);
    integer k;
    begin
      for (k = 0; k < length; k = k + 1) want_glyph(row, col + k, text[(length-1-k)*8 +: 8], ink, ground, text);
    end
  endtask

  integer fd, r, c;
  reg [8*200-1:0] ppm_file;
  reg [23:0] rgb;

  initial begin
    repeat (4) @(negedge clk);
    rst_n = 1;

    // the font ROM into a table
    for (i = 0; i < 128 * 16; i = i + 1) begin
      @(negedge clk); f_code = {2'b00, i[10:4]}; f_row = i[3:0];
      @(negedge clk); font[i[10:4]][i[3:0]] = f_pixels;
    end

    repeat (400) @(posedge bclk);       // one round of the shadow store and more

    // 1. enable low
    enable = 0; new_frame; scan;
    if (claimed != 0) begin errors = errors + 1; $display("FAIL 1: %0d pixels claimed with enable low", claimed); end

    // 2. enable high: the region
    enable = 1; running = 1; out_byte = 8'h60; keys = 6'd0;
    new_frame; scan;
    if (claimed != W * H || outside != 0) begin
      errors = errors + 1;
      $display("FAIL 2: %0d pixels claimed (%0d outside), want %0d and 0", claimed, outside, W * H);
    end

    if ($value$plusargs("PPM=%s", ppm_file)) begin
      fd = $fopen(ppm_file, "w");
      $fwrite(fd, "P3\n%0d %0d\n255\n", W, H);
      for (r = 0; r < H; r = r + 1) begin
        for (c = 0; c < W; c = c + 1) begin
          case (pic[r][c])
            3'd2: rgb = 24'h202428;   // body
            3'd3: rgb = 24'hE8E8E8;   // print
            3'd4: rgb = 24'hA8B870;   // LCD ground
            3'd5: rgb = 24'h283010;   // LCD dot
            3'd6: rgb = 24'hFF4030;   // lit
            3'd7: rgb = 24'h585C60;   // unlit
            default: rgb = 24'h000000;
          endcase
          $fwrite(fd, "%0d %0d %0d ", rgb[23:16], rgb[15:8], rgb[7:0]);
        end
        $fwrite(fd, "\n");
      end
      $fclose(fd);
    end

    // 3. every LCD cell
    for (i = 0; i < 80; i = i + 1) want_glyph(1 + i / 40, 1 + i % 40, glass[i], 3'd5, 3'd4, "LCD");

    // 4. the print of the front
    want_text(0, 1, "UTILIZATION", 11, 3'd3, 3'd2);
    want_text(0, 66, "TELEFIX", 7, 3'd3, 3'd2);
    want_text(3, 25, "15", 2, 3'd3, 3'd2);
    want_text(4, 27, "ACTIVE LEVEL", 12, 3'd3, 3'd2);

    // 5. out_byte 60h: normal mode, LOCAL, LISTEN OFF, not locked; running
    want_text(1, 42, "STOP", 4, 3'd3, 3'd2);      // upper legends bright
    want_text(2, 47, "MCL", 3, 3'd7, 3'd2);       // lower ones dark
    want_text(1, 66, "LOCAL", 5, 3'd6, 3'd2);
    want_text(2, 66, "REM.", 4, 3'd7, 3'd2);
    want_text(1, 74, "ON", 2, 3'd7, 3'd2);
    want_text(2, 74, "OFF", 3, 3'd6, 3'd2);
    want_text(3, 42, "RUNNING", 7, 3'd6, 3'd2);
    want_text(3, 76, "LOCK", 4, 3'd7, 3'd2);

    // service mode, REMOTE, LISTEN ON, locked; stopped; START/MCL key held
    out_byte = 8'h90; running = 0; keys = 6'b000010;
    new_frame; scan;
    want_text(1, 42, "STOP", 4, 3'd7, 3'd2);
    want_text(2, 53, "LOAD", 4, 3'd3, 3'd2);
    want_text(1, 66, "LOCAL", 5, 3'd7, 3'd2);
    want_text(2, 66, "REM.", 4, 3'd6, 3'd2);
    want_text(1, 74, "ON", 2, 3'd6, 3'd2);
    want_text(2, 74, "OFF", 3, 3'd7, 3'd2);
    want_text(3, 42, "RUNNING", 7, 3'd7, 3'd2);
    want_text(3, 76, "LOCK", 4, 3'd6, 3'd2);
    // the held key's cap: the legend's colour is the ground, the body colour the dots
    want_text(2, 47, "MCL", 3, 3'd2, 3'd3);
    want_text(1, 47, "START", 5, 3'd2, 3'd7);
    want_text(1, 53, "STOP", 4, 3'd7, 3'd2);      // the next key is not reversed

    // 6. LCD off
    lcd_on = 0; keys = 6'd0;
    new_frame; scan;
    for (i = 0; i < 80; i = i + 1) want_glyph(1 + i / 40, 1 + i % 40, 8'h20, 3'd5, 3'd4, "LCD off");

    if (errors == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL (%0d errors)", errors);
    $finish;
  end
endmodule

`default_nettype wire
