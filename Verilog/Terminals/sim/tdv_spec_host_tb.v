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
//!   - what the terminal sent back to the host must be the spec's bytes.
//!     terminal_ctrl_tdv has no path back to the host at all, so the core
//!     always "sent nothing"; a case that expects a reply fails.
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
      .COLS  (COLS),
      .ROWS  (ROWS),
      .AWIDTH(AWIDTH)
  ) DUT (
      .clk          (clk),
      .rst_n        (rst_n),
      .byte_valid   (byte_valid),
      .byte_data    (byte_data),
      .ready        (ready),
      .ext_ctrl     (ext_ctrl),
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
  //! 64 clocks in a row.
  task settle;
    integer quiet;
    begin
      quiet = 0;
      while (quiet < 64) begin
        @(posedge clk);
        if (ready && !byte_valid) quiet = quiet + 1;
        else quiet = 0;
      end
    end
  endtask

  task send;
    input [7:0] b;
    begin
      @(negedge clk);
      while (!ready) @(negedge clk);
      byte_data  = b;
      byte_valid = 1'b1;
      @(negedge clk);
      byte_valid = 1'b0;
      settle;
    end
  endtask

  integer fd, r, i, n_tx, n_cells, n_sent, ext_i, row, col, crow, ccol, cshow;
  integer cases = 0, fails = 0, shown_errs, case_bad;
  reg [8*16-1:0]   tag;
  reg [8*64-1:0]   id;
  reg [8*1024-1:0] line;
  reg [7:0]  tx[0:255];
  reg [15:0] snap[0:CELLS-1];
  reg        exp_set[0:CELLS-1];
  reg [15:0] exp_val[0:CELLS-1];
  reg [7:0]  ch, at;
  reg [7:0]  b_tmp;
  reg [15:0] now;

  initial begin
    fd = $fopen("tdv_spec/tdv_spec_host.vec", "r");
    if (fd == 0) begin
      $display("FAIL: cannot open tdv_spec/tdv_spec_host.vec (run make tdv-spec-vectors)");
      $display("TB_RESULT: FAIL");
      $finish;
    end
    while (!$feof(fd)) begin
      r = $fscanf(fd, "%s", tag);
      if (r != 1) begin
        // end of file
      end else if (tag == "#") begin
        r = $fgets(line, fd);
      end else if (tag == "H") begin
        r = $fscanf(fd, "%s %d %d", id, ext_i, n_tx);
        for (i = 0; i < n_tx; i = i + 1) begin
          r = $fscanf(fd, "%h", b_tmp);
          tx[i] = b_tmp;
        end
        for (i = 0; i < CELLS; i = i + 1) exp_set[i] = 1'b0;
        r = $fscanf(fd, "%d", n_cells);
        for (i = 0; i < n_cells; i = i + 1) begin
          r = $fscanf(fd, "%d %d %h %h", row, col, ch, at);
          exp_set[row*COLS+col] = 1'b1;
          exp_val[row*COLS+col] = {at, ch};
        end
        r = $fscanf(fd, "%d %d %d %d", crow, ccol, cshow, n_sent);
        for (i = 0; i < n_sent; i = i + 1) r = $fscanf(fd, "%h", b_tmp);

        // A freshly booted terminal, then EM, as the spec does.
        rst_n    = 1'b0;
        ext_ctrl = (ext_i != 0);
        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        settle;
        send(8'h19);
        for (i = 0; i < CELLS; i = i + 1) snap[i] = RAM.s_cells[phys(i / COLS, i % COLS)];

        for (i = 0; i < n_tx; i = i + 1) send(tx[i]);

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
        if (n_sent != 0) begin
          $display("FAIL %0s: want %0d bytes sent back to the host, the core has no reply path", id, n_sent);
          case_bad = 1;
        end
        if (case_bad) fails = fails + 1;
      end else begin
        $display("FAIL: unknown line tag %0s in tdv_spec_host.vec", tag);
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
