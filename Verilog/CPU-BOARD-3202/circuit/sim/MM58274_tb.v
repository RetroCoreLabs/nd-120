/**************************************************************************
** ND120 CPU - unit test                                                 **
** MM58274 (34A on sheet 40), against the data sheet                     **
** Code/RTC/MM58274C.PDF. Every check names the rule it tests:           **
**  1. power-on contents = the INIT_* parameters                         **
**  2. year rollover 99-12-31 23:59:59 -> 00-01-01 00:00:00, the leap    **
**     year counter counts up, day of week 7 -> 1                        **
**  3. February: 28 -> 29 when the leap counter is 0, 28 -> March 1      **
**     otherwise                                                         **
**  4. 30- and 31-day months, a day tens carry                           **
**  5. the data-changed flag: set by a setting pulse, cleared by a read  **
**     of the control register, not by other reads                      **
**  6. clock stop: no counting, tenths back to 0; start again            **
**  7. 12-hour mode: 11:59:59 AM -> 12:00 PM, 12:59:59 -> 1:00,          **
**     11:59:59 PM -> 12:00 AM and the next day                          **
**  8. register 15: the interrupt select bit chooses the clock setting   **
**     register or the interrupt register                                **
**                                                                       **
** Build (CPU-BOARD-3202/circuit/sim): make test-mm58274                 **
** Self-checking: prints TB_RESULT: PASS / FAIL.                         **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/
`timescale 1ns / 1ps

module MM58274_tb;

  reg sysclk = 0;
  always #5 sysclk = ~sysclk;

  reg  [3:0] addr = 0, wdata = 0;
  reg        wr = 0, rd = 0;
  wire [3:0] rdata;

  localparam integer TENTH = 4;     // sysclk per 100 ms setting pulse

  MM58274 #(.TENTH_CYCLES(TENTH)) dut (
      .sysclk(sysclk), .ADDR(addr), .WDATA(wdata), .WR(wr), .RD(rd), .RDATA(rdata));

  integer errors = 0, checks = 0;

  task write(input [3:0] a, input [3:0] d);
    begin
      @(negedge sysclk); addr = a; wdata = d; wr = 1;
      @(negedge sysclk); wr = 0;
    end
  endtask

  task read(input [3:0] a, output [3:0] d);
    begin
      @(negedge sysclk); addr = a; rd = 1;
      #1 d = rdata;
      @(negedge sysclk); rd = 0;
    end
  endtask

  task expect_reg(input [3:0] a, input [3:0] want, input [8*24-1:0] what);
    reg [3:0] got;
    begin
      read(a, got);
      checks = checks + 1;
      if (got !== want) begin
        errors = errors + 1;
        $display("FAIL %0s: register %h = %h, expected %h", what, a, got, want);
      end
    end
  endtask

  // set the whole time with the clock stopped (the panel processor's order of work)
  task set_time(input [7:0] y, input [7:0] mo, input [7:0] d, input [7:0] h, input [7:0] mi,
                input [7:0] s, input [3:0] setting, input [3:0] dow);
    begin
      write(4'h0, 4'h5);                       // clock stop, interrupt stop
      write(4'hF, setting);
      write(4'hC, y[3:0]);  write(4'hD, y[7:4]);
      write(4'hA, mo[3:0]); write(4'hB, mo[7:4]);
      write(4'h8, d[3:0]);  write(4'h9, d[7:4]);
      write(4'h6, h[3:0]);  write(4'h7, h[7:4]);
      write(4'h4, mi[3:0]); write(4'h5, mi[7:4]);
      write(4'h2, s[3:0]);  write(4'h3, s[7:4]);
      write(4'hE, dow);
    end
  endtask

  task run_seconds(input integer n);
    begin
      write(4'h0, 4'h1);                       // clock run
      repeat (n * 10 * TENTH) @(posedge sysclk);
      write(4'h0, 4'h5);                       // stop again (tenths back to 0)
    end
  endtask

  task expect_time(input [7:0] y, input [7:0] mo, input [7:0] d, input [7:0] h, input [7:0] mi,
                   input [7:0] s, input [8*24-1:0] what);
    begin
      expect_reg(4'hD, y[7:4], what);  expect_reg(4'hC, y[3:0], what);
      expect_reg(4'hB, mo[7:4], what); expect_reg(4'hA, mo[3:0], what);
      expect_reg(4'h9, d[7:4], what);  expect_reg(4'h8, d[3:0], what);
      expect_reg(4'h7, h[7:4], what);  expect_reg(4'h6, h[3:0], what);
      expect_reg(4'h5, mi[7:4], what); expect_reg(4'h4, mi[3:0], what);
      expect_reg(4'h3, s[7:4], what);  expect_reg(4'h2, s[3:0], what);
    end
  endtask

  reg [3:0] v;
  integer   t0;

  initial begin
    // 1. power-on contents
    expect_time(8'h79, 8'h01, 8'h01, 8'h00, 8'h00, 8'h00, "power-on time");
    expect_reg(4'hF, 4'b1101, "power-on setting");

    // 2. year rollover, leap counter, day of week
    set_time(8'h99, 8'h12, 8'h31, 8'h23, 8'h59, 8'h59, 4'b0001, 4'd7);    // leap 0, 24 h
    run_seconds(1);
    expect_time(8'h00, 8'h01, 8'h01, 8'h00, 8'h00, 8'h00, "year rollover");
    expect_reg(4'hF, 4'b0101, "leap counter after New Year");
    expect_reg(4'hE, 4'd1, "day of week 7 -> 1");

    // 3. February
    set_time(8'h96, 8'h02, 8'h28, 8'h23, 8'h59, 8'h59, 4'b0001, 4'd3);    // leap year
    run_seconds(1);
    expect_time(8'h96, 8'h02, 8'h29, 8'h00, 8'h00, 8'h00, "Feb 28 -> 29 leap");
    set_time(8'h97, 8'h02, 8'h28, 8'h23, 8'h59, 8'h59, 4'b0101, 4'd3);    // 1 year after
    run_seconds(1);
    expect_time(8'h97, 8'h03, 8'h01, 8'h00, 8'h00, 8'h00, "Feb 28 -> Mar 1");

    // 4. 30- and 31-day months, day tens carry
    set_time(8'h87, 8'h04, 8'h30, 8'h23, 8'h59, 8'h59, 4'b1101, 4'd1);
    run_seconds(1);
    expect_time(8'h87, 8'h05, 8'h01, 8'h00, 8'h00, 8'h00, "Apr 30 -> May 1");
    set_time(8'h87, 8'h01, 8'h31, 8'h23, 8'h59, 8'h59, 4'b1101, 4'd1);
    run_seconds(1);
    expect_time(8'h87, 8'h02, 8'h01, 8'h00, 8'h00, 8'h00, "Jan 31 -> Feb 1");
    set_time(8'h87, 8'h09, 8'h09, 8'h23, 8'h59, 8'h59, 4'b1101, 4'd1);
    run_seconds(1);
    expect_time(8'h87, 8'h09, 8'h10, 8'h00, 8'h00, 8'h00, "day 09 -> 10");
    set_time(8'h87, 8'h09, 8'h30, 8'h23, 8'h59, 8'h59, 4'b1101, 4'd1);
    run_seconds(1);
    expect_time(8'h87, 8'h10, 8'h01, 8'h00, 8'h00, 8'h00, "Sep 30 -> Oct 1");

    // 5. data-changed flag
    read(4'h0, v);                                   // clears it
    expect_reg(4'h0, 4'h0, "flag cleared by a control read");
    write(4'h0, 4'h1);                               // run
    repeat (TENTH + 2) @(posedge sysclk);
    expect_reg(4'h2, 4'h0, "a time read");           // must not clear the flag
    expect_reg(4'h0, 4'h8, "flag set by a setting pulse");
    write(4'h0, 4'h5);
    expect_reg(4'h0, 4'h0, "flag cleared after it was read");

    // 6. clock stop: tenths 0, no counting
    write(4'h0, 4'h1);
    repeat (3 * TENTH + 1) @(posedge sysclk);
    write(4'h0, 4'h5);
    expect_reg(4'h1, 4'h0, "tenths 0 after clock stop");
    set_time(8'h87, 8'h06, 8'h15, 8'h07, 8'h12, 8'h33, 4'b1101, 4'd2);
    repeat (40 * TENTH) @(posedge sysclk);
    expect_time(8'h87, 8'h06, 8'h15, 8'h07, 8'h12, 8'h33, "stopped clock holds");
    run_seconds(3);
    expect_time(8'h87, 8'h06, 8'h15, 8'h07, 8'h12, 8'h36, "running clock counts");

    // 7. 12-hour mode
    set_time(8'h87, 8'h06, 8'h15, 8'h11, 8'h59, 8'h59, 4'b1100, 4'd2);    // 11:59:59 AM
    run_seconds(1);
    expect_time(8'h87, 8'h06, 8'h15, 8'h12, 8'h00, 8'h00, "12 h: 11:59:59 AM -> 12");
    expect_reg(4'hF, 4'b1110, "12 h: now PM");
    set_time(8'h87, 8'h06, 8'h15, 8'h12, 8'h59, 8'h59, 4'b1110, 4'd2);    // 12:59:59 PM
    run_seconds(1);
    expect_time(8'h87, 8'h06, 8'h15, 8'h01, 8'h00, 8'h00, "12 h: 12:59:59 -> 1:00");
    set_time(8'h87, 8'h06, 8'h15, 8'h11, 8'h59, 8'h59, 4'b1110, 4'd2);    // 11:59:59 PM
    run_seconds(1);
    expect_time(8'h87, 8'h06, 8'h16, 8'h12, 8'h00, 8'h00, "12 h: midnight");
    expect_reg(4'hF, 4'b1100, "12 h: now AM");
    expect_reg(4'hE, 4'd3, "12 h: day of week");

    // 8. register 15 select
    write(4'h0, 4'h7);                               // stop, interrupt register selected
    write(4'hF, 4'h9);
    expect_reg(4'hF, 4'h9, "interrupt register");
    write(4'h0, 4'h5);
    expect_reg(4'hF, 4'b1100, "clock setting register again");

    $display("MM58274: %0d checks, %0d errors", checks, errors);
    if (errors == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule
