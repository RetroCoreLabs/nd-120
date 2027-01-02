`include "nd_storage_status.vh"
/****************************************************************************
** Testbench for nd_storage_floppy_adapter (iverilog) - step 8, spec      **
** acceptance test 6 (floppy through the full stack).                      **
**                                                                         **
** The adapter maps ND_FLOPPY_DMA's disk-image backend port (one logical  **
** SECTOR per disk_req: disk_wr/lsect/format/drive/wordcount ->            **
** disk_done/disk_err + dbuf_addr/wdata/we/rdata, the contract read from   **
** ND-BUS-DEVICES/FLOPPY-DMA/circuit/ND_FLOPPY_DMA.v) onto ONE nd_storage  **
** client port. The disk-port driver below replays the device's observed   **
** handshake (fields registered with the req pulse, done sampled as a      **
** level, combinational dbuf_rdata).                                       **
**                                                                         **
** TWO TIERS in one run:                                                   **
**                                                                         **
** Tier A (unit): adapter vs a SCRIPTED client-port stub serving a 4096-   **
** byte image from a byte array (no SD, no SDRAM), plus a scripted disk-   **
** port driver. A full expectation shadow of the stub image is re-checked  **
** byte-for-byte after every write (RMW preservation proof). Checks:       **
**   (a1) not open: request -> clean done+err, ZERO client traffic         **
**   (a2) open_start -> exactly one c_open_req pulse                       **
**   (a3) full-sector read (fmt 3, 512 w), word-exact, one fetch           **
**   (a4) multi-chunk sequential read: same-block hit (no fetch), next     **
**        block miss (one fetch)                                           **
**   (a5) partial read (wordcount 100 inside a block), word-exact          **
**   (a6) full aligned BLOCK write (wc 1024): direct commit, NO pre-read   **
**   (a7) PARTIAL writes: RMW on a cache miss (pre-read counted) and on a  **
**        cache hit (no pre-read); untouched words preserved (shadow)      **
**   (a8) out-of-range read -> done+err, zero traffic, retry OK            **
**   (a9) step-6 TAIL RULE: size 3001 -> write to the partial tail block   **
**        errs with zero traffic; write to the full block 0 and a read     **
**        ending inside the file still work; a read past EOF errs          **
**   (a10) c_err on the fetch and on the COMMIT -> done+err, cache         **
**        dropped, no wedge, retry succeeds                                **
**   (a11) drive mismatch (DRIVE=0, request for drive 1): TOTAL silence    **
**   (a12) THE NEWEST REQUEST IS THE ONE THAT IS ANSWERED: a request is    **
**        given up and a new one sent on every clock around every step of  **
**        the old one (a read that fetches, a read from the kept block, a  **
**        write). The one answer that follows is the new sector's own      **
**        data; a write that was given up is on the image whole or not at  **
**        all; a new request for the other drive makes this instance       **
**        silent; the last of three requests in a row is the one answered  **
** Tier B (full stack): a second adapter on CLIENT 1 of the real           **
** nd_storage stack (reader + writer + mount + engine + fatchk) with the   **
** behavioral SD card model on nds_storage.img (FLOPPY1.IMG, 4096 B) and   **
** the behavioral mem-port model, skewed clocks. Checks:                   **
**   (b1) open via open_start: open_ok, size 4096                          **
**   (b2) read all four fmt-3 sectors, byte-exact vs the image pattern     **
**   (b3) write one full sector through the disk port; verify the bytes    **
**        LANDED IN THE RIGHT FLOPPY1.IMG CARD SECTORS (card.mem peek at   **
**        first_sector) and read back through the disk port after a        **
**        cache-flushing read of the other block                           **
**   (b4) RMW partial write (fmt 0 sector inside block 1): written region  **
**        exact on the card, neighbors inside the block preserved,         **
**        read-back exact                                                  **
**   (b5) out-of-range -> done+err with ZERO mem-port traffic              **
**   (b6) WHOLE-CARD shadow compare: except the two written regions, all   **
**        4 MB of the card image are byte-identical to the pre-test        **
**        snapshot (catches any stray write anywhere - stronger than       **
**        LEGAL_MIN_SECTOR)                                                **
**   plus card health: CMD CRC7 = 0, data CRC16 = 0                        **
**                                                                         **
** Request pulses are NONBLOCKING one-cycle pulses (repo lesson).          **
** Verdict: TB_RESULT: PASS / TB_RESULT: FAIL <reason>                     **
**                                                                         **
** Last reviewed: 11-JUL-2026                                              **
** Ronny Hansen                                                            **
*****************************************************************************/
`timescale 1ns / 1ps

module nd_storage_floppy_adapter_tb;

  localparam STOR_HALF = 18.5;  // ~27.03 MHz
  localparam CPU_HALF  = 21.7;  // ~23.04 MHz
  localparam N         = 7;

  localparam integer FLP_BYTES   = 4096;  // FLOPPY1.IMG in nds_storage.img
  localparam IMG_BYTES   = 4 * 1024 * 1024;
  localparam IMG_SECTORS = IMG_BYTES / 512;

  reg clk_stor = 0;
  always #STOR_HALF clk_stor = ~clk_stor;
  reg clk_cpu = 0;
  always #CPU_HALF clk_cpu = ~clk_cpu;

  reg rst_n = 0;

  integer errors = 0;

  // MUST match make_storage_image.sh (nds_flp1.bin)
  function [7:0] pat_flp(input integer k);
    pat_flp = ((k % 256) + 29 * ((k / 256) % 256) + 7) % 256;
  endfunction

  // file word w = {byte 2w, byte 2w+1} (big-endian, design doc 4.1)
  function [15:0] fw(input integer w);
    fw = {pat_flp(2 * w), pat_flp(2 * w + 1)};
  endfunction

  // deterministic write patterns (distinct per phase)
  function [15:0] wpatB(input integer w);
    wpatB = 16'h5A00 + w[15:0];
  endfunction
  function [15:0] wpatC(input integer w);
    wpatC = 16'hC300 ^ {w[7:0], w[15:8]};
  endfunction
  function [15:0] wpatD(input integer w);
    wpatD = 16'hD700 + {w[7:0], 1'b1, w[14:8]};
  endfunction
  function [15:0] wpatE(input integer w);
    wpatE = 16'hE100 ^ w[15:0];
  endfunction
  function [15:0] wpatF(input integer w);
    wpatF = 16'hF500 + w[15:0];
  endfunction

  // =====================================================================
  // Tier A: adapter vs scripted client-port stub + scripted disk driver
  // =====================================================================
  reg         ta_req = 0, ta_wr = 0;
  reg  [15:0] ta_lsect = 0;
  reg  [1:0]  ta_fmt = 0, ta_drive = 0;
  reg  [10:0] ta_wc = 0;
  wire        ta_done, ta_err;
  wire [ 3:0] ta_code;              // WHY, from nd_storage_status.vh
  wire [9:0]  ta_dbuf_addr;
  wire [15:0] ta_dbuf_wdata;
  wire        ta_dbuf_we;
  reg         ua_open_start = 0;

  wire        ua_open_req, ua_req, ua_wr;
  wire [15:0] ua_block;
  wire [15:0] ua_buf_rdata;

  reg         u_open_ok = 0;
  reg  [31:0] u_size = FLP_BYTES;
  reg         u_err_inject = 0;   // error EVERY client op
  reg         u_err_on_wr  = 0;   // error only client WRITE ops (the commit)

  reg         u_busy = 0, u_done = 0, u_err = 0, u_bwe = 0;
  // The reason the scripted client reports with u_err. The adapter must
  // hand it to the controller UNCHANGED - a failure inside nd_storage must
  // not be flattened into the adapter's own generic verdict.
  reg  [ 3:0] u_err_code = `NDS_ERR_CARDIO;
  reg  [9:0]  u_baddr = 0;
  reg  [15:0] u_bwdata = 0;

  // device sector buffer model (combinational readout, like the device)
  reg [15:0] ta_dev[0:1023];
  wire [15:0] ta_dbuf_rdata = ta_dev[ta_dbuf_addr];

  // capture of the adapter's read serve into the "device buffer"
  reg [15:0] ta_cap[0:1023];
  always @(posedge clk_cpu)
    if (ta_dbuf_we) ta_cap[ta_dbuf_addr] <= ta_dbuf_wdata;

  nd_storage_floppy_adapter #(
      .DRIVE(2'd0)
  ) dut_u (
      .clk_cpu       (clk_cpu),
      .rst_n         (rst_n),
      .disk_req      (ta_req),
      .disk_wr       (ta_wr),
      .disk_lsect    (ta_lsect),
      .disk_format   (ta_fmt),
      .disk_drive    (ta_drive),
      .disk_wordcount(ta_wc),
      .disk_done     (ta_done),
      .disk_err      (ta_err),
      .disk_err_code (ta_code),
      .dbuf_addr     (ta_dbuf_addr),
      .dbuf_wdata    (ta_dbuf_wdata),
      .dbuf_we       (ta_dbuf_we),
      .dbuf_rdata    (ta_dbuf_rdata),
      .open_start    (ua_open_start),
      .c_open_req    (ua_open_req),
      .c_open_ok     (u_open_ok),
      .c_open_err    (1'b0),
      .c_size_bytes  (u_size),
      .c_req         (ua_req),
      .c_wr          (ua_wr),
      .c_block       (ua_block),
      .c_busy        (u_busy),
      .c_done        (u_done),
      .c_err         (u_err),
      .c_err_code    (u_err_code),
      .c_buf_addr    (u_baddr),
      .c_buf_wdata   (u_bwdata),
      .c_buf_we      (u_bwe),
      .c_buf_rdata   (ua_buf_rdata)
  );

  // stub image (4096 B) + expectation shadow (updated by the driver on
  // every commanded write; compared byte-for-byte after each write op)
  reg [7:0] u_img[0:FLP_BYTES-1];
  reg [7:0] u_exp[0:FLP_BYTES-1];
  integer ii;
  initial begin
    for (ii = 0; ii < FLP_BYTES; ii = ii + 1) begin
      u_img[ii] = pat_flp(ii);
      u_exp[ii] = pat_flp(ii);
    end
  end

  // scripted client stub: read = stream 1024 big-endian words in;
  // write = pull 1024 words out with the engine's A/B/C address timing
  integer u_fetches = 0;
  integer u_writes  = 0;
  integer u_open_reqs = 0;
  reg [15:0] u_lblk = 0;
  reg        u_iswr = 0;
  integer u_wi = 0, u_dly = 0;
  reg [2:0] u_st = 0;
  reg [1:0] u_ph = 0;

  always @(posedge clk_cpu) begin
    u_done <= 1'b0;
    u_err  <= 1'b0;
    u_bwe  <= 1'b0;
    if (ua_open_req) begin
      u_open_reqs = u_open_reqs + 1;
      u_open_ok <= 1'b1;
    end
    case (u_st)
      3'd0: begin
        if (ua_req) begin
          if (ua_wr) u_writes = u_writes + 1;
          else u_fetches = u_fetches + 1;
          u_lblk <= ua_block;
          u_iswr <= ua_wr;
          u_busy <= 1'b1;
          u_dly  <= 5 + ((u_fetches + u_writes) % 7);
          u_st   <= 3'd1;
        end
      end
      3'd1: begin
        if (u_dly == 0) begin
          if (u_err_inject || (u_err_on_wr && u_iswr)) begin
            u_done <= 1'b1;
            u_err  <= 1'b1;
            u_busy <= 1'b0;
            u_st   <= 3'd0;
          end else if (u_iswr) begin
            u_wi <= 0;
            u_ph <= 2'd0;
            u_st <= 3'd3;
          end else begin
            u_wi <= 0;
            u_st <= 3'd2;
          end
        end else u_dly <= u_dly - 1;
      end
      3'd2: begin  // read: stream the block into the adapter
        if (u_wi < 1024) begin
          u_bwe    <= 1'b1;
          u_baddr  <= u_wi[9:0];
          u_bwdata <= {u_img[u_lblk*2048+2*u_wi], u_img[u_lblk*2048+2*u_wi+1]};
          u_wi     <= u_wi + 1;
        end else begin
          u_done <= 1'b1;
          u_busy <= 1'b0;
          u_st   <= 3'd0;
        end
      end
      3'd3: begin  // write: pull the block from the adapter (A/B/C timing)
        case (u_ph)
          2'd0: begin
            u_baddr <= u_wi[9:0];
            u_ph    <= 2'd1;
          end
          2'd1: u_ph <= 2'd2;
          2'd2: begin
            u_img[u_lblk*2048+2*u_wi]   = ua_buf_rdata[15:8];
            u_img[u_lblk*2048+2*u_wi+1] = ua_buf_rdata[7:0];
            u_ph <= 2'd0;
            if (u_wi == 1023) begin
              u_done <= 1'b1;
              u_busy <= 1'b0;
              u_st   <= 3'd0;
            end else u_wi <= u_wi + 1;
          end
          default: u_ph <= 2'd0;
        endcase
      end
      default: u_st <= 3'd0;
    endcase
  end

  // ---- tier A driver tasks --------------------------------------------
  // fields registered with the req pulse (same as the device engine)
  task a_op(input wr, input [1:0] fmt, input [15:0] lsect, input [10:0] wc,
            input [1:0] drv, input [31:0] max_cycles,
            output reg ok, output reg err);
    integer g;
    begin
      @(posedge clk_cpu);
      ta_wr    <= wr;
      ta_fmt   <= fmt;
      ta_lsect <= lsect;
      ta_wc    <= wc;
      ta_drive <= drv;
      ta_req   <= 1'b1;
      @(posedge clk_cpu);
      ta_req <= 1'b0;
      ok  = 0;
      err = 0;
      g   = 0;
      while (!ok && g < max_cycles) begin
        @(posedge clk_cpu);
        if (ta_done) begin
          ok  = 1;
          err = ta_err;
        end
        g = g + 1;
      end
    end
  endtask

  // record a commanded write into the expectation shadow
  task a_expect_write(input [1:0] fmt, input [15:0] lsect, input [10:0] wc);
    integer w0, w, wps;
    reg [15:0] dv;
    begin
      wps = (fmt == 2'd0) ? 256 : (fmt == 2'd1) ? 128 :
            (fmt == 2'd2) ? 64 : 512;
      w0  = lsect * wps;
      for (w = 0; w < wc; w = w + 1) begin
        dv = ta_dev[w];
        u_exp[2*(w0+w)]   = dv[15:8];
        u_exp[2*(w0+w)+1] = dv[7:0];
      end
    end
  endtask

  // full byte compare of the stub image vs the expectation shadow
  task a_check_img(input integer code);
    integer b;
    begin
      for (b = 0; b < FLP_BYTES; b = b + 1) begin
        if (u_img[b] !== u_exp[b]) begin
          if (errors < 10)
            $display("FAIL: (a%0d) stub image byte %0d: got %02x want %02x",
                     code, b, u_img[b], u_exp[b]);
          errors = errors + 1;
        end
      end
    end
  endtask

  // compare a read capture against the expectation shadow
  task a_check_cap(input [1:0] fmt, input [15:0] lsect, input [10:0] wc,
                   input integer code);
    integer w0, w, wps;
    reg [15:0] want;
    begin
      wps = (fmt == 2'd0) ? 256 : (fmt == 2'd1) ? 128 :
            (fmt == 2'd2) ? 64 : 512;
      w0  = lsect * wps;
      for (w = 0; w < wc; w = w + 1) begin
        want = {u_exp[2*(w0+w)], u_exp[2*(w0+w)+1]};
        if (ta_cap[w] !== want) begin
          if (errors < 10)
            $display("FAIL: (a%0d) capture word %0d: got %04x want %04x",
                     code, w, ta_cap[w], want);
          errors = errors + 1;
        end
      end
    end
  endtask

  // ---- (a12) the device's side of the handshake, for a request given up --
  //
  // ND_FLOPPY_DMA cannot tell the adapter to stop. After a device clear or a
  // master clear it forgets the sector it waited for, and its next command
  // sends a new disk_req, also while the adapter still works on the old one.
  // The device, and this driver like it:
  //   - waits for an answer from the clock it raises disk_req (ta_wait);
  //   - takes buffer words only while it waits for a sector to READ, and not
  //     in the clock its own disk_req is on the wire (ta_cap2);
  //   - takes the first disk_done in a clock AFTER the one with its disk_req
  //     on the wire as the answer to the sector it asked for last.
  // What the adapter owes it: every disk_done after a disk_req answers THAT
  // request, with that sector's own data, and no more of the old sector.
  reg        ta_wait = 0;
  reg [15:0] ta_cap2[0:1023];
  always @(posedge clk_cpu)
    if (ta_dbuf_we && ta_wait && !ta_req) ta_cap2[ta_dbuf_addr] <= ta_dbuf_wdata;

  // One round, all sectors 64 words (format 2; sectors 0-15 are block 0 of
  // the image, 16-31 block 1). The OLD request (read or write, drive 0) is
  // sent and given up, and the NEW request, a read of sector lsect2 for drive
  // drv2, is sent in the next clock. WHEN the old one is given up:
  //   trig 0: d clocks after the old request's pulse;
  //   trig 1: d clocks after the client stub has 8 words left of a block it
  //           is READING for the adapter (the end of a fetch or of a write's
  //           pre-read: d walks over the c_done clock and what follows it);
  //   trig 2: d clocks after the stub has 8 words left of a block it is
  //           WRITING (the end of a write's commit).
  // The stub's own delay before a block changes from round to round, so the
  // place is taken from the stub and not counted from the request.
  //   dones  = disk_done pulses seen after the new request's clock, until the
  //            adapter and the client stub are at rest
  //   fills  = dbuf_we pulses seen after the answer was taken (or, for the
  //            other drive, after the new request's clock)
  //   bad    = words of the captured sector that are not sector lsect2's
  //            (drive 0 only; -1 when no answer came, -2 when the place to
  //            give the old request up was never reached)
  task a_giveup(input wr1, input [15:0] lsect1, input integer trig, input integer d,
                input [1:0] drv2, input [15:0] lsect2,
                output integer dones, output integer fills, output integer bad);
    integer g, w, rest;
    reg taken, lost;
    reg [15:0] want;
    begin
      @(posedge clk_cpu);
      ta_wr    <= wr1;
      ta_fmt   <= 2'd2;
      ta_lsect <= lsect1;
      ta_wc    <= 11'd64;
      ta_drive <= 2'd0;
      ta_req   <= 1'b1;
      ta_wait  <= !wr1;
      @(posedge clk_cpu);
      ta_req <= 1'b0;
      g = 0;
      if (trig == 1)
        while (!(u_st == 3'd2 && u_wi >= 1016) && g < 20000) begin
          @(posedge clk_cpu); g = g + 1;
        end
      if (trig == 2)
        while (!(u_st == 3'd3 && u_wi >= 1016) && g < 20000) begin
          @(posedge clk_cpu); g = g + 1;
        end
      lost = (g >= 20000);
      repeat (d) @(posedge clk_cpu);
      for (w = 0; w < 1024; w = w + 1) ta_cap2[w] = 16'hDEAD;
      ta_wr    <= 1'b0;                  // given up; the new request
      ta_lsect <= lsect2;
      ta_drive <= drv2;
      ta_req   <= 1'b1;
      ta_wait  <= 1'b1;
      @(posedge clk_cpu);
      ta_req <= 1'b0;
      dones = 0; fills = 0; taken = 0; g = 0; rest = 0;
      while (rest < 8 && g < 60000) begin
        @(posedge clk_cpu);
        if (ta_done) begin
          dones = dones + 1;
          if (!taken) begin taken = 1; ta_wait <= 1'b0; end
        end else if (ta_dbuf_we && (taken || drv2 != 2'd0)) fills = fills + 1;
        if (dut_u.s_state == 4'd0 && u_st == 3'd0) rest = rest + 1;
        else rest = 0;
        g = g + 1;
      end
      ta_wait <= 1'b0;
      bad = 0;
      if (lost) bad = -2;
      else if (drv2 == 2'd0) begin
        if (!taken) bad = -1;
        else
          for (w = 0; w < 64; w = w + 1) begin
            want = {u_exp[2*(lsect2*64+w)], u_exp[2*(lsect2*64+w)+1]};
            if (ta_cap2[w] !== want) bad = bad + 1;
          end
      end
    end
  endtask

  // After a write that was given up: the 64 words of sector lsect (format 2)
  // on the stub image are the old content (nothing landed) or the device's
  // words (the whole write landed). landed = 1 / 0, or -1 for a mix.
  task a_write_fate(input [15:0] lsect, output integer landed);
    integer w, n_old, n_new;
    reg [15:0] got, was, dv;
    begin
      n_old = 0; n_new = 0;
      for (w = 0; w < 64; w = w + 1) begin
        got = {u_img[2*(lsect*64+w)], u_img[2*(lsect*64+w)+1]};
        was = {u_exp[2*(lsect*64+w)], u_exp[2*(lsect*64+w)+1]};
        dv  = ta_dev[w];
        if (got === was) n_old = n_old + 1;
        if (got === dv)  n_new = n_new + 1;
      end
      landed = (n_new == 64) ? 1 : (n_old == 64) ? 0 : -1;
    end
  endtask

  // (a12) counters, and one round's verdict added to them
  integer gd, gdones, gfills, gbad, gland;
  integer n_round, n_noans, n_wrong, n_extra, n_fill, n_half, n_landed, n_dropped;
  task a_tally(input [8*4-1:0] tag, input integer trig, input integer d,
               input [15:0] lsect2);
    begin
      n_round = n_round + 1;
      if (gbad < 0) n_noans = n_noans + 1;
      if (gbad > 0) begin
        n_wrong = n_wrong + 1;
        if (n_wrong <= 3)
          $display("FAIL: (%0s) old request given up at place %0d + %0d clocks: the answer to the new sector %0d has %0d of 64 words wrong, word 0 = %04x (want %04x)",
                   tag, trig, d, lsect2, gbad, ta_cap2[0],
                   {u_exp[2*lsect2*64], u_exp[2*lsect2*64+1]});
      end
      if (gdones > 1) n_extra = n_extra + 1;
      if (gfills != 0) n_fill = n_fill + 1;
    end
  endtask

  // =====================================================================
  // Tier B: adapter on client 1 of the REAL nd_storage stack
  // =====================================================================
  wire        sd1_clk, sd1_cmd_o, sd1_cmd_oe, sd1_dat0_o, sd1_dat0_oe;
  // SD lines resolved by MUX, no tristates (14-JUL-2026): host output-enable
  // wins, then the card, then the bus pullup (1) - same rule as
  // nd_storage_vtop.v:92.
  wire        cm_cmd_o, cm_cmd_oe, cm_dat0_o, cm_dat0_oe;
  wire        sd1_cmd  = sd1_cmd_oe  ? sd1_cmd_o  : (cm_cmd_oe  ? cm_cmd_o  : 1'b1);
  wire        sd1_dat0 = sd1_dat0_oe ? sd1_dat0_o : (cm_dat0_oe ? cm_dat0_o : 1'b1);

  wire        mem_start_w, mem_we_w, mem_busy_w, mem_done_w;
  wire [19:0] mem_addr_w;
  wire [31:0] mem_wdata_w, mem_rdata_w;

  reg         fb_req = 0, fb_wr = 0;
  reg  [15:0] fb_lsect = 0;
  reg  [1:0]  fb_fmt = 0, fb_drive = 0;
  reg  [10:0] fb_wc = 0;
  wire        fb_done, fb_err;
  wire [ 3:0] fb_code;
  wire [9:0]  fb_dbuf_addr;
  wire [15:0] fb_dbuf_wdata;
  wire        fb_dbuf_we;
  reg         fb_open_start = 0;

  reg [15:0] fb_dev[0:1023];
  wire [15:0] fb_dbuf_rdata = fb_dev[fb_dbuf_addr];

  reg [15:0] fb_cap[0:1023];
  always @(posedge clk_cpu)
    if (fb_dbuf_we) fb_cap[fb_dbuf_addr] <= fb_dbuf_wdata;

  wire        fb_open_req, fb_creq, fb_cwr;
  wire [15:0] fb_block;
  wire [15:0] fb_buf_rdata;

  wire [N-1:0]    open_ok_w, open_err_w, busy_w, done_w, err_w, buf_we_w;
  wire [N*4-1:0]  err_code_w;
  wire [N*32-1:0] size_bytes_w;
  wire [N*10-1:0] buf_addr_w;
  wire [N*16-1:0] buf_wdata_w;
  wire [1:0]      sd_status_w, card_type_w, fs_type_w;

  nd_storage_floppy_adapter #(
      .DRIVE(2'd0)
  ) dut_f (
      .clk_cpu       (clk_cpu),
      .rst_n         (rst_n),
      .disk_req      (fb_req),
      .disk_wr       (fb_wr),
      .disk_lsect    (fb_lsect),
      .disk_format   (fb_fmt),
      .disk_drive    (fb_drive),
      .disk_wordcount(fb_wc),
      .disk_done     (fb_done),
      .disk_err      (fb_err),
      .disk_err_code (fb_code),
      .dbuf_addr     (fb_dbuf_addr),
      .dbuf_wdata    (fb_dbuf_wdata),
      .dbuf_we       (fb_dbuf_we),
      .dbuf_rdata    (fb_dbuf_rdata),
      .open_start    (fb_open_start),
      .c_open_req    (fb_open_req),
      .c_open_ok     (open_ok_w[1]),
      .c_open_err    (open_err_w[1]),
      .c_size_bytes  (size_bytes_w[63:32]),
      .c_req         (fb_creq),
      .c_wr          (fb_cwr),
      .c_block       (fb_block),
      .c_busy        (busy_w[1]),
      .c_done        (done_w[1]),
      .c_err         (err_w[1]),
      .c_err_code    (err_code_w[7:4]),
      .c_buf_addr    (buf_addr_w[19:10]),
      .c_buf_wdata   (buf_wdata_w[31:16]),
      .c_buf_we      (buf_we_w[1]),
      .c_buf_rdata   (fb_buf_rdata)
  );

  nd_storage #(
      .N_CLIENTS (N),
      .RD_CLK_DIV(3'd1),
      .WR_CLKDIV (8'd2),
      .WD_MAX    (32'd5_000_000),
      .SIMULATE  (1)
  ) dut_s (
      .clk_stor  (clk_stor),
      .rst_stor_n(rst_n),
      .clk_cpu   (clk_cpu),
      .rst_cpu_n (rst_n),
      .sd_clk_o  (sd1_clk),
      .sd_cmd_i  (sd1_cmd),
      .sd_cmd_o  (sd1_cmd_o),
      .sd_cmd_oe (sd1_cmd_oe),
      .sd_dat0_i (sd1_dat0),
      .sd_dat0_o (sd1_dat0_o),
      .sd_dat0_oe(sd1_dat0_oe),
      .mem_start (mem_start_w),
      .mem_we    (mem_we_w),
      .mem_addr  (mem_addr_w),
      .mem_wdata (mem_wdata_w),
      .mem_rdata (mem_rdata_w),
      .mem_busy  (mem_busy_w),
      .mem_done  (mem_done_w),
      .open_req  ({5'd0, fb_open_req, 1'b0}),
      .open_ok   (open_ok_w),
      .open_err  (open_err_w),
      .size_bytes(size_bytes_w),
      .req       ({5'd0, fb_creq, 1'b0}),
      .wr        ({5'd0, fb_cwr, 1'b0}),
      .block     ({80'd0, fb_block, 16'd0}),
      .busy      (busy_w),
      .done      (done_w),
      .err       (err_w),
      .err_code  (err_code_w),
      .buf_addr  (buf_addr_w),
      .buf_wdata (buf_wdata_w),
      .buf_we    (buf_we_w),
      .buf_rdata ({{5{16'd0}}, fb_buf_rdata, 16'd0}),
      .sd_status (sd_status_w),
      .card_type (card_type_w),
      .fs_type   (fs_type_w)
  );

  nds_mem_model #(
      .MEM_WORDS(32768)
  ) u_mem (
      .clk  (clk_stor),
      .rst_n(rst_n),
      .start(mem_start_w),
      .we   (mem_we_w),
      .addr (mem_addr_w),
      .wdata(mem_wdata_w),
      .rdata(mem_rdata_w),
      .busy (mem_busy_w),
      .done (mem_done_w)
  );

  // writes ARE legal in this tb (to FLOPPY1.IMG data sectors); the
  // whole-card shadow compare below is the strong stray-write gate
  sd_card_model #(
      .IMAGE           ("nds_storage.img"),
      .MAX_BYTES       (IMG_BYTES),
      .LEGAL_MIN_SECTOR(0)
  ) card (
      .sd_clk   (sd1_clk),
      .sd_cmd_i (sd1_cmd),  .sd_cmd_o (cm_cmd_o),  .sd_cmd_oe (cm_cmd_oe),
      .sd_dat0_i(sd1_dat0), .sd_dat0_o(cm_dat0_o), .sd_dat0_oe(cm_dat0_oe),
      .sd_dat1_i(1'b1), .sd_dat1_o(), .sd_dat1_oe(),
      .sd_dat2_i(1'b1), .sd_dat2_o(), .sd_dat2_oe(),
      .sd_dat3_i(1'b1), .sd_dat3_o(), .sd_dat3_oe()
  );

  // whole-card snapshot (taken before any tier-B activity)
  reg [7:0] card_shadow[0:IMG_BYTES-1];
  reg [31:0] f_first_sec;

  // sticky monitors for the tier-B out-of-range silence window
  reg f_watch = 0;
  integer f_watch_mems = 0, f_watch_reqs = 0;
  always @(posedge clk_cpu)
    if (f_watch && fb_creq) f_watch_reqs = f_watch_reqs + 1;
  always @(posedge clk_stor)
    if (f_watch && mem_start_w) f_watch_mems = f_watch_mems + 1;

  task b_op(input wr, input [1:0] fmt, input [15:0] lsect, input [10:0] wc,
            input [31:0] max_cycles, output reg ok, output reg err);
    integer g;
    begin
      @(posedge clk_cpu);
      fb_wr    <= wr;
      fb_fmt   <= fmt;
      fb_lsect <= lsect;
      fb_wc    <= wc;
      fb_drive <= 2'd0;
      fb_req   <= 1'b1;
      @(posedge clk_cpu);
      fb_req <= 1'b0;
      ok  = 0;
      err = 0;
      g   = 0;
      while (!ok && g < max_cycles) begin
        @(posedge clk_cpu);
        if (fb_done) begin
          ok  = 1;
          err = fb_err;
        end
        g = g + 1;
      end
    end
  endtask

  // =====================================================================
  // test sequence
  // =====================================================================
  integer k, f0, w0, b;
  reg gok, gerr;
  reg [7:0] expb;
  integer shadow_diffs;

  initial begin
`ifdef DUMPFILE
    $dumpfile("nd_storage_floppy_adapter_tb.vcd");
    $dumpvars(0, nd_storage_floppy_adapter_tb);
`endif
    repeat (10) @(posedge clk_stor);
    rst_n = 1;
    repeat (20) @(posedge clk_cpu);

    // ---- Tier A ---------------------------------------------------------

    // (a1) not open: read request -> clean done+err, zero client traffic
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd0, 32'd2000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (a1) not-open request (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    if (u_fetches !== 0 || u_writes !== 0) begin
      $display("FAIL: (a1) client traffic before open (%0d/%0d)",
               u_fetches, u_writes);
      errors = errors + 1;
    end

    // (a2) open_start -> exactly one c_open_req pulse
    @(posedge clk_cpu);
    ua_open_start <= 1'b1;
    @(posedge clk_cpu);
    ua_open_start <= 1'b0;
    repeat (10) @(posedge clk_cpu);
    if (u_open_reqs !== 1 || u_open_ok !== 1'b1) begin
      $display("FAIL: (a2) open_start pass-through (reqs=%0d ok=%b)",
               u_open_reqs, u_open_ok);
      errors = errors + 1;
    end

    // (a3) full-sector read: fmt 3 (512 w) lsect 0, one fetch
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("TB_RESULT: FAIL (a3) read did not complete (ok=%b err=%b)", gok, gerr);
      $finish;
    end
    a_check_cap(2'd3, 16'd0, 11'd512, 3);
    if (u_fetches !== 1) begin
      $display("FAIL: (a3) fetch count %0d (want 1)", u_fetches);
      errors = errors + 1;
    end

    // (a4) multi-chunk sequential: lsect 1 = same block (hit), lsect 2/3 =
    // block 1 (one more fetch)
    a_op(1'b0, 2'd3, 16'd1, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a4) lsect 1 read (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd3, 16'd1, 11'd512, 4);
    if (u_fetches !== 1) begin
      $display("FAIL: (a4) same-block read refetched (%0d)", u_fetches);
      errors = errors + 1;
    end
    a_op(1'b0, 2'd3, 16'd2, 11'd512, 2'd0, 32'd20000, gok, gerr);
    a_check_cap(2'd3, 16'd2, 11'd512, 4);
    a_op(1'b0, 2'd3, 16'd3, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a4) lsect 3 read (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd3, 16'd3, 11'd512, 4);
    if (u_fetches !== 2) begin
      $display("FAIL: (a4) fetch count %0d (want 2)", u_fetches);
      errors = errors + 1;
    end

    // (a5) partial read: fmt 0 lsect 1 (block 0, word offset 256), 100 words
    // (cache holds block 1 now -> one refetch)
    a_op(1'b0, 2'd0, 16'd1, 11'd100, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a5) partial read (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd0, 16'd1, 11'd100, 5);
    if (u_fetches !== 3) begin
      $display("FAIL: (a5) fetch count %0d (want 3)", u_fetches);
      errors = errors + 1;
    end

    // (a6) full aligned BLOCK write (wc 1024, fmt 3 lsect 0 -> block 0,
    // offset 0): direct commit, NO pre-read
    for (k = 0; k < 1024; k = k + 1) ta_dev[k] = wpatB(k);
    f0 = u_fetches;
    a_expect_write(2'd3, 16'd0, 11'd1024);
    a_op(1'b1, 2'd3, 16'd0, 11'd1024, 2'd0, 32'd30000, gok, gerr);
    if (!gok || gerr) begin
      $display("TB_RESULT: FAIL (a6) full-block write (ok=%b err=%b)", gok, gerr);
      $finish;
    end
    if (u_fetches !== f0) begin
      $display("FAIL: (a6) full-block write issued a pre-read (%0d)",
               u_fetches - f0);
      errors = errors + 1;
    end
    if (u_writes !== 1) begin
      $display("FAIL: (a6) write count %0d (want 1)", u_writes);
      errors = errors + 1;
    end
    a_check_img(6);

    // (a7) PARTIAL write, cache MISS (cache = block 0 after a6): fmt 3
    // lsect 3 -> block 1 offset 512 -> RMW pre-read + commit
    for (k = 0; k < 512; k = k + 1) ta_dev[k] = wpatC(k);
    f0 = u_fetches;
    a_expect_write(2'd3, 16'd3, 11'd512);
    a_op(1'b1, 2'd3, 16'd3, 11'd512, 2'd0, 32'd30000, gok, gerr);
    if (!gok || gerr) begin
      $display("TB_RESULT: FAIL (a7) RMW-miss write (ok=%b err=%b)", gok, gerr);
      $finish;
    end
    if (u_fetches !== f0 + 1) begin
      $display("FAIL: (a7) RMW miss pre-read count (%0d)", u_fetches - f0);
      errors = errors + 1;
    end
    a_check_img(7);
    // PARTIAL write, cache HIT (cache = block 1 now): fmt 3 lsect 2 ->
    // block 1 offset 0 -> overlay only, no pre-read
    for (k = 0; k < 512; k = k + 1) ta_dev[k] = wpatD(k);
    f0 = u_fetches;
    a_expect_write(2'd3, 16'd2, 11'd512);
    a_op(1'b1, 2'd3, 16'd2, 11'd512, 2'd0, 32'd30000, gok, gerr);
    if (!gok || gerr) begin
      $display("TB_RESULT: FAIL (a7) RMW-hit write (ok=%b err=%b)", gok, gerr);
      $finish;
    end
    if (u_fetches !== f0) begin
      $display("FAIL: (a7) RMW hit issued a pre-read (%0d)", u_fetches - f0);
      errors = errors + 1;
    end
    a_check_img(7);
    if (u_writes !== 3) begin
      $display("FAIL: (a7) write count %0d (want 3)", u_writes);
      errors = errors + 1;
    end

    // (a8) out-of-range read (fmt 3 lsect 4 ends at byte 5120 > 4096):
    // clean done+err, zero traffic, retry OK
    f0 = u_fetches;
    a_op(1'b0, 2'd3, 16'd4, 11'd512, 2'd0, 32'd2000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (a8) out-of-range read (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    // ...and say WHICH refusal. Before 09-AUG-2026 "no file mounted",
    // "past the end of the image" and "the transfer straddles a block"
    // were one anonymous bit at the controller.
    if (ta_code !== `NDS_ERR_RANGE) begin
      $display("FAIL: (a8) out-of-range reason %0d, want RANGE", ta_code);
      errors = errors + 1;
    end
    if (u_fetches !== f0) begin
      $display("FAIL: (a8) out-of-range caused traffic");
      errors = errors + 1;
    end
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a8) retry after OOR (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd3, 16'd0, 11'd512, 8);

    // (a9) step-6 TAIL RULE: shrink the file to 3001 bytes (NOT a 2048
    // multiple). Writes touching the partial tail block 1 must ERR with
    // zero traffic; block 0 stays writable; reads ending inside the file
    // still work; reads past EOF err.
    u_size = 32'd3001;
    f0 = u_fetches;
    k  = u_writes;
    a_op(1'b1, 2'd3, 16'd2, 11'd512, 2'd0, 32'd2000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (a9) tail-block write not refused (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    if (ta_code !== `NDS_ERR_RANGE) begin
      $display("FAIL: (a9) tail-block write reason %0d, want RANGE", ta_code);
      errors = errors + 1;
    end
    if (u_fetches !== f0 || u_writes !== k) begin
      $display("FAIL: (a9) tail-block write caused traffic");
      errors = errors + 1;
    end
    for (b = 0; b < 256; b = b + 1) ta_dev[b] = wpatE(b);
    a_expect_write(2'd0, 16'd0, 11'd256);
    a_op(1'b1, 2'd0, 16'd0, 11'd256, 2'd0, 32'd30000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a9) full-block-0 write refused (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    if (ta_code !== `NDS_ERR_NONE) begin
      $display("FAIL: (a9) a SUCCESS reported reason %0d, want NONE", ta_code);
      errors = errors + 1;
    end
    a_check_img(9);
    a_op(1'b0, 2'd3, 16'd3, 11'd512, 2'd0, 32'd2000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (a9) read past EOF not refused (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_op(1'b0, 2'd0, 16'd4, 11'd256, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a9) in-range read near EOF refused (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd0, 16'd4, 11'd256, 9);
    u_size = FLP_BYTES;

    // (a10) c_err on the FETCH: done+err, cache dropped, retry succeeds
    u_err_inject = 1;
    f0 = u_fetches;
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (a10) fetch c_err not reported (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    // the reason must arrive UNCHANGED: the adapter passes on what
    // nd_storage said, it does not substitute a verdict of its own
    if (ta_code !== u_err_code) begin
      $display("FAIL: (a10) fetch reason %0d, want the injected %0d",
               ta_code, u_err_code);
      errors = errors + 1;
    end
    if (u_fetches !== f0 + 1) begin
      $display("FAIL: (a10) errored fetch not attempted");
      errors = errors + 1;
    end
    u_err_inject = 0;
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a10) retry after fetch c_err (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd3, 16'd0, 11'd512, 10);
    // c_err on the COMMIT only (cache-hit overlay path): done+err, cache
    // dropped; the retry re-fetches (RMW) and succeeds
    u_err_on_wr = 1;
    for (k = 0; k < 512; k = k + 1) ta_dev[k] = wpatF(k);
    a_op(1'b1, 2'd3, 16'd1, 11'd512, 2'd0, 32'd30000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (a10) commit c_err not reported (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    if (ta_code !== u_err_code) begin
      $display("FAIL: (a10) commit reason %0d, want the injected %0d",
               ta_code, u_err_code);
      errors = errors + 1;
    end
    a_check_img(10);  // failed commit must not have changed the stub image
    u_err_on_wr = 0;
    f0 = u_fetches;
    a_expect_write(2'd3, 16'd1, 11'd512);
    a_op(1'b1, 2'd3, 16'd1, 11'd512, 2'd0, 32'd30000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a10) retry after commit c_err (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    if (u_fetches !== f0 + 1) begin
      $display("FAIL: (a10) retry did not re-fetch after dropped cache (%0d)",
               u_fetches - f0);
      errors = errors + 1;
    end
    a_check_img(10);

    // (a11) drive mismatch: DRIVE=0 adapter must be TOTALLY silent for a
    // drive-1 request (in a 2-drive system the other instance answers)
    f0 = u_fetches;
    k  = u_writes;
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd1, 32'd400, gok, gerr);
    if (gok) begin
      $display("FAIL: (a11) adapter answered a drive-1 request");
      errors = errors + 1;
    end
    if (u_fetches !== f0 || u_writes !== k) begin
      $display("FAIL: (a11) drive-1 request caused traffic");
      errors = errors + 1;
    end
    a_op(1'b0, 2'd3, 16'd0, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a11) drive-0 request after mismatch (ok=%b err=%b)",
               gok, gerr);
      errors = errors + 1;
    end

    // (a12) THE NEWEST REQUEST IS THE ONE THAT IS ANSWERED (the driver and
    // the rule are described at a_giveup above).
    //
    // 12a: the old request is a READ that fetches. Sectors 5 and 6 are in
    // block 0 of the image and sectors 21 and 22 in block 1; the adapter
    // keeps one block, and the old sector is always in the block it does not
    // hold, so the old read is a fetch from the client every round.
    //   11 rounds, old = sector 5, new = sector 21 (another block: the new
    //   request is a fetch too): the new request on each of the first 8
    //   clocks of the old one and at three places in the middle of its fetch.
    //   104 rounds, old = 5 / new = 6 and old = 21 / new = 22 in turn (the
    //   new sector is in the block the old fetch brings): the new request on
    //   each of 31 clocks from 8 words before the end of the fetch, then on
    //   every second clock up to 176 - over the c_done clock, all 128 clocks
    //   in which the adapter hands the 64 words to the device, its disk_done,
    //   and past it.
    n_round = 0; n_noans = 0; n_wrong = 0; n_extra = 0; n_fill = 0;
    a_op(1'b0, 2'd2, 16'd21, 11'd64, 2'd0, 32'd20000, gok, gerr);  // kept block = 1
    for (gd = 0; gd < 11; gd = gd + 1) begin
      w0 = (gd < 8) ? gd : (gd == 8) ? 20 : (gd == 9) ? 300 : 700;
      a_giveup(1'b0, 16'd5, 0, w0, 2'd0, 16'd21, gdones, gfills, gbad);
      a_tally("12a", 0, w0, 16'd21);
    end
    for (gd = 0; gd < 104; gd = gd + 1) begin
      w0 = (gd < 31) ? gd : 32 + 2 * (gd - 31);                    // 0..30, 32..176
      if (gd % 2 == 0) begin
        a_giveup(1'b0, 16'd5, 1, w0, 2'd0, 16'd6, gdones, gfills, gbad);
        a_tally("12a", 1, w0, 16'd6);
      end else begin
        a_giveup(1'b0, 16'd21, 1, w0, 2'd0, 16'd22, gdones, gfills, gbad);
        a_tally("12a", 1, w0, 16'd22);
      end
    end
    // 12b: the old read is served from the kept block (the new sector is in
    // the same block), no client traffic at all: every clock 0..149 from the
    // old request, which is all of its 128 clocks and past its answer.
    a_op(1'b0, 2'd2, 16'd5, 11'd64, 2'd0, 32'd20000, gok, gerr);   // kept block = 0
    f0 = u_fetches;
    for (gd = 0; gd < 150; gd = gd + 1) begin
      if (gd % 2 == 0) begin
        a_giveup(1'b0, 16'd5, 0, gd, 2'd0, 16'd6, gdones, gfills, gbad);
        a_tally("12b", 0, gd, 16'd6);
      end else begin
        a_giveup(1'b0, 16'd6, 0, gd, 2'd0, 16'd5, gdones, gfills, gbad);
        a_tally("12b", 0, gd, 16'd5);
      end
    end
    if (u_fetches !== f0) begin
      $display("FAIL: (a12b) reads inside the kept block fetched from the client (%0d)",
               u_fetches - f0);
      errors = errors + 1;
    end
    $display("(a12) old READ given up, new read: %0d rounds; no answer %0d, wrong sector's data %0d, a second answer %0d, buffer words after the answer %0d",
             n_round, n_noans, n_wrong, n_extra, n_fill);
    if (n_round !== 265 || n_noans !== 0 || n_wrong !== 0 || n_extra !== 0 || n_fill !== 0) begin
      $display("FAIL: (a12) a read that was given up: the newest request was not the one answered");
      errors = errors + 1;
    end

    // 12c: the old request is a WRITE of sector 5 (block 0; the adapter keeps
    // block 1 when it starts, so it is a pre-read of the block, the 64 words
    // collected from the device in 192 clocks, and the commit of the block).
    // It is given up on the first 6 clocks; on 31 clocks from 8 words before
    // the end of the pre-read and then on every third clock up to 214 (the
    // c_done of the pre-read, the whole collecting, the start of the
    // commit); twice in the middle of the commit; and on 41 clocks from 8
    // words before the end of the commit (its c_done, the disk_done, past
    // it). The new request reads sector 21 (block 1). The new sector's
    // answer must be right, and the write that was given up must be on the
    // image WHOLE or NOT AT ALL.
    n_round = 0; n_noans = 0; n_wrong = 0; n_extra = 0; n_fill = 0;
    n_half = 0; n_landed = 0; n_dropped = 0;
    a_op(1'b0, 2'd2, 16'd21, 11'd64, 2'd0, 32'd20000, gok, gerr);  // kept block = 1
    for (gd = 0; gd < 142; gd = gd + 1) begin
      if (gd < 6)        begin k = 0; w0 = gd; end
      else if (gd < 37)  begin k = 1; w0 = gd - 6; end              // 0..30
      else if (gd < 99)  begin k = 1; w0 = 31 + 3 * (gd - 37); end  // 31..214
      else if (gd < 101) begin k = 1; w0 = (gd == 99) ? 600 : 1500; end
      else               begin k = 2; w0 = gd - 101; end            // 0..40
      for (b = 0; b < 64; b = b + 1) ta_dev[b] = 16'h7000 ^ (gd[15:0] * 16'd257) ^ b[15:0];
      a_giveup(1'b1, 16'd5, k, w0, 2'd0, 16'd21, gdones, gfills, gbad);
      a_tally("12c", k, w0, 16'd21);
      a_write_fate(16'd5, gland);
      if (gland < 0) n_half = n_half + 1;
      if (gland == 1) begin
        n_landed = n_landed + 1;
        a_expect_write(2'd2, 16'd5, 11'd64);
      end
      if (gland == 0) n_dropped = n_dropped + 1;
    end
    a_check_img(12);   // and nothing else on the image was touched
    $display("(a12) old WRITE given up, new read: %0d rounds; no answer %0d, wrong sector's data %0d, a second answer %0d, buffer words after the answer %0d",
             n_round, n_noans, n_wrong, n_extra, n_fill);
    $display("(a12)   the write that was given up: landed whole %0d, not at all %0d, half %0d",
             n_landed, n_dropped, n_half);
    if (n_round !== 142 || n_noans !== 0 || n_wrong !== 0 || n_extra !== 0 || n_fill !== 0 ||
        n_half !== 0) begin
      $display("FAIL: (a12) a write that was given up: the newest request was not the one answered");
      errors = errors + 1;
    end
    if (n_landed == 0 || n_dropped == 0) begin
      $display("FAIL: (a12c) the rounds did not meet both a write that landed and one that was dropped");
      errors = errors + 1;
    end

    // 12d: the new request is for the OTHER drive. This instance gives its
    // own work up and is silent from the new request's clock on: no
    // disk_done, no dbuf_we (in a two drive system the other instance
    // answers, and the outputs of the two are OR-ed together).
    n_round = 0; n_noans = 0; n_extra = 0; n_fill = 0;
    a_op(1'b0, 2'd2, 16'd21, 11'd64, 2'd0, 32'd20000, gok, gerr);  // kept block = 1
    for (gd = 0; gd < 67; gd = gd + 1) begin
      k  = (gd < 8) ? 0 : 1;
      w0 = (gd < 8) ? gd : 3 * (gd - 8);                            // 0..174
      // the kept block changes only when the old fetch landed; ask for the
      // sector the adapter does not hold, so every round is a fetch
      if (dut_u.s_have_blk && dut_u.s_cur_blk == 16'd0)
        a_giveup(1'b0, 16'd21, k, w0, 2'd1, 16'd5, gdones, gfills, gbad);
      else
        a_giveup(1'b0, 16'd5, k, w0, 2'd1, 16'd21, gdones, gfills, gbad);
      n_round = n_round + 1;
      if (gbad < 0) n_noans = n_noans + 1;
      if (gdones != 0) n_extra = n_extra + 1;
      if (gfills != 0) n_fill = n_fill + 1;
    end
    $display("(a12) old read given up, new request for the other drive: %0d rounds; an answer from this drive %0d, buffer words from this drive %0d",
             n_round, n_extra, n_fill);
    if (n_round !== 67 || n_noans !== 0 || n_extra !== 0 || n_fill !== 0) begin
      $display("FAIL: (a12d) a request for the other drive did not silence this one");
      errors = errors + 1;
    end
    // and this drive still answers afterwards
    a_op(1'b0, 2'd3, 16'd2, 11'd512, 2'd0, 32'd20000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (a12d) drive-0 request after the other drive's (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    a_check_cap(2'd3, 16'd2, 11'd512, 12);

    // 12e: THREE requests in a row. The first is a read that fetches block
    // 0; the second (sector 22) comes 3, 133, 263 ... clocks later and the
    // third (sector 6) 1 to 5 clocks after the second, while the first one's
    // block is still being fetched. The one answer is the third sector's.
    n_round = 0; n_noans = 0; n_wrong = 0; n_extra = 0; n_fill = 0;
    for (gd = 0; gd < 8; gd = gd + 1) begin
      a_op(1'b0, 2'd2, 16'd21, 11'd64, 2'd0, 32'd20000, gok, gerr);  // kept block = 1
      @(posedge clk_cpu);
      ta_wr <= 1'b0; ta_fmt <= 2'd2; ta_lsect <= 16'd5; ta_wc <= 11'd64;
      ta_drive <= 2'd0; ta_req <= 1'b1;
      @(posedge clk_cpu);
      ta_req <= 1'b0;
      repeat (3 + 130 * gd) @(posedge clk_cpu);
      // the second and the third go through a_giveup: its "old" request is
      // the second one here
      a_giveup(1'b0, 16'd22, 0, 1 + (gd % 5), 2'd0, 16'd6, gdones, gfills, gbad);
      a_tally("12e", 0, 1 + (gd % 5), 16'd6);
    end
    $display("(a12) three requests in a row: %0d rounds; no answer %0d, not the last sector's data %0d, a second answer %0d",
             n_round, n_noans, n_wrong, n_extra);
    if (n_round !== 8 || n_noans !== 0 || n_wrong !== 0 || n_extra !== 0 || n_fill !== 0) begin
      $display("FAIL: (a12e) of three requests in a row the last was not the one answered");
      errors = errors + 1;
    end

    $display("tier A (unit stub) done: %0d errors, %0d fetches, %0d writes, at %0t",
             errors, u_fetches, u_writes, $time);

    // ---- Tier B ---------------------------------------------------------

    // whole-card snapshot BEFORE any tier-B activity
    for (k = 0; k < IMG_BYTES; k = k + 1) card_shadow[k] = card.mem[k];

    // (b1) open FLOPPY1.IMG (client 1) through the adapter's open_start
    @(posedge clk_cpu);
    fb_open_start <= 1'b1;
    @(posedge clk_cpu);
    fb_open_start <= 1'b0;
    k = 0;
    while (!open_ok_w[1] && !open_err_w[1] && k < 3_000_000) begin
      @(posedge clk_cpu);
      k = k + 1;
    end
    if (!open_ok_w[1]) begin
      $display("TB_RESULT: FAIL (b1) floppy open did not complete (oerr=%b)",
               open_err_w[1]);
      $finish;
    end
    repeat (50) @(posedge clk_cpu);
    if (size_bytes_w[63:32] !== FLP_BYTES[31:0]) begin
      $display("FAIL: (b1) size_bytes %0d (want %0d)",
               size_bytes_w[63:32], FLP_BYTES);
      errors = errors + 1;
    end
    f_first_sec = dut_s.s_first_sector[63:32];
    $display("[tb] FLOPPY1.IMG first card sector = %0d", f_first_sec);

    // (b2) read all four fmt-3 sectors, byte-exact vs the image pattern
    for (k = 0; k < 4; k = k + 1) begin
      b_op(1'b0, 2'd3, k, 11'd512, 32'd3_000_000, gok, gerr);
      if (!gok || gerr) begin
        $display("TB_RESULT: FAIL (b2) read lsect %0d (ok=%b err=%b)",
                 k, gok, gerr);
        $finish;
      end
      w0 = k * 512;
      for (b = 0; b < 512; b = b + 1) begin
        if (fb_cap[b] !== fw(w0 + b)) begin
          if (errors < 10)
            $display("FAIL: (b2) lsect %0d word %0d: got %04x want %04x",
                     k, b, fb_cap[b], fw(w0 + b));
          errors = errors + 1;
        end
      end
    end

    // (b3) write fmt-3 lsect 1 (block 0, words 512..1023) through the
    // disk port; verify the card bytes at first_sector, then read back
    // after a cache-flushing read of block 1
    for (k = 0; k < 512; k = k + 1) fb_dev[k] = wpatB(k);
    b_op(1'b1, 2'd3, 16'd1, 11'd512, 32'd6_000_000, gok, gerr);
    if (!gok || gerr) begin
      $display("TB_RESULT: FAIL (b3) full-stack write (ok=%b err=%b)", gok, gerr);
      $finish;
    end
    // card check: file bytes 1024..2047 = card sectors first_sec+2/+3
    for (k = 0; k < 1024; k = k + 1) begin
      expb = (k % 2 == 0) ? wpatB(k / 2) >> 8 : wpatB(k / 2) & 8'hFF;
      if (card.mem[(f_first_sec+2)*512+k] !== expb) begin
        if (errors < 10)
          $display("FAIL: (b3) card byte %0d of the written region: got %02x want %02x",
                   k, card.mem[(f_first_sec+2)*512+k], expb);
        errors = errors + 1;
      end
    end
    // read-back through the disk port: flush the cache with block 1 first
    b_op(1'b0, 2'd3, 16'd2, 11'd512, 32'd3_000_000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (b3) flush read (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    b_op(1'b0, 2'd3, 16'd1, 11'd512, 32'd3_000_000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (b3) read-back (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    for (b = 0; b < 512; b = b + 1) begin
      if (fb_cap[b] !== wpatB(b)) begin
        if (errors < 10)
          $display("FAIL: (b3) read-back word %0d: got %04x want %04x",
                   b, fb_cap[b], wpatB(b));
        errors = errors + 1;
      end
    end
    // block 0's first half must be untouched
    b_op(1'b0, 2'd3, 16'd0, 11'd512, 32'd3_000_000, gok, gerr);
    for (b = 0; b < 512; b = b + 1) begin
      if (fb_cap[b] !== fw(b)) begin
        if (errors < 10)
          $display("FAIL: (b3) untouched word %0d changed: got %04x want %04x",
                   b, fb_cap[b], fw(b));
        errors = errors + 1;
      end
    end

    // (b4) RMW partial write: fmt 0 lsect 5 (block 1, words 256..511 of
    // the block = file words 1280..1535 = card sector first_sec+5)
    for (k = 0; k < 256; k = k + 1) fb_dev[k] = wpatC(k);
    b_op(1'b1, 2'd0, 16'd5, 11'd256, 32'd6_000_000, gok, gerr);
    if (!gok || gerr) begin
      $display("TB_RESULT: FAIL (b4) RMW write (ok=%b err=%b)", gok, gerr);
      $finish;
    end
    for (k = 0; k < 512; k = k + 1) begin
      expb = (k % 2 == 0) ? wpatC(k / 2) >> 8 : wpatC(k / 2) & 8'hFF;
      if (card.mem[(f_first_sec+5)*512+k] !== expb) begin
        if (errors < 10)
          $display("FAIL: (b4) card byte %0d of the RMW region: got %02x want %02x",
                   k, card.mem[(f_first_sec+5)*512+k], expb);
        errors = errors + 1;
      end
    end
    // read-back: flush with block 0, then fmt-3 lsect 2 covers file words
    // 1024..1535 (first 256 untouched, last 256 = the RMW data)
    b_op(1'b0, 2'd3, 16'd0, 11'd512, 32'd3_000_000, gok, gerr);
    b_op(1'b0, 2'd3, 16'd2, 11'd512, 32'd3_000_000, gok, gerr);
    if (!gok || gerr) begin
      $display("FAIL: (b4) read-back (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    for (b = 0; b < 256; b = b + 1) begin
      if (fb_cap[b] !== fw(1024 + b)) begin
        if (errors < 10)
          $display("FAIL: (b4) preserved word %0d: got %04x want %04x",
                   b, fb_cap[b], fw(1024 + b));
        errors = errors + 1;
      end
      if (fb_cap[256+b] !== wpatC(b)) begin
        if (errors < 10)
          $display("FAIL: (b4) RMW word %0d: got %04x want %04x",
                   b, fb_cap[256+b], wpatC(b));
        errors = errors + 1;
      end
    end

    // (b5) out-of-range through the full stack: done+err, zero traffic
    f_watch_mems = 0;
    f_watch_reqs = 0;
    f_watch = 1;
    b_op(1'b0, 2'd3, 16'd4, 11'd512, 32'd2000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (b5) out-of-range read (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    b_op(1'b1, 2'd3, 16'd4, 11'd512, 32'd2000, gok, gerr);
    if (!gok || !gerr) begin
      $display("FAIL: (b5) out-of-range write (ok=%b err=%b)", gok, gerr);
      errors = errors + 1;
    end
    f_watch = 0;
    if (f_watch_reqs !== 0 || f_watch_mems !== 0) begin
      $display("FAIL: (b5) out-of-range not silent (req=%0d mem=%0d)",
               f_watch_reqs, f_watch_mems);
      errors = errors + 1;
    end

    // (b6) whole-card shadow compare: ONLY the two written regions may
    // differ from the pre-test snapshot
    shadow_diffs = 0;
    for (k = 0; k < IMG_BYTES; k = k + 1) begin
      if (k >= (f_first_sec + 2) * 512 && k < (f_first_sec + 4) * 512) begin
        b    = k - (f_first_sec + 2) * 512;
        expb = (b % 2 == 0) ? wpatB(b / 2) >> 8 : wpatB(b / 2) & 8'hFF;
      end else if (k >= (f_first_sec + 5) * 512 && k < (f_first_sec + 6) * 512) begin
        b    = k - (f_first_sec + 5) * 512;
        expb = (b % 2 == 0) ? wpatC(b / 2) >> 8 : wpatC(b / 2) & 8'hFF;
      end else begin
        expb = card_shadow[k];
      end
      if (card.mem[k] !== expb) begin
        if (shadow_diffs < 10)
          $display("FAIL: (b6) card byte %0d (sector %0d): got %02x want %02x",
                   k, k / 512, card.mem[k], expb);
        shadow_diffs = shadow_diffs + 1;
      end
    end
    if (shadow_diffs !== 0) begin
      $display("FAIL: (b6) %0d stray card bytes changed", shadow_diffs);
      errors = errors + 1;
    end

    // ---- health ---------------------------------------------------------
    if (card.crc_errors !== 0) begin
      $display("FAIL: CMD CRC7 errors (%0d)", card.crc_errors);
      errors = errors + 1;
    end
    if (card.wr_crc_errors !== 0) begin
      $display("FAIL: data CRC16 errors (%0d)", card.wr_crc_errors);
      errors = errors + 1;
    end

    if (errors == 0) $display("TB_RESULT: PASS");
    else $display("TB_RESULT: FAIL %0d errors", errors);
    $finish;
  end

  initial begin
    #300_000_000;  // 300 ms absolute watchdog
    $display("TB_RESULT: FAIL absolute watchdog");
    $finish;
  end

endmodule
