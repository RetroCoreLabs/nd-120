// ND_BUS_MEMCARD_tb.v - unit testbench for the ND-100 bus memory card with ECC.
//
// The testbench plays the bus master (CPU or DMA controller) with the memory
// handshake of ND-06.016 V.4: address on BD~ + BAPR~, BINPUT~ for the
// direction, BDAP~, wait for BDRY~, drop BDAP~, wait for BDRY~ to go away.
// Every expected value comes from the manuals, never from the card:
//   - the ECC test-bit table, ND-06.015 5.8.1 (8 rows, PES bits 13-8);
//   - the SINTRAN probe, PH-P2-OPPSTART.NPL 3852-3863 (ECCR 11, write 0,
//     ECCR 4, read: the page is Local when a parity error is reported);
//   - ANY / DIS, ND-06.015 5.8.1; the all-zero pattern (syndrome 10101,
//     ND-06.015 5.7.3) for a word never written;
//   - LL/UL in units of 16K words, ND-06.026 5.7.1.
// Ends with "TB_RESULT: PASS" or "TB_RESULT: FAIL (<n> errors)".
`timescale 1ns/1ps
module ND_BUS_MEMCARD_tb;
  reg clk = 0;
  always #5 clk = ~clk;
  reg rst_n = 0;

  reg  [9:0]  ll   = 10'o200;    // LL = 2M words, just above the 4 MB CPU board
  reg  [10:0] size = 11'd4;      // 4 x 16K words = the 64K words fitted (AW=16)
  wire [10:0] ul;
  wire        cfg_ok;

  // master's drive; the bus is the wired-AND of master and card
  reg  [23:0] m_bd_n   = 24'hFFFFFF;
  reg         BMEM_n   = 1, BAPR_n = 1, BINPUT_n = 1, BDAP_n = 1, BIOXE_n = 1;
  wire [23:0] c_bd_n;
  wire        BDRY_n, BPERR_n;
  wire [23:0] BD_n = m_bd_n & c_bd_n;
  wire [4:0]  eccr;
  wire        err_lamp;
  wire [7:0]  reads, writes;

  ND_BUS_MEMCARD #(.AW(16)) dut (
      .sysclk(clk), .sys_rst_n(rst_n),
      .ll_units(ll), .size_units(size), .ul_units(ul), .cfg_ok(cfg_ok),
      .BD_n(BD_n), .BMEM_n(BMEM_n), .BAPR_n(BAPR_n), .BINPUT_n(BINPUT_n),
      .BDAP_n(BDAP_n), .BIOXE_n(BIOXE_n),
      .BD_n_OUT(c_bd_n), .BDRY_n_OUT(BDRY_n), .BPERR_n_OUT(BPERR_n),
      .eccr(eccr), .err_lamp(err_lamp), .reads(reads), .writes(writes));

  integer errors = 0;
  task check(input cond, input [8*72-1:0] what);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("FAIL: %0s", what);
      end
    end
  endtask

  task tick(input integer n);
    integer k;
    begin
      for (k = 0; k < n; k = k + 1) @(posedge clk);
      #1;
    end
  endtask

  // wait up to n ticks for BDRY~ low; 1 = answered
  task wait_bdry(input integer n, output reg answered);
    integer k;
    begin
      answered = 0;
      for (k = 0; k < n && !answered; k = k + 1) begin
        @(posedge clk); #1;
        if (!BDRY_n) answered = 1;
      end
    end
  endtask

  task address(input [23:0] a, input write);
    begin
      BMEM_n = 0; BINPUT_n = !write;
      m_bd_n = ~a;                 tick(2);
      BAPR_n = 0;                  tick(2);
      BAPR_n = 1;                  tick(1);
      m_bd_n = 24'hFFFFFF;         tick(1);
    end
  endtask

  task mem_write(input [23:0] a, input [15:0] d, output reg answered);
    begin
      address(a, 1);
      m_bd_n = ~{8'd0, d};         tick(1);
      BDAP_n = 0;
      wait_bdry(40, answered);
      tick(1);
      BDAP_n = 1;                  tick(1);
      m_bd_n = 24'hFFFFFF;
      wait_bdry_gone;
      BMEM_n = 1; BINPUT_n = 1;    tick(2);
    end
  endtask

  // read: hold BDAP~ `hold` extra ticks after BDRY~ to prove the card keeps the word
  task mem_read(input [23:0] a, input integer hold, output reg answered,
                output reg [15:0] d, output reg perr, output reg [5:0] code,
                output reg held);
    reg [23:0] first;
    begin
      address(a, 0);
      BDAP_n = 0;
      wait_bdry(40, answered);
      first = ~BD_n;
      d     = first[15:0];
      code  = first[21:16];
      perr  = !BPERR_n;
      tick(hold);
      held  = answered && (~BD_n == first) && !BDRY_n;
      BDAP_n = 1;
      wait_bdry_gone;
      BMEM_n = 1;                  tick(2);
    end
  endtask

  task wait_bdry_gone;
    integer k;
    begin
      for (k = 0; k < 40 && !BDRY_n; k = k + 1) begin @(posedge clk); #1; end
      #1;   // let the wired-AND BD~ net settle after the master's own release
      check(BDRY_n, "card released BDRY~ after BDAP~ went away");
      check(BD_n == 24'hFFFFFF, "BD~ free after the cycle");
      check(BPERR_n, "BPERR~ released after the cycle");
    end
  endtask

  task iox_write(input [15:0] a, input [15:0] d, output reg answered);
    begin
      BMEM_n = 1;
      m_bd_n = ~{8'd0, a};         tick(2);
      BAPR_n = 0;                  tick(2);
      BAPR_n = 1;                  tick(1);
      m_bd_n = ~{8'd0, d};         tick(2);
      BIOXE_n = 0;
      wait_bdry(20, answered);
      tick(1);
      BIOXE_n = 1;                 tick(1);
      m_bd_n = 24'hFFFFFF;
      if (answered) begin
        @(posedge clk); #1; @(posedge clk); #1;
        check(BDRY_n, "BDRY~ released after the IOX");
      end
      tick(2);
    end
  endtask

  localparam [23:0] BASE = 24'o10000000;   // LL 0o200 x 16K words
  reg        ans, perr, held;
  reg [15:0] d;
  reg [5:0]  code;
  integer    r;
  reg [4:0]  tst;
  reg [5:0]  want_code;
  reg [15:0] want_d;

  // ND-06.015 5.8.1 test-bit table: index {TST15,TST6,TST0} -> PES bits 13-8
  function [5:0] table_code(input [2:0] t);
    case (t)
      3'b000: table_code = 6'b000000;   // good
      3'b001: table_code = 6'b000011;   // E0
      3'b010: table_code = 6'b001101;   // E6
      3'b011: table_code = 6'b101110;   // multiple
      3'b100: table_code = 6'b011100;   // E15
      3'b101: table_code = 6'b111111;   // multiple
      3'b110: table_code = 6'b110001;   // multiple
      3'b111: table_code = 6'b010010;   // E9 (the undetected triple)
    endcase
  endfunction
  // the data bit a single-error code points at (ND-06.015 5.7.2.2 trees)
  function [15:0] fix_mask(input [5:0] c);
    case (c)
      6'b000011: fix_mask = 16'h0001;   // bit 0
      6'b001101: fix_mask = 16'h0040;   // bit 6
      6'b011100: fix_mask = 16'h8000;   // bit 15
      6'b010010: fix_mask = 16'h0200;   // bit 9
      default:   fix_mask = 16'h0000;
    endcase
  endfunction

  initial begin
    tick(3); rst_n = 1; tick(2);

    // ---- range and switches ------------------------------------------
    check(cfg_ok, "LL 200 size 4 is a valid setting");
    check(ul == 11'o204, "UL shown = LL + size = 204");

    mem_write(BASE, 16'o054321, ans);              check(ans, "write at LL answered");
    mem_read(BASE, 0, ans, d, perr, code, held);
    check(ans && d == 16'o054321 && !perr, "read at LL returns 054321, no error");

    mem_write(BASE + 24'o177777, 16'o125252, ans); check(ans, "write at UL-1 answered");
    mem_read(BASE + 24'o177777, 0, ans, d, perr, code, held);
    check(ans && d == 16'o125252 && !perr, "read at UL-1 returns 125252");

    mem_read(BASE - 1, 0, ans, d, perr, code, held);
    check(!ans, "no answer just below LL (left to the time-out)");
    mem_read(BASE + 24'o200000, 0, ans, d, perr, code, held);
    check(!ans, "no answer at UL");
    mem_write(BASE + 24'o200000, 16'o1, ans);
    check(!ans, "no write answered at UL");

    for (r = 0; r < 5; r = r + 1) begin : patterns
      reg [15:0] p;
      p = (r == 0) ? 16'o000000 : (r == 1) ? 16'o177777 : (r == 2) ? 16'o052525 :
          (r == 3) ? 16'o125252 : 16'o100001;
      mem_write(BASE + 24'o1000 + r, p, ans);
      mem_read(BASE + 24'o1000 + r, 0, ans, d, perr, code, held);
      check(ans && d == p && !perr && code == 0, "pattern reads back with no error");
    end

    // data held while the master keeps BDAP~ low
    mem_read(BASE, 6, ans, d, perr, code, held);
    check(held, "word and BDRY~ held until BDAP~ goes away");

    // ---- a word never written: all 22 bits zero -> syndrome 10101, fatal
    iox_write(16'o100115, 16'o4, ans);            check(ans && eccr == 5'o4, "ECCR := 4 answered");
    mem_read(BASE + 24'o2000, 0, ans, d, perr, code, held);
    check(ans && perr && code == 6'b110101, "never-written word: FATAL, syndrome 10101");
    check(err_lamp, "error lamp lit");
    // all 22 stored bits one -> syndrome 01010, fatal (ND-06.015 5.7.3)
    dut.s_mem[16'o2002] = 22'h3FFFFF;
    mem_read(BASE + 24'o2002, 0, ans, d, perr, code, held);
    check(ans && perr && code == 6'b101010, "all-one word: FATAL, syndrome 01010");

    // ---- ND-06.015 5.8.1 test-bit table, read with ECCR = 4 -----------
    for (r = 0; r < 8; r = r + 1) begin
      // DIS (bit 3) while the test word is written, as ND-06.015 5.8.1 requires
      tst = 5'b01000 |(((r >> 1) & 1) ? 5'b10000 : 5'd0)      // 6TST  bit 4
                     | (((r >> 2) & 1) ? 5'b00010 : 5'd0)      // 15TST bit 1
                     | ((r & 1)        ? 5'b00001 : 5'd0);     // 0TST  bit 0
      iox_write(16'o100115, {11'd0, tst}, ans);
      check(ans, "ECCR test-bit write answered");
      mem_write(BASE + 24'o3000 + r, 16'o003000, ans);          // bits 0, 6, 15 are 0
      iox_write(16'o100115, 16'o4, ans);
      mem_read(BASE + 24'o3000 + r, 0, ans, d, perr, code, held);
      want_code = table_code(r[2:0]);
      want_d    = 16'o003000 ^ (want_code[5] ? 16'd0 : fix_mask(want_code));
      check(ans && code == ((r == 0) ? 6'd0 : want_code), "test-bit table: error code as ND-06.015 5.8.1");
      check(perr == (r != 0), "BPERR~ with every error while ANY is set");
      check(d == want_d, "single errors corrected (the triple shows as bit 9, as the manual says)");
      if (code != ((r == 0) ? 6'd0 : want_code) || d != want_d)
        $display("   row %0d: code %o (want %o) data %o (want %o)", r, code, want_code, d, want_d);
    end

    // ---- a failing memory chip: flip one stored bit of 22 --------------
    // Expected codes are the syndromes of ND-06.015 5.7.2.2's trees (data bit
    // b -> the check bits it feeds; check bit 16+k -> bit k alone); the manual
    // states bit 1 = 00101, bit 2 = 00111 and gives bits 0, 6, 9, 15 in 5.8.1.
    // Bit 21 alone -> code 37, not fatal (ND-06.015 5.7.3).
    iox_write(16'o100115, 16'o4, ans);
    for (r = 0; r < 22; r = r + 1) begin : one_bit
      reg [5:0] w;
      case (r)
        0: w = 6'o03;  1: w = 6'o05;  2: w = 6'o07;  3: w = 6'o11;
        4: w = 6'o13;  5: w = 6'o14;  6: w = 6'o15;  7: w = 6'o16;
        8: w = 6'o21;  9: w = 6'o22; 10: w = 6'o23; 11: w = 6'o24;
       12: w = 6'o26; 13: w = 6'o30; 14: w = 6'o32; 15: w = 6'o34;
       16: w = 6'o01; 17: w = 6'o02; 18: w = 6'o04; 19: w = 6'o10;
       20: w = 6'o20; default: w = 6'o37;
      endcase
      mem_write(BASE + 24'o5000 + r, 16'o052525, ans);
      dut.s_mem[16'o5000 + r] = dut.s_mem[16'o5000 + r] ^ (22'd1 << r);
      mem_read(BASE + 24'o5000 + r, 0, ans, d, perr, code, held);
      check(ans && perr && code == w, "single stored-bit fault: the manual's code, not fatal");
      check(d == 16'o052525, "single stored-bit fault: data corrected");
      if (code != w || d != 16'o052525)
        $display("   bit %0d: code %o (want %o) data %o", r, code, w, d);
    end
    // two stored bits wrong: always detected, always FATAL (PTOT even)
    for (r = 0; r < 21; r = r + 1) begin : two_bits
      mem_write(BASE + 24'o6000 + r, 16'o125252, ans);
      dut.s_mem[16'o6000 + r] = dut.s_mem[16'o6000 + r] ^ (22'd3 << r);
      mem_read(BASE + 24'o6000 + r, 0, ans, d, perr, code, held);
      check(ans && perr && code[5], "two stored-bit faults: FATAL");
      if (!code[5]) $display("   bits %0d,%0d: code %o", r, r + 1, code);
    end

    // ---- the SINTRAN probe, exactly as PH-P2-OPPSTART.NPL does it -----
    iox_write(16'o100115, 16'o11, ans);
    mem_write(BASE + 24'o4000, 16'o0, ans);
    iox_write(16'o100115, 16'o4, ans);
    mem_read(BASE + 24'o4000, 0, ans, d, perr, code, held);
    check(ans && perr && code == 6'b000011, "SINTRAN probe: parity error E0 reported -> page is Local");

    // ---- ANY = 0: single errors corrected silently, fatal still reported
    iox_write(16'o100115, 16'o11, ans);
    mem_write(BASE + 24'o4001, 16'o0, ans);
    iox_write(16'o100115, 16'o0, ans);
    mem_read(BASE + 24'o4001, 0, ans, d, perr, code, held);
    check(ans && !perr && d == 16'o000001, "ANY=0: single error not reported, bit 0 'corrected'");
    mem_read(BASE + 24'o2001, 0, ans, d, perr, code, held);
    check(ans && perr && code[5], "ANY=0: fatal error still reported");

    // ---- DIS: no correction, no reporting -----------------------------
    iox_write(16'o100115, 16'o10, ans);
    mem_read(BASE + 24'o4000, 0, ans, d, perr, code, held);
    check(ans && !perr && d == 16'o0, "DIS: data as stored, nothing reported");

    // ---- other IOX addresses and refresh are not answered -------------
    iox_write(16'o100114, 16'o4, ans);
    check(!ans && eccr == 5'o10, "IOX 100114 not answered, ECCR unchanged");
    BMEM_n = 0; tick(8);                        // refresh: BMEM~ (+BREF~), no BAPR~
    check(BDRY_n, "refresh cycle not answered");
    BMEM_n = 1; tick(2);

    // ---- settings that are not valid switch the card off --------------
    size = 11'd5;  tick(1);
    check(!cfg_ok, "size larger than the fitted storage is refused");
    mem_read(BASE, 0, ans, d, perr, code, held);
    check(!ans, "card off with an invalid setting");
    size = 11'd0;  tick(1);
    check(!cfg_ok, "size 0 = card off");
    ll = 10'o1776; size = 11'd4; tick(1);
    check(!cfg_ok, "UL beyond 16M words refused");
    ll = 10'o200;  tick(1);
    check(cfg_ok, "valid again");

    check(reads > 0 && writes > 0, "cycle counters moved");
    if (errors == 0) $display("TB_RESULT: PASS");
    else             $display("TB_RESULT: FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
