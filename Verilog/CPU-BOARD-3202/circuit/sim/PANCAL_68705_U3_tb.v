/**************************************************************************
** ND120 CPU - unit test                                                 **
** PANCAL_68705_U3: the panel processor firmware as logic, against the   **
** ROM itself.                                                           **
**                                                                       **
** PANCAL_68705_U3_vectors.txt is made by                                **
** Code/68705/U3/u3_code/gen_u3_vectors.py: the ROM MC68705U3_35C.BIN    **
** runs in an emulator, its C translation runs beside it, the two must   **
** agree on every step, and what the ROM did is written down. This tb    **
** plays the same steps to the module and compares, in order:            **
**   - every frame: the 8 port C lines at each of the 64 DISP5 clocks,   **
**   - every answer byte latched for the CPU (WMM~ rising),              **
**   - every write to the clock chip (register, value).                  **
** The surroundings are those of the reference: a FIFO that gives FF     **
** when it is empty and is deep enough for one step, a clock chip that   **
** is a plain register file (it does not count by itself), status lines **
** and timer interrupts given by the step (three prescaler steps each,  **
** so TDR is 3 again after every interrupt, as in the reference, whose   **
** timer does not run: a frame's wait for TDR == 3 ends at once).        **
**                                                                       **
** Build (CPU-BOARD-3202/circuit/sim):                                   **
**   make test-pancal-u3      latch mode (FIFO on the board CLK)         **
**   make test-pancal-u3-ff   -DFPGA_FF_MODE                             **
**   make test-pancal-u3-fixed  -DU3_FIXED: FIX_YEAR_2000 = FIX_DECEMBER **
**                            = 1 against PANCAL_68705_U3_fixed_vectors  **
**                            (made by u3_panel_fixed, the C version     **
**                            with the same two switches)                **
** Self-checking: prints TB_RESULT: PASS / FAIL.                         **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/
`timescale 1ns / 1ps

module PANCAL_68705_U3_tb;

  reg sysclk = 0;
  always #5 sysclk = ~sysclk;

  reg [1:0] r_div = 0;
  reg       clk    = 0;
  reg       clk_en = 0;
  always @(posedge sysclk) begin
    r_div  <= r_div + 2'd1;
    clk    <= (r_div == 2'd3) ? 1'b1 : (r_div == 2'd1) ? 1'b0 : clk;
    clk_en <= (r_div == 2'd2);   // high in the cycle whose ending edge raises clk
  end

  reg        clear_n = 0;
  reg  [6:0] port_d  = 0;
  reg        tick    = 0;

  wire       rmm_n, wmm_n, read, stat4, pa_drive, rtc_wr, rtc_rd, idle;
  wire [2:0] stat_2_0;
  wire [4:0] disp;
  wire [7:0] pa_out;
  wire [3:0] rtc_addr, rtc_wdata;
  wire [15:0] actlv;

  // ---------------- FIFO as in the reference: FF when empty --------------
  reg [7:0] q [0:4095];
  integer   q_head = 0, q_count = 0;
  reg [7:0] fifo_out = 8'h00;
`ifdef FPGA_FF_MODE
  always @(posedge sysclk) if (!rmm_n && clk_en) begin
`else
  always @(posedge clk) if (!rmm_n) begin
`endif
    if (q_count > 0) begin
      fifo_out <= q[q_head];
      q_head   <= (q_head + 1) % 4096;
      q_count  <= q_count - 1;
    end else begin
      fifo_out <= 8'hFF;
    end
  end
  wire emp_n = (q_count > 0);

  // ---------------- clock chip: a register file -------------------------
  reg [3:0] rtc [0:15];
  wire [3:0] rtc_rdata = rtc[rtc_addr];

`ifdef U3_FIXED
  localparam integer FIXED = 1;
  localparam VECTORS = "PANCAL_68705_U3_fixed_vectors.txt";
`else
  localparam integer FIXED = 0;
  localparam VECTORS = "PANCAL_68705_U3_vectors.txt";
`endif

  PANCAL_68705_U3 #(
      .FIX_YEAR_2000(FIXED),
      .FIX_DECEMBER(FIXED),
      .HOLD_CYCLES(40),
      .PIPE_CYCLES(10),
      .HALF_WORD_CYCLES(2)
  ) dut (
      .sysclk(sysclk), .CLEAR_n(clear_n), .CLK(clk), .CLK_EN(clk_en),
      .EMP_n(emp_n), .PORT_D(port_d), .PA_IN(fifo_out), .PRESCALER_TICK(tick),
      .RMM_n(rmm_n), .WMM_n(wmm_n), .READ(read), .STAT4(stat4), .STAT_2_0(stat_2_0),
      .DISP_5_1(disp), .PA_OUT(pa_out), .PA_DRIVE(pa_drive),
      .RTC_ADDR(rtc_addr), .RTC_WDATA(rtc_wdata), .RTC_WR(rtc_wr), .RTC_RD(rtc_rd),
      .RTC_RDATA(rtc_rdata), .ACTLV(actlv), .IDLE(idle));

  // ---------------- what the module does, in order ----------------------
  // kind 1 = answer (v1), 2 = clock chip write (v1 register, v2 value), 3 = frame (words)
  integer   ob_kind [0:63];
  integer   ob_v1 [0:63], ob_v2 [0:63];
  reg [511:0] ob_words [0:63];
  integer   ob_count = 0;

  reg        wmm_d = 1, disp5_d = 1;
  reg [511:0] words = 0;
  integer    word_count = 0;
  integer    i;

  always @(posedge sysclk) begin
    wmm_d   <= wmm_n;
    disp5_d <= disp[4];
    if (rtc_wr) begin
      rtc[rtc_addr] <= rtc_wdata;
      ob_kind[ob_count] = 2; ob_v1[ob_count] = rtc_addr; ob_v2[ob_count] = rtc_wdata;
      ob_count = ob_count + 1;
    end
    if (wmm_n && !wmm_d) begin
      ob_kind[ob_count] = 1; ob_v1[ob_count] = pa_out;
      ob_count = ob_count + 1;
    end
    if (disp[4] && !disp5_d && clear_n) begin
      words[8*word_count +: 8] = {disp, stat_2_0};
      word_count = word_count + 1;
      if (word_count == 64) begin
        ob_kind[ob_count] = 3; ob_words[ob_count] = words;
        ob_count = ob_count + 1;
        word_count = 0;
      end
    end
  end

  // ---------------- run the vectors --------------------------------------
  integer fd, rc, n, v, v2, steps, errors, frames, answers, writes, line_errors;
  integer j, e, waited;
  reg [8*16-1:0] tag;
  reg [63:0]     rtc_value;
  reg [8*512-1:0] rest;
  reg [511:0]    want_words;

  task wait_idle;
    begin
      waited = 0;
      repeat (4) @(posedge sysclk);
      while (!(idle && q_count == 0) && waited < 2_000_000) begin
        @(posedge sysclk);
        waited = waited + 1;
      end
      repeat (2) @(posedge sysclk);
      if (waited >= 2_000_000) begin
        $display("FAIL step %0d: the module did not come back to its main loop", steps);
        errors = errors + 1;
      end
    end
  endtask

  task fail(input [8*40-1:0] what);
    begin
      if (line_errors < 20)
        $display("FAIL step %0d: %0s", steps, what);
      errors = errors + 1;
      line_errors = line_errors + 1;
    end
  endtask

  initial begin
    errors = 0; steps = 0; frames = 0; answers = 0; writes = 0; line_errors = 0;
    for (i = 0; i < 16; i = i + 1) rtc[i] = 0;
    fd = $fopen(VECTORS, "r");
    if (fd == 0) begin
      $display("FAIL: %0s not found", VECTORS);
      $display("TB_RESULT: FAIL");
      $finish;
    end
    while (!$feof(fd)) begin
      rc = $fscanf(fd, "%s", tag);
      if (rc != 1) begin
        // end of file
      end else if (tag == "#") begin
        rc = $fgets(rest, fd);
      end else if (tag == "R") begin
        rc = $fscanf(fd, "%h", rtc_value);
        for (i = 0; i < 16; i = i + 1) rtc[i] = rtc_value[63 - 4*i -: 4];
        steps = steps + 1; ob_count = 0; e = 0;
        clear_n = 0;
        repeat (8) @(posedge sysclk);
        q_head = 0; q_count = 0; word_count = 0;
        clear_n = 1;
        wait_idle;
      end else if (tag == "S") begin
        rc = $fscanf(fd, "%h", v);
        steps = steps + 1;
        port_d = v[6:0];
      end else if (tag == "T") begin
        rc = $fscanf(fd, "%d", n);
        steps = steps + 1;
        for (j = 0; j < 3 * n; j = j + 1) begin   // 3 prescaler steps per timer interrupt
          @(negedge sysclk); tick = 1;
          @(negedge sysclk); tick = 0;
          if (j % 3 == 2) wait_idle;
        end
      end else if (tag == "B") begin
        rc = $fscanf(fd, "%d", n);
        steps = steps + 1; ob_count = 0; e = 0;
        for (j = 0; j < n; j = j + 1) begin
          rc = $fscanf(fd, "%h", v);
          q[(q_head + q_count + j) % 4096] = v[7:0];
        end
        @(negedge sysclk);
        q_count = q_count + n;
        wait_idle;
      end else if (tag == "A" || tag == "W" || tag == "F" || tag == ".") begin
        // the expected events of the step just run: e counts through what was seen
        if (tag == ".") begin
          if (e != ob_count) fail("the module did more than the ROM");
          e = 0;
        end else begin
          if (tag == "A") begin
            rc = $fscanf(fd, "%h", v);
            answers = answers + 1;
            if (e >= ob_count || ob_kind[e] != 1 || ob_v1[e] != v) begin
              fail("answer byte");
              if (line_errors <= 20 && e < ob_count)
                $display("     want answer %02h, got kind %0d value %02h", v, ob_kind[e], ob_v1[e]);
            end
          end else if (tag == "W") begin
            rc = $fscanf(fd, "%h %h", v, v2);
            writes = writes + 1;
            if (e >= ob_count || ob_kind[e] != 2 || ob_v1[e] != v || ob_v2[e] != v2) begin
              fail("clock chip write");
              if (line_errors <= 20 && e < ob_count)
                $display("     want write %h=%h, got kind %0d %h=%h", v, v2, ob_kind[e], ob_v1[e], ob_v2[e]);
            end
          end else begin
            for (i = 0; i < 64; i = i + 1) begin
              rc = $fscanf(fd, "%h", v);
              want_words[8*i +: 8] = v[7:0];
            end
            frames = frames + 1;
            if (e >= ob_count || ob_kind[e] != 3 || ob_words[e] != want_words) begin
              fail("frame");
              if (line_errors <= 20 && e < ob_count && ob_kind[e] == 3)
                for (i = 0; i < 64; i = i + 1)
                  if (ob_words[e][8*i +: 8] != want_words[8*i +: 8])
                    $display("     word %0d: want %02h got %02h", i, want_words[8*i +: 8], ob_words[e][8*i +: 8]);
            end
          end
          e = e + 1;
        end
      end else begin
        $display("FAIL: unknown item '%0s' in the vectors", tag);
        errors = errors + 1;
      end
    end
    $fclose(fd);
    $display("PANCAL_68705_U3 (%0s): %0d steps, %0d frames, %0d answer bytes, %0d clock chip writes compared, %0d errors",
             VECTORS, steps, frames, answers, writes, errors);
    if (errors == 0 && frames > 1000) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule
