/**************************************************************************
** PANEL_BOARD_1834_tb                                                   **
** The two panel ROMs together. The frames come from the CPU-board       **
** chip's ROM (MC68705U3) run in the emulator: every value it puts on    **
** its Port C, played here through the 7406 inverters onto DP~5..1. The  **
** panel board (PANEL_BOARD_1834: the MC68705P3 ROM, the frame store,    **
** the LCD) must end with the picture the panel ROM draws for that frame **
** in the emulator, and must latch the same bytes for the STOP key and   **
** the START key. Files from Code/68705/P3/p3_code/gen_board_frames.py.  **
**                                                                       **
** Bench settings, not measured rates: one U3 instruction lasts          **
** U3_CLOCKS clocks; the panel chip runs one processor cycle per clock.  **
**                                                                       **
** Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL (n errors)".             **
***************************************************************************/
`timescale 1ns / 1ps
`default_nettype none

module PANEL_BOARD_1834_tb;
  localparam integer U3_CLOCKS  = 4;        // clocks per U3 instruction
  // The panel ROM's own delay loops set these (counted in the emulator with the loops
  // run in full: about 700 000 instructions from reset to the wait for the first frame,
  // 49 000 for the STOP key, 765 000 for START with its pause between MCL and LOAD).
  localparam integer START_WAIT  = 5_000_000;  // clocks from reset to the first frame
  localparam integer SETTLE      = 300_000;    // clocks to let the panel chip finish drawing
  localparam integer KEY_HOLD    = 60_000;     // clocks a key is held
  localparam integer STOP_SETTLE = 500_000;    // clocks after STOP is let go
  localparam integer START_SETTLE = 5_500_000; // clocks after START is let go

  reg        clk = 0;
  reg        reset_n = 0;
  reg  [7:0] port_c = 8'hF8;       // the U3's Port C: all display pins high between frames
  reg  [5:0] keys = 6'd0;
  reg        lcd_line = 0;
  reg  [5:0] lcd_column = 0;
  wire [7:0] lcd_char;
  wire       lcd_cursor, lcd_on, fault;
  wire [7:0] out_byte;

  PANEL_BOARD_1834 DUT (
      .clk(clk), .reset_n(reset_n), .cyc_en(1'b1),
      .dp_5_1_n(~port_c[7:3]),     // 7406: a 1 on the pin pulls the line low
      .keys(keys), .lock(1'b0), .pa6(1'b0), .pa7(1'b0), .timer_pin(1'b0),
      .out_byte(out_byte),
      .lcd_line(lcd_line), .lcd_column(lcd_column), .lcd_char(lcd_char), .lcd_cursor(lcd_cursor), .lcd_on(lcd_on),
      .fault(fault)
  );

  always #5 clk = ~clk;

  integer errors = 0;
  integer fd, code, gap, value, i, line, n;
  reg [8*200-1:0] portc_file, lcd_file;
  reg [7:0] want_glass[0:79];
  reg [7:0] glass[0:79];
  reg [7:0] want_key[0:1][0:15];
  integer   want_key_n[0:1];

  // every byte the board latches (rising edge of PC0), in order
  reg [7:0] latched[0:63];
  integer   latched_n = 0;
  reg       pc0_d = 0;
  always @(posedge clk) begin
    pc0_d <= DUT.s_pc0;
    if (DUT.s_pc0 && !pc0_d && latched_n < 64) begin
      latched[latched_n] = DUT.s_pb;
      latched_n = latched_n + 1;
    end
  end

  // +DEBUG: what the frame store and the chip do, one line per event
  reg dbg = 0;
  reg int_d = 0;
  integer pops = 0;
  initial dbg = $test$plusargs("DEBUG");
  always @(posedge clk) if (dbg) begin
    int_d <= DUT.s_dp_b[0];
    if (DUT.s_dp_b[0] != int_d) $display("%0t INT=%b count=%0d pops=%0d pc=%h", $time, DUT.s_dp_b[0], DUT.s_count, pops, DUT.CHIP.dbg_pc);
    if (DUT.s_pc1_fall) begin
      pops = pops + 1;
      if (pops <= 8 || pops % 64 == 0) $display("%0t PC1 fall %0d: count=%0d word=%b pa=%h pc=%h", $time, pops, DUT.s_count, DUT.s_word, DUT.s_pa, DUT.CHIP.dbg_pc);
    end
  end

  task read_glass;
    begin
      for (i = 0; i < 80; i = i + 1) begin
        @(negedge clk); lcd_line = (i >= 40); lcd_column = (i >= 40) ? i - 40 : i;
        @(negedge clk); glass[i] = lcd_char;
      end
    end
  endtask

  task show(input [8*10-1:0] name, input integer which);
    reg [7:0] c;
    begin
      for (line = 0; line < 2; line = line + 1) begin
        $write("%0s |", name);
        for (i = 0; i < 40; i = i + 1) begin
          c = which ? want_glass[line*40+i] : glass[line*40+i];
          if (c == 8'hDB) $write("#");
          else if (c >= 8'h20 && c < 8'h7F) $write("%c", c);
          else $write("?");
        end
        $write("|\n");
      end
    end
  endtask

  task press(input [5:0] mask, input integer which, input integer settle);
    begin
      latched_n = 0;
      @(negedge clk); keys = mask;
      repeat (KEY_HOLD) @(negedge clk);
      keys = 6'd0;
      repeat (settle) @(negedge clk);
      $write("key %b latched:", mask);
      for (i = 0; i < latched_n; i = i + 1) $write(" %h", latched[i]);
      $write("\n");
      if (latched_n != want_key_n[which]) begin
        errors = errors + 1;
        $display("FAIL key %b: %0d bytes latched, the emulator latches %0d", mask, latched_n, want_key_n[which]);
      end else begin
        for (i = 0; i < latched_n; i = i + 1)
          if (latched[i] !== want_key[which][i]) begin
            errors = errors + 1;
            $display("FAIL key %b: byte %0d is %h, the emulator latches %h", mask, i, latched[i], want_key[which][i]);
          end
      end
    end
  endtask

  initial begin
    if (!$value$plusargs("PORTC=%s", portc_file) || !$value$plusargs("LCD=%s", lcd_file)) begin
      $display("TB_RESULT: FAIL (give +PORTC=<file> +LCD=<file>)");
      $finish;
    end

    // the wanted glass and key bytes
    fd = $fopen(lcd_file, "r");
    if (fd == 0) begin $display("TB_RESULT: FAIL (cannot open the LCD file)"); $finish; end
    for (i = 0; i < 80; i = i + 1) begin code = $fscanf(fd, "%h", value); want_glass[i] = value[7:0]; end
    for (n = 0; n < 2; n = n + 1) begin
      code = $fscanf(fd, "%d", value);
      want_key_n[n] = value;
      for (i = 0; i < want_key_n[n]; i = i + 1) begin code = $fscanf(fd, "%h", value); want_key[n][i] = value[7:0]; end
    end
    $fclose(fd);

    repeat (4) @(negedge clk);
    reset_n = 1;
    repeat (START_WAIT) @(negedge clk);

    // play the U3's Port C
    fd = $fopen(portc_file, "r");
    if (fd == 0) begin $display("TB_RESULT: FAIL (cannot open the port C file)"); $finish; end
    n = 0;
    while ($fscanf(fd, "%d %h", gap, value) == 2) begin
      repeat (gap * U3_CLOCKS) @(negedge clk);
      port_c = value[7:0];
      n = n + 1;
    end
    $fclose(fd);
    @(negedge clk); port_c = 8'hF8;          // 0x04D3: port C back as it was
    $display("%0d port C values played", n);

    repeat (SETTLE) @(negedge clk);
    read_glass;
    show("want", 1);
    show("got ", 0);
    for (i = 0; i < 80; i = i + 1)
      if (glass[i] !== want_glass[i]) errors = errors + 1;
    if (errors != 0) $display("FAIL: %0d of 80 LCD positions differ from the emulator's picture", errors);
    if (!lcd_on) begin errors = errors + 1; $display("FAIL: the LCD is off"); end

    if (dbg) begin $display("TB_RESULT: FAIL (debug run, %0d picture errors)", errors); $finish; end
    press(6'b000001, 0, STOP_SETTLE);        // STOP
    press(6'b000010, 1, START_SETTLE);       // START

    if (fault) begin errors = errors + 1; $display("FAIL: fault is set"); end

    if (errors == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL (%0d errors)", errors);
    $finish;
  end
endmodule

`default_nettype wire
