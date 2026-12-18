`timescale 1ns / 1ps
/**************************************************************************
** ND_BUS_TESTDEV_tb - unit test of the simulation-only bus test device. **
**                                                                       **
** The DMA side is answered by a small memory model here (one transfer   **
** at a time, ack a few ticks after the request), so this checks the     **
** device's own logic: the IOX registers, the 4-write / 4-read sequence, **
** the match count, the interrupt, IDENT and the error bit. The real bus **
** cycles are recorded in the whole-machine run (make bus-cycles).       **
** Prints TB_RESULT: PASS / FAIL.                                        **
***************************************************************************/
module ND_BUS_TESTDEV_tb;
  reg clk = 0;
  always #5 clk = ~clk;
  reg rst_n = 0;

  reg  [15:0] iox_addr = 0, iox_wdata = 0;
  reg         iox_wr = 0, iox_rd = 0;
  wire [15:0] iox_rdata;
  wire        iox_sel;
  wire [3:0]  int_pending;
  reg         ident_strobe = 0;
  reg  [3:0]  ident_level = 0;
  wire        ident_grant_out, ident_hit;
  wire [15:0] ident_code;
  wire        dma_req, dma_wr;
  wire [23:0] dma_addr;
  wire [15:0] dma_wdata;
  reg  [15:0] dma_rdata = 0;
  reg         dma_ack = 0, dma_err = 0, dma_busy = 0;

  ND_BUS_TESTDEV dut (
      .sysclk(clk), .sys_rst_n(rst_n),
      .iox_addr(iox_addr), .iox_wr(iox_wr), .iox_wdata(iox_wdata), .iox_rd(iox_rd),
      .iox_rdata(iox_rdata), .iox_sel(iox_sel), .int_pending(int_pending),
      .ident_strobe(ident_strobe), .ident_level(ident_level), .ident_grant_in(1'b1),
      .ident_grant_out(ident_grant_out), .ident_hit(ident_hit), .ident_code(ident_code),
      .dma_req(dma_req), .dma_wr(dma_wr), .dma_addr(dma_addr), .dma_wdata(dma_wdata),
      .dma_rdata(dma_rdata), .dma_ack(dma_ack), .dma_err(dma_err), .dma_busy(dma_busy));

  // DMA side: memory model, ack 4 ticks after each request
  reg [15:0] mem [0:7];
  reg        corrupt = 0;     // 1 = return wrong read data for word 2 (address 4+2 = 6)
  reg        fail_all = 0;    // 1 = every transfer ends with dma_err
  integer    nwrites = 0, nreads = 0;
  integer    i;
  always @(posedge clk) begin
    dma_ack <= 1'b0;
    dma_err <= 1'b0;
    if (dma_req && !dma_busy) begin
      dma_busy <= 1'b1;
      repeat (4) @(posedge clk);
      if (dma_wr) begin
        mem[dma_addr[2:0]] <= dma_wdata;
        nwrites = nwrites + 1;
      end else begin
        dma_rdata <= (corrupt && dma_addr[2:0] == 3'd6) ? ~mem[dma_addr[2:0]] : mem[dma_addr[2:0]];
        nreads = nreads + 1;
      end
      dma_ack  <= 1'b1;
      dma_err  <= fail_all;
      dma_busy <= 1'b0;
    end
  end

  integer errors = 0, checks = 0;
  task check(input [8*40-1:0] what, input [15:0] got, input [15:0] want);
    begin
      checks = checks + 1;
      if (got !== want) begin
        errors = errors + 1;
        $display("FAIL %0s: got %o want %o", what, got, want);
      end
    end
  endtask

  task iox_write(input [15:0] a, input [15:0] d);
    begin
      @(negedge clk); iox_addr = a; iox_wdata = d; iox_wr = 1;
      @(negedge clk); iox_wr = 0;
    end
  endtask
  reg [15:0] rd;
  task iox_read(input [15:0] a);
    begin
      @(negedge clk); iox_addr = a; iox_rd = 1;
      #1 rd = iox_rdata;
      @(negedge clk); iox_rd = 0;
    end
  endtask

  task run_and_wait;
    integer n;
    begin
      n = 0;
      iox_read(16'o3004);
      while (!rd[3] && n < 2000) begin
        repeat (5) @(posedge clk);
        iox_read(16'o3004);
        n = n + 1;
      end
    end
  endtask

  initial begin
    for (i = 0; i < 8; i = i + 1) mem[i] = 0;
    repeat (3) @(posedge clk);
    rst_n = 1;

    // registers
    iox_write(16'o3003, 16'o000004);
    iox_write(16'o3001, 16'o012345);
    iox_read(16'o3000); check("seed read back", rd, 16'o012345);
    iox_read(16'o3002); check("address read back", rd, 16'o000004);
    iox_read(16'o3004); check("status idle", rd, 16'o0);
    @(negedge clk); iox_addr = 16'o3004; #1 check("iox_sel own address", iox_sel, 1);
    iox_addr = 16'o3010; #1 check("iox_sel other address", iox_sel, 0);
    iox_addr = 16'o1704; #1 check("iox_sel not at HDLC 3 address 1700-1717", iox_sel, 0);
    iox_addr = 16'o2004; #1 check("iox_sel not at HDLC 7 address 2000-2017", iox_sel, 0);
    iox_addr = 16'o3004; iox_rd = 0; #1 check("rdata 0 when not reading", iox_rdata, 0);

    // run: 4 writes, 4 reads, all match, interrupt on level 10
    iox_write(16'o3005, 16'o000005);
    run_and_wait;
    check("status done + int enable", rd, 16'o000011);
    check("writes", nwrites, 4);
    check("reads", nreads, 4);
    for (i = 0; i < 4; i = i + 1) check("memory word", mem[4 + i], 16'o012345 + i);
    iox_read(16'o3006); check("matches", rd, 4);
    check("int pending level 10", int_pending, 4'b0001);

    // IDENT on another level: no answer
    @(negedge clk); ident_level = 4'd11; ident_strobe = 1;
    #1 check("no ident on level 11", ident_hit, 0);
    check("grant passed on", ident_grant_out, 1);
    @(negedge clk); ident_strobe = 0;
    // IDENT on level 10: answers 177 and clears interrupt enable
    @(negedge clk); ident_level = 4'd10; ident_strobe = 1;
    #1 check("ident hit", ident_hit, 1);
    check("ident code", ident_code, 16'o177);
    check("grant not passed", ident_grant_out, 0);
    @(negedge clk); ident_strobe = 0;
    iox_read(16'o3004); check("status after ident", rd, 16'o000010);
    check("no int pending after ident", int_pending, 4'b0000);

    // a wrong read-back word is not counted
    corrupt = 1;
    iox_write(16'o3005, 16'o000004);
    run_and_wait;
    iox_read(16'o3006); check("matches with one bad word", rd, 3);
    corrupt = 0;

    // DMA error sets the error bit
    fail_all = 1;
    iox_write(16'o3005, 16'o000004);
    run_and_wait;
    check("status done + error", rd, 16'o000012);
    iox_read(16'o3006); check("no matches on error", rd, 0);
    fail_all = 0;

    // clear
    iox_write(16'o3005, 16'o000020);
    iox_read(16'o3004); check("status after clear", rd, 16'o0);

    $display("%0d checks, %0d failures", checks, errors);
    if (errors == 0) $display("TB_RESULT: PASS");
    else             $display("TB_RESULT: FAIL");
    $finish;
  end
endmodule
