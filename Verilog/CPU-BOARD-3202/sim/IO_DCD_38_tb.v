/**************************************************************************
** IO_DCD_38 - IO decoding sheet testbench                               **
** (sheet 38, the DECODE_DGA gate array plus its board-level glue)       **
**                                                                       **
** Almost all of the decoding on this sheet happens INSIDE the DGA gate  **
** array, which has its own testbenches. What this sheet adds, and what  **
** has never been tested, is:                                            **
**                                                                       **
**   a) 60-odd pin connections between the DGA's cryptic 4-letter port   **
**      names (XOCN, XRIN, XSCN, XSHN, XSSN ...) and the board signal    **
**      names. A swap of two of those - XSHN/XSSN, XRIN/XRQN - is a      **
**      one-character edit that no review catches.                       **
**   b) the OSC clock select gate and the CLOSC / PWCL glue              **
**   c) the baud-rate divider chain, which changes SHAPE under           **
**      `FPGA_FF_MODE (two ripple 74393s become one synchronous counter) **
**   d) the power-on-clear delay counter                                 **
**   e) the IDB_7_0 output gate                                          **
**                                                                       **
** WHAT THIS WOULD CATCH                                                 **
**   1. A DEAD INPUT: every data-carrying input is toggled on its own at **
**      many random operating points, and one that can never move any    **
**      output is not connected to the DGA at all.                       **
**   2. A DEAD OR STUCK OUTPUT: every one of the sheet's outputs must be **
**      seen both high and low. An output pin connected to the wrong -   **
**      or to no - DGA port usually shows up as one that never moves.    **
**                                                                       **
**      LIMITS OF THIS STIMULUS, MEASURED 20-AUG-2026, NOT ASSUMED. The  **
**      DGA is a deep sequential machine and random single-cycle poking  **
**      cannot reach all of its states, so the following are EXEMPT from **
**      the liveness gate and listed by name rather than hidden:         **
**        inputs  BDRY50_n, ICONTIN_n - both ARE connected (IO_DCD_38.v  **
**                lines 440 and 444, ports XBDN and XCON); they need a   **
**                directed bus-cycle sequence to have any effect         **
**        outputs MCL, FUL_n, CCLR_n (never seen low at a sample        **
**                point) and IDB_7_0_OUT bits 3..7                      **
**                (never seen high; 7..4 are tied to zero by design).   **
**                POWFAIL_n and CLEAR_n are NOT exempt: the sweep holds **
**                them low (it keeps the clear inputs moving) and the   **
**                directed phase clear_ends sees them high.             **
**                30-AUG-2026: the exempt list used to be printed with  **
**                the WRONG NAMES - the liveness name table assumed a   **
**                64-bit packing but outs() is 62 bits, so every name   **
**                was off by two. Names above are the corrected ones.   **
**      Everything NOT on that list must toggle, so a NEWLY stuck signal **
**      still fails. Whether the exempt ones are genuinely unreachable   **
**      or genuinely mis-wired is NOT decided by this testbench - it     **
**      needs a directed DGA command sequence and is recorded as open.   **
**                                                                       **
**      PA_7_0 (the panel FIFO data out) is NOT exempt: commit 1a8c0e1   **
**      fixed the DGA panel FIFO to write exactly ONE byte per LDPANC~   **
**      pulse (the original PFIFC/PFIFD behavior, proven on hardware).   **
**      Before that fix the FIFO wrote a byte on EVERY XCLK while        **
**      LDPANC~ was low, so the random sweep kept it full of garbage     **
**      and PA_7_0 happened to be non-zero at sample points. With the    **
**      corrected RTL the FIFO drains within two board CLKs, so PA_7_0   **
**      liveness is now proven by a DIRECTED push/pop phase instead      **
**      (task fifo_directed): push o125 then o252 through the real       **
**      decode (CSMIS=10, CSCOMM=o06, then an EORF_n write pulse), pop   **
**      them with RMM_n low, and check the exact bytes on PA_7_0.        **
**   3. X ON ANY OUTPUT once the sheet is out of reset.                  **
**   4. IDB_7_0_OUT[7:4] MUST BE HARD ZERO (the RTL ties them off and    **
**      says the earlier pass-through was WRONG), and IDB_7_0_OUT[3:0]   **
**      must be zero unless EPAN~ is low - this IDB is an OR-ed bus.     **
**   5. THE DIVIDER RATIOS: PPOSC must be sysclk/8 and RTOSC-side        **
**      s_XRTOSC must be sysclk/256, MEASURED by counting edges, in      **
**      BOTH build modes. The FF-mode rewrite claims to be bit-exact to  **
**      the ripple cascade; this measures whether it is.                 **
**   6. THE POWER-ON CLEAR must start asserted and release by itself.    **
**   7. THE CLEAR OF THE GATE ARRAY (POWFAIL, CLEAR~) must end by itself **
**      64 periods of the 5 ms clock after POWSENSE~ goes high, counted  **
**      in clocks (task clear_ends).                                     **
**                                                                       **
** This is a CHARACTERISATION test. The DGA's decode function is not     **
** re-implemented here; what is asserted is that every wire on the sheet **
** carries something, nothing is stuck or undefined, and the timing      **
** ratios and gating rules the RTL states in its own comments hold.      **
**                                                                       **
** BOTH BUILD MODES must be run - see the divider note above.            **
**                                                                       **
** Run: cd Verilog/CPU-BOARD-3202/sim && make test-iodcd38               **
**                                                                       **
** Last reviewed: 30-AUG-2026 (directed FIFO phase + name table fix)     **
** Ronny Hansen                                                          **
***************************************************************************/
`timescale 1ns / 1ps
`default_nettype none

module IO_DCD_38_tb;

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

  integer errors = 0;
  integer checks = 0;
  integer i, t;

  localparam integer NIN     = 36;
  localparam integer NTRIALS = 120;

  reg [NIN-1:0] stim, alt;
  reg [63:0] out_a, out_b;
  integer sens[0:NIN-1];
  reg [63:0] or_seen = 0;
  reg [63:0] and_seen = {64{1'b1}};

  always #5 sysclk = ~sysclk;

`ifdef FPGA_FF_MODE
  localparam [8*5:1] MODE = "FF   ";
`else
  localparam [8*5:1] MODE = "LATCH";
`endif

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

  function [8*12:1] name_of;
    input integer b;
    begin
      case (b)
        0:  name_of = "CSCOMM0     "; 1:  name_of = "CSCOMM1     ";
        2:  name_of = "CSCOMM2     "; 3:  name_of = "CSCOMM3     ";
        4:  name_of = "CSCOMM4     "; 5:  name_of = "CSIDBS0     ";
        6:  name_of = "CSIDBS1     "; 7:  name_of = "CSIDBS2     ";
        8:  name_of = "CSIDBS3     "; 9:  name_of = "CSIDBS4     ";
        10: name_of = "CSMIS0      "; 11: name_of = "CSMIS1      ";
        12: name_of = "STAT3       "; 13: name_of = "STAT4       ";
        14: name_of = "BDRY50_n    "; 15: name_of = "BRK_n       ";
        16: name_of = "DAP_n       "; 17: name_of = "EORF_n      ";
        18: name_of = "HIT         "; 19: name_of = "ICONTIN_n   ";
        20: name_of = "ILOAD_n     "; 21: name_of = "ISTOP_n     ";
        22: name_of = "LCS_n       "; 23: name_of = "LSHADOW     ";
        24: name_of = "OPCLCS      "; 25: name_of = "PONI        ";
        26: name_of = "POWSENSE_n  "; 27: name_of = "REF_n       ";
        28: name_of = "RMM_n       "; 29: name_of = "SEL5MS_n    ";
        30: name_of = "SWMCL_n     "; 31: name_of = "IDB0        ";
        32: name_of = "IDB1        "; 33: name_of = "IDB2        ";
        34: name_of = "IDB3        "; 35: name_of = "IDB7        ";
        default: name_of = "???         ";
      endcase
    end
  endfunction

  task apply;
    input [NIN-1:0] s;
    begin
      CSCOMM_4_0 = s[4:0];   CSIDBS_4_0 = s[9:5];   CSMIS_1_0 = s[11:10];
      STAT_4_3   = s[13:12];
      BDRY50_n = s[14]; BRK_n = s[15]; DAP_n = s[16]; EORF_n = s[17];
      HIT = s[18]; ICONTIN_n = s[19]; ILOAD_n = s[20]; ISTOP_n = s[21];
      LCS_n = s[22]; LSHADOW = s[23]; OPCLCS = s[24]; PONI = s[25];
      POWSENSE_n = s[26]; REF_n = s[27]; RMM_n = s[28]; SEL5MS_n = s[29];
      SWMCL_n = s[30];
      IDB_7_0_IN = {s[35], 3'b000, s[34], s[33], s[32], s[31]};
    end
  endtask

  function [63:0] outs;
    input dummy;
    begin
      outs = {IDB_7_0_OUT, PA_7_0,
              CA10, CCLR_n, CEUART_n, CLEAR_n, DT_n, DVACC_n, ECREQ, ECSR_n,
              EDO_n, EIOR_n, EMPID_n, EMP_n, EPANS_n, ESTOF_n, FETCH, FMISS,
              FORM_n, FUL_n, IORQ_n, LHIT, MCL, MREQ_n, PAN_n, PA_n,
              POWFAIL_n, PS_n, REFRQ_n, RINR_n, RT_n, RUART_n, RWCS_n,
              SHORT_n, SIOC_n, SLOW_n, SSEMA_n, STOC_n, STP, TOUT, TRAALD_n,
              VAL, WCHIM_n, WRITE, EPAN_n, 3'b000};
    end
  endfunction

  // one board CLK cycle, driving the FF-mode enable pulses alongside it
  task clk_cycle;
    begin
      CLK = 1'b0; CLK_EN = 1'b0; CLK_FALL_EN = 1'b1;
      @(posedge sysclk); #1;
      CLK_FALL_EN = 1'b0;
      @(posedge sysclk); #1;
      CLK = 1'b1; CLK_EN = 1'b1;
      @(posedge sysclk); #1;
      CLK_EN = 1'b0;
      @(posedge sysclk); #1;
      CLK = 1'b0; CLK_FALL_EN = 1'b1;
      @(posedge sysclk); #1;
      CLK_FALL_EN = 1'b0;
      @(posedge sysclk); #1;
    end
  endtask

  initial begin
    $dumpfile("IO_DCD_38_tb.vcd");
    $dumpvars(0, IO_DCD_38_tb);
    // Keep the committed waveform SHORT and readable: this testbench
    // runs far more stimulus than anyone wants to open in GTKWave, so
    // only the opening 8000 ns is recorded. The pass/fail verdict comes
    // from the text output, never from the waveform.
    #8000 $dumpoff;
  end

  initial begin
    $display("=====================================================");
    $display(" IO_DCD_38 (sheet 38) IO decoding - mode %0s", MODE);
    $display("=====================================================");

    CLK = 1'b0; CLK_EN = 1'b0; CLK_FALL_EN = 1'b0;
    UCLK = 1'b0; XTAL1 = 1'b0; XTAL2 = 1'b0;
    OC_1_0 = 2'b11; OSCCL_n = 1'b1;
    apply({NIN{1'b1}});
    repeat (4) @(posedge sysclk);

    // ---- 1. power-on clear: the sheet's own delay counter must start
    // ----    asserted and release itself, with no help from outside.
    checks = checks + 1;
    if (DUT.regPowerOnClear !== 1'b0) begin
      errors = errors + 1;
      $display("FAIL POR_NOT_ASSERTED_AT_RESET: regPowerOnClear=%b",
               DUT.regPowerOnClear);
    end
    sys_rst_n = 1'b1;
    repeat (40) @(posedge sysclk); #1;
    checks = checks + 1;
    if (DUT.regPowerOnClear !== 1'b1) begin
      errors = errors + 1;
      $display("FAIL POR_NEVER_RELEASES: still 0 after 40 clocks");
    end

    repeat (20) clk_cycle;

    // ---- 2. divider ratios, measured by counting edges
    measure_divider;

    // ---- 3. the input sensitivity / output liveness sweep
    for (i = 0; i < NIN; i = i + 1) sens[i] = 0;
    for (i = 0; i < NIN; i = i + 1) begin
      for (t = 0; t < NTRIALS; t = t + 1) begin
        stim = {$random, $random};
        alt  = stim ^ ({{(NIN-1){1'b0}}, 1'b1} << i);

        apply(stim); clk_cycle; clk_cycle;
        out_a = outs(0);
        or_seen = or_seen | out_a; and_seen = and_seen & out_a;
        check_no_x;
        check_idb_gate;

        apply(alt); clk_cycle; clk_cycle;
        out_b = outs(0);
        or_seen = or_seen | out_b; and_seen = and_seen & out_b;
        check_no_x;
        check_idb_gate;

        if (out_a !== out_b) sens[i] = sens[i] + 1;
      end
    end

    $display(" per-input sensitivity (of %0d operating points each):", NTRIALS);
    for (i = 0; i < NIN; i = i + 1) begin
      $display("   %0s %0d", name_of(i), sens[i]);
      checks = checks + 1;
      // BDRY50_n (bit 14) and ICONTIN_n (bit 19) are exempt - see the header
      if (sens[i] == 0 && i != 14 && i != 19) begin
        errors = errors + 1;
        $display("FAIL DEAD_INPUT: %0s never influenced any output of this sheet",
                 name_of(i));
      end
      if (sens[i] == 0 && (i == 14 || i == 19))
        $display("   NOTE exempt: %0s needs a directed bus-cycle sequence", name_of(i));
      if (sens[i] != 0 && (i == 14 || i == 19))
        $display("   NOTE: %0s is now REACHABLE - the exemption can be removed", name_of(i));
    end

    // ---- 4. the clear ends by itself, 64 ticks after POWSENSE~ (see header)
    clear_ends;

    // ---- 5. directed panel-FIFO push/pop (see header) - proves the
    // ----    LDPANC~ write path and PA_7_0 liveness with exact bytes
    fifo_directed;

    report_liveness;

    $display("-----------------------------------------------------");
    $display(" mode       : %0s", MODE);
    $display(" checks run : %0d", checks);
    $display(" failures   : %0d", errors);
    if (errors == 0) $display("TB_RESULT: PASS");
    else             $display("TB_RESULT: FAIL");
    $display("=====================================================");
    $finish;
  end

  task check_no_x;
    begin
      checks = checks + 1;
      if (^outs(0) === 1'bx) begin
        errors = errors + 1;
        if (errors < 10) $display("FAIL X_OUTPUT: outputs=%h", outs(0));
      end
    end
  endtask

  // IDB_7_0_OUT[7:4] is tied to zero by the RTL (the earlier pass-through is
  // marked WRONG there), and [3:0] must be zero unless EPAN~ is low.
  task check_idb_gate;
    begin
      checks = checks + 2;
      if (IDB_7_0_OUT[7:4] !== 4'b0000) begin
        errors = errors + 1;
        if (errors < 10)
          $display("FAIL IDB_HIGH_NIBBLE_NOT_ZERO: %b", IDB_7_0_OUT[7:4]);
      end
      if (EPAN_n === 1'b1 && IDB_7_0_OUT[3:0] !== 4'b0000) begin
        errors = errors + 1;
        if (errors < 10)
          $display("FAIL IDB_LEAKS_WITH_EPAN_HIGH: %b", IDB_7_0_OUT[3:0]);
      end
    end
  endtask

  // Count sysclk cycles between PPOSC rising edges (must be 8) and between
  // s_XRTOSC rising edges (must be 256). Both are read as the RTL builds
  // them, so the FF-mode rewrite is measured against the ripple cascade
  // rather than assumed equivalent.
  task measure_divider;
    integer n, per_pposc, per_rtosc;
    begin
      OSCCL_n = 1'b1;
      n = 0;
      // simple edge-to-edge count
      @(posedge PPOSC);
      per_pposc = $time;
      @(posedge PPOSC);
      per_pposc = ($time - per_pposc) / 10;   // sysclk period is 10 ns

      @(posedge DUT.s_XRTOSC);
      per_rtosc = $time;
      @(posedge DUT.s_XRTOSC);
      per_rtosc = ($time - per_rtosc) / 10;

      $display(" PPOSC period   : %0d sysclk (expected 8)",   per_pposc);
      $display(" s_XRTOSC period: %0d sysclk (expected 256)", per_rtosc);
      checks = checks + 2;
      if (per_pposc != 8) begin
        errors = errors + 1;
        $display("FAIL PPOSC_RATIO: %0d sysclk per period, expected 8", per_pposc);
      end
      if (per_rtosc != 256) begin
        errors = errors + 1;
        $display("FAIL RTOSC_RATIO: %0d sysclk per period, expected 256", per_rtosc);
      end
    end
  endtask

  // Directed panel-FIFO exercise, added 30-AUG-2026. Commit 1a8c0e1 made the
  // DGA panel FIFO write exactly ONE byte per LDPANC~ pulse (the original
  // PFIFC/PFIFD behavior - LDPANC~ is a single one-sysclk EROF pulse on the
  // real machine) instead of one byte per XCLK while LDPANC~ was low. The
  // random sweep above used to depend on that over-writing to keep the FIFO
  // full of garbage, which is why PA_7_0 happened to be non-zero at its
  // sample points. This task drives the REAL write path instead:
  //   1. present the LDPANC decode (DECODE_DGA_COMM A186: CSMIS=2'b10,
  //      CSCOMM=o06, LCS_n=1) and latch it on a board-CLK rise (A188.Q2B)
  //   2. pulse EORF_n low - LDPANC~ = NAND(EROF, latched) falls, and the
  //      FIFO writes IDB_7_0_IN on the sysclk-detected falling edge
  //   3. pop with RMM_n low - one byte per XCLK rise - and check the exact
  //      bytes on PA_7_0 (o125 then o252 covers all eight bits high AND low;
  //      the drained-empty reads give the zero side, XA = 0 when RMM_n = 1)
  // Samples are OR-ed into or_seen/and_seen so PA_7_0 needs no exemption.
  task fifo_directed;
    integer k;
    reg [63:0] o;
    reg [7:0] expect_byte;
    begin
      apply({NIN{1'b1}});   // idle: LCS_n=1, EORF_n=1, RMM_n=1
      OPCLCS = 1'b0;        // ... and no master clear (OPCLCS high IS one)
      clk_cycle;
      for (k = 0; k < 2; k = k + 1) begin
        // 1. decode + latch
        CSMIS_1_0  = 2'b10;
        CSCOMM_4_0 = 5'o06;
        LCS_n      = 1'b1;
        EORF_n     = 1'b1;
        IDB_7_0_IN = (k == 0) ? 8'o125 : 8'o252;
        clk_cycle;
        // 2. EROF write pulse -> one FIFO byte
        EORF_n = 1'b0;
        repeat (2) @(posedge sysclk); #1;
        EORF_n = 1'b1;
        repeat (2) @(posedge sysclk); #1;
        // clear the decode again before the next byte
        CSCOMM_4_0 = 5'b11111;
        CSMIS_1_0  = 2'b11;
        clk_cycle;
      end
      // 3. pop: one byte per XCLK rise while RMM_n is low
      RMM_n = 1'b0;
      for (k = 0; k < 4; k = k + 1) begin
        clk_cycle;
        o = outs(0);
        or_seen = or_seen | o;
        and_seen = and_seen & o;
        check_no_x;
        if (k < 2) begin
          expect_byte = (k == 0) ? 8'o125 : 8'o252;
          checks = checks + 1;
          if (PA_7_0 !== expect_byte) begin
            errors = errors + 1;
            $display("FAIL FIFO_POP_DATA: pop %0d PA_7_0=%o expected %o",
                     k, PA_7_0, expect_byte);
          end
        end
      end
      // 4. drained: PA_7_0 must read zero again
      checks = checks + 1;
      if (PA_7_0 !== 8'o000) begin
        errors = errors + 1;
        $display("FAIL FIFO_NOT_DRAINED: PA_7_0=%o expected 000", PA_7_0);
      end
      RMM_n = 1'b1;
      clk_cycle;
    end
  endtask

  // The clear of the decoder gate array (ND_DGA sheets 1-2), seen from the
  // sheet's pins. The random sweep above keeps OPCLCS, SWMCL~ and POWSENSE~
  // moving, and each of them sets POWFAIL (flip-flop A600), which holds
  // CLEAR~ low through the latch A569 until the 6-bit divider A596..A605 has
  // counted 64 periods of the 20 ms / 5 ms clock. So the sweep runs with the
  // machine cleared from start to end, and the panel FIFO is held empty.
  // This task lets the clear end the way the circuit does it:
  //   1. all clear inputs idle, SEL5MS~ low (the 5 ms clock, to keep the run
  //      short), POWSENSE~ low for a few clocks: POWFAIL set, divider held
  //      at zero (POWSENSE is the only thing that holds it)
  //   2. POWSENSE~ high: POWFAIL~ must stay low until the 64th rising edge
  //      of the free-running 5 ms clock, so between 63 and 64 periods of
  //      BOARD_CLK_FREQ/200 clocks, and CLEAR~ and MCL must follow
  // Samples go into or_seen/and_seen: POWFAIL~ and CLEAR~ are seen high
  // here and low in the sweep.
  task clear_ends;
    integer n, per;
    reg [63:0] o;
    begin
      per = `BOARD_CLK_FREQ / 200;
      apply({NIN{1'b1}});
      OPCLCS = 1'b0; SEL5MS_n = 1'b0; POWSENSE_n = 1'b0;
      repeat (8) @(posedge sysclk); #1;
      checks = checks + 1;
      if (POWFAIL_n !== 1'b0 || CLEAR_n !== 1'b0) begin
        errors = errors + 1;
        $display("FAIL CLEAR_NOT_SET: POWFAIL_n=%b CLEAR_n=%b with POWSENSE~ low",
                 POWFAIL_n, CLEAR_n);
      end
      POWSENSE_n = 1'b1;
      n = 0;
      while (POWFAIL_n !== 1'b1 && n < 66 * per) begin
        @(posedge sysclk); #1;
        n = n + 1;
      end
      $display(" POWFAIL~ high %0d clocks after POWSENSE~ (64 periods of %0d = %0d)",
               n, per, 64 * per);
      checks = checks + 1;
      if (POWFAIL_n !== 1'b1 || n <= 63 * per || n > 64 * per + 8) begin
        errors = errors + 1;
        $display("FAIL CLEAR_LENGTH: POWFAIL_n=%b after %0d clocks, expected %0d..%0d",
                 POWFAIL_n, n, 63 * per + 1, 64 * per + 8);
      end
      clk_cycle;
      o = outs(0);
      or_seen = or_seen | o; and_seen = and_seen & o;
      check_no_x;
      checks = checks + 1;
      if (CLEAR_n !== 1'b1) begin
        errors = errors + 1;
        $display("FAIL CLEAR_STAYS: CLEAR_n=%b after POWFAIL~ went high", CLEAR_n);
      end
    end
  endtask

  // packed-bit numbers this random stimulus provably cannot drive - see the
  // header. Listing them by number keeps the gate live for everything else.
  // 30-AUG-2026: bits 52..50 (PA_7_0[6:4]) removed from exempt_low - the
  // directed FIFO phase now drives every PA_7_0 bit both ways. The bit
  // numbers below were always the MEASURED ones; only the printed names
  // were off by two (see liveness_name).
  function exempt_low;   // never seen high
    input integer j;
    begin
      // 63,62 = zero-extension padding; 61..58 = IDB_7_0_OUT[7:4], tied to
      // zero by design; 57 = IDB_7_0_OUT[3], not reached by this stimulus
      exempt_low = (j == 63) || (j == 62) || (j == 61) || (j == 60) ||
                   (j == 59) || (j == 58) || (j == 57);
    end
  endfunction
  function exempt_high;  // never seen low
    input integer j;
    begin
      // 25=MCL 28=FUL_n 44=CCLR_n (CCLR_n does pulse
      // low - 20 ns wide - but never at one of this tb's sample points)
      exempt_high = (j == 25) || (j == 28) || (j == 44);
    end
  endfunction

  task report_liveness;
    integer j;
    reg [8*14:1] nm;
    begin
      for (j = 3; j < 64; j = j + 1) begin
        nm = liveness_name(j);
        if (exempt_low(j) && or_seen[j] === 1'b0)
          $display(" NOTE exempt (never high): %0s packed bit %0d", nm, j);
        if (exempt_high(j) && and_seen[j] === 1'b1)
          $display(" NOTE exempt (never low) : %0s packed bit %0d", nm, j);
        if (exempt_low(j) || exempt_high(j)) j = j;  // keep, still checked below
        checks = checks + 2;
        if (or_seen[j] === 1'b0 && !exempt_low(j)) begin
          errors = errors + 1;
          $display("FAIL STUCK_LOW: output %0s (packed bit %0d) never went high - missing or wrong DGA pin?",
                   nm, j);
        end
        if (and_seen[j] === 1'b1 && !exempt_high(j)) begin
          errors = errors + 1;
          $display("FAIL STUCK_HIGH: output %0s (packed bit %0d) never went low - missing or wrong DGA pin?",
                   nm, j);
        end
      end
    end
  endtask

  // Names must match the ACTUAL packing of outs(): 8 + 8 + 43 scalars +
  // 3'b000 = 62 bits, so bits 63:62 are zero-extension padding, IDB is at
  // 61..54, PA at 53..46, CA10 at 45 and so on down to EPAN_n at 3.
  // Fixed 30-AUG-2026: the old table assumed a 64-bit packing (IDB at
  // 63..56), so every printed name was off by two - the failing PA_7_0
  // bits were reported as CCLR_n and CA10 and sent the whole diagnosis
  // toward the cache-clear line.
  function [8*14:1] liveness_name;
    input integer j;
    begin
      case (j)
        61,60,59,58,57,56,55,54: liveness_name = "IDB_7_0_OUT   ";
        53,52,51,50,49,48,47,46: liveness_name = "PA_7_0        ";
        45: liveness_name = "CA10          "; 44: liveness_name = "CCLR_n        ";
        43: liveness_name = "CEUART_n      "; 42: liveness_name = "CLEAR_n       ";
        41: liveness_name = "DT_n          "; 40: liveness_name = "DVACC_n       ";
        39: liveness_name = "ECREQ         "; 38: liveness_name = "ECSR_n        ";
        37: liveness_name = "EDO_n         "; 36: liveness_name = "EIOR_n        ";
        35: liveness_name = "EMPID_n       "; 34: liveness_name = "EMP_n         ";
        33: liveness_name = "EPANS_n       "; 32: liveness_name = "ESTOF_n       ";
        31: liveness_name = "FETCH         "; 30: liveness_name = "FMISS         ";
        29: liveness_name = "FORM_n        "; 28: liveness_name = "FUL_n         ";
        27: liveness_name = "IORQ_n        "; 26: liveness_name = "LHIT          ";
        25: liveness_name = "MCL           "; 24: liveness_name = "MREQ_n        ";
        23: liveness_name = "PAN_n         "; 22: liveness_name = "PA_n          ";
        21: liveness_name = "POWFAIL_n     "; 20: liveness_name = "PS_n          ";
        19: liveness_name = "REFRQ_n       "; 18: liveness_name = "RINR_n        ";
        17: liveness_name = "RT_n          "; 16: liveness_name = "RUART_n       ";
        15: liveness_name = "RWCS_n        "; 14: liveness_name = "SHORT_n       ";
        13: liveness_name = "SIOC_n        "; 12: liveness_name = "SLOW_n        ";
        11: liveness_name = "SSEMA_n       "; 10: liveness_name = "STOC_n        ";
        9:  liveness_name = "STP           "; 8:  liveness_name = "TOUT          ";
        7:  liveness_name = "TRAALD_n      "; 6:  liveness_name = "VAL           ";
        5:  liveness_name = "WCHIM_n       "; 4:  liveness_name = "WRITE         ";
        3:  liveness_name = "EPAN_n        ";
        default: liveness_name = "(pad)         ";
      endcase
    end
  endfunction

endmodule

`default_nettype wire
