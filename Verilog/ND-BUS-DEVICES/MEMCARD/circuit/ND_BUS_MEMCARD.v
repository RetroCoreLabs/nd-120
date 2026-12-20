/**************************************************************************
** ND-100 BUS MEMORY CARD WITH ECC                                       **
**                                                                       **
** A memory card for the ND-100 bus, answering word addresses LL..UL-1   **
** like a real ND memory card (3042 / 3097 family), with the ND 6-bit    **
** error correction, so that SINTRAN and TPE CONFIGURATION find it as    **
** LOCAL memory, not "Mpm 5".                                            **
**                                                                       **
** Spec, with every source: ND-BUS-DEVICES/EXTERNAL-MEMORY-PLAN.md       **
**                                                                       **
** Address range (ND-06.026 5.7.1): lower limit LL and the size are set  **
** in units of 16K words (32 KB), as the card's octal LL switch does;    **
** the card computes UL = LL + SIZE and shows it (ul_units). It answers  **
** only BMEM~ cycles whose address is in LL..UL-1.                       **
**                                                                       **
** Memory cycle (ND-06.016 V.4/V.5, same handshake as ND_BUS_TESTMEM.v): **
**   take the address from BD~ at the BAPR~ leading edge, BINPUT~ high = **
**   read, low = write; read: after BDAP~ goes low drive the word and    **
**   then BDRY~; write: take the word with BDAP~ low and answer BDRY~;   **
**   after the master drops BDAP~ remove the data and drop BDRY~.        **
**   Refresh cycles (BMEM~ + BREF~, no BAPR~) are not answered: the CPU  **
**   board's own memory PAL 44310D makes their BDRY~.                    **
**                                                                       **
** ECC (ND-06.015 5.7.2.2 and 5.8.1), 22-bit words = 16 data + T16..T21: **
**   T16 = 0^1^2^3^4^6^8^10        T19 = 3^4^5^6^7^13^14^15              **
**   T17 = 0^2^4^7^9^10^12^14      T20 = 8^9^10^11^12^13^14^15           **
**   T18 = 1^2^5^6^7^11^12^15      T21 = 0^1^3^5^8^9^11^13               **
**   T21 is reconstructed: the OCR text reads "0 1 3 5 8 8 9 11 13"; the  **
**   manual's rule that the total parity PTOT covers all 22 bits fixes it **
**   (see the plan, section 6.1). T16, T18, T20 are stored inverted so   **
**   all-zero memory reads as syndrome 10101 (ND-06.015 5.7.3).          **
**   Read: syndrome S = trees XOR stored bits; PTOT = parity of S0..S5.  **
**   Reported code (6 bits, bit 5 = FATAL), ND-06.015 5.7.3:             **
**     S=0, PTOT=0 good; S=0, PTOT=1 bit 21 error -> 37, not fatal;      **
**     S in {6,12,17,25,27,31,33,35,36,37} or PTOT=0 -> FATAL | S;       **
**     otherwise a single error -> S, and a data-bit error is corrected. **
**                                                                       **
** ECC control register ECCR (ND-06.015 5.8.1), written by TRR ECCR =    **
** an IOX write to bus address 100115, which every memory card takes:    **
**   bit 0 0TST, 1 15TST, 4 6TST: force data bit 0/15/6 to 1 in the      **
**     check-bit generator on WRITE (the data is stored unchanged);      **
**   bit 2 ANY: report every error (else only fatal ones);               **
**   bit 3 DIS: no correction and no reporting.                          **
**   Reporting = BPERR~ low and the code on BD16..BD21 with the read     **
**   data; the CPU latches PES from BD21..BD16 at BDRY+BPERR             **
**   (BIF_DPATH_PESPEA_13.v, PAL 45001B).                                **
**                                                                       **
** BERROR~ is not driven: the ND-120 board has no input for it (it only **
** drives it, BIF_BCTL_BDRV_7.v). BPERR~ comes with the data, before     **
** BDRY~, as PAL 45001B needs (BDRY50 & /BDRY75 & BPERR50). The error    **
** lamp is reset by master clear (ND-06.015 D.3.3); the physical ECC     **
** disable switch is not modelled. See the plan, section 6.1.            **
**                                                                       **
** All bus lines are active low, BD~ is inverted (a free bus reads all   **
** ones). Outputs drive their inactive level (1) when idle - wired-AND,  **
** no z inside the FPGA.                                                 **
***************************************************************************/
module ND_BUS_MEMCARD #(
    parameter AW = 16,       //! address bits of the storage actually fitted (2^AW words)
    parameter RDY_DELAY = 0  //! extra sysclk ticks after BDAP~ low before the card acts (0 = as fast as possible)
) (
    input  wire        sysclk,     //! System clock
    input  wire        sys_rst_n,  //! Reset (active low): bus master clear
    // Card switches, as on an ND card (units of 16K words = 32 KB)
    input  wire [9:0]  ll_units,   //! lower limit switch: first address / 16K
    input  wire [10:0] size_units, //! card size / 16K (0 = card off)
    output wire [10:0] ul_units,   //! upper limit shown to the user: LL + SIZE
    output wire        cfg_ok,     //! 1 = setting valid (fits the storage and 16M words)
    // ND-100 bus lines as they stand on the backplane, WITHOUT this card's own drive
    input  wire [23:0] BD_n,       //! BD~ address/data lines (inverted)
    input  wire        BMEM_n,     //! BMEM~: this bus cycle accesses memory
    input  wire        BAPR_n,     //! BAPR~: address present
    input  wire        BINPUT_n,   //! BINPUT~: low = memory write, high = memory read
    input  wire        BDAP_n,     //! BDAP~: data present / BD~ free
    input  wire        BIOXE_n,    //! BIOXE~: IOX strobe (ECCR write)
    // This card's drive onto the bus
    output reg  [23:0] BD_n_OUT,   //! BD~ driven by the card: all ones when idle
    output reg         BDRY_n_OUT, //! BDRY~: data ready / accepted
    output reg         BPERR_n_OUT,//! BPERR~: an error is reported with this read
    // Front panel / test visibility (not bus lines)
    output reg  [4:0]  eccr,       //! the ECC control register
    output reg         err_lamp,   //! an error was detected since reset
    output reg  [7:0]  reads,      //! read cycles answered (wraps)
    output reg  [7:0]  writes      //! write cycles answered (wraps)
);
  localparam [15:0] ECCR_IOX = 16'o100115;
  localparam [5:0]  INV      = 6'b010101;   // T16, T18, T20 stored inverted

  // ---- range -----------------------------------------------------------
  wire [11:0] s_ul   = {2'b00, ll_units} + {1'b0, size_units};
  assign ul_units    = s_ul[10:0];
  // 2^AW words of storage = 2^(AW-14) units of 16K words
  wire [11:0] s_cap  = (AW >= 14) ? (12'd1 << (AW - 14)) : 12'd0;
  assign cfg_ok      = (size_units != 11'd0) && ({1'b0, size_units} <= s_cap) && (s_ul <= 12'd1024);

  // ---- ECC trees (ND-06.015 5.7.2.2) -------------------------------------
  function [5:0] ecc_gen;   // {T21,T20,T19,T18,T17,T16}, not inverted
    input [15:0] d;
    begin
      ecc_gen[0] = d[0]^d[1]^d[2]^d[3]^d[4]^d[6]^d[8]^d[10];
      ecc_gen[1] = d[0]^d[2]^d[4]^d[7]^d[9]^d[10]^d[12]^d[14];
      ecc_gen[2] = d[1]^d[2]^d[5]^d[6]^d[7]^d[11]^d[12]^d[15];
      ecc_gen[3] = d[3]^d[4]^d[5]^d[6]^d[7]^d[13]^d[14]^d[15];
      ecc_gen[4] = d[8]^d[9]^d[10]^d[11]^d[12]^d[13]^d[14]^d[15];
      ecc_gen[5] = d[0]^d[1]^d[3]^d[5]^d[8]^d[9]^d[11]^d[13];
    end
  endfunction

  // syndrome (S4..S0) of each single data bit, from the trees above
  // (T21 only enters PTOT, so bit 5 of the tree output is not needed here)
  /* verilator lint_off UNUSEDSIGNAL */
  function [4:0] bit_syn;
    input [3:0] b;
    reg [15:0] one;
    reg [5:0]  g;
    begin
      one = 16'd1 << b;
      g = ecc_gen(one);
      bit_syn = g[4:0];
    end
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  function is_multi_code;   // the ten syndromes no single bit makes
    input [4:0] s;
    begin
      case (s)
        5'o06, 5'o12, 5'o17, 5'o25, 5'o27, 5'o31, 5'o33, 5'o35, 5'o36, 5'o37: is_multi_code = 1'b1;
        default: is_multi_code = 1'b0;
      endcase
    end
  endfunction

  // ---- storage --------------------------------------------------------
  // 22 bits per word: [15:0] data, [21:16] stored check bits. The real card
  // powers up with random contents; here every word starts all zero, which the
  // ECC reports as the all-zero pattern (syndrome 10101, fatal), as ND
  // designed the inversion to show.
  reg [21:0] s_mem [0:(1<<AW)-1];
  integer i;
  initial for (i = 0; i < (1 << AW); i = i + 1) s_mem[i] = 22'd0;

  // ---- read check of one stored word -----------------------------------
  reg  [AW-1:0] s_index;
  wire [21:0]   s_word  = s_mem[s_index];
  wire [5:0]    s_s     = ecc_gen(s_word[15:0]) ^ (s_word[21:16] ^ INV);
  wire [4:0]    s_syn   = s_s[4:0];
  wire          s_ptot  = ^s_s;
  wire          s_good  = (s_syn == 5'd0) && !s_ptot;
  wire          s_b21   = (s_syn == 5'd0) && s_ptot;
  wire          s_fatal = (s_syn != 5'd0) && (!s_ptot || is_multi_code(s_syn));
  wire          s_single= !s_good && !s_fatal;
  wire [5:0]    s_code  = s_b21 ? 6'o37 : {s_fatal, s_syn};

  // corrected data: flip the data bit whose syndrome this is
  reg [15:0] s_fix;
  integer b;
  always @(*) begin
    s_fix = 16'd0;
    for (b = 0; b < 16; b = b + 1)
      if (s_single && !s_b21 && (s_syn == bit_syn(b[3:0]))) s_fix[b] = 1'b1;
  end
  wire        s_dis     = eccr[3];
  wire [15:0] s_rdata   = s_dis ? s_word[15:0] : (s_word[15:0] ^ s_fix);
  wire        s_report  = !s_dis && !s_good && (eccr[2] || s_fatal);

  // write: test bits force data bits 0/15/6 to 1 in the generator only
  // (0TST = ECCR bit 0, 15TST = bit 1, 6TST = bit 4); the data is stored unchanged
  wire [15:0] s_wdata = ~BD_n[15:0];
  wire [15:0] s_wgen  = s_wdata | {eccr[1], 8'd0, eccr[4], 5'd0, eccr[0]};
  wire [21:0] s_wword = {ecc_gen(s_wgen) ^ INV, s_wdata};

  // ---- bus side -----------------------------------------------------------
  reg         s_prev_bapr_n;
  reg         s_sel;        // memory cycle is ours
  reg         s_write;
  reg  [1:0]  s_phase;      // 0 wait BDAP~, 1 read data out, 2 answered
  reg         s_iox_sel;    // IOX to ECCR in progress
  reg         s_iox_done;

  // ---- answer delay (slow-card experiment) ----------------------------------
  // A slow card (for example a microcontroller serving the bus from PSRAM)
  // answers a memory cycle later than this model's normal timing. s_delay extra
  // ticks are waited after BDAP~ goes low before a write is taken or read data
  // is driven; everything after that is unchanged. RDY_DELAY sets it; a
  // simulator run can override it with +MEMCARD_DELAY=<ticks>.
  // 0 = the measured timing in README.md.
  reg  [15:0] s_wait;
  integer     s_delay;
  initial begin
    s_delay = RDY_DELAY;
`ifdef VERILATOR
    if ($value$plusargs("MEMCARD_DELAY=%d", s_delay))
      $display("[memcard] answer delay %0d ticks after BDAP~", s_delay);
`endif
  end

`ifdef VERILATOR
  // Simulation report: how many memory cycles the card answered, printed at
  // 1, 2, 4, 8, ... cycles with the card's own sysclk tick count, so a long
  // run (a SINTRAN boot) shows whether, and when, it used the card at all.
  reg [63:0] s_sim_ticks = 64'd0;
  reg [31:0] s_sim_cycles = 32'd0;
  reg        s_sim_prev_bdry_n = 1'b1;
  always @(posedge sysclk) begin
    s_sim_ticks       <= s_sim_ticks + 64'd1;
    s_sim_prev_bdry_n <= BDRY_n_OUT;
    if (s_sel && s_sim_prev_bdry_n && !BDRY_n_OUT) begin
      s_sim_cycles <= s_sim_cycles + 32'd1;
      if (((s_sim_cycles + 32'd1) & s_sim_cycles) == 32'd0)
        $display("[memcard] %0d memory cycles answered, tick %0d", s_sim_cycles + 32'd1, s_sim_ticks);
    end
  end
`endif

  wire [23:0] s_addr      = ~BD_n;
  wire        s_bapr_fall = !BAPR_n && s_prev_bapr_n;
  wire [9:0]  s_unit      = s_addr[23:14];
  wire        s_in_range  = cfg_ok && ({2'b00, s_unit} >= {2'b00, ll_units}) && ({2'b00, s_unit} < s_ul);
  wire [23:0] s_off       = s_addr - {ll_units, 14'd0};   // only [AW-1:0] is used
  /* verilator lint_off UNUSEDSIGNAL */
  wire [23:0] s_off_unused = s_off;
  /* verilator lint_on UNUSEDSIGNAL */

  always @(posedge sysclk or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
      s_prev_bapr_n <= 1'b1;
      s_sel         <= 1'b0;
      s_write       <= 1'b0;
      s_phase       <= 2'd0;
      s_index       <= {AW{1'b0}};
      s_iox_sel     <= 1'b0;
      s_iox_done    <= 1'b0;
      s_wait        <= 16'd0;
      BD_n_OUT      <= 24'hFFFFFF;
      BDRY_n_OUT    <= 1'b1;
      BPERR_n_OUT   <= 1'b1;
      eccr          <= 5'd0;
      err_lamp      <= 1'b0;
      reads         <= 8'd0;
      writes        <= 8'd0;
    end else begin
      s_prev_bapr_n <= BAPR_n;

      // address cycle
      if (s_bapr_fall) begin
        s_sel      <= !BMEM_n && s_in_range;
        s_write    <= !BINPUT_n;
        s_index    <= s_off[AW-1:0];
        s_phase    <= 2'd0;
        s_iox_sel  <= BMEM_n && (s_addr[15:0] == ECCR_IOX);
        s_iox_done <= 1'b0;
        s_wait     <= 16'd0;
      end

      // memory data cycle
      if (s_sel && !BDAP_n) begin
        case (s_phase)
          2'd0: begin
            if ($signed({16'd0, s_wait}) < s_delay) begin
              s_wait <= s_wait + 16'd1;   // slow card: not ready yet
            end else if (s_write) begin
              s_mem[s_index] <= s_wword;
              BDRY_n_OUT     <= 1'b0;
              writes         <= writes + 8'd1;
              s_phase        <= 2'd2;
            end else begin
              // word and, when reported, the error code + BPERR~ together
              BD_n_OUT    <= ~{2'b00, (s_report ? s_code : 6'd0), s_rdata};
              BPERR_n_OUT <= !s_report;
              if (!s_good && !s_dis) err_lamp <= 1'b1;
              s_phase     <= 2'd1;
            end
          end
          2'd1: begin
            BDRY_n_OUT <= 1'b0;        // data has been on BD~ one tick
            reads      <= reads + 8'd1;
            s_phase    <= 2'd2;
          end
          default: ;
        endcase
      end
      if (s_sel && BDAP_n && s_phase == 2'd2) begin
        BD_n_OUT    <= 24'hFFFFFF;
        BDRY_n_OUT  <= 1'b1;
        BPERR_n_OUT <= 1'b1;
        s_sel       <= 1'b0;
        s_phase     <= 2'd0;
      end

      // ECCR: IOX write to 100115 (data is on BD~ when BIOXE~ falls)
      if (s_iox_sel && !BIOXE_n && !s_iox_done) begin
        eccr       <= ~BD_n[4:0];
        BDRY_n_OUT <= 1'b0;
        s_iox_done <= 1'b1;
      end
      if (s_iox_sel && s_iox_done && BIOXE_n) begin
        BDRY_n_OUT <= 1'b1;
        s_iox_sel  <= 1'b0;
        s_iox_done <= 1'b0;
      end
    end
  end
endmodule
