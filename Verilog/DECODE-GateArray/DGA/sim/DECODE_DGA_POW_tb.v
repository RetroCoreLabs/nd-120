`timescale 1ns / 1ps

/**************************************************************************
** Testbench for DECODE_DGA_POW - power-up / master-clear / RTC / bus-    **
** timeout sheet of the Decoder Gate Array (DGA pages 8/9/10).            **
**                                                                       **
** Sequential DUT: six F595 RS latches (A569 CLEAR, A571 STOP flag,      **
** A570 ESLOAD, A576 LOAD flag, A574 RESTART flag, A575 CONTINUE flag),  **
** the power-fail chain of sheet 2 (A611, A600 POWFAIL, the divider      **
** A596..A605 clocked through A601 by MS20 or, with TESTE, by RTOSC),    **
** the A572 restart-capture FF (clocked by the CLEAR~ rise, async preset **
** by CLRTI), the synchronous sysclk RTC counter (replaces the original  **
** A577/F714 divide chain), and the RTOSC ripple network: A633 rfclk    **
** (/2), A629 PANOSC (/4), A623..A619 6-bit ripple (TESTO = /64), and   **
** the A630/A631 F617 pair whose NOR A636 produces TOUT.                **
**                                                                       **
** Build modes (all five run by the Makefile target test-dga-pow):       **
**   1. plain                    - F595 sync branch, ripple-chain F714s, **
**                                 RTC limit derived from the default    **
**                                 BOARD_CLK_FREQ (100 MHz -> 1999999 /  **
**                                 499999; checked statically via        **
**                                 dut.s_rtc_limit, rollover not run)    **
**   2. -DVERILATOR_SIM          - sync F595 (transparent branch was     **
**                                 deleted 20-AUG-2026), RTC 8192/2048   **
**                                 with                                  **
**                                 the runtime-writable period regs      **
**                                 (s_rtc_20ms_var / s_rtc_5ms_var,      **
**                                 poked hierarchically by this tb)      **
**   3. -DVERILATOR_SIM -DRTC_SIM_20MS=600 - build-knob period override, **
**                                 600/150 (the 4:1 ratio via /4)        **
**   4. -DFPGA_FF_MODE -DBOARD_CLK_FREQ=25600 - synchronous chain + A572 **
**                                 sysclk capture; derived limit 511/127 **
**                                 exercised dynamically (rollover run)  **
**   5. -DVERILATOR_SIM -DFPGA_FF_MODE - the sim FF-mode combination     **
**                                 (sync F595 + synchronous chain)       **
**                                                                       **
** INDEPENDENT golden model, re-derived from the gate structure (F595   **
** truth table incl. the S&R -> Q=1,QB=1 row; NAND network; F714 ripple **
** as a binary counter; F617 clocked-sample-of-old-value semantics).    **
** The six latches and A572 are mirrored clock by clock (the F595 is a  **
** clocked RS flip-flop in every build, so a latch takes its inputs as  **
** they were before the edge); the outputs are compared at settled      **
** points. The power-fail mirror is written from sheet 2: POWFAIL is    **
** set by POWSENSE or PWCL and cleared by the carry of a 6-bit counter  **
** of MS20 (or RTOSC) edges that POWSENSE holds at 0; CLEAR~ is the QB  **
** of the latch with S = NAND(STP~, PWCL~), R = POWFAIL~, and is also   **
** low while the FPGA reset is. The RTC mirror re-implements the        **
** counter semantics: count sysclk edges, fire (rtc_n -> 0, LATCHED)    **
** at limit+1 edges after release, re-arm only on CLRTI or RESCL.       **
**                                                                       **
** TOUT (bus-timeout) gate behavior measured and pinned here (feeds the **
** MOR/IOX-error level-12/14 chain; Tang "TOUT never fires" analysis is **
** deferred - this tb documents the sim gates, it changes NOTHING):     **
**   - rfclk = RTOSC/2 (A633, reset high by CLOSC).                     **
**   - A630: REFRQN <= 0 (request refresh) on EVERY rfclk rise (D=0);   **
**     REFN low async-sets REFRQN=1 (acknowledge).                      **
**   - A631: on every rfclk rise samples the PRE-EDGE REFRQN (both      **
**     F617s clock on the same edge; A631 sees the old A630 value);     **
**     BDRY50N low async-sets A631.Q=1.                                 **
**   - TOUT = ~(A631.Q | rfclk): asserted during rfclk-LOW half-periods **
**     while A631.Q=0. Arming: a refresh request that survives one full **
**     rfclk period unacknowledged (no REFN pulse) with no BDRY50N      **
**     activity. From the first request to TOUT: 3 more RTOSC rises     **
**     (1.5 rfclk periods). TOUT is a PERIODIC LEVEL (re-asserts every  **
**     rfclk-low half) until cleared by BDRY50N (immediate), an acked   **
**     REFN cycle (at the next rfclk rise), or CLOSC (forces rfclk=1).  **
**                                                                       **
** PINNED RTL behaviors (documented, not patched):                       **
**  P1. sys_rst_n release: five F595s are forced idle during reset,    **
**      the CLEAR latch A569 is forced SET. With PWCL high in reset     **
**      (the board's power-on circuit always does that) POWFAIL is set  **
**      and CLEAR goes on after the reset until the divider's carry;    **
**      A572 then captures ESLOADN=1 and the RESTART flag is not set.   **
**      A reset with PWCL low (the board cannot do it; the soak does)   **
**      ends CLEAR one clock after the release, while ESLOAD changes:   **
**      the flip-flop builds capture the value before that edge, the    **
**      builds that clock A572 by CLEAR~ the value after it.            **
**  P2. Post-reset STOP flag: CLEAR sets it (A580 -> A571), STPN=0.     **
**  P3. RTC fire is LATCHED: s_rtc_n stays 0 after the terminal count   **
**      until CLRTIN or RESCL (CLOSC|RESET); it never self-clears.      **
**      Fire happens exactly limit+1 sysclk edges after release.        **
**  P4. F595 S&R rows are reachable (e.g. PWCL=1 while STPN=1 drives    **
**      A570 to Q=1,QB=1) and are exercised by the soak.                **
**  P5. Dead logic: the A620/A624/A616/A618/A617/A627/A626 divide chain **
**      (the original RTC path) drives no output - TESTE is observable  **
**      only at the A620 mux output (checked hierarchically).           **
**  P6. The TANG_NO_RTC_PAN diagnostic knob is NOT built here.          **
**                                                                       **
** Layers:                                                               **
**  A. Power-up sequencing (CLOSC/RESET window, CLEAR/MCL/IDB codes).   **
**  B. Flag directed: STOP/START/SSTOP, LOAD (only latches while        **
**     stopped), CONTINUE, RESTART via warm sys_rst_n (per-build P1),   **
**     CLRTIN flag clear, EMCLN master clear, PRQN codes.               **
**  C. RTC: static limit checks (both SEL5MSN values), fire timing      **
**     (limit+1 edges), latched-until-clear, PANN level-13 assertion,   **
**     re-arm via CLRTIN and via RESET, 5 ms path, runtime pokes        **
**     (VERILATOR_SIM builds only). Plain build: static checks only.    **
**  D. TOUT/refresh directed script (explicit expected values, see      **
**     above) + CLOSC re-arm.                                            **
**  E. Divider: 130 RTOSC cycles checking TESTO (/64), PANOSC (/4),     **
**     rfclk phase, REFRQN cadence, TOUT periodicity - with and         **
**     without REFN acks.                                                **
**  F. Hold: long idle, outputs stable.                                  **
**  H. CLEAR and POWFAIL (inside A and B, and the MS20 timing in C):    **
**     power-on clear lasting to the divider's carry, PWCL while        **
**     running (master clear line), POWSENSE while running (no CLEAR    **
**     until the machine stops, RESTART flag when power is back), the   **
**     carry exactly 64 * (limit + 1) clocks after POWSENSE lets go.    **
**  G. 4000-step fixed-seed xorshift32 soak (seed 32'h9C0FFEE1), all    **
**     17 inputs toggled plus bursts of divider clocks, full 15-signal  **
**     check per step.                                                   **
**                                                                       **
** Ronny Hansen                                                          **
** 01-AUG-2026                                                           **
***************************************************************************/

module DECODE_DGA_POW_tb;

`ifdef VERILATOR_SIM
  localparam EXPECTED_CHECKS = 66756;  // builds 2/3/5 (fire + poke tests)
`elsif FPGA_FF_MODE
  localparam EXPECTED_CHECKS = 66690;  // build 4 (fire tests, no pokes)
`else
  localparam EXPECTED_CHECKS = 66575;  // build 1 (static RTC checks only)
`endif

  // Expected RTC limits per build (hard-coded independently of the DUT
  // arithmetic; the Makefile pairs -DRTC_SIM_20MS=600 / -DBOARD_CLK_FREQ=25600
  // with these constants).
`ifdef RTC_SIM_20MS
  localparam [20:0] TB_LIM20 = 21'd600;
  localparam [20:0] TB_LIM5  = 21'd150;
`elsif VERILATOR_SIM
  localparam [20:0] TB_LIM20 = 21'd8192;
  localparam [20:0] TB_LIM5  = 21'd2048;
`elsif FPGA_FF_MODE
  localparam [20:0] TB_LIM20 = 21'd511;   // 25600/50 - 1
  localparam [20:0] TB_LIM5  = 21'd127;   // 25600/200 - 1
`else
  localparam [20:0] TB_LIM20 = 21'd1999999;  // BOARD_CLK_FREQ=100000000 (Makefile)
  localparam [20:0] TB_LIM5  = 21'd499999;
`endif

`ifdef VERILATOR_SIM
  `define TB_DO_FIRE
`elsif FPGA_FF_MODE
  `define TB_DO_FIRE
`endif

  // ---------------------------------------------------------------- DUT I/O
  reg  sysclk;
  reg  sys_rst_n_r;
  reg  r_BDRY50N, r_CLOSC, r_CLRTIN, r_CONTINUEN, r_EMCLN, r_LOADN;
  reg  r_POWSENSE, r_PRQN, r_PWCL, r_REFN, r_RESET, r_RTOSC;
  reg  r_SEL5MSN, r_SSTOPN, r_STARTN, r_STOPN, r_TESTE;

  wire CLEAR, IDB0, IDB1, IDB2, MCL, PANN, PANOSC, POWFAILN;
  wire REFRQN, STPN, TESTO, TOUT;

  DECODE_DGA_POW dut (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n_r),
      .BDRY50N(r_BDRY50N),
      .CLOSC(r_CLOSC),
      .CLRTIN(r_CLRTIN),
      .CONTINUEN(r_CONTINUEN),
      .EMCLN(r_EMCLN),
      .LOADN(r_LOADN),
      .POWSENSE(r_POWSENSE),
      .PRQN(r_PRQN),
      .PWCL(r_PWCL),
      .REFN(r_REFN),
      .RESET(r_RESET),
      .RTOSC(r_RTOSC),
      .SEL5MSN(r_SEL5MSN),
      .SSTOPN(r_SSTOPN),
      .STARTN(r_STARTN),
      .STOPN(r_STOPN),
      .TESTE(r_TESTE),
      .CLEAR(CLEAR),
      .IDB0(IDB0),
      .IDB1(IDB1),
      .IDB2(IDB2),
      .MCL(MCL),
      .PANN(PANN),
      .PANOSC(PANOSC),
      .POWFAILN(POWFAILN),
      .REFRQN(REFRQN),
      .STPN(STPN),
      .TESTO(TESTO),
      .TOUT(TOUT)
  );

  always begin
    sysclk = 1'b0; #5;
    sysclk = 1'b1; #5;
  end

  // ------------------------------------------------------------ golden model
  // F595 latch states (q, qb pairs)
  reg m_stp_q, m_stp_qb;   // A571 STOP flag
  reg m_esl_q, m_esl_qb;   // A570 ESLOAD (qb = s_esload_n)
  reg m_lod_q, m_lod_qb;   // A576 LOAD flag (qb = s_lod_n)
  reg m_rst_q, m_rst_qb;   // A574 RESTART flag (qb = s_rst_n)
  reg m_con_q, m_con_qb;   // A575 CONTINUE flag (qb = s_conn_n)
  reg m_a572_q;            // A572 (s_lrst = ~q)
  reg m_clr_q, m_clr_qb;   // A569 CLEAR latch (qb = CLEAR~)
  // power-fail chain (sheet 2)
  reg [20:0] m_ms20_cnt;   // MS20: free-running, same period as the RTC counter
  reg        m_pf_rtosc_d; // RTOSC one clock ago (A601's test path)
  reg [5:0]  m_pf_cnt;     // A596 (bit 0) .. A605 (bit 5)
  reg        m_powfail;    // A600 Q
  // ripple chain
  reg       m_q633;        // A633 Q (rfclk = ~Q)
  reg       m_q629;        // A629 Q (PANOSC = ~Q)
  reg [5:0] m_cnt6;        // A623..A619 (TESTO = ~cnt6[5])
  reg       m_refrq_n;     // A630 Q
  reg       m_a631;        // A631 Q
  // RTC mirror
  reg [20:0] m_rtc_cnt;
  reg        m_rtc_n;
  reg [20:0] tb_lim20, tb_lim5;

  wire w_clrti_lvl = ~r_CLRTIN;
  wire w_rescl_lvl = r_CLOSC | r_RESET;

  // Independent RTC mirror: re-derived counter semantics (see header P3).
  always @(posedge sysclk) begin
    if (w_clrti_lvl) begin
      m_rtc_n   <= 1'b1;
      m_rtc_cnt <= 21'd0;
    end else if (w_rescl_lvl) begin
      m_rtc_n   <= 1'b1;
      m_rtc_cnt <= 21'd0;
    end else if (m_rtc_cnt >= (r_SEL5MSN ? tb_lim20 : tb_lim5)) begin
      m_rtc_cnt <= 21'd0;
      m_rtc_n   <= 1'b0;
    end else begin
      m_rtc_cnt <= m_rtc_cnt + 21'd1;
    end
  end

  // Power-fail chain mirror, from sheet 2. A601 picks MS20, or RTOSC when
  // TESTE is high; the six toggle stages count its rising edges and are held
  // at 0 by POWSENSE (and by the FPGA reset); A600 is set by POWSENSE or PWCL
  // and takes a 0 at the carry out of the last stage.
  wire w_ms20_rise = (m_ms20_cnt >= (r_SEL5MSN ? tb_lim20 : tb_lim5));
  wire w_pf_tick   = r_TESTE ? (r_RTOSC & ~m_pf_rtosc_d) : w_ms20_rise;
  always @(posedge sysclk) begin
    m_pf_rtosc_d <= r_RTOSC;
    if (w_rescl_lvl)      m_ms20_cnt <= 21'd0;
    else if (w_ms20_rise) m_ms20_cnt <= 21'd0;
    else                  m_ms20_cnt <= m_ms20_cnt + 21'd1;
    if (!sys_rst_n_r || r_POWSENSE) m_pf_cnt <= 6'd0;
    else if (w_pf_tick)             m_pf_cnt <= m_pf_cnt + 6'd1;
    if (r_POWSENSE | r_PWCL)                 m_powfail <= 1'b1;
    else if (w_pf_tick && m_pf_cnt == 6'd63) m_powfail <= 1'b0;
  end

  integer checks, errors;

  task chk(input [127:0] name, input act, input exp);
    begin
      checks = checks + 1;
      if (act !== exp) begin
        errors = errors + 1;
        if (errors < 60)
          $display("FAIL @%0t %0s act=%b exp=%b", $time, name, act, exp);
      end
    end
  endtask

  // F595 (S&R row -> Q=1,QB=1). in_reset: the FPGA reset holds the latch,
  // idle (Q=0,QB=1) or, for the CLEAR latch, set (Q=1,QB=0).
  task upd595(inout q, inout qb, input s, input r, input in_reset, input reset_set);
    begin
      if (in_reset) begin
        q  = reset_set;
        qb = ~reset_set;
      end else if (s & r) begin
        q  = 1'b1;
        qb = 1'b1;
      end else if (r) begin
        q  = 1'b0;
        qb = 1'b1;
      end else if (s) begin
        q  = 1'b1;
        qb = 1'b0;
      end
      // else hold
    end
  endtask

  reg e_clear_n, e_mcl, e_mcl_n, e_a579n, e_fi;

  // The gates between the latches, from the latch states as they are now.
  task eval_gates;
    begin
      e_clear_n = sys_rst_n_r & m_clr_qb;   // CLEAR~: the latch A569, and the FPGA reset
      e_mcl     = ~(r_EMCLN & e_clear_n);
      e_mcl_n   = ~e_mcl;
      e_a579n   = ~(e_mcl_n & r_CLRTIN & m_stp_q);
      e_fi      = ~sys_rst_n_r;             // the F595s are held while in reset
    end
  endtask

  // The six F595 and A572, clock by clock. Every build runs the F595 as a
  // clocked RS flip-flop (its transparent branch was deleted 20-AUG-2026), so
  // each latch takes its inputs as they were before the edge.
  reg n_stp_q, n_stp_qb, n_esl_q, n_esl_qb, n_lod_q, n_lod_qb;
  reg n_rst_q, n_rst_qb, n_con_q, n_con_qb, n_clr_q, n_clr_qb, n_a572_q;
  reg e_clear_n_new;
  always @(posedge sysclk) begin : latch_mirror
    eval_gates;
    n_stp_q = m_stp_q; n_stp_qb = m_stp_qb;
    n_esl_q = m_esl_q; n_esl_qb = m_esl_qb;
    n_lod_q = m_lod_q; n_lod_qb = m_lod_qb;
    n_rst_q = m_rst_q; n_rst_qb = m_rst_qb;
    n_con_q = m_con_q; n_con_qb = m_con_qb;
    n_clr_q = m_clr_q; n_clr_qb = m_clr_qb;
    upd595(n_stp_q, n_stp_qb, ~(r_SSTOPN & e_clear_n & r_STOPN), ~r_STARTN, e_fi, 1'b0);
    upd595(n_esl_q, n_esl_qb, m_stp_qb, r_PWCL, e_fi, 1'b0);
    upd595(n_lod_q, n_lod_qb, ~r_LOADN, e_a579n, e_fi, 1'b0);
    upd595(n_rst_q, n_rst_qb, ~m_a572_q, e_a579n, e_fi, 1'b0);
    upd595(n_con_q, n_con_qb, ~r_CONTINUEN, e_a579n, e_fi, 1'b0);
    // A569: S = A578 = NAND(STP~, PWCL~), R = POWFAIL~; held SET by the reset
    upd595(n_clr_q, n_clr_qb, ~(m_stp_qb & ~r_PWCL), ~m_powfail, e_fi, 1'b1);
    // A572: ESLOAD~ is taken when CLEAR~ goes high; CLRTI presets it
    e_clear_n_new = sys_rst_n_r & n_clr_qb;
    n_a572_q = m_a572_q;
    if (~r_CLRTIN) n_a572_q = 1'b1;
    else if (e_clear_n_new & ~e_clear_n) begin
`ifdef FPGA_FF_MODE
      n_a572_q = m_esl_qb;   // a sysclk flip-flop: ESLOAD~ as it was before the edge
`else
      n_a572_q = n_esl_qb;   // clocked by CLEAR~ itself: ESLOAD~ as the edge leaves it
`endif
    end
    m_stp_q = n_stp_q; m_stp_qb = n_stp_qb;
    m_esl_q = n_esl_q; m_esl_qb = n_esl_qb;
    m_lod_q = n_lod_q; m_lod_qb = n_lod_qb;
    m_rst_q = n_rst_q; m_rst_qb = n_rst_qb;
    m_con_q = n_con_q; m_con_qb = n_con_qb;
    m_clr_q = n_clr_q; m_clr_qb = n_clr_qb;
    m_a572_q = n_a572_q;
  end

  // rfclk-rise side effects (A630/A631 clocked, A629 toggles unless CLOSC)
  reg e_old_refrq;
  task ev_rfclk_rise;
    begin
      e_old_refrq = m_refrq_n;
      if (r_BDRY50N == 1'b0) m_a631 = 1'b1;
      else m_a631 = e_old_refrq;
      if (r_REFN == 1'b0) m_refrq_n = 1'b1;
      else m_refrq_n = 1'b0;
      if (r_CLOSC) m_q629 = 1'b0;
      else m_q629 = ~m_q629;
    end
  endtask

  reg e_nq633;
  task ev_rtosc_rise;
    begin
      if (r_CLOSC) e_nq633 = 1'b0;
      else e_nq633 = ~m_q633;
      if (m_q633 == 1'b1 && e_nq633 == 1'b0) ev_rfclk_rise;
      m_q633 = e_nq633;
      if (r_CLOSC | r_RESET) m_cnt6 = 6'd0;
      else m_cnt6 = m_cnt6 + 6'd1;
    end
  endtask

  task ev_closc_assert;
    begin
      if (m_q633 == 1'b1) ev_rfclk_rise;  // CLOSC-forced rfclk rise
      m_q633 = 1'b0;
      m_q629 = 1'b0;
      m_cnt6 = 6'd0;
    end
  endtask

  // CLRTI presets A572 at once (asynchronous in every build)
  task ev_clrti_assert;
    begin
      m_a572_q = 1'b1;
    end
  endtask

  task tb_settle;
    begin
      repeat (4) @(negedge sysclk);
      #1;
    end
  endtask

  reg e_prq, e_a597, e_a598, e_a599, e_a592, e_rfclk;
  task check_all;
    begin
      eval_gates;
      e_prq   = ~r_PRQN;
      e_a597  = ~(m_con_qb & m_lod_qb & e_prq);
      e_a598  = ~(m_rst_qb & ~m_con_qb);
      e_a599  = ~(~m_rtc_n & r_PRQN & m_lod_qb & m_rst_qb);
      e_a592  = ~(e_mcl_n & m_rst_qb & m_con_qb & m_lod_qb & r_PRQN & m_rtc_n & m_stp_qb);
      e_rfclk = ~m_q633;
      chk("CLEAR", CLEAR, ~e_clear_n);
      chk("MCL", MCL, e_mcl);
      chk("POWFAILN", POWFAILN, ~m_powfail);
      chk("PFCNT", (dut.r_pf_cnt === m_pf_cnt) ? 1'b1 : 1'b0, 1'b1);
      chk("STPN", STPN, m_stp_qb);
      chk("IDB2", IDB2, ~(m_lod_qb & m_con_qb & m_rst_qb & e_mcl_n));
      chk("IDB1", IDB1, ~(e_a597 & m_rst_qb & e_mcl_n));
      chk("IDB0", IDB0, ~(e_mcl_n & e_a598 & e_a599));
      chk("PANN", PANN, ~(r_SSTOPN & e_a592));
      chk("TESTO", TESTO, ~m_cnt6[5]);
      chk("PANOSC", PANOSC, ~m_q629);
      chk("REFRQN", REFRQN, m_refrq_n);
      chk("TOUT", TOUT, ~(m_a631 | e_rfclk));
      chk("RTC_N", dut.s_rtc_n, m_rtc_n);
      chk("A620Y", dut.s_a620_y, r_TESTE ? r_RTOSC : ~m_cnt6[5]);
    end
  endtask

  task step_check;
    begin
      tb_settle;
      check_all;
    end
  endtask

  // ------------------------------------------------------- stimulus helpers
  task rtosc_rise_t;
    begin
      @(negedge sysclk);
      r_RTOSC = 1'b1;
      ev_rtosc_rise;
      step_check;
    end
  endtask

  task rtosc_fall_t;
    begin
      @(negedge sysclk);
      r_RTOSC = 1'b0;
      step_check;
    end
  endtask

  task refn_pulse;
    begin
      @(negedge sysclk);
      r_REFN = 1'b0;
      m_refrq_n = 1'b1;
      repeat (2) @(negedge sysclk);
      r_REFN = 1'b1;
      step_check;
    end
  endtask

  task bdry_pulse;
    begin
      @(negedge sysclk);
      r_BDRY50N = 1'b0;
      m_a631 = 1'b1;
      repeat (2) @(negedge sysclk);
      r_BDRY50N = 1'b1;
      step_check;
    end
  endtask

  task closc_pulse;
    begin
      @(negedge sysclk);
      r_CLOSC = 1'b1;
      ev_closc_assert;
      repeat (3) @(negedge sysclk);
      r_CLOSC = 1'b0;
      step_check;
    end
  endtask

  task reset_pulse;
    begin
      @(negedge sysclk);
      r_RESET = 1'b1;
      m_cnt6 = 6'd0;
      repeat (3) @(negedge sysclk);
      r_RESET = 1'b0;
      step_check;
    end
  endtask

  task clrtin_pulse;
    begin
      @(negedge sysclk);
      r_CLRTIN = 1'b0;
      ev_clrti_assert;
      step_check;  // mid-pulse: a579n=1, flags reset, RTC re-armed
      @(negedge sysclk);
      r_CLRTIN = 1'b1;
      step_check;
    end
  endtask

  // Active-low pulse on one input, selected by index (task inout args are
  // copy-in/copy-out in Verilog, so the regs are driven via a case instead):
  // 0=STARTN 1=STOPN 2=SSTOPN 3=LOADN 4=CONTINUEN
  task npulse(input integer sel);
    begin
      @(negedge sysclk);
      case (sel)
        0: r_STARTN = 1'b0;
        1: r_STOPN = 1'b0;
        2: r_SSTOPN = 1'b0;
        3: r_LOADN = 1'b0;
        4: r_CONTINUEN = 1'b0;
      endcase
      step_check;  // mid-pulse level check (also settles the model)
      @(negedge sysclk);
      case (sel)
        0: r_STARTN = 1'b1;
        1: r_STOPN = 1'b1;
        2: r_SSTOPN = 1'b1;
        3: r_LOADN = 1'b1;
        4: r_CONTINUEN = 1'b1;
      endcase
      step_check;
    end
  endtask

  // FPGA reset as the board gives it: PWCL is high while sys_rst_n is low and
  // for a few clocks after (the power-on circuit of IO_DCD_38).
  task warm_rst_pulse;
    begin
      @(negedge sysclk);
      sys_rst_n_r = 1'b0;
      r_PWCL = 1'b1;
      step_check;  // in-reset state
      @(negedge sysclk);
      sys_rst_n_r = 1'b1;
      step_check;
      @(negedge sysclk);
      r_PWCL = 1'b0;
      step_check;
    end
  endtask

  // Clocks for the power-fail divider through A601's test path (TESTE high
  // takes RTOSC): pf_run_to leaves the divider at a count with TESTE still
  // high, pf_one gives one more clock, pf_done takes TESTE away. One check
  // at the end of each, so the number of checks does not depend on where
  // the divider stood (MS20 also clocks it while TESTE is low).
  task pf_clock;
    begin
      @(negedge sysclk);
      r_RTOSC = 1'b1;
      ev_rtosc_rise;
      repeat (2) @(negedge sysclk);
      r_RTOSC = 1'b0;
      repeat (2) @(negedge sysclk);
    end
  endtask

  task pf_run_to(input [5:0] target);
    begin
      if (r_RTOSC) begin
        @(negedge sysclk);
        r_RTOSC = 1'b0;
      end
      @(negedge sysclk);
      r_TESTE = 1'b1;
      repeat (4) @(negedge sysclk);
      while (m_pf_cnt !== target) pf_clock;
      step_check;
    end
  endtask

  task pf_one;
    begin
      pf_clock;
      step_check;
    end
  endtask

  task pf_done;
    begin
      @(negedge sysclk);
      r_TESTE = 1'b0;
      step_check;
    end
  endtask

  // Ends a CLEAR: runs the divider to its carry.
  task pf_end_clear;
    begin
      pf_run_to(6'd63);
      pf_one;
      pf_done;
    end
  endtask

  // The MS20 path: POWSENSE and RESET together put the divider and the MS20
  // counter at 0; from the clock they let go, POWFAIL must last exactly
  // 64 * (limit + 1) system clocks.
  integer pn;
  reg p_done;
  task pf_ms20_test(input [20:0] limit);
    begin
      @(negedge sysclk);
      r_POWSENSE = 1'b1;
      r_RESET = 1'b1;
      m_cnt6 = 6'd0;
      repeat (3) @(negedge sysclk);
      chk("PF_MS20_SET", POWFAILN, 1'b0);
      r_POWSENSE = 1'b0;
      r_RESET = 1'b0;
      pn = 0;
      p_done = 1'b0;
      while (!p_done && pn < (64 * (limit + 1) + 10)) begin
        @(posedge sysclk);
        #1;
        pn = pn + 1;
        if (POWFAILN === 1'b1) p_done = 1'b1;
      end
      chk("PF_MS20_EDGE", (p_done && (pn == 64 * (limit + 1))) ? 1'b1 : 1'b0, 1'b1);
      step_check;
    end
  endtask

  // RTC fire-timing test: pulse CLRTIN, then count sysclk edges to the fire.
  integer fn;
  reg f_fired;
  task rtc_fire_test(input [20:0] limit);
    begin
      @(negedge sysclk);
      r_CLRTIN = 1'b0;
      ev_clrti_assert;
      repeat (3) @(negedge sysclk);
      r_CLRTIN = 1'b1;
      fn = 0;
      f_fired = 1'b0;
      while (!f_fired && fn < (limit + 21'd10)) begin
        @(posedge sysclk);
        #1;
        fn = fn + 1;
        if (dut.s_rtc_n === 1'b0) f_fired = 1'b1;
      end
      chk("RTC_FIRE_EDGE", (f_fired && (fn == limit + 1)) ? 1'b1 : 1'b0, 1'b1);
      // P3: latched until cleared
      repeat (60) @(posedge sysclk);
      #1;
      chk("RTC_LATCHED", dut.s_rtc_n, 1'b0);
      step_check;
    end
  endtask

  // ------------------------------------------------------------------- soak
  reg [31:0] lfsr;
  function [31:0] xnext(input [31:0] x);
    reg [31:0] y;
    begin
      y = x ^ (x << 13);
      y = y ^ (y >> 17);
      y = y ^ (y << 5);
      xnext = y;
    end
  endfunction

  integer i, act, k;
  reg soak_teste;

  initial begin
    checks = 0;
    errors = 0;
    tb_lim20 = TB_LIM20;
    tb_lim5  = TB_LIM5;

    // idle input levels
    sys_rst_n_r = 1'b0;
    r_BDRY50N = 1'b1;
    r_CLOSC = 1'b0;
    r_CLRTIN = 1'b1;
    r_CONTINUEN = 1'b1;
    r_EMCLN = 1'b1;
    r_LOADN = 1'b1;
    r_POWSENSE = 1'b0;
    r_PRQN = 1'b1;
    r_PWCL = 1'b1;    // the board's power-on circuit: high in reset
    r_REFN = 1'b1;
    r_RESET = 1'b0;
    r_RTOSC = 1'b0;
    r_SEL5MSN = 1'b1;
    r_SSTOPN = 1'b1;
    r_STARTN = 1'b1;
    r_STOPN = 1'b1;
    r_TESTE = 1'b0;

    // model init (aligned by the power-up sequence below)
    m_stp_q = 1'b0; m_stp_qb = 1'b1;
    m_esl_q = 1'b0; m_esl_qb = 1'b1;
    m_lod_q = 1'b0; m_lod_qb = 1'b1;
    m_rst_q = 1'b0; m_rst_qb = 1'b1;
    m_con_q = 1'b0; m_con_qb = 1'b1;
    m_a572_q = 1'b0;
    m_clr_q = 1'b1; m_clr_qb = 1'b0;
    m_ms20_cnt = 21'd0;
    m_pf_rtosc_d = 1'b0;
    m_pf_cnt = 6'd0;
    m_powfail = 1'b1;
    m_q633 = 1'b0;
    m_q629 = 1'b0;
    m_cnt6 = 6'd0;
    m_refrq_n = 1'b1;
    m_a631 = 1'b1;
    m_rtc_cnt = 21'd0;
    m_rtc_n = 1'b1;

    // ------------------------------------------------- A. power-up sequence
    repeat (2) @(negedge sysclk);
    r_CLOSC = 1'b1;   // CLOSC high briefly at power-on (clears the chain X)
    r_RESET = 1'b1;
    ev_closc_assert;
    m_cnt6 = 6'd0;
    repeat (4) @(negedge sysclk);
    // Deterministic F617 init: one REFN and one BDRY50N pulse while in reset
    r_REFN = 1'b0;
    m_refrq_n = 1'b1;
    repeat (2) @(negedge sysclk);
    r_REFN = 1'b1;
    r_BDRY50N = 1'b0;
    m_a631 = 1'b1;
    repeat (2) @(negedge sysclk);
    r_BDRY50N = 1'b1;
    step_check;  // in-reset, CLOSC+RESET high: CLEAR=1, MCL=1, IDBx=1
    // explicit reset-window landmarks
    chk("PU_CLEAR", CLEAR, 1'b1);
    chk("PU_MCL", MCL, 1'b1);
    chk("PU_IDB2", IDB2, 1'b1);
    chk("PU_IDB1", IDB1, 1'b1);
    chk("PU_IDB0", IDB0, 1'b1);
    chk("PU_POWFAILN", POWFAILN, 1'b0);   // PWCL is high: POWFAIL is set
    @(negedge sysclk);
    r_CLOSC = 1'b0;
    r_RESET = 1'b0;
    step_check;
    @(negedge sysclk);
    sys_rst_n_r = 1'b1;
    step_check;
    // P1: the FPGA reset is over and CLEAR goes on (A569 holds it)
    chk("PU_CLEAR_HELD", CLEAR, 1'b1);
    chk("PU_MCL_HELD", MCL, 1'b1);
    // P2: CLEAR has set the STOP flag (A580 -> A571)
    chk("PU_STPN", STPN, 1'b0);
    @(negedge sysclk);
    r_PWCL = 1'b0;                        // the power-on circuit lets go
    step_check;
    chk("PU_CLEAR_NOPWCL", CLEAR, 1'b1);  // S of A569 is held by the STOP flag
    chk("PU_PF_NOPWCL", POWFAILN, 1'b0);
    // the divider: CLEAR lasts until its carry (count 63 -> 0)
    pf_run_to(6'd63);
    chk("PU_CLEAR_63", CLEAR, 1'b1);
    chk("PU_POWFAILN_63", POWFAILN, 1'b0);
    pf_one;                               // the carry
    chk("PU_PF_CARRY", POWFAILN, 1'b1);
    chk("PU_CLEAR0", CLEAR, 1'b0);
    chk("PU_MCL0", MCL, 1'b0);
    pf_done;
    // ESLOAD~ was high all the time (PWCL, then stopped): no RESTART flag
    chk("PU_RSTFLAG", dut.s_rst_n, 1'b1);
    chk("PU_STPN_AFTER", STPN, 1'b0);     // the machine is left stopped
    // CLRTIN clears lrst and the RESTART flag in every build
    clrtin_pulse;
    chk("PU_RSTCLR", dut.s_rst_n, 1'b1);

    // --------------------------------------------------- B. flag directed
    // START: clear the STOP flag -> running (STPN=1)
    npulse(0);
    chk("B_RUN_STPN", STPN, 1'b1);
    chk("B_ESLOADN", dut.s_esload_n, 1'b0);  // running arms ESLOAD (S=STPN)
    // STOP: set the STOP flag
    npulse(1);
    chk("B_STOP_STPN", STPN, 1'b0);
    // SSTOP also sets it (after a re-start)
    npulse(0);
    npulse(2);
    chk("B_SSTOP_STPN", STPN, 1'b0);
    // LOAD latches only while stopped (a579n=0)
    npulse(3);
    chk("B_LOD_IDB2", IDB2, 1'b1);
    chk("B_LOD_IDB1", IDB1, 1'b0);
    chk("B_LOD_IDB0", IDB0, 1'b0);
    // starting the machine clears the LOAD flag (stp -> 0 -> a579n=1)
    npulse(0);
    chk("B_LODCLR_IDB2", IDB2, 1'b0);
    // LOAD while running does NOT latch (S&R -> QB=1, then R-only reset)
    npulse(3);
    chk("B_LODRUN_IDB2", IDB2, 1'b0);
    // CONTINUE latches while stopped: IDB2 + IDB0 code
    npulse(1);
    npulse(4);
    chk("B_CON_IDB2", IDB2, 1'b1);
    chk("B_CON_IDB0", IDB0, 1'b1);
    npulse(0);  // clears CONTINUE flag
    chk("B_CONCLR_IDB2", IDB2, 1'b0);
    // PRQ code: IDB1 while no conn/lod flag
    @(negedge sysclk);
    r_PRQN = 1'b0;
    step_check;
    chk("B_PRQ_IDB1", IDB1, 1'b1);
    chk("B_PRQ_PANN", PANN, 1'b0);
    @(negedge sysclk);
    r_PRQN = 1'b1;
    step_check;
    // EMCLN master clear: all IDB codes + PANN, flags wiped
    npulse(1);
    npulse(3);  // set a flag to be wiped
    @(negedge sysclk);
    r_EMCLN = 1'b0;
    step_check;
    chk("B_MCL", MCL, 1'b1);
    chk("B_MCL_IDB2", IDB2, 1'b1);
    chk("B_MCL_IDB1", IDB1, 1'b1);
    chk("B_MCL_IDB0", IDB0, 1'b1);
    chk("B_MCL_PANN", PANN, 1'b0);
    @(negedge sysclk);
    r_EMCLN = 1'b1;
    step_check;
    chk("B_MCLREL_IDB2", IDB2, 1'b0);  // LOAD flag was wiped by MCL
    // Warm restart: run, then the FPGA reset as the board gives it (P1)
    npulse(0);
    chk("B_WARM_ESL", dut.s_esload_n, 1'b0);
    warm_rst_pulse;
    chk("B_WARM_CLEAR", CLEAR, 1'b1);     // CLEAR goes on after the reset
    chk("B_WARM_STPN", STPN, 1'b0);
    pf_end_clear;
    chk("B_WARM_CLEAR0", CLEAR, 1'b0);
    chk("B_WARM_RST", dut.s_rst_n, 1'b1);
    chk("B_WARM_IDB2", IDB2, 1'b0);
    clrtin_pulse;
    chk("B_WARMCLR_RST", dut.s_rst_n, 1'b1);
    // PWCL while running (the master clear line, command LCS): CLEAR, the
    // machine stops, ESLOADN is forced high (S&R row on A570, P4)
    npulse(0);
    chk("B_PWCL_RUN", STPN, 1'b1);
    @(negedge sysclk);
    r_PWCL = 1'b1;
    step_check;
    chk("B_PWCL_ESL", dut.s_esload_n, 1'b1);
    chk("B_PWCL_POWFAILN", POWFAILN, 1'b0);
    chk("B_PWCL_CLEAR", CLEAR, 1'b1);
    chk("B_PWCL_MCL", MCL, 1'b1);
    chk("B_PWCL_STPN", STPN, 1'b0);
    @(negedge sysclk);
    r_PWCL = 1'b0;
    step_check;
    chk("B_PWCLREL_ESL", dut.s_esload_n, 1'b1);  // stopped: S=STPN=0, holds
    chk("B_PWCLREL_CLEAR", CLEAR, 1'b1);         // until the divider's carry
    pf_end_clear;
    chk("B_PWCLEND_CLEAR", CLEAR, 1'b0);
    chk("B_PWCLEND_PF", POWFAILN, 1'b1);
    chk("B_PWCLEND_RST", dut.s_rst_n, 1'b1);     // no RESTART flag
    chk("B_PWCLEND_STPN", STPN, 1'b0);           // left stopped
    // POWSENSE while running (the supply fails): POWFAIL at once, no CLEAR
    // while the machine runs; CLEAR when it has stopped; when the power is
    // back and the divider has counted, CLEAR ends and the RESTART flag is
    // set (ESLOADN was low: the machine ran when the power went)
    npulse(0);
    chk("B_PF_ESL", dut.s_esload_n, 1'b0);
    @(negedge sysclk);
    r_POWSENSE = 1'b1;
    step_check;
    chk("B_PF_POWFAILN", POWFAILN, 1'b0);
    chk("B_PF_NOCLEAR", CLEAR, 1'b0);
    chk("B_PF_STPN", STPN, 1'b1);
    npulse(1);                                   // the machine stops
    chk("B_PF_CLEAR", CLEAR, 1'b1);
    chk("B_PF_ESL_HELD", dut.s_esload_n, 1'b0);
    @(negedge sysclk);
    r_POWSENSE = 1'b0;
    step_check;
    chk("B_PF_CLEAR_HELD", CLEAR, 1'b1);
    pf_end_clear;
    chk("B_PFEND_CLEAR", CLEAR, 1'b0);
    chk("B_PFEND_POWFAILN", POWFAILN, 1'b1);
    chk("B_PFEND_RST", dut.s_rst_n, 1'b0);       // RESTART flag
    clrtin_pulse;
    chk("B_PFCLR_RST", dut.s_rst_n, 1'b1);
    npulse(0);                                   // running again for the RTC part

    // ----------------------------------------------------------- C. RTC
    // static limit checks (divider-length arithmetic, both SEL5MSN values)
    chk("C_LIM20", (dut.s_rtc_limit === TB_LIM20) ? 1'b1 : 1'b0, 1'b1);
    @(negedge sysclk);
    r_SEL5MSN = 1'b0;
    #1;
    chk("C_LIM5", (dut.s_rtc_limit === TB_LIM5) ? 1'b1 : 1'b0, 1'b1);
    @(negedge sysclk);
    r_SEL5MSN = 1'b1;
    step_check;
`ifdef TB_DO_FIRE
    // machine running, RTC armed: fire at limit+1 edges, then PANN=0
    rtc_fire_test(TB_LIM20);
    chk("C_FIRE_PANN", PANN, 1'b0);   // level-13 request line via A592
    clrtin_pulse;                      // CLRTIN re-arms
    chk("C_REARM_PANN", PANN, 1'b1);
    chk("C_REARM_RTCN", dut.s_rtc_n, 1'b1);
    // 5 ms path
    @(negedge sysclk);
    r_SEL5MSN = 1'b0;
    rtc_fire_test(TB_LIM5);
    // RESET (RESCL) also re-arms
    reset_pulse;
    chk("C_RESCL_RTCN", dut.s_rtc_n, 1'b1);
    @(negedge sysclk);
    r_SEL5MSN = 1'b1;
    step_check;
`ifndef VERILATOR_SIM
    pf_ms20_test(TB_LIM20);            // the power-fail divider on MS20
`endif
`endif
`ifdef VERILATOR_SIM
    // runtime-tunable period regs (public_flat_rw pair): poke and re-measure
    @(negedge sysclk);
    dut.s_rtc_20ms_var = 21'd97;
    tb_lim20 = 21'd97;
    #1;
    chk("C_POKE20_LIM", (dut.s_rtc_limit === 21'd97) ? 1'b1 : 1'b0, 1'b1);
    rtc_fire_test(21'd97);
    pf_ms20_test(21'd97);              // the power-fail divider on MS20
    @(negedge sysclk);
    dut.s_rtc_5ms_var = 21'd25;
    tb_lim5 = 21'd25;
    r_SEL5MSN = 1'b0;
    #1;
    chk("C_POKE5_LIM", (dut.s_rtc_limit === 21'd25) ? 1'b1 : 1'b0, 1'b1);
    rtc_fire_test(21'd25);
    // restore build defaults
    @(negedge sysclk);
    dut.s_rtc_20ms_var = TB_LIM20;
    dut.s_rtc_5ms_var  = TB_LIM5;
    tb_lim20 = TB_LIM20;
    tb_lim5  = TB_LIM5;
    r_SEL5MSN = 1'b1;
    clrtin_pulse;
`endif
    clrtin_pulse;  // leave the RTC re-armed for the rest of the run

    // ------------------------------------------- D. TOUT directed script
    // known phase: chain cleared, request/monitor flops set
    closc_pulse;
    refn_pulse;
    bdry_pulse;
    chk("D_INIT_TOUT", TOUT, 1'b0);
    chk("D_INIT_REFRQN", REFRQN, 1'b1);
    rtosc_rise_t;                       // q633=1, rfclk=0
    chk("D_S1_TOUT", TOUT, 1'b0);
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk rise 1: request raised
    chk("D_S2_REFRQN", REFRQN, 1'b0);
    chk("D_S2_TOUT", TOUT, 1'b0);
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk low half: grace period
    chk("D_S3_TOUT", TOUT, 1'b0);
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk rise 2: unacked -> A631=0
    chk("D_S4_TOUT", TOUT, 1'b0);       // still masked by rfclk=1
    chk("D_S4_REFRQN", REFRQN, 1'b0);
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk falls: TIMEOUT
    chk("D_S5_TOUT", TOUT, 1'b1);
    // BDRY50N clears TOUT immediately
    bdry_pulse;
    chk("D_BDRY_TOUT", TOUT, 1'b0);
    // periodic re-assert: next rfclk cycle re-arms and re-fires
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk rise: A631 <= 0 again
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk low: TOUT again
    chk("D_S7_TOUT", TOUT, 1'b1);
    // REFN ack: does not clear TOUT immediately...
    refn_pulse;
    chk("D_ACK_TOUT", TOUT, 1'b1);
    // ...but the next rfclk rise loads A631=1 and the cycle stays clean
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk rise: A631 <= 1, new request
    chk("D_S8_TOUT", TOUT, 1'b0);
    rtosc_fall_t;
    rtosc_rise_t;                       // rfclk low: no timeout (A631=1)
    chk("D_S9_TOUT", TOUT, 1'b0);
    // recreate TOUT, then CLOSC clears it (forces rfclk=1)
    rtosc_fall_t;
    rtosc_rise_t;                       // rise: A631 <= 0
    rtosc_fall_t;
    rtosc_rise_t;                       // low: TOUT
    chk("D_S10_TOUT", TOUT, 1'b1);
    closc_pulse;
    chk("D_CLOSC_TOUT", TOUT, 1'b0);
    @(negedge sysclk);
    r_RTOSC = 1'b0;
    step_check;

    // ------------------------------------------------ E. divider sweep
    // free-running, no acks: TESTO=/64, PANOSC=/4, TOUT periodic
    for (i = 0; i < 130; i = i + 1) begin
      rtosc_rise_t;
      rtosc_fall_t;
    end
    // acked refresh cadence: REFN pulse every 4 RTOSC rises - no TOUT
    for (i = 0; i < 32; i = i + 1) begin
      rtosc_rise_t;
      rtosc_fall_t;
      if ((i % 4) == 3) begin
        refn_pulse;
        chk("E_ACK_TOUT", TOUT, 1'b0);
      end
    end

    // ------------------------------------------------------- F. hold
    repeat (100) @(negedge sysclk);
    step_check;
    repeat (100) @(negedge sysclk);
    step_check;

    // ------------------------------------------------------- G. soak
    lfsr = 32'h9C0FFEE1;
    for (i = 0; i < 4000; i = i + 1) begin
      lfsr = xnext(lfsr);
      act  = lfsr % 19;
      case (act)
        0: begin
          @(negedge sysclk);
          if (r_RTOSC) r_RTOSC = 1'b0;
          else begin
            r_RTOSC = 1'b1;
            ev_rtosc_rise;
          end
        end
        1: begin
          @(negedge sysclk);
          r_REFN = 1'b0;
          m_refrq_n = 1'b1;
          repeat (2) @(negedge sysclk);
          r_REFN = 1'b1;
        end
        2: begin
          @(negedge sysclk);
          r_BDRY50N = 1'b0;
          m_a631 = 1'b1;
          repeat (2) @(negedge sysclk);
          r_BDRY50N = 1'b1;
        end
        3: begin
          @(negedge sysclk);
          r_STARTN = 1'b0;
          repeat (2) @(negedge sysclk);
          r_STARTN = 1'b1;
        end
        4: begin
          @(negedge sysclk);
          r_STOPN = 1'b0;
          repeat (2) @(negedge sysclk);
          r_STOPN = 1'b1;
        end
        5: begin
          @(negedge sysclk);
          r_SSTOPN = 1'b0;
          repeat (2) @(negedge sysclk);
          r_SSTOPN = 1'b1;
        end
        6: begin
          @(negedge sysclk);
          r_LOADN = 1'b0;
          repeat (2) @(negedge sysclk);
          r_LOADN = 1'b1;
        end
        7: begin
          @(negedge sysclk);
          r_CONTINUEN = 1'b0;
          repeat (2) @(negedge sysclk);
          r_CONTINUEN = 1'b1;
        end
        8: begin
          @(negedge sysclk);
          r_EMCLN = 1'b0;
          repeat (2) @(negedge sysclk);
          r_EMCLN = 1'b1;
        end
        9: begin
          @(negedge sysclk);
          r_PRQN = ~r_PRQN;
        end
        10: begin
          @(negedge sysclk);
          r_CLRTIN = 1'b0;
          ev_clrti_assert;
          repeat (2) @(negedge sysclk);
          r_CLRTIN = 1'b1;
        end
        11: begin
          @(negedge sysclk);
          r_TESTE = ~r_TESTE;
        end
        12: begin
          @(negedge sysclk);
          r_SEL5MSN = ~r_SEL5MSN;
        end
        13: begin
          @(negedge sysclk);
          r_PWCL = ~r_PWCL;
        end
        14: begin
          @(negedge sysclk);
          r_CLOSC = 1'b1;
          ev_closc_assert;
          repeat (2) @(negedge sysclk);
          r_CLOSC = 1'b0;
        end
        15: begin
          @(negedge sysclk);
          r_RESET = 1'b1;
          m_cnt6 = 6'd0;
          repeat (2) @(negedge sysclk);
          r_RESET = 1'b0;
        end
        16: begin
          @(negedge sysclk);
          sys_rst_n_r = 1'b0;
          repeat (2) @(negedge sysclk);
          sys_rst_n_r = 1'b1;
        end
        17: begin
          @(negedge sysclk);
          r_POWSENSE = ~r_POWSENSE;
        end
        18: begin
          // 70 clocks for the power-fail divider through the test path, so a
          // CLEAR made by the soak ends (TESTE goes back to what it was)
          if (r_RTOSC) begin
            @(negedge sysclk);
            r_RTOSC = 1'b0;
          end
          soak_teste = r_TESTE;
          @(negedge sysclk);
          r_TESTE = 1'b1;
          for (k = 0; k < 70; k = k + 1) begin
            @(negedge sysclk);
            r_RTOSC = 1'b1;
            ev_rtosc_rise;
            repeat (2) @(negedge sysclk);
            r_RTOSC = 1'b0;
            @(negedge sysclk);
          end
          r_TESTE = soak_teste;
        end
      endcase
      step_check;
    end

    // --------------------------------------------------------- verdict
    $display("checks=%0d errors=%0d (expected %0d)", checks, errors, EXPECTED_CHECKS);
    if (errors == 0 && checks == EXPECTED_CHECKS)
      $display("TB_RESULT: PASS (%0d checks)", checks);
    else
      $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule
