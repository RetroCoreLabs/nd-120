// IO_DCD_38_refresh_tb.v - refresh clock and bus time-out in REAL time
//
// What this proves
// ----------------
// On the 3202D board the refresh clock RTOSC is the 39.3216 MHz crystal
// divided by 256 (153.6 kHz). The DGA halves it to RFCLK (76.8 kHz), raises
// a refresh request (REFRQ~) on every RFCLK rise, and uses the same RFCLK to
// detect a bus cycle that never ends: if the refresh request is still
// waiting at the next RFCLK rise, TOUT goes high when RFCLK falls
// (DECODE_DGA_POW.v, A630/A631/A636). So on the original board:
//
//   refresh period            = 256 * 2 / 39.3216 MHz = 13020.83 ns
//   time-out after a held bus = 1.5 .. 2.5 refresh periods
//                             = 19531.25 .. 32552.08 ns
//   TOUT high time            = half a refresh period = 6510.42 ns
//
// The FPGA boards run the board clock at other speeds (5 .. 40 MHz), so
// these times must come from BOARD_CLK_FREQ, not from a fixed /256.
// This testbench runs the whole sheet 38 (IO_DCD_38 + the DGA inside it)
// at one board clock per build and checks the times in nanoseconds.
//
// Build: iverilog -DBOARD_CLK_FREQ=<Hz> [-DFPGA_FF_MODE] ... ; the clock
// period of the testbench is derived from the same BOARD_CLK_FREQ.
// Make target: test-iodcd38-refresh (all clocks, both modes).
//
// Times are computed from the number of board-clock ticks between events,
// multiplied by the exact tick length 1e9 / BOARD_CLK_FREQ ns, so the
// rounding of the testbench clock to whole picoseconds does not matter.
//
// Tolerances (one board-clock tick is the divider's own jitter):
//   - every single refresh period : 13020.83 ns +- 1 tick
//   - average over NPER periods   : 13020.83 ns +- 1 tick / NPER
//   - time-out                    : inside 19531.25 .. 32552.08 ns +- 2 ticks
//     (1 tick divider jitter, plus up to 1 tick because the cycle start and
//     TOUT are seen on whole board-clock edges: in latch mode the divider
//     steps on the falling edge, so an RFCLK edge can fall half a tick before
//     the start the testbench counts from)
//   - TOUT high time              : 6510.42 ns +- 1 tick
//
// Verdict: "TB_RESULT: PASS" or FAIL lines.

`timescale 1ps / 1ps
`default_nettype none

module IO_DCD_38_refresh_tb;

`ifndef BOARD_CLK_FREQ
  initial begin
    $display("FAIL NO_BOARD_CLK_FREQ: build with -DBOARD_CLK_FREQ=<Hz>");
    $finish;
  end
  localparam real FREQ_HZ = 39321600.0;
`else
  localparam real FREQ_HZ = `BOARD_CLK_FREQ;
`endif

  // Original board numbers
  localparam real XTAL_HZ    = 39321600.0;
  localparam real REF_NS     = 512.0 * 1.0e9 / XTAL_HZ;   // 13020.83 ns
  localparam real TICK_NS    = 1.0e9 / FREQ_HZ;
  localparam integer HALF_PS = (1.0e12 / FREQ_HZ) / 2.0 + 0.5;
  localparam integer NPER    = 40;   // refresh periods averaged
  localparam integer NPHASE  = 9;    // held-cycle start phases tried

`ifdef FPGA_FF_MODE
  localparam [8*5:1] MODE = "FF   ";
`else
  localparam [8*5:1] MODE = "LATCH";
`endif

  reg        sysclk = 1'b0;
  reg        sys_rst_n = 1'b0;
  reg        CLK_EN, CLK_FALL_EN;
  reg        BDRY50_n, BRK_n, CLK, DAP_n, EORF_n, HIT, ICONTIN_n;
  reg        ILOAD_n, ISTOP_n, LCS_n, LSHADOW, OPCLCS, OSCCL_n, PONI;
  reg        POWSENSE_n, REF_n, RMM_n, SEL5MS_n, SWMCL_n, UCLK, XTAL1, XTAL2;
  reg [4:0]  CSCOMM_4_0, CSIDBS_4_0;
  reg [1:0]  CSMIS_1_0, OC_1_0, STAT_4_3;
  reg [7:0]  IDB_7_0_IN;

  wire [7:0] IDB_7_0_OUT, PA_7_0;
  wire CA10, CCLR_n, CEUART_n, CLEAR_n, DT_n, DVACC_n, ECREQ, ECSR_n, EDO_n;
  wire EIOR_n, EMPID_n, EMP_n, EPANS_n, ESTOF_n, FETCH, FMISS, FORM_n, FUL_n;
  wire IORQ_n, LHIT, MCL, MREQ_n, OSC, PANOSC, PAN_n, PA_n, POWFAIL_n, PPOSC;
  wire PS_n, REFRQ_n, RINR_n, RT_n, RUART_n, RWCS_n, SHORT_n, SIOC_n, SLOW_n;
  wire SSEMA_n, STOC_n, STP, TOUT, TRAALD_n, VAL, WCHIM_n, WRITE, EPAN_n;

  always #(HALF_PS) sysclk = ~sysclk;

  // board-clock tick counter: every time below is a tick count
  integer tick = 0;
  always @(posedge sysclk) tick <= tick + 1;

  IO_DCD_38 DUT (
      .sysclk(sysclk), .sys_rst_n(sys_rst_n),
      .CLK_EN(CLK_EN), .CLK_FALL_EN(CLK_FALL_EN),
      .BDRY50_n(BDRY50_n), .BRK_n(BRK_n), .CLK(CLK),
      .CSCOMM_4_0(CSCOMM_4_0), .CSIDBS_4_0(CSIDBS_4_0), .CSMIS_1_0(CSMIS_1_0),
      .DAP_n(DAP_n), .EORF_n(EORF_n), .HIT(HIT), .ICONTIN_n(ICONTIN_n),
      .ILOAD_n(ILOAD_n), .ISTOP_n(ISTOP_n), .LCS_n(LCS_n), .LSHADOW(LSHADOW),
      .OC_1_0(OC_1_0), .OPCLCS(OPCLCS), .OSCCL_n(OSCCL_n), .PONI(PONI),
      .POWSENSE_n(POWSENSE_n), .REF_n(REF_n), .RMM_n(RMM_n),
      .SEL5MS_n(SEL5MS_n), .STAT_4_3(STAT_4_3), .SWMCL_n(SWMCL_n),
      .UCLK(UCLK), .XTAL1(XTAL1), .XTAL2(XTAL2),
      .IDB_7_0_IN(IDB_7_0_IN), .IDB_7_0_OUT(IDB_7_0_OUT),
      .CA10(CA10), .CCLR_n(CCLR_n), .CEUART_n(CEUART_n), .CLEAR_n(CLEAR_n),
      .DT_n(DT_n), .DVACC_n(DVACC_n), .ECREQ(ECREQ), .ECSR_n(ECSR_n),
      .EDO_n(EDO_n), .EIOR_n(EIOR_n), .EMPID_n(EMPID_n), .EMP_n(EMP_n),
      .EPANS_n(EPANS_n), .ESTOF_n(ESTOF_n), .FETCH(FETCH), .FMISS(FMISS),
      .FORM_n(FORM_n), .FUL_n(FUL_n), .IORQ_n(IORQ_n), .LHIT(LHIT),
      .MCL(MCL), .MREQ_n(MREQ_n), .OSC(OSC), .PANOSC(PANOSC), .PAN_n(PAN_n),
      .PA_7_0(PA_7_0), .PA_n(PA_n), .POWFAIL_n(POWFAIL_n), .PPOSC(PPOSC),
      .PS_n(PS_n), .REFRQ_n(REFRQ_n), .RINR_n(RINR_n), .RT_n(RT_n),
      .RUART_n(RUART_n), .RWCS_n(RWCS_n), .SHORT_n(SHORT_n), .SIOC_n(SIOC_n),
      .SLOW_n(SLOW_n), .SSEMA_n(SSEMA_n), .STOC_n(STOC_n), .STP(STP),
      .TOUT(TOUT), .TRAALD_n(TRAALD_n), .VAL(VAL), .WCHIM_n(WCHIM_n),
      .WRITE(WRITE), .EPAN_n(EPAN_n)
  );

  integer errors = 0;
  integer checks = 0;

  // ---------------------------------------------------------------------
  // The refresh "board": while no bus cycle is held, answer every refresh
  // request with a short REF~ pulse 4 ticks later (the refresh cycle runs
  // and REF~ sets REFRQ~ back high, A630's async set). While a cycle is
  // held (hold=1) the bus is busy and no refresh can run.
  // ---------------------------------------------------------------------
  reg hold = 1'b0;
  always @(negedge REFRQ_n) begin
    if (!hold) begin
      repeat (4) @(posedge sysclk);
      #1 if (!hold) begin
        REF_n = 1'b0;
        repeat (2) @(posedge sysclk);
        #1 REF_n = 1'b1;
      end
    end
  end

  function real absr;
    input real x;
    begin
      absr = (x < 0.0) ? -x : x;
    end
  endfunction

  // ---- 1. refresh period ------------------------------------------------
  task check_refresh_period;
    integer k, t0, tp, tn, dt, dmin, dmax;
    real    avg_ns, min_ns, max_ns;
    begin
      @(negedge REFRQ_n); t0 = tick; tp = t0;
      dmin = 32'h7fffffff; dmax = 0;
      for (k = 0; k < NPER; k = k + 1) begin
        @(negedge REFRQ_n); tn = tick;
        dt = tn - tp; tp = tn;
        if (dt < dmin) dmin = dt;
        if (dt > dmax) dmax = dt;
      end
      avg_ns = (tp - t0) * TICK_NS / NPER;
      min_ns = dmin * TICK_NS;
      max_ns = dmax * TICK_NS;
      $display(" refresh period : average %0.2f ns (original %0.2f), single %0.2f .. %0.2f ns",
               avg_ns, REF_NS, min_ns, max_ns);
      checks = checks + 3;
      if (absr(avg_ns - REF_NS) > TICK_NS / NPER + 0.01) begin
        errors = errors + 1;
        $display("FAIL REFRESH_AVERAGE: %0.2f ns, want %0.2f +- %0.2f ns",
                 avg_ns, REF_NS, TICK_NS / NPER);
      end
      if (min_ns < REF_NS - TICK_NS - 0.01) begin
        errors = errors + 1;
        $display("FAIL REFRESH_SHORTEST: %0.2f ns, want >= %0.2f ns",
                 min_ns, REF_NS - TICK_NS);
      end
      if (max_ns > REF_NS + TICK_NS + 0.01) begin
        errors = errors + 1;
        $display("FAIL REFRESH_LONGEST: %0.2f ns, want <= %0.2f ns",
                 max_ns, REF_NS + TICK_NS);
      end
    end
  endtask

  // ---- 2. time-out after a held bus cycle --------------------------------
  // A bus cycle starts (BDRY50~ pulses low then stays high: the data-ready
  // never comes) and is held; no refresh can run. TOUT must rise inside the
  // 3202D window, and stay high for half a refresh period.
  real to_min_ns = 1.0e12, to_max_ns = 0.0;

  task check_timeout;
    input integer phase;          // start offset, in 1/NPHASE of a period
    integer t_start, t_rise, t_fall, wait_ticks;
    real    to_ns, hi_ns;
    begin
      // line up on a refresh request, then move to the wanted phase
      @(negedge REFRQ_n);
      repeat (8) @(posedge sysclk);   // let the refresh pulse finish
      wait_ticks = ((REF_NS / TICK_NS) * phase) / NPHASE;
      repeat (wait_ticks) @(posedge sysclk);
      #1;
      hold = 1'b1;
      BDRY50_n = 1'b0;                // cycle start: A631 async set
      @(posedge sysclk); #1;
      BDRY50_n = 1'b1;                // ... and the answer never comes
      t_start = tick;

      // TOUT must come before 3 refresh periods
      fork : wait_tout
        begin
          @(posedge TOUT);
          disable wait_tout;
        end
        begin
          repeat ((3.0 * REF_NS) / TICK_NS) @(posedge sysclk);
          disable wait_tout;
        end
      join
      t_rise = tick;
      if (TOUT !== 1'b1) begin
        errors = errors + 1;
        $display("FAIL TIMEOUT_NEVER: phase %0d/%0d, no TOUT after 3 refresh periods",
                 phase, NPHASE);
        t_fall = t_rise;
      end else begin
        @(negedge TOUT);
        t_fall = tick;
      end

      to_ns = (t_rise - t_start) * TICK_NS;
      hi_ns = (t_fall - t_rise) * TICK_NS;
      if (to_ns < to_min_ns) to_min_ns = to_ns;
      if (to_ns > to_max_ns) to_max_ns = to_ns;
      $display(" phase %0d/%0d     : time-out %0.2f ns, TOUT high %0.2f ns",
               phase, NPHASE, to_ns, hi_ns);
      checks = checks + 2;
      if (to_ns < 1.5 * REF_NS - 2.0 * TICK_NS - 0.01 ||
          to_ns > 2.5 * REF_NS + 2.0 * TICK_NS + 0.01) begin
        errors = errors + 1;
        $display("FAIL TIMEOUT_WINDOW: %0.2f ns, want %0.2f .. %0.2f ns (+- 2 ticks)",
                 to_ns, 1.5 * REF_NS, 2.5 * REF_NS);
      end
      if (absr(hi_ns - 0.5 * REF_NS) > TICK_NS + 0.01) begin
        errors = errors + 1;
        $display("FAIL TOUT_LENGTH: %0.2f ns, want %0.2f +- %0.2f ns",
                 hi_ns, 0.5 * REF_NS, TICK_NS);
      end

      // end the cycle (the board answers TOUT with BERROR and finishes it)
      BDRY50_n = 1'b0;
      @(posedge sysclk); #1;
      BDRY50_n = 1'b1;
      hold = 1'b0;
      REF_n = 1'b0;                   // the waiting refresh runs now
      repeat (2) @(posedge sysclk); #1;
      REF_n = 1'b1;
    end
  endtask

  integer p;
  initial begin
    $display("=====================================================");
    $display(" IO_DCD_38 refresh + bus time-out in real time");
    $display(" mode %0s, BOARD_CLK_FREQ %0.0f Hz, tick %0.3f ns", MODE, FREQ_HZ, TICK_NS);
    $display("=====================================================");

    CLK = 1'b0; CLK_EN = 1'b0; CLK_FALL_EN = 1'b0;
    UCLK = 1'b0; XTAL1 = 1'b0; XTAL2 = 1'b0;
    OC_1_0 = 2'b11; OSCCL_n = 1'b1;
    CSCOMM_4_0 = 5'h1f; CSIDBS_4_0 = 5'h1f; CSMIS_1_0 = 2'b11; STAT_4_3 = 2'b11;
    BRK_n = 1'b1; DAP_n = 1'b1; EORF_n = 1'b1; HIT = 1'b1; ICONTIN_n = 1'b1;
    ILOAD_n = 1'b1; ISTOP_n = 1'b1; LCS_n = 1'b1; LSHADOW = 1'b1; OPCLCS = 1'b1;
    PONI = 1'b1; POWSENSE_n = 1'b1; RMM_n = 1'b1; SEL5MS_n = 1'b1; SWMCL_n = 1'b1;
    IDB_7_0_IN = 8'hff;
    BDRY50_n = 1'b1; REF_n = 1'b1;

    repeat (4) @(posedge sysclk);
    sys_rst_n = 1'b1;
    // One refresh cycle at start: in FF mode A630 powers up with REFRQ~ = 0
    // (a request already waiting), so the responder above would never see a
    // falling edge. The REF~ pulse serves that first request.
    repeat (40) @(posedge sysclk); #1;
    REF_n = 1'b0;
    repeat (2) @(posedge sysclk); #1;
    REF_n = 1'b1;
    // let the power-on clear and CLOSC release, then a few refresh periods
    repeat ((3.0 * REF_NS) / TICK_NS + 100) @(posedge sysclk);

    check_refresh_period;
    for (p = 0; p < NPHASE; p = p + 1)
      check_timeout(p);
    $display(" time-out seen  : %0.2f .. %0.2f ns (3202D window %0.2f .. %0.2f ns)",
             to_min_ns, to_max_ns, 1.5 * REF_NS, 2.5 * REF_NS);
    // after all the held cycles, refresh must still run at the right rate
    check_refresh_period;

    $display("-----------------------------------------------------");
    $display(" %0d checks, %0d errors (mode %0s, %0.0f Hz)", checks, errors, MODE, FREQ_HZ);
    if (errors == 0) $display("TB_RESULT: PASS");
    else             $display("TB_RESULT: FAIL");
    $finish;
  end

  // whole-run watchdog: 20 times the expected run length, so a divider that
  // is too slow (the old fixed /256 at 5 MHz is 8x slow) still reaches the
  // FAIL lines that say by how much
  initial begin
    #((NPER * 2 + NPHASE * 5 + 20) * REF_NS * 1000.0 * 20.0);
    $display("FAIL WATCHDOG: testbench did not finish");
    $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule
