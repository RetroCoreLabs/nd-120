/**************************************************************************
** ND120 DGA                                                             **
** DECODE/DGA/POW                                                        **
**                                                                       **
**  Page 8 DECODE - DECODE_DGA_POW- Sheet 1 of 3                         **
**  Page 9 DECODE - DECODE_DGA_POW- Sheet 2 of 3                         **
**  Page 10 DECODE - DECODE_DGA_POW- Sheet 3 of 3                        **
**                                                                       **
** Last reviewed: 2-FEB-2025                                             **
** Ronny Hansen                                                          **
**                                                                       **
** FPGA changes:                                                         **
**  - sys_rst_n added: forces all F595 RS latches to idle (Q=0,Qn=1)    **
**    during FPGA reset, preventing boot lockup from uninitialized state **
**  - The power-fail chain (A607, A611, A601, A596, A602, A593, A594,   **
**    A591, A605, A600, A588) and the CLEAR latch (A578, A569) of        **
**    sheets 1 and 2 are clocked by sysclk here (no clock made from a    **
**    signal). CLEAR is the latch A569, and also the FPGA reset: while   **
**    sys_rst_n is low CLEAR is active. See "CLEAR and POWFAIL" below.   **
**  - RTC counter replaced with synchronous sysclk counter (A577 was    **
**    the original D_FF; A623/A619/A624/A616/A618/A617/A625 chain was   **
**    unreliable in FPGA fabric due to cascaded data-signal clocks).     **
**  - VERILATOR_SIM: short RTC count (8192/2048 cycles) for fast sim.   **
**    Matches original TESTE=1 F714-chain effective period (~8K cycles). **
**    Fast enough for simulation, slow enough for instruction verify.    **
**    FPGA: real 20ms/5ms count at 100 MHz.                             **
***************************************************************************/

module DECODE_DGA_POW (
    // System
    input sysclk,      // System clock (for F595 synchronous RS latch on FPGA)
    input sys_rst_n,   // FPGA system reset (active-low): forces latches to idle, pulses CLEAR
    // Inputs
    input BDRY50N,    //! Bus Data Ready (Delayed 50ns) (from BIF_5.BDRY50_n)
    input CLOSC,        //! Clear Oscillator signal (From IO_DCD_38) - High briefly at power-on then 0
    input CLRTIN,       //! Clear Real Time Clock
    input CONTINUEN,    //! Continue Enable
    input EMCLN,        //! Enable Master Clear
    input LOADN,        //! Load
    input POWSENSE,     //! Power Sense: 1 = the supply is failing. Sets POWFAIL and holds the power-fail divider at 0
    input PRQN,         //! Panel Request
    input PWCL,         //! Power clear: 1 = master clear asked for (power-on, the master clear line SWMCL~ of the A plug, or microcode command LCS). Sets POWFAIL
    input REFN,         //! Refresh
    input RESET,        //! Reset
    input RTOSC,        //! Real Time Oscillator
    input SEL5MSN,  //! Select 5ms (if active will trigger RTC after 5ms, not 20ms)
    input SSTOPN,   //! Set Stop Flip-Flop
    input STARTN,   //! Start
    input STOPN,    //! Stop
    input TESTE,    //! Test Enable

    // Outputs
    output CLEAR,     //! Clear signal
    output IDB0,      //! IDB 0
    output IDB1,      //! IDB 1
    output IDB2,      //! IDB 2
    output MCL,       //! Master Clear
    output PANN,      //! Panel Interrupt Vector
    output PANOSC,    //! Panel Oscillator
    output POWFAILN,  //! Power Fail, 0 = active: from POWSENSE or PWCL until the next carry of the power-fail divider (A600)
    output REFRQN,    //! Refresh Request
    output STPN,      //! Stop
    output TESTO,     //! Test Output
    output TOUT       //! Time Out
);

  /*******************************************************************************
   ** The wires are defined here                                                 **
   *******************************************************************************/
  wire a580_nand_out;
  wire a590_nand_out;
  wire a592_nand_out;
  wire a597_nand_out;
  wire a598_nand_out;
  wire a599_nand_out;
  wire a609_nand_out;
  wire s_a579_out_n;
  wire s_a616_q;
  wire s_a617_q_n;
  wire s_a618_q_n;
  wire s_a618_q;
  wire s_a620_y;
  wire s_a621_q_n;
  wire s_a622_q_n;
  wire s_a623_q_n;
  wire s_a624_q_n;
  wire s_a626_q_n;
  wire s_a627_q_n;
  wire s_a631_q;
  wire s_a632_q_n;
  wire s_a634_q_n;
  wire s_bdry50_n;
  wire s_clear_n;
  wire s_clear;
  wire s_closc;
  wire s_clrti_n;
  wire s_clrti;
  wire s_conn_n;
  wire s_conn;
  wire s_continue_n;
  wire s_continue;
  wire s_emcl_n;
  wire s_esload_n;
  wire s_gnd;
  wire s_idb0;
  wire s_idb1;
  wire s_idb2;
  wire s_load_n;
  wire s_load;
  wire s_lod_n;
  wire s_lrst;
  wire s_mcl_n;
  wire s_mcl;
  wire s_pan_n;
  wire s_panosc;
  wire s_powfail_n;
  wire s_powfail;
  wire s_powsense;
  wire s_pows_n;
  wire s_a578_out;
  wire s_a569_qb;
  wire s_prq_n;
  wire s_prq;
  wire s_pwcl_n;
  wire s_pwcl;
  wire s_ref_n;
  wire s_refrq_n;
  wire s_rescl_n;
  wire s_rescl;
  wire s_reset;
  wire s_rfclk;
  wire s_rst_n;
  wire s_rtc_n;
  wire s_rtc;
  wire s_rtosc;
  wire s_sel5ms_n;
  wire s_sstop_n;
  wire s_start_n;
  wire s_start;
  wire s_stop_n;
  wire s_stp_n;
  wire s_stp;
  wire s_test_enable;
  wire s_testo;
  wire s_tout;
  wire s_vcc;
  wire s_zz0;
  wire s_zz1;

  /*******************************************************************************
   ** Here all input connections are defined                                     **
   *******************************************************************************/
  assign s_bdry50_n = BDRY50N;
  assign s_closc = CLOSC;
  assign s_clrti_n = CLRTIN;
  assign s_continue_n = CONTINUEN;
  assign s_emcl_n = EMCLN;
  assign s_load_n = LOADN;
  assign s_powsense = POWSENSE;
  assign s_prq_n = PRQN;
  assign s_pwcl = PWCL;
  assign s_ref_n = REFN;
  assign s_reset = RESET;
  assign s_rtosc = RTOSC;
  assign s_sel5ms_n = SEL5MSN;
  assign s_sstop_n = SSTOPN;
  assign s_start_n = STARTN;
  assign s_stop_n = STOPN;
  assign s_test_enable = TESTE;

  /*******************************************************************************
   ** Here all output connections are defined                                    **
   *******************************************************************************/
  assign CLEAR = s_clear;
  assign IDB0 = s_idb0;
  assign IDB1 = s_idb1;
  assign IDB2 = s_idb2;
  assign MCL = s_mcl;
  assign PANN = s_pan_n;
  assign PANOSC = s_panosc;
  assign POWFAILN = s_powfail_n;
  assign REFRQN = s_refrq_n;
  assign STPN = s_stp_n;
  assign TESTO = s_testo;
  assign TOUT = s_tout;

  /*******************************************************************************
   ** Here all in-lined components are defined                                   **
   *******************************************************************************/

  // Ground and power
  assign s_gnd = 1'b0;
  assign s_vcc = 1'b1;

  // A588 (F101): POWFAIL~ = NOT POWFAIL
  assign s_powfail_n = ~s_powfail;

  // NOT Gate's
  assign s_clear = ~s_clear_n;
  assign s_clrti = ~s_clrti_n;
  assign s_conn = ~s_conn_n;
  assign s_continue = ~s_continue_n;
  assign s_load = ~s_load_n;
  assign s_mcl_n = ~s_mcl;
  assign s_prq = ~s_prq_n;
  assign s_pwcl_n = ~s_pwcl;
  assign s_rtc = ~s_rtc_n;
  assign s_start = ~s_start_n;

  /*******************************************************************************
   ** Here all normal components are defined                                     **
   *******************************************************************************/

  // A597 NAND_GATE_3_INPUTS
  assign a597_nand_out = ~(s_conn_n & s_lod_n & s_prq);

  //A609 NAND_GATE_3_INPUTS
  assign a609_nand_out = ~(s_conn_n & s_lod_n & s_zz0);

  // A598 NAND_GATE
  assign a598_nand_out = ~(s_rst_n & s_conn);

  // A599 NAND_GATE_4_INPUTS
  assign a599_nand_out = ~(s_rtc & s_prq_n & s_lod_n & s_rst_n);

  // A590 NAND_GATE_3_INPUTS
  assign a590_nand_out = ~(s_zz0 & s_lod_n & s_rst_n);

  // A580 NAND_GATE_3_INPUTS
  assign a580_nand_out = ~(s_sstop_n & s_clear_n & s_stop_n);

  // A606 NAND_GATE_4_INPUTS
  assign s_idb2 = ~(s_lod_n & s_conn_n & s_rst_n & s_mcl_n);

  //A592 NAND_GATE_8_INPUTS
`ifdef TANG_NO_RTC_PAN
  // DIAGNOSTIC (masked-level-10 root cause): drop the RTC's contribution to the
  // PAN (panel/timing) request so the free-running RTC raises NO interrupt. If
  // the phantom macro-interrupt / PIL->10 wedge vanishes with this, the held RTC
  // PAN was the source (conkick already exonerated).
  assign a592_nand_out = ~(s_mcl_n & s_rst_n & s_conn_n & s_lod_n & s_zz1 & s_prq_n & 1'b1 & s_stp_n);
`else
  assign a592_nand_out = ~(s_mcl_n & s_rst_n & s_conn_n & s_lod_n & s_zz1 & s_prq_n & s_rtc_n & s_stp_n);
`endif

  // A603 NAND_GATE_4_INPUTS
  assign s_idb1 = ~(a597_nand_out & s_rst_n & s_mcl_n & a609_nand_out);

  // A604 NAND_GATE_4_INPUTS
  assign s_idb0 = ~(s_mcl_n & a598_nand_out & a599_nand_out & a590_nand_out);

  // A595 NAND_GATE
  assign s_pan_n = ~(s_sstop_n & a592_nand_out);

  //A573 NAND_GATE
  assign s_mcl = ~(s_emcl_n & s_clear_n);

  // A636 NOR GATE
  assign s_tout = ~(s_a631_q | s_rfclk);

  // A635 NOR_GATE
  assign s_rescl_n = ~(s_closc | s_reset);

  // A579 NAND_GATE_3_INPUTS
  assign s_a579_out_n = ~(s_mcl_n & s_clrti_n & s_stp);

  // A578 NAND_GATE
  assign s_a578_out = ~(s_stp_n & s_pwcl_n);

  // A611 NOR_GATE
  assign s_pows_n = ~(s_powsense | s_pwcl);

  // CLEAR~ is the latch A569 (below, "CLEAR and POWFAIL"); the FPGA reset
  // also gives CLEAR, at once.
  assign s_clear_n = sys_rst_n & s_a569_qb;

  J_K_FLIPFLOP #(
      .InvertClockEnable(0)
  ) A616 (
      .clock(s_a624_q_n),
      .j(s_a618_q_n),
      .k(s_vcc),
      .preset(s_gnd),
      .q(s_a616_q),
      .qBar(),
      .reset(s_rescl),
      .tick(1'b1)
  );

  J_K_FLIPFLOP #(
      .InvertClockEnable(0)
  ) A618 (
      .clock(s_a624_q_n),
      .j(s_a616_q),
      .k(s_vcc),
      .preset(s_gnd),
      .q(s_a618_q),
      .qBar(s_a618_q_n),
      .reset(s_rescl),
      .tick(1'b1)
  );

  J_K_FLIPFLOP #(
      .InvertClockEnable(0)
  ) A617 (
      .clock(s_a624_q_n),
      .j(s_a618_q),
      .k(s_a618_q),
      .preset(s_gnd),
      .q(),
      .qBar(s_a617_q_n),
      .reset(s_rescl),
      .tick(1'b1)
  );

`ifdef FPGA_FF_MODE
  // P4 (docs/plan-fix-unconstrained-clocks.md): CLEAR~ was A572's clock pin,
  // a clock made from a signal (Gowin auto-created a bogus 100MHz base clock
  // for it and could not analyze any path touching it). A572 takes ESLOAD~
  // on the sysclk edge at which CLEAR~ goes high instead; the async CLRTI
  // preset is kept.
  //
  // CLEAR~ goes high at the edge where the latch A569 holds CLEAR (QB low)
  // and its R input POWFAIL~ is high: the F595 gives QB = 1 for R = 1
  // whatever S is. The edge is taken from the latch's inputs, not from its
  // output one clock later, because the same CLEAR~ lets go of the R input
  // of the RESTART flag A574 (through MCL and A579): a capture one clock
  // late would leave A572's old value on the S input of A574 for that clock
  // and could set the RESTART flag at the end of a master clear.
  wire s_a572_clearn_rise = sys_rst_n & ~s_a569_qb & s_powfail_n;

  reg r_a572_q = 1'b0;  // q starts 0 -> s_lrst (qBar) starts 1, as the original
  always @(posedge sysclk or posedge s_clrti) begin
    if (s_clrti) r_a572_q <= 1'b1;
    else if (s_a572_clearn_rise) r_a572_q <= s_esload_n;
  end
  assign s_lrst = ~r_a572_q;
`else
  D_FLIPFLOP #(.ACTIVE_ASYNC(1),
      .InvertClockEnable(0)
  ) A572 (
      .clock(s_clear_n),
      .d(s_esload_n),
      .preset(s_clrti),
      .q(),
      .qBar(s_lrst),
      .reset(s_zz0),  //negated zz1
      .tick(1'b1)
  );
`endif

  // A577: RTC (Real Time Clock) — synchronous sysclk counter replaces the
  // F714/JK ripple chain (A623->A619->A624->A616/A618/A617 chain) which uses
  // cascaded data-signal clocks unreliable in FPGA fabric.
  //
  // Simulation: short count (256 cycles) so boot completes quickly.
  // FPGA: real-time 20ms/5ms count at 100MHz.
  // BOARD_CLK_FREQ: actual frequency of sysclk in Hz. Every board build sets
  // it with its clock (build-defines.md), and every simulation sets 39321600
  // (the 3202D crystal). There is NO default any more: the refresh clock
  // RTOSC is made from it (IO_DCD_38.v), so refresh and the bus time-out
  // would silently run at the wrong speed under a guessed value. A build
  // without it stops with the reason in the module name below.
`ifndef BOARD_CLK_FREQ
  BOARD_CLK_FREQ_IS_NOT_DEFINED__EVERY_BUILD_MUST_SET_IT_IN_HZ__SIMULATIONS_USE_39321600 u_no_board_clk_freq ();
  `define BOARD_CLK_FREQ 39321600  // only so the lines below parse; the build has already failed
`endif

`ifdef RTC_REAL_PERIOD
  // Force the REAL board-clock period even in a Verilator build - used to
  // reproduce FPGA real-time behavior (OPCOM output pacing) in simulation.
  localparam RTC_20MS = (`BOARD_CLK_FREQ / 50) - 1;    // 20 ms
  localparam RTC_5MS  = (`BOARD_CLK_FREQ / 200) - 1;   // 5 ms
`elsif VERILATOR_SIM
  // Original TESTE=1 F714 chain: RTOSC(period=256cyc) -> /2(A624) -> /8(A616/A618/A617) -> /2(A577) ~ 8192 sysclk per interrupt
  // 256 was too fast (32x) - instruction verify programs couldn't execute enough instructions per RTC period
  //
  // RTC_SIM_20MS: optional build-time override of the simulation RTC period, in
  // sysclk cycles (RTC_5MS tracks it at 1/4, preserving the 4:1 ratio). Used to
  // study rate-sensitive software: the TPE INSTRUCTION verifier's init sweep
  // clears each IDENT level and re-reads it, and at the 8192 default the RTC
  // re-asserts level 13 (IOC bit3) inside that clear-verify window. Leave it
  // undefined for the historical 8192 baseline - all golden traces assume it.
  // Scale ND120_SEND_GAP in the probe/harness with this value: OPCOM input is
  // serviced once per RTC tick, so a longer period drops typed characters.
`ifdef RTC_SIM_20MS
  localparam RTC_20MS = 21'd`RTC_SIM_20MS;
  localparam RTC_5MS  = 21'd`RTC_SIM_20MS / 21'd4;
`else
  localparam RTC_20MS = 21'd8192;   // Matches original ~8K-cycle period (TESTE=1 baseline)
  localparam RTC_5MS  = 21'd2048;   // Proportional (1/4 of 20ms)
`endif
`else
  // Derive from the real board clock. The old fixed 1_999_999 assumed 100 MHz;
  // on the Basys3 the CPU/board domain is 16.67 MHz, which stretched the
  // "20 ms" tick to ~120 ms - OPCOM output (one char per tick via MS20/MOPC)
  // crawled at ~8 chars/sec and the OS timebase ran 6x slow.
  localparam RTC_20MS = (`BOARD_CLK_FREQ / 50) - 1;    // 20 ms
  localparam RTC_5MS  = (`BOARD_CLK_FREQ / 200) - 1;   // 5 ms
`endif

  reg [20:0] s_rtc_cnt;
  reg        s_rtc_n_reg;

`ifdef VERILATOR_SIM
  // Harness-writable copies of the period, so the simulation RTC can be retuned
  // at RUNTIME (nd120_probe "rtc" command) rather than only at build time. The
  // boot itself is RTC-paced - OPCOM services one character per RTC tick - so a
  // build-time-only period multiplies boot time by the same factor (measured:
  // 8x period => boot still short of TPE> at 177M ticks vs 44M at the default).
  // Booting fast and slowing the clock down only for rate-sensitive software
  // avoids that. Initialised to the compiled-in values, so a run that never
  // pokes them is bit-identical to the old behaviour (golden traces unaffected).
  // The public_flat_rw attributes are REQUIRED: nothing in the RTL ever assigns
  // these, so without them Verilator constant-folds both away and the harness
  // has no member to write.
  reg [20:0] s_rtc_20ms_var /* verilator public_flat_rw */ = RTC_20MS;
  reg [20:0] s_rtc_5ms_var  /* verilator public_flat_rw */ = RTC_5MS;
  wire [20:0] s_rtc_limit = s_sel5ms_n ? s_rtc_20ms_var : s_rtc_5ms_var;
`else
  // Sized copies: RTC_20MS/RTC_5MS are 32-bit integer localparams, so selecting
  // between them directly would widen the conditional to 32 bits on a 21-bit net.
  localparam [20:0] RTC_20MS_S = RTC_20MS[20:0];
  localparam [20:0] RTC_5MS_S  = RTC_5MS[20:0];
  wire [20:0] s_rtc_limit = s_sel5ms_n ? RTC_20MS_S : RTC_5MS_S;
`endif

  always @(posedge sysclk) begin
    if (s_clrti) begin
      // Preset (re-arm): microcode cleared CLRTIN, restart the counter
      s_rtc_n_reg <= 1'b1;
      s_rtc_cnt   <= 21'd0;
    end else if (s_rescl) begin
      s_rtc_n_reg <= 1'b1;
      s_rtc_cnt   <= 21'd0;
    end else if (s_rtc_cnt >= s_rtc_limit) begin
      s_rtc_cnt   <= 21'd0;
      s_rtc_n_reg <= 1'b0;  // Fire RTC interrupt
    end else begin
      s_rtc_cnt   <= s_rtc_cnt + 21'd1;
    end
  end

  assign s_rtc_n = s_rtc_n_reg;

  // ---------------------------------------------------------------------------
  // CLEAR and POWFAIL (sheets 1 and 2)
  //
  // The circuit, as drawn:
  //   A607 (F112)  buffers POWSENSE.
  //   A611 (F202)  POWS~ = NOR(POWSENSE, PWCL).
  //   A600 (F617)  D = ground, C = A605 QB, SB = POWS~, RB = its own Q.
  //                Q = POWFAIL. Set by POWSENSE or PWCL; the next rising edge
  //                of A605 QB clocks the 0 in.
  //   A588 (F101)  POWFAIL~: the output POWFAILN and the R of A569.
  //   A601 (F571)  the divider's clock: MS20 (the 20 ms / 5 ms clock of
  //                sheet 3), or RTOSC when TESTE is high.
  //   A596, A602, A593, A594, A591, A605 (F714)
  //                six toggle stages, each clocked by the QB of the one
  //                before: a 6-bit binary up counter. R = POWSENSE,
  //                S = ground. A605 QB rises when it goes from 63 to 0.
  //   A578 (F302)  NAND(STP~, PWCL~).
  //   A569 (F595)  S = A578, R = POWFAIL~, G = high, QB = CLEAR~.
  //
  // What it does:
  //   - PWCL high (power-on, the master clear line, command LCS): POWFAIL is
  //     set; A569 has S = 1, R = 0 and gives CLEAR. CLEAR sets the stop flag
  //     (A580, A571), so S stays high after PWCL is gone. CLEAR lasts until
  //     the divider's next carry takes POWFAIL away: then S = 1, R = 1 and
  //     QB goes high.
  //   - POWSENSE high while the machine runs (STP~ = 1, PWCL = 0): POWFAIL is
  //     set (the power-fail interrupt), A569 has S = 0, R = 0 and holds: no
  //     CLEAR until the machine has stopped. The divider is held at 0, so
  //     POWFAIL lasts 64 MS20 periods after POWSENSE is gone.
  //
  // A600 with SB and RB both low: the cell library's table (F617,
  // "prohibition") gives Q = 0 for that. With RB wired to Q that table would
  // keep POWFAIL at 0 for ever once it is 0, and CLEAR has no other source
  // than this flip-flop, so the chip in the machine must let SB win. That is
  // what is written here. It follows from the drawing; it is not measured on
  // a chip.
  //
  // MS20: sheet 3 makes it by dividing RTOSC, free-running, reset only by
  // RESCL. This file replaced that divider and the RTC flip-flop A577 by one
  // counter that starts again at CLRTI (s_rtc_cnt above), so that counter is
  // no free-running MS20. r_ms20_cnt is that clock: the same period as the
  // RTC counter (s_rtc_limit + 1 system clocks), reset by RESCL only.
  //
  // FPGA reset: the real chip has no reset here. While sys_rst_n is low the
  // divider is held at 0, as POWSENSE does on the chip, and CLEAR is active.
  // PWCL is high then (the board's power-on circuit), so POWFAIL is set by
  // its own gate, and A569 is held in the state its inputs give it then
  // (S = 1, R = 0: CLEAR). After the reset CLEAR therefore lasts 64 MS20
  // periods: 1.28 s on a board, 64 * 8193 clocks in a simulator build.
  // ---------------------------------------------------------------------------
  reg  [20:0] r_ms20_cnt = 21'd0;
  wire        s_ms20_rise = (r_ms20_cnt >= s_rtc_limit);
  reg         r_pf_rtosc_d = 1'b0;
  wire        s_pf_rtosc_rise = s_rtosc & ~r_pf_rtosc_d;
  // A601: TESTE high selects RTOSC, else MS20
  wire        s_pf_t_rise = s_test_enable ? s_pf_rtosc_rise : s_ms20_rise;

  reg  [5:0]  r_pf_cnt = 6'd0;   // Q of A596 (bit 0) .. A605 (bit 5)
  wire        s_a605_qb_rise = s_pf_t_rise & (r_pf_cnt == 6'd63);
  reg         r_a600_q = 1'b1;   // POWFAIL; high while the supply comes up (PWCL)

  always @(posedge sysclk) begin
    r_pf_rtosc_d <= s_rtosc;

    if (s_rescl)          r_ms20_cnt <= 21'd0;
    else if (s_ms20_rise) r_ms20_cnt <= 21'd0;
    else                  r_ms20_cnt <= r_ms20_cnt + 21'd1;

    if (!sys_rst_n || s_powsense) r_pf_cnt <= 6'd0;  // F714 R
    else if (s_pf_t_rise)         r_pf_cnt <= r_pf_cnt + 6'd1;

    if (!s_pows_n)           r_a600_q <= 1'b1;       // F617 SB
    else if (s_a605_qb_rise) r_a600_q <= 1'b0;       // D = ground
  end

  assign s_powfail = r_a600_q;

  F595 #(
      .RESET_SET(1)
  ) A569 (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n),
      .H01_S (s_a578_out),
      .H02_R (s_powfail_n),
      .H03_G (s_zz1),
      .N01_Q (),
      .N02_QB(s_a569_qb)
  );


  /*******************************************************************************
   ** Here all sub-circuits are defined                                          **
   *******************************************************************************/

  // Connected all F091 (A637 and A613) to this F091
  F091 A613B (
      .N01(s_zz1),  // N01 = Always 1
      .N02(s_zz0)   // N02 = Always 0
  );

  F595 A570 (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n),
      .H01_S (s_stp_n),
      .H02_R (s_pwcl),
      .H03_G (s_zz1),
      .N01_Q (),
      .N02_QB(s_esload_n)
  );

  F595 A571 (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n),
      .H01_S (a580_nand_out),
      .H02_R (s_start),
      .H03_G (s_zz1),
      .N01_Q (s_stp),
      .N02_QB(s_stp_n)
  );

`ifdef FPGA_FF_MODE
  // P3 (docs/plan-fix-unconstrained-clocks.md): the F714/F617 RTOSC ripple
  // network made s_rfclk and the chain QBs register-driven clock roots.
  // Synchronous re-implementation on posedge sysclk:
  //  - A623/A632/A634/A621/A622/A619 toggle on the previous stage's QB rise
  //    (= Q fall) - exactly a 6-bit binary up counter stepped on the RTOSC
  //    rise (reset RESCL).
  //  - A633 (rfclk = QB) / A629 (panosc = QB) are /2 toggles (reset CLOSC).
  //  - A630/A631 (F617) clock on the rfclk rise with async active-low set;
  //    the rise is derived from the q633 NEXT value so a CLOSC-forced QB
  //    rise clocks them exactly like the original async network did.
  reg       r_rtosc_d = 1'b0;
  reg       r_q633 = 1'b0;     // A633 Q (s_rfclk  = QB = ~Q), reset CLOSC
  reg       r_q629 = 1'b0;     // A629 Q (s_panosc = QB = ~Q), reset CLOSC
  reg [5:0] r_cnt6 = 6'd0;     // A623/A632/A634/A621/A622/A619 chain, reset RESCL
  reg       r_refrq_n = 1'b0;  // A630 Q (F617: D=0,       C=rfclk, SB_n=s_ref_n)
  reg       r_a631_q = 1'b0;   // A631 Q (F617: D=refrq_n, C=rfclk, SB_n=s_bdry50_n)

  wire s_rtosc_rise = s_rtosc & ~r_rtosc_d;
  wire s_q633_next  = s_closc ? 1'b0 : (s_rtosc_rise ? ~r_q633 : r_q633);
  wire s_rfclk_rise = r_q633 & ~s_q633_next;  // rfclk = ~q633

  always @(posedge sysclk) begin
    r_rtosc_d <= s_rtosc;
    r_q633    <= s_q633_next;

    if (s_closc)           r_q629 <= 1'b0;
    else if (s_rfclk_rise) r_q629 <= ~r_q629;

    if (s_rescl)           r_cnt6 <= 6'd0;
    else if (s_rtosc_rise) r_cnt6 <= r_cnt6 + 6'd1;

    if (!s_ref_n)          r_refrq_n <= 1'b1;  // F617 async set
    else if (s_rfclk_rise) r_refrq_n <= 1'b0;  // D = 0

    if (!s_bdry50_n)       r_a631_q <= 1'b1;   // F617 async set
    else if (s_rfclk_rise) r_a631_q <= r_refrq_n;
  end

  assign s_rfclk    = ~r_q633;
  assign s_panosc   = ~r_q629;
  assign s_a623_q_n = ~r_cnt6[0];
  assign s_a632_q_n = ~r_cnt6[1];
  assign s_a634_q_n = ~r_cnt6[2];
  assign s_a621_q_n = ~r_cnt6[3];
  assign s_a622_q_n = ~r_cnt6[4];
  assign s_testo    = ~r_cnt6[5];
  assign s_refrq_n  = r_refrq_n;
  assign s_a631_q   = r_a631_q;
`else
  F714 A623 (
      .H01_T (s_rtosc),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a623_q_n)
  );

  F714 A633 (
      .H01_T (s_rtosc),
      .H02_R (s_closc),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_rfclk)
  );

  F714 A632 (
      .H01_T (s_a623_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a632_q_n)
  );

  F714 A629 (
      .H01_T (s_rfclk),
      .H02_R (s_closc),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_panosc)
  );

  F714 A634 (
      .H01_T (s_a632_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a634_q_n)
  );

  F714 A621 (
      .H01_T (s_a634_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a621_q_n)
  );

  F714 A622 (
      .H01_T (s_a621_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a622_q_n)
  );

  F617 A630 (
      .H01_D (s_zz0),
      .H02_C (s_rfclk),
      .H03_RB(s_vcc),
      .H04_SB(s_ref_n),
      .N01_Q (s_refrq_n),
      .N02_QB()
  );

  F617 A631 (
      .H01_D (s_refrq_n),
      .H02_C (s_rfclk),
      .H03_RB(s_vcc),
      .H04_SB(s_bdry50_n),
      .N01_Q (s_a631_q),
      .N02_QB()
  );

  F714 A619 (
      .H01_T (s_a622_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_testo)
  );
`endif

  F714 A627 (
      .H01_T (s_a617_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a627_q_n)
  );

  F714 A626 (
      .H01_T (s_a627_q_n),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a626_q_n)
  );

  F714 A624 (
      .H01_T (s_a620_y),
      .H02_R (s_rescl),
      .H03_S (s_gnd),
      .N01_Q (),
      .N02_QB(s_a624_q_n)
  );

  F571 A620 (
      .A(s_test_enable),
      .D0(s_testo),
      .D1(s_rtosc),
      .ENB_N(s_gnd),
      .Y(s_a620_y)
  );

  F103 A628 (
      .F_IN (s_rescl_n),
      .F_OUT(s_rescl)
  );

  F595 A576 (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n),
      .H01_S (s_load),
      .H02_R (s_a579_out_n),
      .H03_G (s_zz1),
      .N01_Q (),
      .N02_QB(s_lod_n)
  );

  F595 A574 (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n),
      .H01_S (s_lrst),
      .H02_R (s_a579_out_n),
      .H03_G (s_zz1),
      .N01_Q (),
      .N02_QB(s_rst_n)
  );

  /* verilator lint_off UNOPTFLAT */
  F595 A575 (
      .sysclk(sysclk),
      .sys_rst_n(sys_rst_n),
      .H01_S (s_continue),
      .H02_R (s_a579_out_n),
      .H03_G (s_zz1),
      .N01_Q (),
      .N02_QB(s_conn_n)
  );
  /* verilator lint_on UNOPTFLAT */

endmodule
