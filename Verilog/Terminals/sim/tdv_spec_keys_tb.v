//============================================================================
//! Spec testbench, keyboard half: every key case of the shared TDV 2200/9 S
//! spec (RetroTermWeb spec/tdv2200/keys.json, reached through the owner's
//! PC key map pc-keymap.json) run through ps2_decoder_tdv -> key_tdv2200,
//! and the bytes that reach the host line compared with the spec.
//!
//! The cases come from tdv_spec/tdv_spec_keys.vec, written by
//! tdv_spec_vectors.py from the JSON - no value in this file is typed in.
//! One line per case:
//!   K <id> <ext_ctrl> <n events> <event>... <n bytes> <byte>...
//! event = 10-bit hex: bit 9 release, bit 8 E0 prefix, bits 7:0 scancode.
//!
//! Every case starts from reset (the spec boots a fresh terminal for each),
//! with the Norwegian layout (the 4580 is a Norwegian keyboard). A case the
//! spec gives as "sends nothing" (hostBytes null or "") is checked too: the
//! core must send nothing.
//!
//! Every case is checked. Each failure is printed by case id. There is no
//! tolerance count and no skip list: one failing case = TB_RESULT: FAIL.
//! Cases the core cannot do yet are listed by id in Verilog/Terminals/BUGS.md.
//!
//! Written 07-DEC-2026.
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module tdv_spec_keys_tb;

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  reg       code_valid = 1'b0;
  reg [7:0] code_data = 8'h00;
  reg       code_release = 1'b0;
  reg       code_extended = 1'b0;
  reg       ext_ctrl = 1'b1;

  wire       key_valid;
  wire [7:0] key_data;
  wire       out_valid;
  wire [7:0] out_data;

  always #12.5 clk = ~clk;  // 40 MHz

  ps2_decoder_tdv DEC (
      .clk          (clk),
      .rst_n        (rst_n),
      .code_valid   (code_valid),
      .code_data    (code_data),
      .code_release (code_release),
      .code_extended(code_extended),
      .layout_no    (1'b1),
      .ext_ctrl     (ext_ctrl),
      .ascii_valid  (key_valid),
      .ascii_data   (key_data),
      .shift_active (),
      .ctrl_active  (),
      .caps_active  (),
      .alt_active   (),
      .numlock_active()
  );

  //! A modelled UART: busy for 40 clocks after each byte (as tdv_keys_tb.v).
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

  task ev;
    input [9:0] e;
    begin
      @(negedge clk);
      code_data     = e[7:0];
      code_extended = e[8];
      code_release  = e[9];
      code_valid    = 1'b1;
      @(negedge clk);
      code_valid    = 1'b0;
      repeat (4) @(negedge clk);
    end
  endtask

  task drain;
    integer quiet, last;
    begin
      quiet = 0;
      last  = rx_count;
      while (quiet < 400) begin
        @(posedge clk);
        if (rx_count == last) quiet = quiet + 1;
        else begin
          quiet = 0;
          last  = rx_count;
        end
      end
    end
  endtask

  integer fd, r, i, n_ev, n_want, ext_i, ok;
  integer cases = 0, fails = 0;
  reg [8*16-1:0]  tag;
  reg [8*64-1:0]  id;
  reg [8*1024-1:0] line;
  reg [9:0] evs[0:31];
  reg [7:0] want[0:31];
  reg [9:0] e_tmp;
  reg [7:0] b_tmp;

  initial begin
    fd = $fopen("tdv_spec/tdv_spec_keys.vec", "r");
    if (fd == 0) begin
      $display("FAIL: cannot open tdv_spec/tdv_spec_keys.vec (run make tdv-spec-vectors)");
      $display("TB_RESULT: FAIL");
      $finish;
    end
    while (!$feof(fd)) begin
      r = $fscanf(fd, "%s", tag);
      if (r != 1) begin
        // end of file
      end else if (tag == "#") begin
        r = $fgets(line, fd);
      end else if (tag == "K") begin
        r = $fscanf(fd, "%s %d %d", id, ext_i, n_ev);
        for (i = 0; i < n_ev; i = i + 1) begin
          r = $fscanf(fd, "%h", e_tmp);
          evs[i] = e_tmp;
        end
        r = $fscanf(fd, "%d", n_want);
        for (i = 0; i < n_want; i = i + 1) begin
          r = $fscanf(fd, "%h", b_tmp);
          want[i] = b_tmp;
        end

        // A freshly booted terminal for every case.
        rst_n    = 1'b0;
        ext_ctrl = (ext_i != 0);
        repeat (4) @(negedge clk);
        rx_count = 0;
        rst_n    = 1'b1;
        repeat (4) @(negedge clk);

        for (i = 0; i < n_ev; i = i + 1) ev(evs[i]);
        drain;

        cases = cases + 1;
        ok = (rx_count == n_want);
        for (i = 0; ok && i < n_want; i = i + 1)
          if (rx_bytes[i] !== want[i]) ok = 0;
        if (!ok) begin
          fails = fails + 1;
          $write("FAIL %0s: want", id);
          for (i = 0; i < n_want; i = i + 1) $write(" %02h", want[i]);
          if (n_want == 0) $write(" (nothing)");
          $write(", got");
          for (i = 0; i < rx_count && i < 32; i = i + 1) $write(" %02h", rx_bytes[i]);
          if (rx_count == 0) $write(" (nothing)");
          $write("\n");
        end
      end else begin
        $display("FAIL: unknown line tag %0s in tdv_spec_keys.vec", tag);
        fails = fails + 1;
      end
    end
    $fclose(fd);

    $display("tdv_spec_keys: %0d cases, %0d pass, %0d fail", cases, cases - fails, fails);
    if (cases == 0) $display("FAIL: no cases read");
    if (fails == 0 && cases > 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule

`default_nettype wire
