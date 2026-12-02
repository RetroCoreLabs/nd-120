/**************************************************************************
** ND_BUS_TERMINATOR - exhaustive testbench                              **
**                                                                       **
** The module stands for the backplane terminator on one active-low      **
** ND-100 bus line: the wired-AND of every driver, high when nobody      **
** drives. Checked exhaustively for 1, 2, 3 and 4 drivers (every value   **
** and every enable combination):                                        **
**   - NOBODY DRIVES (all enables 0)  -> the line reads 1, whatever the  **
**     drivers' values are;                                              **
**   - ANY ENABLED DRIVER AT 0        -> the line reads 0;               **
**   - every enabled driver at 1      -> the line reads 1;               **
**   - the line is never x or z.                                         **
** A driver that is switched off must not move the line, so its value is **
** swept too.                                                            **
**                                                                       **
** Run: cd Verilog/Shared/support/sim && make test-busterm               **
***************************************************************************/
`timescale 1ns / 1ps
`default_nettype none

module ND_BUS_TERMINATOR_tb;

  integer errors = 0;
  integer checks = 0;
  integer v, k;

  reg [0:0] d1, e1;
  reg [1:0] d2, e2;
  reg [2:0] d3, e3;
  reg [3:0] d4, e4;
  wire l1, l2, l3, l4;

  ND_BUS_TERMINATOR #(.N(1)) T1 (.DRIVE_n(d1), .OE(e1), .LINE_n(l1));
  ND_BUS_TERMINATOR #(.N(2)) T2 (.DRIVE_n(d2), .OE(e2), .LINE_n(l2));
  ND_BUS_TERMINATOR #(.N(3)) T3 (.DRIVE_n(d3), .OE(e3), .LINE_n(l3));
  ND_BUS_TERMINATOR #(.N(4)) T4 (.DRIVE_n(d4), .OE(e4), .LINE_n(l4));

  // The expected line, worked out driver by driver (not with the same
  // expression the module uses).
  function want_line;
    input integer n;
    input [3:0] d, e;
    integer i;
    begin
      want_line = 1'b1;               // nobody pulls low: terminator holds 1
      for (i = 0; i < n; i = i + 1)
        if (e[i] && !d[i]) want_line = 1'b0;  // an enabled driver at 0
    end
  endfunction

  task check;
    input integer n;
    input got;
    input [3:0] d, e;
    reg w;
    begin
      w = want_line(n, d, e);
      checks = checks + 1;
      if (got !== w) begin
        errors = errors + 1;
        if (errors < 20)
          $display("FAIL N=%0d DRIVE_n=%b OE=%b: line %b, want %b", n, d, e, got, w);
      end
      // name the two rules separately so a failure says which one broke
      if (e == 4'b0000 && got !== 1'b1) begin
        errors = errors + 1;
        $display("FAIL NOBODY_DRIVES_NOT_1 N=%0d DRIVE_n=%b", n, d);
      end
    end
  endtask

  initial begin
    $display("=====================================================");
    $display(" ND_BUS_TERMINATOR exhaustive test, 1..4 drivers");
    $display("=====================================================");

    for (v = 0; v < 4; v = v + 1) begin
      {e1, d1} = v[1:0]; #1; check(1, l1, {3'b0, d1}, {3'b0, e1});
    end
    for (v = 0; v < 16; v = v + 1) begin
      {e2, d2} = v[3:0]; #1; check(2, l2, {2'b0, d2}, {2'b0, e2});
    end
    for (v = 0; v < 64; v = v + 1) begin
      {e3, d3} = v[5:0]; #1; check(3, l3, {1'b0, d3}, {1'b0, e3});
    end
    for (v = 0; v < 256; v = v + 1) begin
      {e4, d4} = v[7:0]; #1; check(4, l4, d4, e4);
    end

    // the two headline cases, stated once each in plain terms
    e4 = 4'b0000; d4 = 4'b0000; #1;
    checks = checks + 1;
    if (l4 !== 1'b1) begin errors = errors + 1; $display("FAIL nobody drives (values all 0) -> %b, want 1", l4); end
    for (k = 0; k < 4; k = k + 1) begin
      e4 = 4'b0001 << k; d4 = ~(4'b0001 << k); #1;   // only driver k enabled, at 0
      checks = checks + 1;
      if (l4 !== 1'b0) begin errors = errors + 1; $display("FAIL driver %0d alone at 0 -> %b, want 0", k, l4); end
    end

    $display("-----------------------------------------------------");
    $display(" checks run : %0d", checks);
    $display(" failures   : %0d", errors);
    if (errors == 0 && checks == 345) $display("TB_RESULT: PASS");
    else begin
      if (checks != 345) $display(" expected 345 checks, ran %0d", checks);
      $display("TB_RESULT: FAIL");
    end
    $display("=====================================================");
    $finish;
  end

endmodule

`default_nettype wire
