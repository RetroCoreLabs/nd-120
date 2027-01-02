//============================================================================
//! Test bench for terminal_top's char_half_rate input: the character side of
//! the terminal stepping on every second pixel clock must give the same
//! terminal as stepping on every clock.
//!
//! Two whole terminals (terminal_top, TDV 2200 build) on the same clock get
//! the same bytes: A with char_half_rate low, B with it high. The bytes are
//! the host bytes of every case in a vector file of the TDV spec bench
//! (tdv_spec/tdv_spec_host.vec by default, +VEC=<file> for another); what the
//! spec expects is not looked at here - tdv_spec_host_tb does that. For each
//! case both terminals are reset, get EM (19h) and the case's bytes (for a P
//! case also one clock of privacy_clear and the bytes after it), and then:
//!
//!   - every cell of the character memory, the row at the top, the cursor
//!     (place and shown or hidden), reverse screen, the lamps and Extended
//!     Control Mode must be the same in A and B;
//!   - the bytes each terminal sent back to the host must be the same bytes
//!     in the same order, and so must the bytes sent to the printer. Both are
//!     taken by a taker that works on EVERY clock and is ready on some clocks
//!     and not on others, so a byte taken twice or lost shows;
//!   - the bell must have sounded the same number of times (one clock each).
//!
//! privacy_clear comes one clock later on every second case, so that it
//! falls on both kinds of clock.
//!
//! Prints "TB_RESULT: PASS" or "TB_RESULT: FAIL (n of m cases)".
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

//! One terminal with its senders and takers.
module half_rate_unit #(
    parameter HALF = 0
) (
    input wire clk
);
  localparam integer TAKE_WAIT = 40000;

  reg        rst_n = 1'b0;
  reg        byte_valid = 1'b0;
  reg  [7:0] byte_data = 8'h00;
  wire       byte_ready;
  reg        ext_ctrl = 1'b0;
  reg        privacy_clear = 1'b0;
  wire       ext_ctrl_now;
  wire       reply_valid, prn_valid, bell;
  wire [7:0] reply_data, prn_data;
  wire [3:0] leds;

  //! The takers: ready on the clocks a small shift register says.
  reg [15:0] lfsr = 16'hACE1;
  always @(posedge clk) lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
  wire reply_ready = lfsr[0];
  wire prn_ready   = lfsr[5] & lfsr[9];

  reg [7:0] got_reply[0:255];
  reg [7:0] got_prn[0:1023];
  integer   n_reply = 0, n_prn = 0, n_bell = 0;
  always @(posedge clk) begin
    if (reply_valid && reply_ready) begin
      if (n_reply < 256) got_reply[n_reply] = reply_data;
      n_reply = n_reply + 1;
    end
    if (prn_valid && prn_ready) begin
      if (n_prn < 1024) got_prn[n_prn] = prn_data;
      n_prn = n_prn + 1;
    end
    if (bell) n_bell = n_bell + 1;
  end

  terminal_top #(
      .FONT_FILE("../font/font8x16.hex")
  ) T (
      .byte_clk(clk), .byte_rst_n(rst_n),
      .byte_valid(byte_valid), .byte_data(byte_data), .byte_ready(byte_ready),
      .national(1'b1),
      .ext_ctrl(ext_ctrl),
      .ext_ctrl_now(ext_ctrl_now),
      .reply_valid(reply_valid), .reply_data(reply_data), .reply_ready(reply_ready),
      .prn_valid(prn_valid), .prn_data(prn_data), .prn_ready(prn_ready),
      .privacy_clear(privacy_clear),
      .mode(1'b0),
      .char_half_rate(HALF != 0),
      .pix_clk(clk), .pix_rst_n(rst_n),
      .pixel(), .colour(), .dim(), .panel_active(),
      .hsync(), .vsync(), .de(), .hblank(), .vblank(),
      .panel_enable(1'b0),
      .panel_pil(4'd0), .panel_actlv(16'd0), .panel_lev0(1'b0), .panel_hit(1'b0),
      .panel_ring(2'd0), .panel_paging_on(1'b0), .panel_interrupt_on(1'b0),
      .panel_running(1'b0), .panel_cpu_red(1'b0), .panel_cpu_green(1'b0),
      .panel_hdd_rd(1'b0), .panel_hdd_wr(1'b0), .panel_flp_rd(1'b0), .panel_flp_wr(1'b0),
      .panel_mips(16'd0),
      .bell(bell), .leds(leds), .dbg_saw_esc6()
  );

  //! Nothing on its way in and the controller idle, 200 clocks in a row.
  wire quiet_now = byte_ready && !byte_valid && T.s_ctrl_ready &&
                   (T.FIFO.s_wptr == T.FIFO.s_rptr) && !T.s_pix_byte_valid;
  task settle;
    integer quiet, t;
    begin
      quiet = 0;
      t = 0;
      while (quiet < 200 && t < TAKE_WAIT) begin
        @(posedge clk);
        t = t + 1;
        if (quiet_now) quiet = quiet + 1;
        else quiet = 0;
      end
    end
  endtask

  //! Set when the terminal did not take a byte: the rest is not sent.
  reg stuck = 1'b0;

  task send;
    input [7:0] b;
    integer t;
    begin
      @(negedge clk);
      t = 0;
      while (!byte_ready && t < TAKE_WAIT) begin @(negedge clk); t = t + 1; end
      if (!byte_ready) begin
        stuck = 1'b1;
      end else begin
        byte_data  = b;
        byte_valid = 1'b1;
        @(negedge clk);
        byte_valid = 1'b0;
      end
    end
  endtask

  //! One whole case. `late` moves privacy_clear one clock.
  task run_case;
    input         ext;
    input integer n_tx;
    input integer n_after;
    input         with_clear;
    input         late;
    integer i;
    begin
      rst_n    = 1'b0;
      ext_ctrl = ext;
      repeat (4) @(negedge clk);
      n_reply = 0; n_prn = 0; n_bell = 0;
      rst_n = 1'b1;
      settle;
      stuck = 1'b0;
      send(8'h19);
      for (i = 0; i < n_tx; i = i + 1) if (!stuck) send(terminal_half_rate_tb.tx[i]);
      if (with_clear) begin
        settle;
        @(negedge clk);
        if (late) @(negedge clk);
        privacy_clear = 1'b1;
        @(negedge clk);
        privacy_clear = 1'b0;
        stuck = 1'b0;
        settle;
        for (i = 0; i < n_after; i = i + 1) if (!stuck) send(terminal_half_rate_tb.tx_after[i]);
      end
      settle;
    end
  endtask
endmodule

module terminal_half_rate_tb;
  localparam integer COLS  = 80;
  localparam integer ROWS  = 25;
  localparam integer CELLS = COLS * ROWS;
  //! After the last byte: the attribute walk of the controller goes over the
  //! whole screen at least twice, also at half rate.
  localparam integer WALK_WAIT = 2 * (2 * 3 * CELLS + 1000);

  reg clk = 1'b0;
  always #12.5 clk = ~clk;

  reg [7:0] tx[0:255];
  reg [7:0] tx_after[0:255];

  half_rate_unit #(.HALF(0)) A (.clk(clk));
  half_rate_unit #(.HALF(1)) B (.clk(clk));

  integer fd, r, i, n_tx, n_after, ext_i;
  integer cases = 0, fails = 0, bad, shown, with_p = 0, with_reply = 0, with_prn = 0, with_bell = 0;
  reg [8*256-1:0]  vec_file;
  reg [8*64-1:0]   tag;
  reg [8*64-1:0]   id;
  reg [7:0]        b_tmp;

  initial begin
    if (!$value$plusargs("VEC=%s", vec_file)) vec_file = "tdv_spec/tdv_spec_host.vec";
    fd = $fopen(vec_file, "r");
    if (fd == 0) begin
      $display("FAIL: cannot open %0s", vec_file);
      $display("TB_RESULT: FAIL");
      $finish;
    end
    while (!$feof(fd)) begin
      // Only the start of each line is read; the rest (what the spec expects)
      // is passed over word by word until the next line's tag.
      r = $fscanf(fd, "%s", tag);
      if (r == 1 && (tag == "H" || tag == "P")) begin
        r = $fscanf(fd, "%s %d %d", id, ext_i, n_tx);
        for (i = 0; i < n_tx; i = i + 1) begin
          r = $fscanf(fd, "%h", b_tmp);
          tx[i] = b_tmp;
        end
        n_after = 0;
        if (tag == "P") begin
          r = $fscanf(fd, "%d", n_after);
          for (i = 0; i < n_after; i = i + 1) begin
            r = $fscanf(fd, "%h", b_tmp);
            tx_after[i] = b_tmp;
          end
        end

        fork
          A.run_case(ext_i != 0, n_tx, n_after, tag == "P", cases[0]);
          B.run_case(ext_i != 0, n_tx, n_after, tag == "P", cases[0]);
        join
        repeat (WALK_WAIT) @(posedge clk);

        cases = cases + 1;
        bad   = 0;
        shown = 0;
        for (i = 0; i < CELLS; i = i + 1)
          if (A.T.CHARRAM.s_cells[i] !== B.T.CHARRAM.s_cells[i]) begin
            if (shown < 4)
              $display("FAIL %0s: cell %0d is %04h at full rate, %04h at half rate",
                       id, i, A.T.CHARRAM.s_cells[i], B.T.CHARRAM.s_cells[i]);
            shown = shown + 1;
            bad   = 1;
          end
        if (shown > 4) $display("FAIL %0s: ... %0d cells differ in all", id, shown);
        if (A.T.s_top_row !== B.T.s_top_row || A.T.s_cursor_row !== B.T.s_cursor_row ||
            A.T.s_cursor_col !== B.T.s_cursor_col || A.T.s_cursor_enable !== B.T.s_cursor_enable ||
            A.T.s_rev_screen !== B.T.s_rev_screen) begin
          $display("FAIL %0s: top row / cursor / reverse screen differ: %0d %0d,%0d %b %b against %0d %0d,%0d %b %b",
                   id, A.T.s_top_row, A.T.s_cursor_row, A.T.s_cursor_col, A.T.s_cursor_enable, A.T.s_rev_screen,
                   B.T.s_top_row, B.T.s_cursor_row, B.T.s_cursor_col, B.T.s_cursor_enable, B.T.s_rev_screen);
          bad = 1;
        end
        if (A.leds !== B.leds || A.ext_ctrl_now !== B.ext_ctrl_now) begin
          $display("FAIL %0s: lamps or Extended Control Mode differ", id);
          bad = 1;
        end
        if (A.stuck !== B.stuck) begin
          $display("FAIL %0s: one terminal took every byte and the other did not", id);
          bad = 1;
        end
        if (A.n_reply != B.n_reply) begin
          $display("FAIL %0s: %0d bytes sent back at full rate, %0d at half rate", id, A.n_reply, B.n_reply);
          bad = 1;
        end else
          for (i = 0; i < A.n_reply && i < 256; i = i + 1)
            if (A.got_reply[i] !== B.got_reply[i]) begin
              $display("FAIL %0s: byte %0d sent back is %02h at full rate, %02h at half rate",
                       id, i, A.got_reply[i], B.got_reply[i]);
              bad = 1;
            end
        if (A.n_prn != B.n_prn) begin
          $display("FAIL %0s: %0d printer bytes at full rate, %0d at half rate", id, A.n_prn, B.n_prn);
          bad = 1;
        end else
          for (i = 0; i < A.n_prn && i < 1024; i = i + 1)
            if (A.got_prn[i] !== B.got_prn[i]) begin
              $display("FAIL %0s: printer byte %0d is %02h at full rate, %02h at half rate",
                       id, i, A.got_prn[i], B.got_prn[i]);
              bad = 1;
            end
        if (A.n_bell != B.n_bell) begin
          $display("FAIL %0s: bell %0d clocks at full rate, %0d at half rate", id, A.n_bell, B.n_bell);
          bad = 1;
        end
        if (tag == "P")     with_p     = with_p + 1;
        if (A.n_reply != 0) with_reply = with_reply + 1;
        if (A.n_prn != 0)   with_prn   = with_prn + 1;
        if (A.n_bell != 0)  with_bell  = with_bell + 1;
        if (bad) fails = fails + 1;
      end
    end
    $fclose(fd);
    $display("%0d cases: %0d with privacy_clear, %0d with bytes sent back, %0d with printer bytes, %0d with the bell",
             cases, with_p, with_reply, with_prn, with_bell);
    if (cases == 0) begin
      $display("TB_RESULT: FAIL (no cases read)");
    end else if (fails == 0) $display("TB_RESULT: PASS (%0d cases, full rate and half rate agree)", cases);
    else $display("TB_RESULT: FAIL (%0d of %0d cases)", fails, cases);
    $finish;
  end
endmodule

`default_nettype wire
