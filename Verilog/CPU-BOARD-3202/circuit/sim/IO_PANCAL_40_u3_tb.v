/**************************************************************************
** ND120 CPU - unit test                                                 **
** IO_PANCAL_40 with ND120_PANEL_U3: the whole panel processor model     **
** (PANCAL_68705_U3) and the clock chip (MM58274) on sheet 40, as the    **
** CPU and the A plug see them.                                          **
**                                                                       **
** The DGA side is the one of IO_PANCAL_40_clock_tb.v: the real          **
** FIFO_8BIT (DEPTH 13), the A282 VAL/RIWR handshake, TRR PANC / TRA     **
** PANS, single LDPANC bytes for the display commands.                   **
**                                                                       **
** Checks:                                                               **
**  1. reset: PANS = PRES 1, FUL_n 1, READ 0, VAL 1 (PB5 = 1 at reset)   **
**  2. the CPU sets the clock (PFUNC 4..7, four bytes) and reads it      **
**     back through the MM58274: same half-day, seconds a little later   **
**     (seconds kept a multiple of 60: the ROM writes the units of the   **
**     seconds wrongly, 0x0AA8, and a 0 is right either way)             **
**  3. a label command (0x0E 'B' 'A' 'D' 'C') sends one frame on the A   **
**     plug: 64 DISP5 clocks on DP~5 (inverted by the 7406), channel 1   **
**     on DP~4 = the ROM's character table bytes of "ABCD"               **
**     (83 d5 3b 1d a8 54 3a 1d, from MC68705U3_35C.BIN at 0x0D22),      **
**     DP~1 never pulled low by the frame                                **
**  4. the active levels (0x0A 02 80) come out on PANEL_ACTLV as 8002    **
**  5. STAT3: never high in the plain build; with ND120_PANEL_U3_STAT3   **
**     (make test-pancal-u3-sheet-stat3) high for 32 sysclk, the first   **
**     pulse at the start of the main loop, then one per period while    **
**     the FIFO is empty (period .. period + 64: timer interrupts add),  **
**     never one while a command runs, and more than 10 of them          **
**                                                                       **
** Build (CPU-BOARD-3202/circuit/sim): make test-pancal-u3-sheet         **
** Self-checking: prints TB_RESULT: PASS / FAIL.                         **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/
`timescale 1ns / 1ps

module IO_PANCAL_40_u3_tb;

  reg sysclk = 0;
  always #5 sysclk = ~sysclk;

  reg [1:0] r_div = 0;
  reg       clk    = 0;
  reg       clk_en = 0;
  always @(posedge sysclk) begin
    r_div  <= r_div + 2'd1;
    clk    <= (r_div == 2'd3) ? 1'b1 : (r_div == 2'd1) ? 1'b0 : clk;
    clk_en <= (r_div == 2'd2);
  end

  reg        clear_n = 0;
  reg        epans_n = 1;
  reg        mapans  = 0;
  reg        ldpanc  = 0;
  reg  [7:0] idb_lo  = 0;

  wire [15:0] idb;
  wire [4:0]  dp_n;
  wire        rmm_n;
  wire [1:0]  stat_4_3;
  wire [15:0] actlv;

  // ---------------- DGA FIFO + XA gating + flags (as IO_PANCAL_40_clock_tb) ----
  wire [7:0] ad;
  wire       fifo_full, fifo_empty;
`ifdef FPGA_FF_MODE
  wire fifo_clk = sysclk;
  wire fifo_wr  = ldpanc & clk_en;
  wire fifo_rd  = ~rmm_n & clk_en;
`else
  wire fifo_clk = clk;
  wire fifo_wr  = ldpanc;
  wire fifo_rd  = ~rmm_n;
`endif
  FIFO_8BIT #(.DEPTH(13)) fifo (
      .clk(fifo_clk), .rst(~clear_n), .wr_en(fifo_wr), .rd_en(fifo_rd),
      .data_in(idb_lo), .data_out(ad), .full(fifo_full), .empty(fifo_empty));
  wire [7:0] pa    = rmm_n ? 8'b0 : ad;
  wire       emp_n = ~fifo_empty;
  wire       ful_n = ~fifo_full;

  // ---------------- DGA IDBS A282 handshake (VAL / RIWR) -----------------
  wire stat4 = stat_4_3[1];
  reg  val  = 0;
  reg  riwr = 0;
  always @(posedge clk) begin
    val  <= ~riwr & stat4;
    riwr <= (stat4 & riwr) | (val & stat4 & mapans);
  end

  IO_PANCAL_40 dut (
      .sysclk (sysclk), .CLK(clk), .CLK_EN(clk_en), .CLEAR_n(clear_n),
      .EMP_n  (emp_n), .EPANS(epans_n), .FUL_n(ful_n),
      .IONI   (1'b1), .LEV0(1'b0), .LHIT(1'b1), .PANOSC(1'b0),
      .PA_7_0 (pa), .PCR_1_0(2'b10), .PONI(1'b1), .VAL(val),
      .IDB_15_0_OUT(idb), .DP_5_1_n(dp_n), .RMM_n(rmm_n), .STAT_4_3(stat_4_3),
      .PANEL_ACTLV(actlv));

  // ---------------- the A plug: frames on DP~5..1 ------------------------
  // DISP = ~DP~ (7406); a frame word is taken at each rising edge of DISP5.
  wire [4:0] disp = ~dp_n;
  reg        disp5_d = 0;
  reg [7:0]  words [0:63];
  integer    word_count = 0;
  integer    frames = 0;
  reg        dp1_low_in_frame = 0;
  always @(posedge sysclk) begin
    disp5_d <= disp[4];
    if (disp[4] && !disp5_d && clear_n) begin
      words[word_count] = {disp, 3'b000};
      if (disp[0]) dp1_low_in_frame = 1;
      word_count = word_count + 1;
      if (word_count == 64) begin
        word_count = 0;
        frames = frames + 1;
      end
    end
  end

  // ---------------- STAT3 (PB4) watch ------------------------------------
  // The period the sheet computes: PANEL_TICK_CYCLES / 1000 * 5129 / 1000.
  localparam integer STAT3_PERIOD = (`ND120_PANEL_CLOCK_TICK_CYCLES / 1000) * 5129 / 1000;
  wire    stat3 = stat_4_3[0];
  reg     stat3_d = 0;
  reg [5:0] state_d = 0;
  integer t = 0, rise_t = -1, high_n = 0, stat3_pulses = 0, stat3_bad = 0;
  integer max_gap = 0, gaps = 0;
  always @(posedge sysclk) begin
    t = t + 1;
    stat3_d <= stat3;
    state_d <= dut.CHIP_35C.r_state;
    if (stat3) high_n = high_n + 1;
    if (!fifo_empty) rise_t = -1;   // a command: the loop starts again, the next pulse comes at once
    if (stat3 && !stat3_d) begin
      stat3_pulses = stat3_pulses + 1;
      if (state_d != 6'd3) begin
        stat3_bad = stat3_bad + 1;
        $display("FAIL STAT3 rose while the panel processor was not idle (state %0d) at %0d", state_d, t);
      end
      if (!fifo_empty) begin
        stat3_bad = stat3_bad + 1;
        $display("FAIL STAT3 rose with a byte in the FIFO at %0d", t);
      end
      // a pulse that follows the last one inside the idle loop must be one period on
      if (rise_t >= 0 && (t - rise_t) < STAT3_PERIOD) begin
        stat3_bad = stat3_bad + 1;
        $display("FAIL STAT3 pulses %0d sysclk apart, less than the period %0d", t - rise_t, STAT3_PERIOD);
      end
      if (rise_t >= 0) begin
        gaps = gaps + 1;
        if (t - rise_t > max_gap) max_gap = t - rise_t;
      end
      rise_t = t;
    end
    if (!stat3 && stat3_d) begin
      if (high_n != 32) begin
        stat3_bad = stat3_bad + 1;
        $display("FAIL STAT3 high for %0d sysclk, expected 32", high_n);
      end
      high_n = 0;
    end
  end

  // ---------------- helpers ---------------------------------------------
  integer errors = 0;
  integer checks = 0;

  task check(input [15:0] got, input [15:0] want, input [255:0] label);
    begin
      checks = checks + 1;
      if (got !== want) begin
        errors = errors + 1;
        $display("FAIL %0s: got %04h (o%06o) expected %04h (o%06o)", label, got, got, want, want);
      end
    end
  endtask

  task ldpanc_byte(input [7:0] b);
    begin
      @(negedge clk);
      idb_lo = b;
      ldpanc = 1;
      @(negedge clk);
      ldpanc = 0;
    end
  endtask

  task trr_panc(input [15:0] a);
    begin
      ldpanc_byte(a[15:8]);
      ldpanc_byte(a[7:0]);
    end
  endtask

  reg [15:0] pans;
  task tra_pans;
    begin
      @(negedge clk);
      epans_n = 0;
      mapans  = 1;
      @(posedge clk);
      #1 pans = idb;
      @(negedge clk);
      epans_n = 1;
      mapans  = 0;
    end
  endtask

  task wait_val(input integer limit_cycles);
    integer n;
    begin
      n = 0;
      while (!val && n < limit_cycles) begin
        @(posedge sysclk);
        n = n + 1;
      end
      checks = checks + 1;
      if (!val) begin
        errors = errors + 1;
        $display("FAIL wait_val: no answer within %0d sysclk", limit_cycles);
      end
    end
  endtask

  task wait_quiet(input integer limit_cycles);
    integer n;
    begin
      n = 0;
      while (!(fifo_empty && dut.CHIP_35C.IDLE === 1'b1) && n < limit_cycles) begin
        @(posedge sysclk);
        n = n + 1;
      end
      repeat (4) @(posedge sysclk);
      checks = checks + 1;
      if (n >= limit_cycles) begin
        errors = errors + 1;
        $display("FAIL wait_quiet: the panel processor is still busy after %0d sysclk", limit_cycles);
      end
    end
  endtask

  function [15:0] panc_wr(input [2:0] pfunc, input [7:0] wpan);
    panc_wr = {5'b00000, pfunc, wpan};
  endfunction
  function [15:0] panc_rd(input [2:0] pfunc);
    panc_rd = {2'b00, 1'b1, 2'b00, pfunc, 8'h00};
  endfunction

  task write_pfunc(input [2:0] pfunc, input [7:0] b);
    begin
      trr_panc(panc_wr(pfunc, b));
      wait_val(400000);
      tra_pans;
      check(pans[7:0],  b,     "write echo byte");
      check(pans[10:8], pfunc, "write STAT2:0 = PFUNC");
      check(pans[13],   1'b0,  "write READ=0");
      check(pans[12],   1'b1,  "write VAL=1 (answered)");
      wait_quiet(400000);
    end
  endtask

  task read_pfunc(input [2:0] pfunc, output [7:0] b);
    begin
      trr_panc(panc_rd(pfunc));
      wait_val(400000);
      tra_pans;
      check(pans[10:8], pfunc, "read STAT2:0 = PFUNC");
      check(pans[13],   1'b1,  "read READ=1");
      check(pans[12],   1'b1,  "read VAL=1");
      b = pans[7:0];
      wait_quiet(400000);
    end
  endtask

  reg [7:0]  b0, b1, b2, b3;
  reg [15:0] rd_hd, rd_sec;
  integer    i, k, frames_before;
  reg [7:0]  ch1 [0:7];
  reg [63:0] want_ch1;

  localparam [15:0] SET_HD  = 16'd12345;    // half-days after 1979-01-01: a day in 1995
  localparam [15:0] SET_SEC = 16'd7200;     // 02:00:00 in the half-day

  initial begin
    repeat (20) @(posedge sysclk);
    clear_n = 1;
    wait_quiet(400000);

    // 1. reset
    tra_pans;
    check(pans[15], 1'b1, "reset PRES");
    check(pans[14], 1'b1, "reset FUL_n");
    check(pans[13], 1'b0, "reset READ");
    check(pans[12], 1'b1, "reset VAL (PB5 = 1)");

    // 2. set the clock, read it back through the clock chip
    write_pfunc(3'd4, SET_SEC[7:0]);
    write_pfunc(3'd5, SET_SEC[15:8]);
    write_pfunc(3'd6, SET_HD[7:0]);
    write_pfunc(3'd7, SET_HD[15:8]);
    read_pfunc(3'd4, b0);
    read_pfunc(3'd5, b1);
    read_pfunc(3'd6, b2);
    read_pfunc(3'd7, b3);
    rd_sec = {b1, b0};
    rd_hd  = {b3, b2};
    check(rd_hd, SET_HD, "half-days read back");
    checks = checks + 1;
    if (rd_sec < SET_SEC || rd_sec > SET_SEC + 16'd2) begin
      errors = errors + 1;
      $display("FAIL seconds read back: %0d, expected %0d .. %0d", rd_sec, SET_SEC, SET_SEC + 2);
    end

    // 3. a label: one frame on the A plug, channel 1 = "ABCD"
    frames_before = frames;
    dp1_low_in_frame = 0;
    ldpanc_byte(8'h0E);
    ldpanc_byte("B"); ldpanc_byte("A"); ldpanc_byte("D"); ldpanc_byte("C");
    wait_quiet(400000);
    check(frames - frames_before, 1, "one frame for the label command");
    for (k = 0; k < 8; k = k + 1) begin
      ch1[k] = 8'h00;
      for (i = 0; i < 8; i = i + 1) ch1[k][i] = words[8 * (7 - k) + i][6];   // DP~4 = PC6
    end
    want_ch1 = 64'h83_d5_3b_1d_a8_54_3a_1d;
    for (k = 0; k < 8; k = k + 1)
      check({8'h00, ch1[k]}, {8'h00, want_ch1[63 - 8*k -: 8]}, "channel 1 byte of ABCD");
    check(dp1_low_in_frame, 1'b0, "DP~1 (DISP1, PC3) stays 0 in the frame");

    // 4. active levels
    ldpanc_byte(8'h0A); ldpanc_byte(8'h02); ldpanc_byte(8'h80);
    wait_quiet(400000);
    check(actlv, 16'h8002, "PANEL_ACTLV after 0x0A 02 80");

    // 5. STAT3, after a stretch of idle time
    rise_t = -1;
    repeat (20 * STAT3_PERIOD) @(posedge sysclk);
    // ... then 12 more periods of idle, every gap between two pulses measured
    gaps = 0; max_gap = 0;
    repeat (12 * STAT3_PERIOD) @(posedge sysclk);
`ifdef ND120_PANEL_U3_STAT3
    checks = checks + 1;
    if (gaps < 10 || max_gap > STAT3_PERIOD + 64) begin
      errors = errors + 1;
      $display("FAIL STAT3 in 12 idle periods: %0d gaps, the longest %0d sysclk (period %0d, at most +64)",
               gaps, max_gap, STAT3_PERIOD);
    end
    $display("STAT3: %0d gaps in 12 idle periods, the longest %0d sysclk", gaps, max_gap);
`endif
    checks = checks + 1;
    errors = errors + stat3_bad;
`ifdef ND120_PANEL_U3_STAT3
    checks = checks + 1;
    if (stat3_pulses <= 10) begin
      errors = errors + 1;
      $display("FAIL only %0d STAT3 pulses with ND120_PANEL_U3_STAT3", stat3_pulses);
    end
    $display("STAT3: %0d pulses, period %0d sysclk", stat3_pulses, STAT3_PERIOD);
`else
    check(stat3_pulses, 0, "STAT3 never high without ND120_PANEL_U3_STAT3");
`endif

    $display("IO_PANCAL_40 with PANCAL_68705_U3: %0d checks, %0d errors", checks, errors);
    if (errors == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule
