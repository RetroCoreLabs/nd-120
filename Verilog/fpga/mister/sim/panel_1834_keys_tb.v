//============================================================================
//! Self-checking test bench for panel_1834_keys.v: the six keys of the ND
//! operator panel from Right Alt + F1 .. F6.
//!
//!   1. An F key without Right Alt is not claimed and holds no panel key.
//!   2. Right Alt + each F key: claimed, its own panel key and no other.
//!   3. Left Alt (11 without E0) is not Right Alt.
//!   4. The keyboard's repeat of a held F key is claimed.
//!   5. Several keys held together: the leftmost and the rightmost, then all
//!      six, each released on its own.
//!   6. Right Alt let go before the F key: the panel key stays until the F
//!      key is let go, and that key up is claimed.
//!   7. The Right Alt key itself and other keys are never claimed.
//!   8. enable low: nothing is claimed, held keys are dropped.
//!
//! Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL (n errors)".
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module panel_1834_keys_tb;
  reg clk = 0, rst_n = 0, enable = 1;
  always #10 clk = ~clk;

  reg        code_valid = 0, code_release = 0, code_extended = 0;
  reg  [7:0] code_data = 8'h00;
  wire [5:0] keys;
  wire       claim;

  panel_1834_keys DUT (
      .clk(clk), .rst_n(rst_n), .enable(enable),
      .code_valid(code_valid), .code_data(code_data),
      .code_release(code_release), .code_extended(code_extended),
      .keys(keys), .claim(claim)
  );

  integer errors = 0, checks = 0;
  reg     was_claimed;

  //! One key event; was_claimed is `claim` during it.
  task ev;
    input [7:0] code;
    input       ext;
    input       up;
    begin
      @(negedge clk);
      code_data = code; code_extended = ext; code_release = up; code_valid = 1'b1;
      #1 was_claimed = claim;
      @(negedge clk);
      code_valid = 1'b0;
      @(negedge clk);
    end
  endtask

  task want;
    input [8*40-1:0] what;
    input            exp_claim;
    input [5:0]      exp_keys;
    begin
      checks = checks + 1;
      if (was_claimed !== exp_claim || keys !== exp_keys) begin
        errors = errors + 1;
        $display("FAIL %0s: claim %b (want %b), keys %b (want %b)", what, was_claimed, exp_claim, keys, exp_keys);
      end
    end
  endtask

  reg [7:0] fcode[0:5];
  integer i;

  initial begin
    fcode[0] = 8'h05; fcode[1] = 8'h06; fcode[2] = 8'h04;
    fcode[3] = 8'h0C; fcode[4] = 8'h03; fcode[5] = 8'h0B;
    repeat (3) @(negedge clk);
    rst_n = 1;

    // 1. no Right Alt
    for (i = 0; i < 6; i = i + 1) begin
      ev(fcode[i], 0, 0); want("F key alone, down", 0, 6'd0);
      ev(fcode[i], 0, 1); want("F key alone, up", 0, 6'd0);
    end

    // 3. Left Alt is not Right Alt
    ev(8'h11, 0, 0); want("Left Alt down", 0, 6'd0);
    ev(8'h05, 0, 0); want("Left Alt + F1", 0, 6'd0);
    ev(8'h05, 0, 1); want("Left Alt + F1 up", 0, 6'd0);
    ev(8'h11, 0, 1); want("Left Alt up", 0, 6'd0);

    // 2. Right Alt + each F key
    ev(8'h11, 1, 0); want("Right Alt down", 0, 6'd0);
    for (i = 0; i < 6; i = i + 1) begin
      ev(fcode[i], 0, 0); want("Right Alt + F key down", 1, 6'd1 << i);
      // 4. the keyboard's repeat
      ev(fcode[i], 0, 0); want("repeat of the held F key", 1, 6'd1 << i);
      ev(fcode[i], 0, 1); want("F key up", 1, 6'd0);
    end
    // an extended code that happens to be 05 is not F1
    ev(8'h05, 1, 0); want("E0 05 is not F1", 0, 6'd0);
    ev(8'h05, 1, 1); want("E0 05 up", 0, 6'd0);
    // 7. another key
    ev(8'h1C, 0, 0); want("the A key down", 0, 6'd0);
    ev(8'h1C, 0, 1); want("the A key up", 0, 6'd0);

    // 5. the leftmost and the rightmost together
    ev(8'h05, 0, 0); want("STOP down", 1, 6'b000001);
    ev(8'h0B, 0, 0); want("LISTEN down with STOP held", 1, 6'b100001);
    ev(8'h05, 0, 1); want("STOP up, LISTEN held", 1, 6'b100000);
    ev(8'h0B, 0, 1); want("LISTEN up", 1, 6'b000000);
    // all six, released one by one
    for (i = 0; i < 6; i = i + 1) ev(fcode[i], 0, 0);
    want("all six down", 1, 6'b111111);
    for (i = 0; i < 6; i = i + 1) begin
      ev(fcode[i], 0, 1); want("one of six up", 1, 6'b111111 & ~((6'd2 << i) - 6'd1));
    end

    // 6. Right Alt let go first
    ev(8'h04, 0, 0); want("LOAD down", 1, 6'b000100);
    ev(8'h11, 1, 1); want("Right Alt up, LOAD held", 0, 6'b000100);
    ev(8'h04, 0, 0); want("repeat of LOAD without Right Alt", 1, 6'b000100);
    ev(8'h06, 0, 0); want("F2 without Right Alt while LOAD is held", 0, 6'b000100);
    ev(8'h06, 0, 1); want("F2 up", 0, 6'b000100);
    ev(8'h04, 0, 1); want("LOAD up", 1, 6'b000000);
    ev(8'h04, 0, 0); want("F3 again, no Right Alt", 0, 6'b000000);
    ev(8'h04, 0, 1); want("F3 up", 0, 6'b000000);

    // 8. enable low
    ev(8'h11, 1, 0);
    ev(8'h05, 0, 0); want("STOP down before enable goes low", 1, 6'b000001);
    @(negedge clk) enable = 0;
    @(negedge clk);
    ev(8'h06, 0, 0); want("enable low: nothing claimed, keys dropped", 0, 6'd0);
    ev(8'h05, 0, 1); want("enable low: the key up goes to the terminal", 0, 6'd0);
    ev(8'h06, 0, 1); want("enable low: F2 up", 0, 6'd0);
    enable = 1;
    ev(8'h06, 0, 0); want("enable high again, Right Alt still held", 1, 6'b000010);
    ev(8'h06, 0, 1); want("F2 up", 1, 6'd0);

    if (errors == 0) $display("TB_RESULT: PASS (%0d checks)", checks);
    else $display("TB_RESULT: FAIL (%0d errors)", errors);
    $finish;
  end
endmodule

`default_nettype wire
