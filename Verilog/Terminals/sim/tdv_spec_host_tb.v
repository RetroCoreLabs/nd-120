//============================================================================
//! Spec testbench, screen half: every case of the shared TDV 2200/9 S spec's
//! host-sequences.json (RetroTermWeb spec/tdv2200/) run through
//! terminal_ctrl_tdv + char_ram, and the screen compared with the spec.
//!
//! The cases come from tdv_spec/tdv_spec_host.vec, written by
//! tdv_spec_vectors.py from the JSON - no value in this file is typed in.
//! One line per case:
//!   H <id> <ext_ctrl> <n bytes> <byte>... <n cells> (<row> <col> <char> <attr>)...
//!     <cursor row> <cursor col> <cursor shown> <n sent> <byte>...
//!
//! Each case does what the spec's own README says: a fresh terminal (reset),
//! EM (19h) to erase the screen, a snapshot of every cell ("before"), the
//! case's bytes, then:
//!   - the cells that differ from "before" must be exactly the spec's cells,
//!     character AND attribute byte;
//!   - the cursor must be at the spec's row and column, shown or hidden as
//!     the spec says;
//!   - what the terminal sent back to the host (reply_*) must be the spec's
//!     bytes.
//!
//! The terminal is set up as the spec's machine was: Norwegian
//! (national = 1: the spec stores DB as 02/40, column 0 of the national
//! table), the TD720 graphics board fitted (GFX_BOARD = 1: the spec's US
//! cases hide the cursor and print nothing after US, which the 9 S does
//! only with 5953 = 'G'; the board's port is always ready here), and a
//! printer that takes nothing (prn_ready = 0): on the spec run the '*' after
//! CSI i never reached the screen, which is what the 9 S does while its
//! printer queue does not take the first byte (U32 99C4 waits with no time
//! limit). GUESS, NOT VALIDATED: that the spec machine had no printer that
//! took bytes - it is the reading that fits the case, not a measurement.
//!
//! A byte the terminal does not take within TAKE_WAIT clocks is not sent,
//! and nor is any byte after it (the terminal is waiting for something:
//! the printer above, or Ctrl + CLEAR after a privacy message). After the
//! last byte the bench waits WALK_WAIT clocks, so that the attribute walk
//! of Graphic Rendition Attr. (terminal_ctrl_tdv.v s_wk_row) has gone over
//! the whole screen at least twice.
//!
//! The same bench runs a second vector file: the cases measured on the 9 S
//! firmware for BUGS.md T1.13 (tdv_measured/tdv_measured_host.vec, written by
//! tdv_measured_vectors.py from tdv_measured/measured.json). The file is
//! chosen with +VEC=<file>. Those cases add one line form,
//!   P <id> <ext_ctrl> <n bytes> <byte>... <n bytes after> <byte>... <cells as H>
//! which sends the first bytes, gives one Ctrl + CLEAR (keyboard code FB,
//! privacy_clear) and then sends the bytes after it.
//!
//! Every case is checked. Each failure is printed by case id. There is no
//! tolerance count and no skip list: one failing case = TB_RESULT: FAIL.
//! Cases the core cannot do yet are listed by id in Verilog/Terminals/BUGS.md.
//!
//! Written 07-DEC-2026.
//============================================================================

`timescale 1ns / 1ps
`default_nettype none

module tdv_spec_host_tb;

  localparam integer COLS   = 80;
  localparam integer ROWS   = 25;
  localparam integer AWIDTH = 11;
  localparam integer CELLS  = COLS * ROWS;

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  reg        byte_valid = 1'b0;
  reg  [7:0] byte_data = 8'h00;
  wire       ready;
  reg        ext_ctrl = 1'b1;
  reg        privacy_clear = 1'b0;
  wire       ext_ctrl_now;
  wire       reply_valid, prn_valid, gfx_valid;
  wire [7:0] reply_data, prn_data, gfx_data;

  localparam integer TAKE_WAIT = 20000;
  localparam integer WALK_WAIT = 2 * 3 * CELLS + 1000;

  //! What the terminal sends back, every byte, in order.
  reg [7:0] got_tx[0:63];
  integer   n_got = 0;
  always @(posedge clk)
    if (reply_valid) begin
      if (n_got < 64) got_tx[n_got] = reply_data;
      n_got = n_got + 1;
    end

  wire              we;
  wire [AWIDTH-1:0] waddr;
  wire [      15:0] wdata;
  wire [AWIDTH-1:0] raddr2;
  wire [      15:0] rdata2;
  wire [      15:0] rdata;

  wire [7:0] top_row, cursor_col, cursor_row;
  wire       cursor_enable, bell, rev_screen, blink_on;
  wire [3:0] leds;

  always #12.5 clk = ~clk;  // 40 MHz

  terminal_ctrl_tdv #(
      .COLS     (COLS),
      .ROWS     (ROWS),
      .AWIDTH   (AWIDTH),
      .GFX_BOARD(1)
  ) DUT (
      .clk          (clk),
      .rst_n        (rst_n),
      .ce           (1'b1),
      .byte_valid   (byte_valid),
      .byte_data    (byte_data),
      .ready        (ready),
      .ext_ctrl     (ext_ctrl),
      .ext_ctrl_now (ext_ctrl_now),
      .national     (1'b1),
      .reply_valid  (reply_valid),
      .reply_data   (reply_data),
      .reply_ready  (1'b1),
      .prn_valid    (prn_valid),
      .prn_data     (prn_data),
      .prn_ready    (1'b0),
      .gfx_valid    (gfx_valid),
      .gfx_data     (gfx_data),
      .gfx_ready    (1'b1),
      .privacy_clear(privacy_clear),
      .ram_we       (we),
      .ram_waddr    (waddr),
      .ram_wdata    (wdata),
      .ram_raddr2   (raddr2),
      .ram_rdata2   (rdata2),
      .top_row      (top_row),
      .cursor_col   (cursor_col),
      .cursor_row   (cursor_row),
      .cursor_enable(cursor_enable),
      .rev_screen   (rev_screen),
      .blink_on     (blink_on),
      .frame_end    (1'b0),
      .bell         (bell),
      .leds         (leds)
  );

  char_ram #(
      .COLS  (COLS),
      .ROWS  (ROWS),
      .AWIDTH(AWIDTH)
  ) RAM (
      .clk   (clk),
      .we    (we),
      .waddr (waddr),
      .wdata (wdata),
      .raddr2(raddr2),
      .re2   (1'b1),
      .rdata2(rdata2),
      .raddr ({AWIDTH{1'b0}}),
      .rdata (rdata)
  );

  //! The cell a SCREEN row/column is stored in (the controller rolls the
  //! picture by moving top_row, terminal_ctrl_tdv.v stored_row/cell_addr).
  function integer phys;
    input integer row;
    input integer col;
    integer s;
    begin
      s = top_row + row;
      if (s >= ROWS) s = s - ROWS;
      phys = s * COLS + col;
    end
  endfunction

  //! Wait until the controller has been ready (idle, nothing in flight) for
  //! 64 clocks in a row, or TAKE_WAIT clocks have gone by.
  task settle;
    integer quiet, t;
    begin
      quiet = 0;
      t = 0;
      while (quiet < 64 && t < TAKE_WAIT) begin
        @(posedge clk);
        t = t + 1;
        if (ready && !byte_valid) quiet = quiet + 1;
        else quiet = 0;
      end
    end
  endtask

  //! Set when the terminal did not take a byte: the rest is not sent.
  reg stuck;

  task send;
    input [7:0] b;
    integer t;
    begin
      @(negedge clk);
      t = 0;
      while (!ready && t < TAKE_WAIT) begin @(negedge clk); t = t + 1; end
      if (!ready) begin
        stuck = 1'b1;
      end else begin
        byte_data  = b;
        byte_valid = 1'b1;
        @(negedge clk);
        byte_valid = 1'b0;
        settle;
      end
    end
  endtask

  integer fd, r, i, n_tx, n_after, n_cells, n_sent, ext_i, row, col, crow, ccol, cshow;
  reg [8*256-1:0]  vec_file;
  reg [7:0]  tx_after[0:255];
  integer cases = 0, fails = 0, shown_errs, case_bad;
  reg [8*16-1:0]   tag;
  reg [8*64-1:0]   id;
  reg [8*1024-1:0] line;
  reg [7:0]  tx[0:255];
  reg [7:0]  want_tx[0:63];
  reg [15:0] snap[0:CELLS-1];
  reg        exp_set[0:CELLS-1];
  reg [15:0] exp_val[0:CELLS-1];
  reg [7:0]  ch, at;
  reg [7:0]  b_tmp;
  reg [15:0] now;

  initial begin
    if (!$value$plusargs("VEC=%s", vec_file)) vec_file = "tdv_spec/tdv_spec_host.vec";
    fd = $fopen(vec_file, "r");
    if (fd == 0) begin
      $display("FAIL: cannot open %0s (run make tdv-spec-vectors or make tdv-measured-vectors)", vec_file);
      $display("TB_RESULT: FAIL");
      $finish;
    end
    while (!$feof(fd)) begin
      r = $fscanf(fd, "%s", tag);
      if (r != 1) begin
        // end of file
      end else if (tag == "#") begin
        r = $fgets(line, fd);
      end else if (tag == "H" || tag == "P") begin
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
        for (i = 0; i < CELLS; i = i + 1) exp_set[i] = 1'b0;
        r = $fscanf(fd, "%d", n_cells);
        for (i = 0; i < n_cells; i = i + 1) begin
          r = $fscanf(fd, "%d %d %h %h", row, col, ch, at);
          exp_set[row*COLS+col] = 1'b1;
          exp_val[row*COLS+col] = {at, ch};
        end
        r = $fscanf(fd, "%d %d %d %d", crow, ccol, cshow, n_sent);
        for (i = 0; i < n_sent; i = i + 1) begin
          r = $fscanf(fd, "%h", b_tmp);
          if (i < 64) want_tx[i] = b_tmp;
        end

        // A freshly booted terminal, then EM, as the spec does.
        rst_n    = 1'b0;
        ext_ctrl = (ext_i != 0);
        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        settle;
        stuck = 1'b0;
        send(8'h19);
        repeat (WALK_WAIT) @(posedge clk);
        for (i = 0; i < CELLS; i = i + 1) snap[i] = RAM.s_cells[phys(i / COLS, i % COLS)];
        n_got = 0;

        for (i = 0; i < n_tx; i = i + 1) if (!stuck) send(tx[i]);
        if (tag == "P") begin
          // Ctrl + CLEAR: one clock of privacy_clear, whatever the terminal
          // is doing; a terminal that was waiting for it takes bytes again.
          @(negedge clk);
          privacy_clear = 1'b1;
          @(negedge clk);
          privacy_clear = 1'b0;
          stuck = 1'b0;
          settle;
          for (i = 0; i < n_after; i = i + 1) if (!stuck) send(tx_after[i]);
        end
        repeat (WALK_WAIT) @(posedge clk);

        cases    = cases + 1;
        case_bad = 0;
        shown_errs = 0;
        for (i = 0; i < CELLS; i = i + 1) begin
          now = RAM.s_cells[phys(i / COLS, i % COLS)];
          if (exp_set[i] ? (now !== exp_val[i] || now === snap[i]) : (now !== snap[i])) begin
            if (shown_errs < 4) begin
              if (exp_set[i])
                $display("FAIL %0s: cell %0d,%0d want char %02h attr %02h, got char %02h attr %02h%0s",
                         id, i / COLS, i % COLS, exp_val[i][7:0], exp_val[i][15:8], now[7:0], now[15:8],
                         (now === snap[i]) ? " (unchanged)" : "");
              else
                $display("FAIL %0s: cell %0d,%0d should not change, got char %02h attr %02h (was %02h %02h)",
                         id, i / COLS, i % COLS, now[7:0], now[15:8], snap[i][7:0], snap[i][15:8]);
            end
            shown_errs = shown_errs + 1;
            case_bad   = 1;
          end
        end
        if (shown_errs > 4) $display("FAIL %0s: ... %0d wrong cells in all", id, shown_errs);
        if (cursor_row != crow || cursor_col != ccol) begin
          $display("FAIL %0s: cursor want %0d,%0d got %0d,%0d", id, crow, ccol, cursor_row, cursor_col);
          case_bad = 1;
        end
        if (cursor_enable !== (cshow != 0)) begin
          $display("FAIL %0s: cursor shown want %0d got %0d", id, cshow, cursor_enable);
          case_bad = 1;
        end
        if (n_got != n_sent) begin
          $display("FAIL %0s: want %0d bytes sent back to the host, got %0d", id, n_sent, n_got);
          case_bad = 1;
        end else begin
          for (i = 0; i < n_sent && i < 64; i = i + 1)
            if (got_tx[i] !== want_tx[i]) begin
              $display("FAIL %0s: sent byte %0d want %02h got %02h", id, i, want_tx[i], got_tx[i]);
              case_bad = 1;
            end
        end
        if (case_bad) fails = fails + 1;
      end else begin
        $display("FAIL: unknown line tag %0s in %0s", tag, vec_file);
        fails = fails + 1;
      end
    end
    $fclose(fd);

    $display("tdv_spec_host: %0d cases, %0d pass, %0d fail", cases, cases - fails, fails);
    if (cases == 0) $display("FAIL: no cases read");
    if (fails == 0 && cases > 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule

`default_nettype wire
