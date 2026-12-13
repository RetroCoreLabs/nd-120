//============================================================================
//! Self-checking testbench for term_tx_merge.v: key_tdv2200 and a held
//! reply (the CSI 6 n report, 8 bytes) into one console_uart_tx, decoded
//! back off the wire. Every byte of both must arrive, each once, the reply
//! in order, the keys in order.
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module term_tx_merge_tb;

  reg clk = 1'b0;
  reg rst_n = 1'b0;
  always #12.5 clk = ~clk;  // 40 MHz

  localparam integer CLK_HZ = 40_000_000;
  localparam integer BAUD   = 2_000_000;  // fast, so the bench is short
  localparam integer BIT    = CLK_HZ / BAUD;

  reg        key_in_valid = 1'b0;
  reg  [7:0] key_in_data = 8'h00;
  wire       k_valid, k_ready;
  wire [7:0] k_data;

  key_tdv2200 KEYEXP (
      .clk      (clk),
      .rst_n    (rst_n),
      .key_valid(key_in_valid),
      .key_data (key_in_data),
      .out_valid(k_valid),
      .out_data (k_data),
      .out_ready(k_ready)
  );

  reg  [7:0] reply_mem[0:7];
  integer    reply_i = 8;
  wire       r_valid = (reply_i < 8);
  wire [7:0] r_data  = reply_mem[reply_i[2:0]];
  wire       r_ready;
  always @(posedge clk) if (r_valid && r_ready) reply_i <= reply_i + 1;

  wire       tx_valid, tx_ready, txd;
  wire [7:0] tx_data;

  term_tx_merge DUT (
      .key_valid  (k_valid),
      .key_data   (k_data),
      .key_ready  (k_ready),
      .reply_valid(r_valid),
      .reply_data (r_data),
      .reply_ready(r_ready),
      .tx_valid   (tx_valid),
      .tx_data    (tx_data),
      .tx_ready   (tx_ready)
  );

  console_uart_tx #(
      .CLK_HZ    (CLK_HZ),
      .BAUD      (BAUD),
      .DATA_BITS (8),
      .PARITY    (0),
      .PARITY_ODD(1'b0)
  ) TX (
      .divisor_ovr(16'd0),
      .clk        (clk),
      .rst_n      (rst_n),
      .byte_valid (tx_valid),
      .byte_data  (tx_data),
      .ready      (tx_ready),
      .txd        (txd)
  );

  //! What went into the UART, and from which side, in order.
  reg [7:0] in_k[0:31], in_r[0:31], in_all[0:63];
  integer   n_k = 0, n_r = 0, n_all = 0;
  always @(posedge clk)
    if (tx_valid && tx_ready) begin
      in_all[n_all] = tx_data; n_all = n_all + 1;
      if (k_valid) begin in_k[n_k] = tx_data; n_k = n_k + 1; end
      else begin in_r[n_r] = tx_data; n_r = n_r + 1; end
    end
  //! A byte offered while the UART is busy would be lost.
  integer lost = 0;
  always @(posedge clk) if (tx_valid && !tx_ready) lost = lost + 1;

  // Wire decoder: 8N1, sample mid-bit.
  reg [7:0] got[0:63];
  integer   n_got = 0;
  integer   b;
  reg [7:0] sh;
  initial begin
    @(posedge rst_n);
    forever begin
      @(negedge txd);
      #(BIT * 25 / 2);
      for (b = 0; b < 8; b = b + 1) begin
        #(BIT * 25);
        sh[b] = txd;
      end
      #(BIT * 25);
      got[n_got] = sh;
      n_got = n_got + 1;
    end
  end

  task key;
    input [7:0] c;
    begin
      @(negedge clk);
      key_in_data  = c;
      key_in_valid = 1'b1;
      @(negedge clk);
      key_in_valid = 1'b0;
    end
  endtask

  integer i, fails;
  reg [7:0] want_r[0:7];
  reg [7:0] want_k[0:7];
  initial begin
    want_r[0] = 8'h1B; want_r[1] = "["; want_r[2] = "0"; want_r[3] = "4";
    want_r[4] = ";";   want_r[5] = "0"; want_r[6] = "8"; want_r[7] = "R";
    for (i = 0; i < 8; i = i + 1) reply_mem[i] = want_r[i];
    want_k[0] = "a"; want_k[1] = "b"; want_k[2] = "c";
    // F1 = marker B2 -> ESC [ 5 0 _
    want_k[3] = 8'h1B; want_k[4] = "["; want_k[5] = "5"; want_k[6] = "0"; want_k[7] = "_";

    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    repeat (4) @(negedge clk);
    // Keys and the reply at the same moment.
    key("a");
    @(negedge clk) reply_i = 0;
    key("b");
    key("c");
    key(8'hB2);
    repeat (40 * 10 * BIT) @(negedge clk);

    fails = 0;
    if (n_k != 8 || n_r != 8) begin
      $display("FAIL: %0d key bytes and %0d reply bytes into the UART, want 8 and 8", n_k, n_r);
      fails = fails + 1;
    end
    for (i = 0; i < 8; i = i + 1) begin
      if (in_k[i] !== want_k[i]) begin
        $display("FAIL: key byte %0d want %02h got %02h", i, want_k[i], in_k[i]); fails = fails + 1;
      end
      if (in_r[i] !== want_r[i]) begin
        $display("FAIL: reply byte %0d want %02h got %02h", i, want_r[i], in_r[i]); fails = fails + 1;
      end
    end
    if (n_got != n_all) begin
      $display("FAIL: %0d bytes on the wire, %0d went into the UART", n_got, n_all); fails = fails + 1;
    end else begin
      for (i = 0; i < n_got; i = i + 1)
        if (got[i] !== in_all[i]) begin
          $display("FAIL: wire byte %0d want %02h got %02h", i, in_all[i], got[i]); fails = fails + 1;
        end
    end
    if (lost != 0) begin
      $display("FAIL: %0d bytes offered to a busy UART", lost); fails = fails + 1;
    end
    $display("term_tx_merge: %0d bytes on the wire", n_got);
    if (fails == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule

`default_nettype wire
