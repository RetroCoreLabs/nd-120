/**************************************************************************
** TESTBENCH: ND_FLOPPY_DMA - the full DMA device stack                  **
**                                                                       **
**   scripted CPU bus master -> ND_BUS_SLAVE -> ND_FLOPPY_DMA            **
**                                    |              |                   **
**                                    |         ND_DMA_MASTER            **
**                                    |              |                   **
**                              BCU + ND-memory model (from the DMA tb)  **
**                                                                       **
** The CPU side builds a 12-word command block in the memory model,      **
** loads the pointer registers by IOX, writes the execute bit, and       **
** polls status - exactly like the real driver. The controller then      **
** DMA-fetches the block, moves sector data between the disk-image       **
** model and ND memory through the DMA master, and DMA-writes status     **
** back into the block.                                                  **
**                                                                       **
** Covered: dualDensity status bit (always 1), +0 constant read (1),     **
** multi-sector read crossing a sector boundary with a partial tail      **
** (300 words), write of two full sectors, status writeback words        **
** (RSR1 copy, last memory address, remaining words = 0), the END OF A   **
** COMMAND in the order of ND-11.021.01 chapter 1: the six status words  **
** are in ND memory, with status word 1 at CB+6 saying READY (bit 3 = 1) **
** and not active (bit 2 = 0), BEFORE the card shows ready for transfer  **
** or raises its interrupt condition (checked on every command by the    **
** "ready_order" monitor below), READ FORMAT (0x22) returning the media  **
** format word 017 in CB+7 (IOX +4 returns the hardware status word,     **
** not the format word), IDENTIFY stub completion,                       **
** level-11 interrupt on completion + IDENT code 021 + clear - and a     **
** REAL floppy image phase: testdata/210523I01-XX-01D.img (an original   **
** ND distribution diskette, 1261568 bytes) is loaded into the disk      **
** model and read back through the controller at the start, middle and   **
** end of the image, word-compared against the file content.             **
**                                                                       **
** Bus errors (ND-11.021.01 section 3.9, octal): a memory word that does **
** not answer during the command block fetch gives error code 40 in      **
** status word 1, during the data transfer 42 (both directions), and     **
** during the transfer of the status block 41. After an error 40 the     **
** status block carries zero for last memory address and remaining       **
** words, not the numbers of the command before. Error 41 cannot be read **
** from the block it failed to write, so it is checked in the hardware   **
** status word (OR of errors, hard error) and in the card's error code.  **
** The status transfer STOPS at the word that got the bus error: the     **
** status words after it are not written (the manual does not say; the   **
** card follows the shared C card here), and the command still ends      **
** ready for transfer with its interrupt.                                **
**                                                                       **
** Device clear (control word bit 4, section 3.6) while a command is in  **
** flight, at every clock distance from the start of the command: the    **
** card's engine is idle from the next clock on, it asks for no more     **
** DMA cycles and no more sectors, it stays ready and not active, and no **
** status block is written for the command that was given up.            **
**                                                                       **
** One control word with device clear AND execute (bits 4 and 8) while a **
** command is in flight, at every clock distance from its start: the old **
** command is given up and the command at the pointer is started and     **
** runs to its end with its own data and a clean status block. The same  **
** word on an idle card, in and out of boot mode, starts the command too.**
**                                                                       **
** One control word with device clear AND autoload (bits 4 and 2) while a **
** command (at every clock distance from its start) or an autoload       **
** sector read is in flight: what was running is given up and the boot   **
** read starts from logical sector 0. When the card shows ready, its     **
** sector buffer holds that sector and nothing of an older one.          **
**                                                                       **
** A sector that was given up by a device clear, and a new command that  **
** asks for another sector while the disk model is still delivering the  **
** old one: the new command moves its own sector's data, in both         **
** directions, at every clock distance between the two.                  **
**                                                                       **
** Verdict line: TB_RESULT: PASS / TB_RESULT: FAIL                       **
**                                                                       **
** Last reviewed: 12-JUL-2026                                            **
** Ronny Hansen                                                          **
***************************************************************************/

`timescale 1ns / 1ps

module nd_floppy_dma_tb;

  reg sysclk = 0;
  reg sys_rst_n = 0;
  always #10 sysclk = ~sysclk;

  // ---- CPU-side bus (IOX master) ----
  reg  [23:0] bd_out = 24'hFFFFFF;
  wire [23:0] bd_in;
  reg  bapr_n = 1, bioxe_n = 1, binack_n = 1, outident_n = 1;
  wire binput_n, bdap_n, bdry_n;
  wire bint10_n, bint11_n, bint12_n, bint13_n;

  wire [15:0] iox_addr, iox_wdata, iox_rdata;
  wire iox_wr, iox_rd;
  wire ident_strobe;
  wire [3:0] ident_level;
  wire [3:0] intp;
  wire ident_hit;
  wire [15:0] ident_code;

  ND_BUS_SLAVE u_slave (
      .sysclk(sysclk), .sys_rst_n(sys_rst_n),
      .BD_23_0_n_OUT(bd_out), .BD_23_0_n_IN(bd_in),
      .BAPR_n(bapr_n), .BIOXE_n(bioxe_n), .BINACK_n(binack_n),
      .OUTIDENT_n(outident_n),
      .BINPUT_n(binput_n), .BDAP_n(bdap_n), .BDRY_n(bdry_n),
      .BINT10_n(bint10_n), .BINT11_n(bint11_n),
      .BINT12_n(bint12_n), .BINT13_n(bint13_n),
      .iox_addr(iox_addr), .iox_wr(iox_wr), .iox_wdata(iox_wdata),
      .iox_rd(iox_rd), .iox_rdata(iox_rdata), .iox_hit(1'b1),
      .int_pending(intp),
      .ident_strobe(ident_strobe), .ident_level(ident_level),
      .ident_hit(ident_hit), .ident_code(ident_code)
  );

  // ---- DMA master between the controller and the memory bus ----
  wire        c_dma_req, c_dma_wr;
  wire [23:0] c_dma_addr;
  wire [15:0] c_dma_wdata, c_dma_rdata;
  wire        c_dma_ack, c_dma_err, c_dma_busy;

  wire        m_breq_n;
  reg         bmem_n = 1;
  reg         grant_head_n = 1;
  wire [23:0] m_bd_out_n;
  reg  [23:0] mem_bd_n = 24'hFFFFFF;
  wire [23:0] mbd_bus_n = m_bd_out_n & mem_bd_n;
  wire        m_bapr_n, m_binput_n, m_bdap_n;
  reg         m_bdry_n = 1;

  ND_DMA_MASTER #(.TIMEOUT_TICKS(16'd500), .MIN_GAP_TICKS(8'd4)) u_dma (
      .sysclk(sysclk), .sys_rst_n(sys_rst_n),
      .dma_req(c_dma_req), .dma_wr(c_dma_wr), .dma_addr(c_dma_addr),
      .dma_wdata(c_dma_wdata), .dma_rdata(c_dma_rdata),
      .dma_ack(c_dma_ack), .dma_err(c_dma_err), .dma_busy(c_dma_busy),
      .BREQ_n(m_breq_n),
      .INGRANT_n(grant_head_n), .OUTGRANT_n(),
      .BMEM_n(bmem_n),
      .BD_23_0_n_OUT(m_bd_out_n), .BD_23_0_n_IN(mbd_bus_n),
      .BAPR_n(m_bapr_n), .BINPUT_n(m_binput_n), .BDAP_n(m_bdap_n),
      .BDRY_n(m_bdry_n)
  );

  // ---- disk backend wires ----
  wire        disk_req, disk_wr;
  wire [15:0] disk_lsect;
  wire [1:0]  disk_format, disk_drive;
  wire [10:0] disk_wordcount;
  reg         disk_done = 0, disk_err_in = 0;
  // WHY the backend failed (SD-FAT/circuit/nd_storage_status.vh). 0 = NONE;
  // this bench drives disk_err_in by hand, so a specific reason is not the
  // point here - the mapping itself is proven in the adapter benches.
  reg [3:0]   disk_err_code = 4'd0;
  // media descriptor for the 1.2MB image: 1024 B/s + DS + DD = 017
  reg  [3:0]  disk_media_fmt = 4'b1111;
  reg  [9:0]  dbuf_addr = 0;
  reg  [15:0] dbuf_wdata = 0;
  reg         dbuf_we = 0;
  wire [15:0] dbuf_rdata;

  // DISK_TIMEOUT enabled (4000 ticks) so the C2 no-drive watchdog test can
  // fire; 4000 >> the backend's ~512-cycle worst-case per-sector latency, so
  // every normal transfer below still completes without a false trip.
  ND_FLOPPY_DMA #(
      .DELAY_TICKS(16'd20),
      .DISK_TIMEOUT(16'd4000)
  ) u_fdma (
      .sysclk(sysclk), .sys_rst_n(sys_rst_n),
      .iox_addr(iox_addr), .iox_wr(iox_wr), .iox_wdata(iox_wdata),
      .iox_rd(iox_rd), .iox_rdata(iox_rdata),
      .int_pending(intp),
      .ident_strobe(ident_strobe), .ident_level(ident_level),
      .ident_grant_in(1'b1), .ident_grant_out(),
      .ident_hit(ident_hit), .ident_code(ident_code),
      .dma_req(c_dma_req), .dma_wr(c_dma_wr), .dma_addr(c_dma_addr),
      .dma_wdata(c_dma_wdata), .dma_rdata(c_dma_rdata),
      .dma_ack(c_dma_ack), .dma_err(c_dma_err), .dma_busy(c_dma_busy),
      .disk_req(disk_req), .disk_wr(disk_wr),
      .disk_lsect(disk_lsect), .disk_format(disk_format),
      .disk_drive(disk_drive), .disk_wordcount(disk_wordcount),
      .disk_done(disk_done), .disk_err_in(disk_err_in),
      .disk_err_code(disk_err_code),
      .disk_media_fmt(disk_media_fmt),
      .dbuf_addr(dbuf_addr), .dbuf_wdata(dbuf_wdata), .dbuf_we(dbuf_we),
      .dbuf_rdata(dbuf_rdata)
  );

  // ---- BCU + ND memory model (same protocol as the DMA master tb) ----
  reg [15:0] memory [0:65535];

  // Memory that does not answer: the words dead_lo..dead_hi are "inexistent
  // memory" (ND-11.021.01 section 3.10, error 40: "specifying a pointer to an
  // inexistent memory") while dead_on is set. The model takes the address and
  // then never gives BDRY for such a word, and stores or returns nothing. On a
  // real ND-100 the bus control unit then gives BERROR; ND_DMA_MASTER has no
  // BERROR input, it gives up on its own timeout (TIMEOUT_TICKS, 500 clocks
  // here) and reports that to the card as dma_err. The model lets go of the
  // bus when the master has given up (state 6 below).
  reg        dead_on = 0;
  reg [15:0] dead_lo = 0;
  reg [15:0] dead_hi = 0;

  function is_dead(input [15:0] a);
    is_dead = dead_on && (a >= dead_lo) && (a <= dead_hi);
  endfunction

  // words the memory model has stored since the start of the simulation
  // (the device clear check counts what is written after a clear)
  integer mem_writes = 0;
  reg [23:0] m_addr;
  reg        m_write;
  reg [3:0]  m_state = 0;
  reg [3:0]  m_cnt = 0;

  always @(posedge sysclk) begin
    case (m_state)
      4'd0: if (m_breq_n == 1'b0) begin m_cnt <= 4'd2; m_state <= 4'd1; end
      4'd1: begin
        if (m_cnt != 0) m_cnt <= m_cnt - 4'd1;
        else begin bmem_n <= 1'b0; grant_head_n <= 1'b0; m_state <= 4'd2; end
      end
      4'd2: if (m_bapr_n == 1'b0) begin
        m_addr  <= ~mbd_bus_n;
        m_write <= (m_binput_n == 1'b0);
        m_state <= 4'd3;
      end
      4'd3: if (m_bdap_n == 1'b0) begin
        if (is_dead(m_addr[15:0])) begin
          // no such memory: no BDRY, nothing stored, nothing returned
          m_state <= 4'd6;
        end else begin
          if (m_write) begin
            memory[m_addr[15:0]] <= ~mbd_bus_n[15:0];
            mem_writes = mem_writes + 1;
          end
          else mem_bd_n <= ~{8'd0, memory[m_addr[15:0]]};
          m_bdry_n     <= 1'b0;
          grant_head_n <= 1'b1;
          m_state      <= 4'd4;
        end
      end
      4'd4: if (m_bdap_n == 1'b1) begin
        m_bdry_n <= 1'b1;
        mem_bd_n <= 24'hFFFFFF;
        bmem_n   <= 1'b1;
        m_state  <= 4'd5;
      end
      4'd5: m_state <= 4'd0;
      // dead word: wait until the master has given up (it takes BDAP away
      // on its timeout), then free the bus for the next request
      4'd6: if (m_bdap_n == 1'b1) begin
        grant_head_n <= 1'b1;
        bmem_n       <= 1'b1;
        m_state      <= 4'd5;
      end
      default: m_state <= 4'd0;
    endcase
  end

  // ---- disk image model (format 0: 256 words per sector) ----
  // Sized for the real image: 1261568 bytes = 630784 words = 2464
  // logical sectors at 256 words. The synthetic pattern fills the
  // low sectors for the protocol tests; the real image is loaded
  // over it for the real-image phase.
  localparam WPS = 256;
  localparam IMG_WORDS = 630784;
  reg [15:0] image[0:IMG_WORDS - 1];
  integer ii, w, base;
  initial begin
    for (ii = 0; ii < 64 * WPS; ii = ii + 1)
      image[ii] = 16'h9000 + ii[15:0];
  end

  reg img_loaded;
  initial img_loaded = 0;

  task load_real_image;
    integer fd, n;
    begin
      fd = $fopen("../../testdata/210523I01-XX-01D.img", "rb");
      if (fd == 0) begin
        // image files are local-only (gitignored) - see testdata/README.md
        $display("[tb] SKIP real-image phase: testdata/210523I01-XX-01D.img not present");
      end else begin
        img_loaded = 1;
        // $fread packs big-endian per element - the same byte order the
        // C models use (ReadWord: hi byte first)
        n = $fread(image, fd);
        $fclose(fd);
        check(n == 2 * IMG_WORDS, "real image short read");
        $display("[tb] real image loaded: %0d bytes; first words %06o %06o %06o %06o",
                 n, image[0], image[1], image[2], image[3]);
      end
    end
  endtask

  // C2 test hook: when set, the backend SILENTLY ignores the next disk_req
  // (never raises disk_done) - models an absent drive whose adapter never
  // answers, so the controller's watchdog must recover it.
  reg drop_disk = 0;

  // THE DISK MODEL ANSWERS THE NEWEST REQUEST. This is the rule of the card's
  // disk port (SD-FAT/circuit/nd_storage_floppy_adapter.v, "THE NEWEST
  // REQUEST IS THE ONE THAT IS ANSWERED"): the card cannot tell the backend
  // to stop, so a disk_req in ANY state means the card has given up what it
  // asked for before. From the clock the model sees that pulse the old sector
  // gets no disk_done and not one more dbuf_we, and the new sector is started.
  // A sector that is given up and NOT followed by a new request is delivered
  // to the end, with its disk_done - the model cannot know it was given up.
  // (This model used to be one block that sat in a loop until its sector was
  // done and did not hear a disk_req meanwhile, like the adapter then: the
  // new request was lost and the old sector's disk_done answered it.)
  // The clock by clock timing of a sector is what it was: a read puts word w
  // on the buffer port w + 1 clocks after the request is seen and disk_done
  // one clock after the last word; a write shows an address for two clocks,
  // takes the word, and gives disk_done with the last word.
  reg [1:0] dm_state = 0;      // 0 idle, 1 read, 2 write: address shown, 3 write: take
  integer   dm_w = 0, dm_wc = 0, dm_base = 0;

  always @(posedge sysclk) begin
    disk_done   <= 1'b0;
    disk_err_in <= 1'b0;
    dbuf_we     <= 1'b0;
    if (disk_req && drop_disk) begin
      drop_disk <= 1'b0;  // consume the drop; no disk_done -> watchdog fires
      dm_state  <= 2'd0;
    end else if (disk_req) begin
      // position honors the format the controller declares
      base = disk_lsect * ((disk_format == 2'd3) ? 512 :
                           (disk_format == 2'd2) ? 64 :
                           (disk_format == 2'd1) ? 128 : 256);
      dm_base <= base;
      dm_wc   <= disk_wordcount;
      if (!disk_wr) begin
        dm_w     <= 0;
        dm_state <= 2'd1;
      end else begin
        dbuf_addr <= 10'd0;
        dm_w      <= 0;
        dm_state  <= 2'd2;
      end
    end else begin
      case (dm_state)
        2'd1: begin                 // read: one word per clock, then done
          if (dm_w < dm_wc) begin
            dbuf_addr  <= dm_w[9:0];
            dbuf_wdata <= image[dm_base + dm_w];
            dbuf_we    <= 1'b1;
            dm_w       <= dm_w + 1;
          end else begin
            disk_done <= 1'b1;
            dm_state  <= 2'd0;
          end
        end
        2'd2: dm_state <= 2'd3;     // write: the address has been out one clock
        2'd3: begin                 // write: take the word, show the next address
          image[dm_base + dm_w] = dbuf_rdata;
          if (dm_w + 1 < dm_wc) begin
            dbuf_addr <= dm_w[9:0] + 10'd1;
            dm_w      <= dm_w + 1;
            dm_state  <= 2'd2;
          end else begin
            disk_done <= 1'b1;
            dm_state  <= 2'd0;
          end
        end
        default: ;
      endcase
    end
  end

  integer errors = 0;

  // The longest message below is 74 characters; 80 bytes keep all of it
  // (the old 32-byte width cut the front off every long message).
  task check(input cond, input [639:0] what);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("FAIL: %0s (time %0t)", what, $time);
      end
    end
  endtask

  // ---- ready_order: the status block is in memory BEFORE ready -----------
  //
  // ND-11.021.01 chapter 1 (Introduction, "When activating for read/write
  // operations"): "When data transfer has terminated, the status block of 6
  // words (1 word = 16 bits) is transferred to the ND-100 and placed in
  // memory after the command block. Finally the "READY-FOR-TRANSFER" signal
  // is set, which also gives an interrupt to the ND-100 (if interrupt is
  // enabled)." Register NFINI (57 hex): "RFT is always set when writing to
  // this register" - the card's own program writes it as its last step.
  //
  // So at the clock edge where the card's ready-for-transfer flag first goes
  // to 1 for a command (s_rft: bit 3 of the hardware status word, section
  // 3.7, and together with "interrupt enabled" the interrupt condition), the
  // six words CB+6..CB+11 must ALREADY be in the memory model, and status
  // word 1 at CB+6 (section 3.4) must say bit 3 "device ready for transfer"
  // = 1 and bit 2 "device active" = 0. A program that is woken by the
  // interrupt, or that sees bit 3 in the register, reads CB+6 at once.
  //
  // run_command() fills CB+6..CB+11 with WB_MARK before it starts a command
  // (WB_MARK itself has bit 2 set, so a block that was never written fails
  // as "still active" too) and sets wb_watch. ready_seen counts the commands
  // this monitor judged; the end of the bench compares it with cmds_run, so
  // the check cannot pass by never running.
  localparam [15:0] WB_MARK = 16'hDEAD;
  reg        wb_watch  = 0;   // a command block command is in flight
  reg [15:0] wb_cb     = 0;   // its command block address
  reg        rft_q     = 1;   // s_rft one clock ago (reset value of s_rft)
  integer    cmds_run   = 0;
  integer    ready_seen = 0;
  integer    wbi;
  // A BUS ERROR IN THE STATUS TRANSFER ENDS THE TRANSFER. The first status
  // word whose memory does not answer (wb_stop; 12 = every word answers) is
  // where the card gets its bus error, ND-11.021.01 section 3.10: "If the
  // BERROR signal is true during a transfer of the status to the ND-100, the
  // error code Bus Error Status Transfer is given." The manual does not say
  // whether the status words after that one are still sent; decided to follow
  // the shared C card (portable/src/nd_dma.c take_word(): "Bus error/timeout
  // ends the whole request immediately", and the six status words are ONE
  // request there, begin_writeback() in nd_floppy_dma.c). So at the moment of
  // ready: every word BEFORE wb_stop is in memory, and every word AFTER it
  // still holds WB_MARK - the card did not try it.
  integer    wb_stop;
  // clear_execute() below cannot arm this monitor before its control word is
  // written the way run_command() does: the card is busy with an older
  // command then, and that command may still end (ready goes to 1) in the
  // clocks before the word lands. So it asks for the monitor to be armed by
  // the control word itself: ce_arm = 1, and the clock a control word with
  // bit 8 (execute) lands at the card sets wb_watch. From the next clock on a
  // rise of ready belongs to the command that word started.
  reg        ce_arm = 0;

  always @(posedge sysclk) begin
    if (ce_arm && iox_wr && (iox_addr == 16'o001563) && iox_wdata[8]) begin
      wb_watch <= 1'b1;
      ce_arm   <= 1'b0;
    end
    rft_q <= u_fdma.s_rft;
    if (wb_watch && u_fdma.s_rft && !rft_q) begin
      wb_watch   <= 1'b0;
      ready_seen <= ready_seen + 1;
      wb_stop = 12;
      for (wbi = 11; wbi >= 6; wbi = wbi - 1)
        if (is_dead(wb_cb + wbi[15:0])) wb_stop = wbi;
      // (status word 1 at CB+6 can only be asked about when its memory
      // answers; when it does not, it is the word the transfer stopped at)
      if (wb_stop > 6) begin
        check((memory[wb_cb + 16'd6] & 16'h0008) !== 0,
              "ready_order: card shows ready but CB+6 bit 3 (ready) is not set");
        check((memory[wb_cb + 16'd6] & 16'h0004) === 0,
              "ready_order: card shows ready but CB+6 bit 2 (active) is still set");
      end
      // (a status word whose memory does not answer - the bus error checks
      // below - can never be in memory, so it is not asked for here)
      for (wbi = 6; wbi < 12; wbi = wbi + 1) begin
        if (wbi < wb_stop && memory[wb_cb + wbi[15:0]] === WB_MARK)
          check(1'b0,
                "ready_order: card shows ready before all six status words are in memory");
        if (wbi > wb_stop && memory[wb_cb + wbi[15:0]] !== WB_MARK)
          check(1'b0,
                "ready_order: a status word was written after the one that got the bus error");
      end
    end
  end

  // ---- CPU-side IOX tasks (same sequences as the other tbs) ----

  task bus_apr(input [15:0] addr);
    begin
      @(negedge sysclk);
      bd_out = ~{8'd0, addr};
      bapr_n = 0;
      @(negedge sysclk);
      @(negedge sysclk);
      bapr_n = 1;
      bd_out = 24'hFFFFFF;
      @(negedge sysclk);
    end
  endtask

  task iox_write(input [15:0] addr, input [15:0] data);
    integer guard;
    begin
      bus_apr(addr | 16'd1);
      bd_out  = ~{8'd0, data};
      bioxe_n = 0;
      guard = 0;
      while (bdry_n !== 1'b0 && guard < 50) begin
        @(negedge sysclk); guard = guard + 1;
      end
      check(bdry_n === 1'b0, "iox_write: BDRY_n never asserted");
      @(negedge sysclk);
      bioxe_n = 1;
      bd_out  = 24'hFFFFFF;
      @(negedge sysclk);
      @(negedge sysclk);
    end
  endtask

  task iox_read(input [15:0] addr, output [15:0] data);
    integer guard;
    begin
      bus_apr(addr & 16'hFFFE);
      bioxe_n = 0;
      guard = 0;
      while (binput_n !== 1'b0 && guard < 50) begin
        @(negedge sysclk); guard = guard + 1;
      end
      check(binput_n === 1'b0, "iox_read: BINPUT_n never asserted");
      binack_n = 0;
      guard = 0;
      while (bdry_n !== 1'b0 && guard < 50) begin
        @(negedge sysclk); guard = guard + 1;
      end
      check(bdry_n === 1'b0, "iox_read: BDRY_n never asserted");
      data = ~bd_in[15:0];
      binack_n = 1;
      bioxe_n  = 1;
      @(negedge sysclk);
      @(negedge sysclk);
    end
  endtask

  task ident(input [15:0] levelcode, output hit, output [15:0] code);
    integer guard;
    begin
      bus_apr(levelcode);
      outident_n = 0;
      guard = 0;
      while (binput_n !== 1'b0 && guard < 10) begin
        @(negedge sysclk); guard = guard + 1;
      end
      if (binput_n === 1'b0) begin
        hit = 1;
        binack_n = 0;
        guard = 0;
        while (bdry_n !== 1'b0 && guard < 50) begin
          @(negedge sysclk); guard = guard + 1;
        end
        code = ~bd_in[15:0];
        binack_n = 1;
      end else begin
        hit  = 0;
        code = 0;
      end
      outident_n = 1;
      @(negedge sysclk);
      @(negedge sysclk);
    end
  endtask

  // execute a command block already placed at CB and wait for ready
  task run_command(input [15:0] cb, input enable_int);
    integer guard, k;
    reg [15:0] st;
    begin
      // ready_order monitor: mark the six status words as "not written" and
      // arm the check for the moment the card shows ready
      for (k = 6; k < 12; k = k + 1) memory[cb + k[15:0]] = WB_MARK;
      wb_cb    = cb;
      cmds_run = cmds_run + 1;
      iox_write(16'o001565, 16'd0);        // pointer high
      iox_write(16'o001567, cb);           // pointer low
      // arm before the execute write: from here on a rise of ready belongs
      // to this command (the card is ready and idle until that write lands)
      @(negedge sysclk);
      wb_watch = 1'b1;
      iox_write(16'o001563,
                16'h0100 | (enable_int ? 16'h0002 : 16'h0000));
      guard = 0;
      st = 0;
      while (!(st & 16'h0008) && guard < 30000) begin
        iox_read(16'o001562, st);
        guard = guard + 1;
      end
      check((st & 16'h0008) !== 0, "controller never became ready");
      check((st & 16'h8000) !== 0, "dualDensity bit not set in RSR1");
      // No wait here: ND-11.021.01 chapter 1 puts the status block in
      // memory BEFORE ready for transfer, so the caller inspects the command
      // block straight after the ready bit was read. (This bench used to wait
      // 100 clocks at this point for a second write of CB+6 that came after
      // ready - that wait hid the wrong order.)
    end
  endtask

  // ---- dead_command: nothing more from a command after a device clear ----
  //
  // ND-11.021.01 section 3.6, hardware control word: "4 Device Clear". That
  // line is all the manual says about it; it gives no list of what the clear
  // does. What this card does on a clear was already there and is not changed
  // by this check: ready for transfer, not active, no error, boot mode left,
  // the command under way given up. The check is that "given up" is true at
  // EVERY clock of a command, also the clocks where the card's engine was
  // about to take its next step.
  //
  // From the clock after the one in which the control word with bit 4 lands
  // at the card (clr_watch), until the bench ends the watch:
  //   - the engine is idle (s_eng = 0),
  //   - the card asks for no DMA cycle (c_dma_req) and no sector (disk_req),
  //   - the card says ready for transfer and not active, and the interrupt
  //     line stays quiet (the clearing control word has bit 1 = 0).
  // A DMA cycle that was asked for BEFORE the clear still runs to its end on
  // the bus (the bus master has it); so at most ONE more word reaches memory.
  //
  // The flags are sticky for one clear; clear_and_watch() reads them.
  reg     clr_arm   = 0;   // the next control word with bit 4 starts a watch
  reg     clr_watch = 0;   // a clear has landed, the card is being watched
  reg     v_eng = 0, v_dma = 0, v_disk = 0, v_rdy = 0, v_int = 0;
  integer clr_mem_writes = 0;   // mem_writes when the clear landed
  wire    clr_strobe = iox_wr && (iox_addr == 16'o001563) && iox_wdata[4];

  always @(posedge sysclk) begin
    if (clr_arm && clr_strobe) begin
      clr_watch      <= 1'b1;
      clr_arm        <= 1'b0;
      clr_mem_writes  = mem_writes;
    end
    if (clr_watch) begin
      if (u_fdma.s_eng !== 4'd0)                            v_eng  <= 1'b1;
      if (c_dma_req !== 1'b0)                               v_dma  <= 1'b1;
      if (disk_req !== 1'b0)                                v_disk <= 1'b1;
      if (u_fdma.s_rft !== 1'b1 || u_fdma.s_active !== 1'b0) v_rdy <= 1'b1;
      if (bint11_n !== 1'b1)                                v_int  <= 1'b1;
    end
  end

  // how many clears, and after how many of them each rule was broken
  integer n_clears = 0;
  integer n_eng = 0, n_dma = 0, n_disk = 0, n_rdy = 0, n_int = 0;
  integer n_mem = 0, n_blk = 0;

  // start the command block at cb and come back at once (no wait for ready).
  // The six status words are marked like in run_command(), so a status block
  // written by a command that was given up can be seen.
  task start_command(input [15:0] cb);
    integer k;
    begin
      for (k = 6; k < 12; k = k + 1) memory[cb + k[15:0]] = WB_MARK;
      iox_write(16'o001565, 16'd0);        // pointer high
      iox_write(16'o001567, cb);           // pointer low
      iox_write(16'o001563, 16'h0100);     // execute
    end
  endtask

  // ONE control word with device clear AND execute (bits 4 and 8, octal 420)
  // for the command block at cb, then wait for ready. The pointer registers
  // must already hold cb: the card may be busy with an older command, whose
  // block is at the same pointer. ce_first is the hardware status word of the
  // first read after the control word.
  reg [15:0] ce_first;
  task clear_execute(input [15:0] cb);
    integer guard, k;
    reg [15:0] st;
    begin
      for (k = 6; k < 12; k = k + 1) memory[cb + k[15:0]] = WB_MARK;
      wb_cb    = cb;
      cmds_run = cmds_run + 1;
      @(negedge sysclk);
      ce_arm = 1'b1;                       // the control word arms ready_order
      iox_write(16'o001563, 16'o000420);   // device clear + execute
      iox_read(16'o001562, ce_first);
      guard = 0;
      st = ce_first;
      while (!(st & 16'h0008) && guard < 30000) begin
        iox_read(16'o001562, st);
        guard = guard + 1;
      end
      check((st & 16'h0008) !== 0, "controller never became ready (clear + execute)");
    end
  endtask

  // ---- boot_start: the card after device clear + autoload in one word ----
  //
  // From the clock a control word with bits 4 and 2 lands at the card
  // (al_arm must be set) until ready for transfer comes: the card must say
  // active and not ready in the next clock, and in the clock ready comes its
  // sector buffer must hold logical sector 0 of the diskette (512 words,
  // format 3), all of it. That is where a sector that was given up would be
  // seen: served as boot data, or mixed into it.
  // At most ONE word may reach ND memory after the word has landed: the DMA
  // cycle that was already asked for.
  reg     al_arm = 0, al_watch = 0, al_ready = 0;
  reg     al_first = 0;             // the first watched clock
  reg     al_idle = 0;              // not "active and not ready" right after it
  reg     al_late = 0;              // the word landed on an IDLE card in boot mode
  integer al_bad = 0;               // words of the buffer that are not sector 0
  integer al_mem = 0;               // mem_writes when the word landed
  integer ali;
  always @(posedge sysclk) begin
    if (al_arm && iox_wr && (iox_addr == 16'o001563) &&
        iox_wdata[4] && iox_wdata[2]) begin
      al_arm   <= 1'b0;
      al_watch <= 1'b1;
      al_first <= 1'b1;
      al_mem    = mem_writes;
      // what the card was doing in the very clock the word landed
      al_late  <= (u_fdma.s_eng === 4'd0) && (u_fdma.s_boot_active === 1'b1);
    end
    if (al_watch) begin
      al_first <= 1'b0;
      if (al_first && !(u_fdma.s_active === 1'b1 && u_fdma.s_rft === 1'b0))
        al_idle <= 1'b1;
      if (u_fdma.s_rft === 1'b1) begin
        al_watch <= 1'b0;
        al_ready <= 1'b1;
        al_bad    = 0;
        for (ali = 0; ali < 512; ali = ali + 1)
          if (u_fdma.s_buffer[ali] !== image[ali]) al_bad = al_bad + 1;
      end
    end
  end

  // rounds, and how many of them broke each rule
  integer n_al = 0, n_al_start = 0, n_al_buf = 0, n_al_word = 0;
  integer n_al_mem = 0, n_al_blk = 0;
  // rounds whose word landed on an idle card in boot mode, and how many of
  // those did not leave boot mode with the card idle and ready
  integer n_al_late = 0, n_al_late_bad = 0;

  // wait for ready (bit 3 of the hardware status word), then read +0
  task boot_word(output [15:0] bw);
    integer guard;
    reg [15:0] st;
    begin
      guard = 0; st = 0;
      while (!(st & 16'h0008) && guard < 2000) begin
        iox_read(16'o001562, st);
        guard = guard + 1;
      end
      check((st & 16'h0008) !== 0, "controller never became ready (boot word)");
      iox_read(16'o001560, bw);
    end
  endtask

  // write the control word cw (bits 4 and 2 set), judge the boot start with
  // the monitor above, and read the first three words of the boot stream.
  // blk = 1: the command that was given up had not reached its status
  // transfer, so none of the six status words at cb may be written.
  // `what` is the command that was running, d the clocks it had run.
  task clear_autoload(input [15:0] cw, input [15:0] cb, input blk,
                      input integer d, input [639:0] what);
    integer    k;
    reg [15:0] bw;
    reg        wbad, bbad;
    begin
      @(negedge sysclk);
      al_ready = 0; al_idle = 0; al_bad = 0;
      al_arm = 1'b1;
      iox_write(16'o001563, cw);
      wbad = 0;
      if (al_late) begin
        // The autoload read was over before the word landed: the card was idle
        // and in boot mode. That is not the busy card of this check. Such a
        // word leaves boot mode and starts nothing, as it always did here.
        n_al_late = n_al_late + 1;
        if (!(u_fdma.s_eng === 4'd0 && u_fdma.s_boot_active === 1'b0 &&
              u_fdma.s_rft === 1'b1 && u_fdma.s_active === 1'b0))
          n_al_late_bad = n_al_late_bad + 1;
      end else begin
      for (k = 0; k < 3; k = k + 1) begin
        if (k > 0) iox_write(16'o001563, 16'o000004);
        boot_word(bw);
        if (bw !== image[k]) begin
          if (!wbad && n_al_word < 3)
            $display("FAIL: control word %06o %0d clocks into %0s: boot word %0d is %04x, the diskette has %04x (time %0t)",
                     cw, d, what, k, bw, image[k], $time);
          wbad = 1;
        end
      end
      bbad = 0;
      for (k = 6; k < 12; k = k + 1)
        if (memory[cb + k[15:0]] !== WB_MARK) bbad = 1;
      n_al = n_al + 1;
      if (al_idle || !al_ready)  n_al_start = n_al_start + 1;
      if (al_bad != 0)           n_al_buf   = n_al_buf + 1;
      if (wbad)                  n_al_word  = n_al_word + 1;
      if (mem_writes - al_mem > 1) n_al_mem = n_al_mem + 1;
      if (blk && bbad)           n_al_blk   = n_al_blk + 1;
      end
      al_arm = 1'b0; al_watch = 1'b0;
      iox_write(16'o001563, 16'o000020);   // leave boot mode: device clear
    end
  endtask

  // device clear now, then watch the card for `window` clocks and count.
  // blk = 1: also require that none of the six status words was written
  // (only right when the clear comes before the command writes its status).
  task clear_and_watch(input [15:0] cb, input integer window, input blk);
    integer k;
    reg     any;
    begin
      v_eng = 0; v_dma = 0; v_disk = 0; v_rdy = 0; v_int = 0;
      @(negedge sysclk);
      clr_arm = 1'b1;
      iox_write(16'o001563, 16'o000020);   // control word bit 4: device clear
      repeat (window) @(negedge sysclk);
      clr_watch = 1'b0;
      n_clears = n_clears + 1;
      if (v_eng)  n_eng  = n_eng  + 1;
      if (v_dma)  n_dma  = n_dma  + 1;
      if (v_disk) n_disk = n_disk + 1;
      if (v_rdy)  n_rdy  = n_rdy  + 1;
      if (v_int)  n_int  = n_int  + 1;
      if (mem_writes - clr_mem_writes > 1) n_mem = n_mem + 1;
      any = 0;
      for (k = 6; k < 12; k = k + 1)
        if (memory[cb + k[15:0]] !== WB_MARK) any = 1;
      if (blk && any) n_blk = n_blk + 1;
    end
  endtask

  reg [15:0] rdata;
  reg [15:0] rdata2;
  reg        ihit;
  reg [15:0] icode;
  integer    i;

  localparam CB = 16'h0100;  // command block address in ND memory
  localparam CB2 = 16'h0200; // a second command block, for the bus error checks

  initial begin
`ifdef DUMPFILE
    $dumpfile("nd_floppy_dma_tb.vcd");
    $dumpvars(0, nd_floppy_dma_tb);
`endif
    for (i = 0; i < 65536; i = i + 1) memory[i] = 16'hDEAD;

    repeat (5) @(negedge sysclk);
    sys_rst_n = 1;
    repeat (5) @(negedge sysclk);

    // 1: RSR1 basics before any command
    iox_read(16'o001562, rdata);
    check((rdata & 16'h8000) !== 0, "dualDensity not set at reset");
    check((rdata & 16'h4000) !== 0, "streamer interface (b14) not set");
    check((rdata & 16'h0008) !== 0, "not ready at reset");
    // +0 outside boot mode returns the C model's constant 1
    iox_read(16'o001560, rdata);
    check(rdata === 16'd1, "+0 read outside boot not 1");

    // 2: READ 300 words (multi-sector: 256 + 44) from lsect 2 to 0x4000
    memory[CB + 0] = 16'h0000;  // func 0 read, drive 0, format 0
    memory[CB + 1] = 16'd2;     // logical sector 2
    memory[CB + 2] = 16'd0;     // mem addr high
    memory[CB + 3] = 16'h4000;  // mem addr low
    memory[CB + 4] = 16'h8000;  // word-count select
    memory[CB + 5] = 16'd300;   // 300 words
    run_command(CB, 1'b0);
    for (i = 0; i < 300; i = i + 1) begin
      if (memory[16'h4000 + i] !== (16'h9000 + (2 * WPS + i)))
        check(1'b0, "read data wrong in ND memory");
    end
    check(memory[16'h4000 + 300] === 16'hDEAD, "read overran its count");
    // status writeback: w6 Status Word 1, w9 last mem addr low,
    // w11 remaining words = 0. Per ND-11.021 the dual-density bit 15 lives
    // on the IOX hardware status word, NOT on the memory Status Word 1 -
    // CB+6 bit 15 must be CLEAR (it is "not used" there).
    check((memory[CB + 6] & 16'h8000) === 0,
          "CB+6 Status Word 1 must not carry dual-density bit 15");
    check(memory[CB + 9] === (16'h4000 + 16'd300), "writeback last addr wrong");
    check(memory[CB + 11] === 16'd0, "writeback remaining not 0");
    // End status (the "Never Ready" bug): after completion CB+6 must say
    // READY (bit 3) = 1 and BUSY (bit 2) = 0 - a driver waiting on FSTA1
    // in memory must see the controller go ready. ND-11.021.01 chapter 1:
    // the block is in memory before the card shows ready (the ready_order
    // monitor checks the moment itself).
    check((memory[CB + 6] & 16'h0008) !== 0, "CB+6 READY (bit3) not set");
    check((memory[CB + 6] & 16'h0004) === 0, "CB+6 BUSY (bit2) still set");
    // w7 = status 2: selected unit 0, no format bits for a plain read
    check(memory[CB + 7] === 16'd0, "read CB+7 status2 not 0");

    // 3: WRITE 512 words (two sectors) from 0x5000 to lsect 10
    for (i = 0; i < 512; i = i + 1) memory[16'h5000 + i] = 16'hB000 + i[15:0];
    memory[CB + 0] = 16'h0001;  // func 1 write
    memory[CB + 1] = 16'd10;
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h5000;
    memory[CB + 4] = 16'h8000;
    memory[CB + 5] = 16'd512;
    run_command(CB, 1'b0);
    for (i = 0; i < 512; i = i + 1) begin
      if (image[10 * WPS + i] !== (16'hB000 + i[15:0]))
        check(1'b0, "written image data wrong");
    end
    check(image[12 * WPS] === (16'h9000 + 12 * WPS), "write overran the image");

    // 4: IDENTIFY (0x38) stub: completes with clean status writeback
    memory[CB + 0] = 16'h0038;
    memory[CB + 5] = 16'd0;
    memory[CB + 6] = 16'hDEAD;
    run_command(CB, 1'b0);
    check((memory[CB + 6] & 16'hDEAD) !== 16'hDEAD, "identify writeback missing");
    check((memory[CB + 6] & 16'h8000) === 0, "identify CB+6 bit15 must be clear");
    check((memory[CB + 6] & 16'h0008) !== 0, "identify CB+6 READY not set");
    check((memory[CB + 6] & 16'h0004) === 0, "identify CB+6 BUSY still set");

    // 4b: READ FORMAT (0x22): the media format word (Status Word 2) is
    //     delivered in memory at CB+7 - NOT on any IOX register. The 1.2MB
    //     descriptor (disk_media_fmt = 4'b1111) reads 017 octal: 1024
    //     bytes/sector + double sided + double density, unit 0.
    memory[CB + 0] = 16'h0022;  // func 0x22 READ FORMAT, drive 0
    memory[CB + 5] = 16'd0;
    memory[CB + 6] = 16'hDEAD;
    memory[CB + 7] = 16'hDEAD;
    run_command(CB, 1'b0);
    check(memory[CB + 7] === 16'o000017, "READ FORMAT CB+7 not 017");
    check((memory[CB + 6] & 16'h0008) !== 0, "READ FORMAT CB+6 READY not set");
    check((memory[CB + 6] & 16'h0004) === 0, "READ FORMAT CB+6 BUSY still set");
    // ND-11.021 §3.1 Note 1 / §3.7: IOX +2 and +4 BOTH return the hardware
    // status word (bit 15 dual-density set), NOT the format word. Read both
    // and prove they are identical and are not the CB+7 format value.
    iox_read(16'o001562, rdata);
    iox_read(16'o001564, rdata2);
    check(rdata2 === rdata, "IOX +4 must equal +2 (hardware status word)");
    check((rdata2 & 16'h8000) !== 0, "IOX +4 hardware status dualDensity not set");
    check(rdata2 !== 16'o000017, "IOX +4 must be hardware status, not the format word");

    // 5: interrupt + IDENT: run a command with interrupt enabled
    check(bint11_n === 1'b1, "BINT11 asserted before enable");
    memory[CB + 0] = 16'h0000;
    memory[CB + 1] = 16'd1;
    memory[CB + 3] = 16'h6000;
    memory[CB + 5] = 16'd16;
    run_command(CB, 1'b1);
    check(bint11_n === 1'b0, "BINT11_n not asserted on completion");
    ident(16'o000011, ihit, icode);
    check(ihit === 1'b1, "IDENT PL11 no hit");
    check(icode === 16'o000021, "IDENT code not 021");
    check(bint11_n === 1'b1, "BINT11_n not released after IDENT");

    // 5b: BOOT MODE (the '1560&' path): per word - activate (control
    //     bit 2), poll status ready, read the stream word from +0.
    //     Cross the 512-word chunk boundary to prove the refill.
    begin : bootstream
      integer guard, k;
      reg [15:0] st, bw;
      for (k = 0; k < 515; k = k + 1) begin
        iox_write(16'o001563, 16'o000004);  // activate next boot word
        guard = 0; st = 0;
        while (!(st & 16'h0008) && guard < 30000) begin
          iox_read(16'o001562, st);
          guard = guard + 1;
        end
        check((st & 16'h0008) !== 0, "boot stream never ready");
        iox_read(16'o001560, bw);
        if (bw !== image[k])
          check(1'b0, "boot stream word wrong");
      end
      // a real command leaves boot mode
      // THE CONTROL WORD HERE IS A DEVICE CLEAR AND NOTHING ELSE: octal 20,
      // bit 4 (ND-11.021.01 section 3.6, "4 Device Clear"). It used to be
      // octal 420 with the comment "deviceClear (b4) + b8? no: clear only".
      // Octal 420 is bit 4 AND bit 8, and bit 8 is execute ("8 Execute
      // command", same section): that word also started the command block
      // left at the pointer, so the command of 5c below was started by it and
      // not by 5c's own execute, which came while that command ran and was
      // dropped. The comment said what was meant - the boot stream part ends
      // with a clear - so the value now says it too. What the clear does is
      // checked here, which it was not: boot mode is left (+0 gives the
      // constant 1 again, not a boot word), ready for transfer, not active.
      // Device clear together with execute is checked on its own in 5j.
      iox_write(16'o001563, 16'o000020);  // device clear (bit 4) only
      iox_read(16'o001560, bw);
      check(bw === 16'd1, "+0 after the clear that ends the boot stream is not 1");
      iox_read(16'o001562, st);
      check((st & 16'h000C) === 16'h0008,
            "not ready, or active, after the clear that ends the boot stream");
    end

    // 5c: SECTOR-COUNT mode (C1). w4 bit15 = 0 selects sector count; w5 is
    //     a count of SECTORS, so 2 sectors at format 0 (256 w/s) must move
    //     512 words - not 2. Read lsect 4..5 to 0x4800 and word-compare.
    memory[CB + 0] = 16'h0000;   // func 0 read, drive 0, format 0
    memory[CB + 1] = 16'd4;      // logical sector 4
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h4800;
    memory[CB + 4] = 16'h0000;   // b15 = 0 -> SECTOR count, high byte 0
    memory[CB + 5] = 16'd2;      // 2 sectors
    run_command(CB, 1'b0);
    for (i = 0; i < 512; i = i + 1) begin
      if (memory[16'h4800 + i] !== (16'h9000 + (4 * WPS + i)))
        check(1'b0, "sector-count read data wrong");
    end
    check(memory[16'h4800 + 512] === 16'hDEAD, "sector-count read overran");
    check(memory[CB + 11] === 16'd0, "sector-count remaining not 0");

    // 5d: PARTIAL-SECTOR WRITE (C3). Write 300 words (1 full sector + 44)
    //     to lsect 20. Pre-seed sectors 20/21 on the image with a sentinel;
    //     after the write, sector 20 = source words 0..255, sector 21 words
    //     0..43 = source 256..299, and words 44..255 MUST still be the
    //     sentinel (the fix writes only 44 words to sector 21, not a full
    //     sector of stale buffer).
    for (i = 0; i < WPS; i = i + 1) begin
      image[20 * WPS + i] = 16'hE000 + i[15:0];
      image[21 * WPS + i] = 16'hE000 + i[15:0];
    end
    for (i = 0; i < 300; i = i + 1) memory[16'h5800 + i] = 16'hC000 + i[15:0];
    memory[CB + 0] = 16'h0001;   // func 1 write, format 0
    memory[CB + 1] = 16'd20;
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h5800;
    memory[CB + 4] = 16'h8000;   // word-count mode
    memory[CB + 5] = 16'd300;
    run_command(CB, 1'b0);
    for (i = 0; i < WPS; i = i + 1) begin
      if (image[20 * WPS + i] !== (16'hC000 + i[15:0]))
        check(1'b0, "partial write: full sector 20 wrong");
    end
    for (i = 0; i < 44; i = i + 1) begin
      if (image[21 * WPS + i] !== (16'hC000 + (WPS + i)))
        check(1'b0, "partial write: sector 21 head wrong");
    end
    for (i = 44; i < WPS; i = i + 1) begin
      if (image[21 * WPS + i] !== (16'hE000 + i[15:0]))
        check(1'b0, "partial write: stale tail leaked past word 44");
    end

    // 5e: NO-DRIVE WATCHDOG (C2). Make the backend ignore the next request;
    //     the controller must NOT wedge - the watchdog completes the command
    //     with DRIVE_NOT_READY (oct 20 in RSR1 bits 8-14, OR bit 4 set) and
    //     returns to ready, so a subsequent command still works.
    drop_disk = 1'b1;
    memory[CB + 0] = 16'h0000;   // func 0 read, drive 0
    memory[CB + 1] = 16'd6;
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h6800;
    memory[CB + 4] = 16'h8000;
    memory[CB + 5] = 16'd16;
    memory[CB + 6] = 16'hDEAD;
    run_command(CB, 1'b0);       // returns only if the controller went ready
    // error code lives in Status Word 1 bits 9-14 (ND-11.021 §3.4/§3.9)
    check((memory[CB + 6] & 16'h7E00) === (16'o000020 << 9),
          "watchdog: CB+6 error code not DRIVE_NOT_READY (oct 20) at bits 9-14");
    check((memory[CB + 6] & 16'h0010) !== 0, "watchdog: CB+6 OR bit not set");
    check((memory[CB + 6] & 16'h0008) !== 0, "watchdog: CB+6 READY not set");
    // controller recovered: a normal read now succeeds again
    memory[CB + 1] = 16'd4;
    memory[CB + 3] = 16'h6800;
    memory[CB + 5] = 16'd8;
    run_command(CB, 1'b0);
    for (i = 0; i < 8; i = i + 1) begin
      if (memory[16'h6800 + i] !== (16'h9000 + (4 * WPS + i)))
        check(1'b0, "post-watchdog read wrong");
    end

    // 5f: BUS ERROR CODES 40 and 42 (ND-11.021.01 section 3.9, octal):
    //       "40 ND-100 Bus error command fetch
    //        41 ND-100 Bus error status transfer
    //        42 ND-100 Bus error data transfer
    //        43 Illegal command"
    //     "These error codes are given in bits 9-15 of status word 1."
    //     Section 3.10 on 40: "If the BERROR signal is true during a fetch of
    //     the command block from the ND-100, the error code ND-100 Bus Error
    //     Command Fetch is given. ... It can also be caused by a memory parity
    //     error in the area where the CCB is situated."
    //
    //     40: ONE word of the command block (CB2+3) does not answer, the rest
    //     of the block does - so the status block can be written and read.
    memory[CB2 + 0] = 16'h0000;  // func 0 read, drive 0, format 0
    memory[CB2 + 1] = 16'd4;
    memory[CB2 + 2] = 16'd0;
    memory[CB2 + 3] = 16'h6800;
    memory[CB2 + 4] = 16'h8000;  // word count
    memory[CB2 + 5] = 16'd8;
    dead_lo = CB2 + 16'd3; dead_hi = CB2 + 16'd3; dead_on = 1'b1;
    run_command(CB2, 1'b0);
    dead_on = 1'b0;
    $display("[tb] bus error at command fetch: CB+6 = %06o, error code %02o (octal)",
             memory[CB2 + 6], memory[CB2 + 6][14:9]);
    check((memory[CB2 + 6] & 16'h7E00) === (16'o000040 << 9),
          "bus error at command fetch: CB+6 error code is not 40 octal");
    check((memory[CB2 + 6] & 16'h0010) !== 0,
          "bus error at command fetch: CB+6 OR of errors (bit 4) not set");

    //     42, card to memory (read data): the data area does not answer.
    memory[CB + 0] = 16'h0000;   // func 0 read
    memory[CB + 1] = 16'd4;
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h8000;   // data address: dead
    memory[CB + 4] = 16'h8000;
    memory[CB + 5] = 16'd8;
    dead_lo = 16'h8000; dead_hi = 16'h8FFF; dead_on = 1'b1;
    run_command(CB, 1'b0);
    $display("[tb] bus error at data transfer (read):  CB+6 = %06o, error code %02o (octal)",
             memory[CB + 6], memory[CB + 6][14:9]);
    check((memory[CB + 6] & 16'h7E00) === (16'o000042 << 9),
          "bus error at data transfer (read): CB+6 error code is not 42 octal");
    check((memory[CB + 6] & 16'h0010) !== 0,
          "bus error at data transfer (read): CB+6 OR of errors (bit 4) not set");

    //     42, memory to card (write data): the source area does not answer.
    memory[CB + 0] = 16'h0001;   // func 1 write
    memory[CB + 1] = 16'd30;
    memory[CB + 3] = 16'h8000;
    memory[CB + 5] = 16'd8;
    run_command(CB, 1'b0);
    dead_on = 1'b0;
    $display("[tb] bus error at data transfer (write): CB+6 = %06o, error code %02o (octal)",
             memory[CB + 6], memory[CB + 6][14:9]);
    check((memory[CB + 6] & 16'h7E00) === (16'o000042 << 9),
          "bus error at data transfer (write): CB+6 error code is not 42 octal");
    check(image[30 * WPS] === (16'h9000 + 30 * WPS),
          "bus error at data transfer (write): the diskette was written");

    // 5g: BUS ERROR CODE 41, status transfer. ND-11.021.01 section 3.10:
    //     "During DMA transfers between the controller and the ND-100 memory,
    //     the ND-100 bus signal BERROR is watched. If the BERROR signal is
    //     true during a transfer of the status to the ND-100, the error code
    //     Bus Error Status Transfer is given."
    //     The command itself is a good read of 8 words; one word of its status
    //     block (CB2+9, last memory address) does not answer. Status word 1 at
    //     CB2+6 was written before that, so the error cannot be read from the
    //     block. It is read where the manual puts errors of the card outside
    //     the block: hardware status word bit 4 "OR of Errors" and bit 7 "Hard
    //     Error - DMA Transfer" (section 3.7), and in the card's own error
    //     code (the number the real card also shows "in the digit display on
    //     the rear edge of the controller", section 3.9).
    memory[CB2 + 0] = 16'h0000;
    memory[CB2 + 1] = 16'd4;
    memory[CB2 + 2] = 16'd0;
    memory[CB2 + 3] = 16'h6800;
    memory[CB2 + 4] = 16'h8000;
    memory[CB2 + 5] = 16'd8;
    dead_lo = CB2 + 16'd9; dead_hi = CB2 + 16'd9; dead_on = 1'b1;
    i = mem_writes;
    run_command(CB2, 1'b0);
    dead_on = 1'b0;
    // THE TRANSFER STOPS AT THE WORD THAT GOT THE BUS ERROR. The manual does
    // not say what happens to the status words after it; decided to follow
    // the shared C card, which ends the whole six word transfer at the first
    // bus error (portable/src/nd_dma.c take_word(), "Bus error/timeout ends
    // the whole request immediately"). The command moved 8 data words, then
    // the three status words CB2+6..8 reached memory, CB2+9 got the bus error,
    // and CB2+10 and CB2+11 were never tried: they still hold the mark
    // run_command() put there, and memory took 8 + 3 words, not 8 + 5.
    $display("[tb] bus error at status transfer: words to memory %0d, CB+10 = %04x, CB+11 = %04x",
             mem_writes - i, memory[CB2 + 10], memory[CB2 + 11]);
    check(memory[CB2 + 6] !== WB_MARK && memory[CB2 + 7] !== WB_MARK &&
          memory[CB2 + 8] !== WB_MARK,
          "bus error at status transfer: a status word before the failed one is missing");
    check(memory[CB2 + 10] === WB_MARK,
          "bus error at status transfer: CB+10 was written after the bus error at CB+9");
    check(memory[CB2 + 11] === WB_MARK,
          "bus error at status transfer: CB+11 was written after the bus error at CB+9");
    check(mem_writes - i == 11,
          "bus error at status transfer: not 8 data words + 3 status words to memory");
    iox_read(16'o001562, rdata);
    $display("[tb] bus error at status transfer: hardware status %06o, card error code %02o (octal)",
             rdata, u_fdma.s_err_code);
    check(u_fdma.s_err_code === 6'o41,
          "bus error at status transfer: the card's error code is not 41 octal");
    check((rdata & 16'h0010) !== 0,
          "bus error at status transfer: hardware status bit 4 (OR of errors) not set");
    check((rdata & 16'h0080) !== 0,
          "bus error at status transfer: hardware status bit 7 (hard error) not set");
    check((rdata & 16'h0008) !== 0,
          "bus error at status transfer: the card did not end ready for transfer");
    // the data itself was moved before the status block
    for (i = 0; i < 8; i = i + 1) begin
      if (memory[16'h6800 + i] !== (16'h9000 + (4 * WPS + i)))
        check(1'b0, "bus error at status transfer: read data wrong");
    end
    //     The FIRST status word (CB2+6) does not answer, interrupt enabled.
    //     Nothing of the status block reaches memory: the transfer stops at
    //     its first word. What the shared C card does then is what is checked
    //     here (nd_floppy_dma.c, floppy_dma_complete(), case
    //     FLOPPY_PHASE_WRITEBACK): hard error, error code 41, not active,
    //     ready for transfer, and the interrupt line from "interrupt enabled
    //     AND ready for transfer" - the end of every command, ND-11.021.01
    //     chapter 1: "Finally the READY-FOR-TRANSFER signal is set, which also
    //     gives an interrupt to the ND-100 (if interrupt is enabled)."
    for (i = 0; i < 8; i = i + 1) memory[16'h6800 + i] = 16'hDEAD;
    dead_lo = CB2 + 16'd6; dead_hi = CB2 + 16'd6; dead_on = 1'b1;
    i = mem_writes;
    run_command(CB2, 1'b1);
    dead_on = 1'b0;
    $display("[tb] bus error at the first status word: words to memory %0d, CB+7..11 = %04x %04x %04x %04x %04x",
             mem_writes - i, memory[CB2 + 7], memory[CB2 + 8], memory[CB2 + 9],
             memory[CB2 + 10], memory[CB2 + 11]);
    check(memory[CB2 + 7] === WB_MARK && memory[CB2 + 8] === WB_MARK &&
          memory[CB2 + 9] === WB_MARK && memory[CB2 + 10] === WB_MARK &&
          memory[CB2 + 11] === WB_MARK,
          "bus error at the first status word: a later status word was written");
    check(mem_writes - i == 8,
          "bus error at the first status word: not only the 8 data words to memory");
    check(u_fdma.s_err_code === 6'o41,
          "bus error at the first status word: the card's error code is not 41 octal");
    check(bint11_n === 1'b0,
          "bus error at the first status word: no interrupt at the end of the command");
    iox_read(16'o001562, rdata);
    check((rdata & 16'h009C) === 16'h0098,
          "bus error at the first status word: not hard error, OR of errors, ready, not active");
    ident(16'o000011, ihit, icode);
    check(ihit === 1'b1 && icode === 16'o000021,
          "bus error at the first status word: IDENT did not answer 021 on level 11");
    check(bint11_n === 1'b1,
          "bus error at the first status word: interrupt line not released after IDENT");
    for (i = 0; i < 8; i = i + 1) begin
      if (memory[16'h6800 + i] !== (16'h9000 + (4 * WPS + i)))
        check(1'b0, "bus error at the first status word: read data wrong");
    end

    // the next command starts clean (execute clears the error, as before)
    memory[CB + 0] = 16'h0000;
    memory[CB + 1] = 16'd4;
    memory[CB + 3] = 16'h6800;
    memory[CB + 5] = 16'd8;
    run_command(CB, 1'b0);
    check((memory[CB + 6] & 16'h7E10) === 0, "command after the bus errors is not clean");
    iox_read(16'o001562, rdata);
    check((rdata & 16'h0090) === 0, "hardware status after the bus errors is not clean");

    // 5h: DEVICE CLEAR WHILE A COMMAND IS IN FLIGHT (the dead_command monitor
    //     above says what is checked and why). The clear is given at EVERY
    //     clock distance d from the start of the command, one command per
    //     distance, so that it also lands on the clocks where the engine
    //     takes a step: asks for a DMA cycle, asks for a sector, goes to its
    //     next state.
    //
    //     Sweep A: a READ of 300 words (command block fetch, sector read,
    //     data words to memory). All distances are before the status block,
    //     so none of the six status words may be written (blk = 1). The watch
    //     of 400 clocks is longer than the sector the disk model was asked
    //     for before the clear (257 clocks), so it is quiet for the next one.
    begin : clear_sweep
      integer d;
      memory[CB + 0] = 16'h0000;  // func 0 read
      memory[CB + 1] = 16'd2;
      memory[CB + 2] = 16'd0;
      memory[CB + 3] = 16'h4000;
      memory[CB + 4] = 16'h8000;
      memory[CB + 5] = 16'd300;
      for (d = 0; d < 450; d = d + 1) begin
        start_command(CB);
        repeat (d) @(negedge sysclk);
        clear_and_watch(CB, 400, 1'b1);
      end
      //   Sweep B: a command without data (0x38): command block fetch, the
      //   six status words, the completion delay. Here the clear also lands
      //   in the status transfer and in the delay; a status word that was
      //   asked for before the clear may still reach memory (blk = 0).
      memory[CB + 0] = 16'h0038;
      memory[CB + 5] = 16'd0;
      for (d = 0; d < 260; d = d + 1) begin
        start_command(CB);
        repeat (d) @(negedge sysclk);
        clear_and_watch(CB, 100, 1'b0);
      end
      $display("[tb] device clear in flight: %0d clears", n_clears);
      $display("[tb]   engine not idle after the clear:          %0d", n_eng);
      $display("[tb]   DMA cycle asked for after the clear:      %0d", n_dma);
      $display("[tb]   sector asked for after the clear:         %0d", n_disk);
      $display("[tb]   not ready / active after the clear:       %0d", n_rdy);
      $display("[tb]   interrupt line after the clear:           %0d", n_int);
      $display("[tb]   more than one word to memory after clear: %0d", n_mem);
      $display("[tb]   status block written by the dead command: %0d", n_blk);
      check(n_clears == 710, "device clear: the sweep did not run");
      check(n_eng == 0,  "device clear: the engine was not idle after the clear");
      check(n_dma == 0,  "device clear: a DMA cycle was asked for after the clear");
      check(n_disk == 0, "device clear: a sector was asked for after the clear");
      check(n_rdy == 0,  "device clear: the card was not ready, or active, after the clear");
      check(n_int == 0,  "device clear: the interrupt line came after the clear");
      check(n_mem == 0,  "device clear: more than one word reached memory after the clear");
      check(n_blk == 0,  "device clear: the dead command wrote a status block");
    end
    // after all those clears the card still does a normal command
    memory[CB + 0] = 16'h0000;
    memory[CB + 1] = 16'd5;
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h6800;
    memory[CB + 4] = 16'h8000;
    memory[CB + 5] = 16'd8;
    run_command(CB, 1'b0);
    for (i = 0; i < 8; i = i + 1) begin
      if (memory[16'h6800 + i] !== (16'h9000 + (5 * WPS + i)))
        check(1'b0, "read after the device clears is wrong");
    end
    check((memory[CB + 6] & 16'h7E10) === 0, "read after the device clears is not clean");

    // 5i: A SECTOR THAT WAS GIVEN UP, AND THE NEXT COMMAND'S SECTOR.
    //     The card cannot call a sector back from the disk backend. After a
    //     device clear the backend goes on delivering the old sector until it
    //     sees the next disk_req (the disk model above), and the next command
    //     asks for its own sector while that is still going on. ND-11.021.01
    //     does not describe the card's disk port; what must hold is plain:
    //     the command moves ITS sector's data and no word of the old one.
    //
    //     One round: a READ of 300 words from sector 2 is started, a device
    //     clear is given d clocks later, and the next command follows at once
    //     as the driver would give it (pointer, execute). d goes over every
    //     clock of the old command up to its second sector, so the old
    //     sector's words and its disk_done land on every clock of the new
    //     command's start - also the one clock in which the card's new
    //     disk_req is on the wire.
    //     Every d is run twice:
    //       v = 0: the next command READS 300 words from sector 7;
    //       v = 1: the next command WRITES 300 words to sectors 40 and 41
    //              (its words are collected from ND memory into the sector
    //              buffer while the old sector is still being delivered).
    begin : stale_sweep
      integer d, v, bad, n_rd_bad, n_wr_bad, n_st_bad;
      reg [15:0] w_new, w_old;
      n_rd_bad = 0; n_wr_bad = 0; n_st_bad = 0;
      w_new = 16'h9000 + 7 * WPS;   // first word of sector 7
      w_old = 16'h9000 + 2 * WPS;   // first word of the old sector 2
      for (i = 0; i < 300; i = i + 1) memory[16'h5000 + i] = 16'hA500 + i[15:0];
      memory[CB2 + 2] = 16'd0;
      memory[CB2 + 4] = 16'h8000;  // word count
      memory[CB2 + 5] = 16'd300;
      for (d = 0; d < 450; d = d + 1) for (v = 0; v < 2; v = v + 1) begin
        // the old command: read 300 words from sector 2
        memory[CB + 0] = 16'h0000;
        memory[CB + 1] = 16'd2;
        memory[CB + 2] = 16'd0;
        memory[CB + 3] = 16'h4000;
        memory[CB + 4] = 16'h8000;
        memory[CB + 5] = 16'd300;
        start_command(CB);
        repeat (d) @(negedge sysclk);
        iox_write(16'o001563, 16'o000020);   // device clear
        bad = 0;
        if (v == 0) begin
          for (i = 0; i < 300; i = i + 1) memory[16'h6800 + i] = 16'hDEAD;
          memory[CB2 + 0] = 16'h0000;  // read
          memory[CB2 + 1] = 16'd7;
          memory[CB2 + 3] = 16'h6800;
          run_command(CB2, 1'b0);
          for (i = 0; i < 300; i = i + 1)
            if (memory[16'h6800 + i] !== (16'h9000 + (7 * WPS + i))) bad = bad + 1;
          if (bad != 0) begin
            n_rd_bad = n_rd_bad + 1;
            if (n_rd_bad <= 3) begin
              $display("FAIL: clear %0d clocks into the old read, then READ sector 7: %0d of 300 words wrong, word 0 = %04x (sector 7 has %04x, old sector 2 has %04x) (time %0t)",
                       d, bad, memory[16'h6800], w_new, w_old, $time);
            end
          end
        end else begin
          for (i = 0; i < 2 * WPS; i = i + 1) image[40 * WPS + i] = 16'hE000 + i[15:0];
          memory[CB2 + 0] = 16'h0001;  // write
          memory[CB2 + 1] = 16'd40;
          memory[CB2 + 3] = 16'h5000;
          run_command(CB2, 1'b0);
          for (i = 0; i < 300; i = i + 1)
            if (image[40 * WPS + i] !== (16'hA500 + i[15:0])) bad = bad + 1;
          for (i = 300; i < 2 * WPS; i = i + 1)
            if (image[40 * WPS + i] !== (16'hE000 + i[15:0])) bad = bad + 1;
          if (bad != 0) begin
            n_wr_bad = n_wr_bad + 1;
            if (n_wr_bad <= 3) begin
              $display("FAIL: clear %0d clocks into the old read, then WRITE sectors 40-41: %0d of 512 words on the diskette wrong, word 0 = %04x (written %04x, old sector 2 has %04x) (time %0t)",
                       d, bad, image[40 * WPS], 16'hA500, w_old, $time);
            end
          end
        end
        if ((memory[CB2 + 6] & 16'h7E10) !== 0 || memory[CB2 + 11] !== 16'd0)
          n_st_bad = n_st_bad + 1;
      end
      $display("[tb] sector given up, next command at once: 450 clock distances, a READ and a WRITE at each");
      $display("[tb]   next READ moved wrong data:             %0d", n_rd_bad);
      $display("[tb]   next WRITE put wrong data on the disk:  %0d", n_wr_bad);
      $display("[tb]   next command ended with an error:       %0d", n_st_bad);
      check(n_rd_bad == 0, "sector given up: the next READ moved data that is not its sector's");
      check(n_wr_bad == 0, "sector given up: the next WRITE put wrong data on the diskette");
      check(n_st_bad == 0, "sector given up: the next command did not end clean");
    end

    // 5j: DEVICE CLEAR AND EXECUTE IN ONE CONTROL WORD (octal 420).
    //     ND-11.021.01 section 3.6 names the two bits, "4 Device Clear" and
    //     "8 Execute command", and does not say what the card does when both
    //     are set. Decided to follow the shared C card (portable/src/
    //     nd_floppy_dma.c, floppy_write(), REG_LOAD_CONTROL): the clear is
    //     done first - the command under way is given up, the errors are
    //     cleared - and then the execute bit is acted on like in any control
    //     word, so the command at the pointer is started. There the new
    //     command begins when the old command's last DMA or disk request has
    //     come back (command_begins() lets it through because the old one is
    //     given up, floppy_tick() starts it when the card is free).
    //
    //     On an IDLE card the word starts the command (it did before too).
    //     First out of boot mode, then in boot mode, which the command leaves.
    begin : clear_execute_checks
      integer d, v, bad, guard;
      integer n_ce, n_start_bad, n_data_bad, n_st_bad;
      reg [15:0] st, bw;
      memory[CB + 0] = 16'h0000;   // read, format 0
      memory[CB + 1] = 16'd5;
      memory[CB + 2] = 16'd0;
      memory[CB + 3] = 16'h6800;
      memory[CB + 4] = 16'h8000;
      memory[CB + 5] = 16'd8;
      iox_write(16'o001565, 16'd0);        // pointer high
      iox_write(16'o001567, CB);           // pointer low (stays for all of 5j)
      for (i = 0; i < 8; i = i + 1) memory[16'h6800 + i] = 16'hDEAD;
      clear_execute(CB);
      for (i = 0; i < 8; i = i + 1)
        if (memory[16'h6800 + i] !== (16'h9000 + (5 * WPS + i)))
          check(1'b0, "clear + execute on an idle card: read data wrong");
      check((memory[CB + 6] & 16'h7E10) === 0, "clear + execute on an idle card: status not clean");
      // in boot mode: one boot word is made ready and read, then the word
      iox_write(16'o001563, 16'o000004);   // activate autoload
      guard = 0; st = 0;
      while (!(st & 16'h0008) && guard < 30000) begin
        iox_read(16'o001562, st);
        guard = guard + 1;
      end
      iox_read(16'o001560, bw);
      check(bw === image[0], "clear + execute in boot mode: the boot word before it is wrong");
      memory[CB + 1] = 16'd6;
      for (i = 0; i < 8; i = i + 1) memory[16'h6800 + i] = 16'hDEAD;
      clear_execute(CB);
      for (i = 0; i < 8; i = i + 1)
        if (memory[16'h6800 + i] !== (16'h9000 + (6 * WPS + i)))
          check(1'b0, "clear + execute in boot mode: read data wrong");
      check((memory[CB + 6] & 16'h7E10) === 0, "clear + execute in boot mode: status not clean");
      iox_read(16'o001560, bw);
      check(bw === 16'd1, "clear + execute in boot mode: boot mode was not left");

      //   On a BUSY card, at every clock distance d from the start of the old
      //   command. The old command is a READ of 300 words from sector 2. d
      //   clocks after its execute the command block at the pointer is
      //   changed to the new command and the one control word is written.
      //   Every d is run twice (64 word sectors, format 2, so that both new
      //   commands ask for two sectors and stay short):
      //     v = 0: the new command READS 70 words from sector 100;
      //     v = 1: the new command WRITES 70 words to sectors 200 and 201.
      //   Checked: the first status read after the word says active and not
      //   ready (the new command was started), the new command's data is
      //   right, its status block is clean - and, by the ready_order
      //   monitor, ready for transfer comes once, after that status block.
      n_ce = 0; n_start_bad = 0; n_data_bad = 0; n_st_bad = 0;
      for (i = 0; i < 70; i = i + 1) memory[16'h5000 + i] = 16'hA500 + i[15:0];
      for (d = 0; d < 450; d = d + 1) for (v = 0; v < 2; v = v + 1) begin
        memory[CB + 0] = 16'h0000;   // the old command: read, format 0
        memory[CB + 1] = 16'd2;
        memory[CB + 2] = 16'd0;
        memory[CB + 3] = 16'h4000;
        memory[CB + 4] = 16'h8000;
        memory[CB + 5] = 16'd300;
        start_command(CB);
        repeat (d) @(negedge sysclk);
        memory[CB + 4] = 16'h8000;
        memory[CB + 5] = 16'd70;
        bad = 0;
        if (v == 0) begin
          for (i = 0; i < 70; i = i + 1) memory[16'h6800 + i] = 16'hDEAD;
          memory[CB + 0] = 16'h0200;  // read, format 2
          memory[CB + 1] = 16'd100;
          memory[CB + 3] = 16'h6800;
          clear_execute(CB);
          for (i = 0; i < 70; i = i + 1)
            if (memory[16'h6800 + i] !== (16'h9000 + (100 * 64 + i))) bad = bad + 1;
          if (memory[CB + 9] !== (16'h6800 + 16'd70)) bad = bad + 1;
        end else begin
          for (i = 0; i < 128; i = i + 1) image[200 * 64 + i] = 16'hE000 + i[15:0];
          memory[CB + 0] = 16'h0201;  // write, format 2
          memory[CB + 1] = 16'd200;
          memory[CB + 3] = 16'h5000;
          clear_execute(CB);
          for (i = 0; i < 70; i = i + 1)
            if (image[200 * 64 + i] !== (16'hA500 + i[15:0])) bad = bad + 1;
          for (i = 70; i < 128; i = i + 1)
            if (image[200 * 64 + i] !== (16'hE000 + i[15:0])) bad = bad + 1;
        end
        n_ce = n_ce + 1;
        if ((ce_first & 16'h000C) !== 16'h0004) begin
          n_start_bad = n_start_bad + 1;
          if (n_start_bad <= 3)
            $display("FAIL: clear + execute %0d clocks into the old read: the first status read after it is %06o - not active, or ready: the new command was not started (time %0t)",
                     d, ce_first, $time);
        end
        if (bad != 0) begin
          n_data_bad = n_data_bad + 1;
          if (n_data_bad <= 3)
            $display("FAIL: clear + execute %0d clocks into the old read: the new %0s moved %0d words wrong (time %0t)",
                     d, v ? "WRITE" : "READ", bad, $time);
        end
        if ((memory[CB + 6] & 16'h7E1C) !== 16'h0008 || memory[CB + 11] !== 16'd0)
          n_st_bad = n_st_bad + 1;
      end
      //   The old command has no data (0x38): the word also lands in its
      //   status transfer and in its completion delay, and, for the last
      //   distances, on a card that has just become idle again. The new
      //   command reads 8 words from sector 5.
      for (d = 0; d < 260; d = d + 1) begin
        memory[CB + 0] = 16'h0038;
        memory[CB + 5] = 16'd0;
        start_command(CB);
        repeat (d) @(negedge sysclk);
        for (i = 0; i < 8; i = i + 1) memory[16'h6800 + i] = 16'hDEAD;
        memory[CB + 0] = 16'h0000;   // read, format 0
        memory[CB + 1] = 16'd5;
        memory[CB + 2] = 16'd0;
        memory[CB + 3] = 16'h6800;
        memory[CB + 4] = 16'h8000;
        memory[CB + 5] = 16'd8;
        clear_execute(CB);
        bad = 0;
        for (i = 0; i < 8; i = i + 1)
          if (memory[16'h6800 + i] !== (16'h9000 + (5 * WPS + i))) bad = bad + 1;
        n_ce = n_ce + 1;
        if ((ce_first & 16'h000C) !== 16'h0004) begin
          n_start_bad = n_start_bad + 1;
          if (n_start_bad <= 3)
            $display("FAIL: clear + execute %0d clocks into a command without data: the first status read after it is %06o - not active, or ready: the new command was not started (time %0t)",
                     d, ce_first, $time);
        end
        if (bad != 0) begin
          n_data_bad = n_data_bad + 1;
          if (n_data_bad <= 3)
            $display("FAIL: clear + execute %0d clocks into a command without data: the new READ moved %0d of 8 words wrong (time %0t)",
                     d, bad, $time);
        end
        if ((memory[CB + 6] & 16'h7E1C) !== 16'h0008 || memory[CB + 11] !== 16'd0)
          n_st_bad = n_st_bad + 1;
      end
      $display("[tb] device clear + execute in one control word on a busy card: %0d rounds", n_ce);
      $display("[tb]   new command not started:                %0d", n_start_bad);
      $display("[tb]   new command moved wrong data:           %0d", n_data_bad);
      $display("[tb]   new command's status block not clean:   %0d", n_st_bad);
      check(n_ce == 1160, "clear + execute: the rounds did not run");
      check(n_start_bad == 0, "clear + execute on a busy card: the new command was not started");
      check(n_data_bad == 0,  "clear + execute on a busy card: the new command moved wrong data");
      check(n_st_bad == 0,    "clear + execute on a busy card: the new command did not end clean");
    end

    // 5k: DEVICE CLEAR AND AUTOLOAD IN ONE CONTROL WORD (octal 24).
    //     ND-11.021.01 section 3.6 names the two bits and does not say what
    //     the card does when both are set. Decided to follow the shared C
    //     card (portable/src/nd_floppy_dma.c, floppy_write() and
    //     execute_autoload()): the clear is done first - what was running is
    //     given up, boot mode is left - and then the autoload bit enters boot
    //     mode again, at logical sector 0 of unit 0. An autoload sector read
    //     that was under way is given up too (boot_stale there: what it
    //     brings is thrown away). Autoload has priority over execute when
    //     both bits are set. What is checked is said at the boot_start
    //     monitor and the task clear_autoload() above.
    begin : clear_autoload_checks
      integer    d, v, k;
      reg [15:0] st, bw;
      //   On an IDLE card out of boot mode the word starts the boot read. It
      //   did before, and with the execute bit in the word too.
      for (k = 6; k < 12; k = k + 1) memory[CB + k[15:0]] = WB_MARK;
      clear_autoload(16'o000024, CB, 1'b1, 0, "nothing (idle card)");
      clear_autoload(16'o000424, CB, 1'b1, 0, "nothing (idle card)");
      check(n_al_start == 0 && n_al_buf == 0 && n_al_word == 0 &&
            n_al_mem == 0 && n_al_blk == 0,
            "clear + autoload on an idle card: the boot read did not start from sector 0");

      //   Into a READ of 300 words from sector 2, without and with the
      //   execute bit in the same word (octal 24 and 424). A status block
      //   at CB would say that the old command went on, or that the execute
      //   bit was acted on.
      for (d = 0; d < 450; d = d + 1) for (v = 0; v < 2; v = v + 1) begin
        memory[CB + 0] = 16'h0000;
        memory[CB + 1] = 16'd2;
        memory[CB + 2] = 16'd0;
        memory[CB + 3] = 16'h4000;
        memory[CB + 4] = 16'h8000;
        memory[CB + 5] = 16'd300;
        start_command(CB);
        repeat (d) @(negedge sysclk);
        clear_autoload(v ? 16'o000424 : 16'o000024, CB, 1'b1, d, "a READ");
      end
      //   Into a WRITE of 8 words (64 word sectors): command block fetch,
      //   words from ND memory into the sector buffer, the sector to the
      //   diskette, the status transfer, the completion delay.
      for (d = 0; d < 500; d = d + 1) begin
        memory[CB + 0] = 16'h0201;
        memory[CB + 1] = 16'd200;
        memory[CB + 3] = 16'h5000;
        memory[CB + 5] = 16'd8;
        start_command(CB);
        repeat (d) @(negedge sysclk);
        clear_autoload(16'o000024, CB, 1'b0, d, "a WRITE");
      end
      //   Into the autoload read of sector 0 itself, and on past its end: one
      //   clock at a time where the sector is complete. The monitor says for
      //   each round if the word landed on a busy card (the boot must start
      //   again) or on an idle card in boot mode (counted by itself).
      for (k = 6; k < 12; k = k + 1) memory[CB + k[15:0]] = WB_MARK;
      for (d = 0; d < 520; d = (d < 496) ? d + 4 : d + 1) begin
        iox_write(16'o001563, 16'o000004);
        repeat (d) @(negedge sysclk);
        clear_autoload(16'o000024, CB, 1'b1, d, "the autoload read of sector 0");
      end
      //   Into the autoload read of sector 1, the second chunk of the boot
      //   stream: 512 words are read, the next activate asks for sector 1.
      //   The boot must start again from sector 0, and with its words.
      for (d = 0; d < 520; d = d + 40) begin
        for (k = 0; k < 512; k = k + 1) begin
          iox_write(16'o001563, 16'o000004);
          boot_word(bw);
          if (bw !== image[k]) check(1'b0, "clear + autoload: the boot stream before it is wrong");
        end
        iox_write(16'o001563, 16'o000004);
        repeat (d) @(negedge sysclk);
        clear_autoload(16'o000024, CB, 1'b1, d, "the autoload read of sector 1");
      end
      $display("[tb] device clear + autoload in one control word: %0d rounds", n_al);
      $display("[tb]   boot read not started (ready, or not active):  %0d", n_al_start);
      $display("[tb]   sector buffer not sector 0 at ready:           %0d", n_al_buf);
      $display("[tb]   wrong word read from the boot stream:          %0d", n_al_word);
      $display("[tb]   more than one word to memory after the word:   %0d", n_al_mem);
      $display("[tb]   a status block was written:                    %0d", n_al_blk);
      $display("[tb]   landed on an idle card in boot mode: %0d, of those not left idle and ready: %0d",
               n_al_late, n_al_late_bad);
      check(n_al + n_al_late == 2 + 900 + 500 + 148 + 13, "clear + autoload: the rounds did not run");
      // both sides of the edge were really met, and no more than the edge
      check(n_al_late > 0 && n_al_late < 24, "clear + autoload: the end of the autoload read was not met");
      check(n_al_late_bad == 0, "clear + autoload on an idle card in boot mode: not as before");
      check(n_al_start == 0, "clear + autoload on a busy card: the boot read was not started");
      check(n_al_buf == 0,   "clear + autoload on a busy card: ready without sector 0 in the buffer");
      check(n_al_word == 0,  "clear + autoload on a busy card: wrong boot data");
      check(n_al_mem == 0,   "clear + autoload on a busy card: the old command went on writing memory");
      check(n_al_blk == 0,   "clear + autoload on a busy card: a status block was written");

      //   Autoload WITHOUT device clear on a busy card is as it was: nothing
      //   comes of it, the command runs to its end and boot mode is not
      //   entered.
      for (d = 0; d < 450; d = d + 50) begin
        memory[CB + 0] = 16'h0000;
        memory[CB + 1] = 16'd2;
        memory[CB + 3] = 16'h4000;
        memory[CB + 5] = 16'd300;
        for (i = 0; i < 300; i = i + 1) memory[16'h4000 + i] = 16'hDEAD;
        start_command(CB);
        repeat (d) @(negedge sysclk);
        iox_write(16'o001563, 16'o000004);
        iox_read(16'o001562, st);
        check((st & 16'h000C) === 16'h0004,
              "autoload without clear on a busy card: the command is no longer active");
        boot_word(bw);
        check(bw === 16'd1, "autoload without clear on a busy card: boot mode was entered");
        for (i = 0; i < 300; i = i + 1)
          if (memory[16'h4000 + i] !== (16'h9000 + (2 * WPS + i)))
            check(1'b0, "autoload without clear on a busy card: read data wrong");
        check((memory[CB + 6] & 16'h7E1C) === 16'h0008 && memory[CB + 11] === 16'd0,
              "autoload without clear on a busy card: the command did not end clean");
      end
    end

    // 5l: THE ADDRESS AND THE COUNT IN THE STATUS BLOCK AFTER A BUS ERROR IN
    //     THE COMMAND BLOCK FETCH (error code 40). There is no command then, so
    //     there is no last memory address and no remaining word either. ND-
    //     11.021.01 does not say what the status block carries; decided to
    //     follow the shared C card (portable/src/nd_floppy_dma.c,
    //     floppy_dma_complete(), FLOPPY_PHASE_FETCH_CB: "Nothing in the block
    //     can be trusted", last_addr and remaining are set to 0): CB+8 and
    //     CB+9 (last memory address) and CB+10 and CB+11 (remaining words) are
    //     zero. The command before it must leave other numbers in the card,
    //     else the check proves nothing: a read of 300 words to address 01
    //     8000 (hex) whose second sector's words hit dead memory, so it ends
    //     at address 01 8100 with 44 words left. Done for each of the six
    //     words of the block that the card fetches.
    for (i = 0; i < 6; i = i + 1) begin
      memory[CB + 0] = 16'h0000;
      memory[CB + 1] = 16'd2;
      memory[CB + 2] = 16'd1;
      memory[CB + 3] = 16'h8000;
      memory[CB + 4] = 16'h8000;
      memory[CB + 5] = 16'd300;
      dead_lo = 16'h8100; dead_hi = 16'h81FF; dead_on = 1'b1;
      run_command(CB, 1'b0);
      check(memory[CB + 8] === 16'h0001 && memory[CB + 9] === 16'h8100 &&
            memory[CB + 11] === 16'd44,
            "fetch bus error, address and count: the command before it did not leave them");
      memory[CB2 + 0] = 16'h0000;
      memory[CB2 + 1] = 16'd4;
      memory[CB2 + 2] = 16'd0;
      memory[CB2 + 3] = 16'h6800;
      memory[CB2 + 4] = 16'h8000;
      memory[CB2 + 5] = 16'd8;
      dead_lo = CB2 + i[15:0]; dead_hi = CB2 + i[15:0];
      run_command(CB2, 1'b0);
      dead_on = 1'b0;
      $display("[tb] bus error at command block word %0d: CB+6..11 = %06o %06o %06o %06o %06o %06o (octal)",
               i, memory[CB2 + 6], memory[CB2 + 7], memory[CB2 + 8],
               memory[CB2 + 9], memory[CB2 + 10], memory[CB2 + 11]);
      check((memory[CB2 + 6] & 16'h7E00) === (16'o000040 << 9),
            "fetch bus error, address and count: the error code is not 40 octal");
      check(memory[CB2 + 8] === 16'd0 && memory[CB2 + 9] === 16'd0,
            "fetch bus error: CB+8/CB+9 carry the last address of the command before");
      check(memory[CB2 + 10] === 16'd0 && memory[CB2 + 11] === 16'd0,
            "fetch bus error: CB+10/CB+11 carry the remaining words of the command before");
    end

    // 6: REAL IMAGE phase - load the ND distribution diskette and read
    //    it back through the controller at start, middle and end
    load_real_image();
    if (img_loaded) begin
    // 6a: first 512 words (lsect 0, two sectors)
    memory[CB + 0] = 16'h0000;
    memory[CB + 1] = 16'd0;
    memory[CB + 2] = 16'd0;
    memory[CB + 3] = 16'h7000;
    memory[CB + 4] = 16'h8000;
    memory[CB + 5] = 16'd512;
    run_command(CB, 1'b0);
    for (i = 0; i < 512; i = i + 1) begin
      if (memory[16'h7000 + i] !== image[i])
        check(1'b0, "real image start readback wrong");
    end
    // 6b: middle of the image (lsect 1200)
    memory[CB + 1] = 16'd1200;
    memory[CB + 3] = 16'h7000;
    memory[CB + 5] = 16'd512;
    run_command(CB, 1'b0);
    for (i = 0; i < 512; i = i + 1) begin
      if (memory[16'h7000 + i] !== image[1200 * WPS + i])
        check(1'b0, "real image middle readback wrong");
    end
    // 6c: the last two sectors of the diskette
    memory[CB + 1] = 16'd2462;
    memory[CB + 3] = 16'h7000;
    memory[CB + 5] = 16'd512;
    run_command(CB, 1'b0);
    for (i = 0; i < 512; i = i + 1) begin
      if (memory[16'h7000 + i] !== image[2462 * WPS + i])
        check(1'b0, "real image end readback wrong");
    end
    end  // img_loaded

    // the ready_order monitor must have judged every command that was run
    $display("[tb] ready_order: %0d commands run, %0d judged at the moment of ready",
             cmds_run, ready_seen);
    check(cmds_run > 0, "ready_order: no command was run");
    check(ready_seen == cmds_run,
          "ready_order: not every command was judged at the moment of ready");

    if (errors == 0) $display("TB_RESULT: PASS");
    else begin
      $display("%0d errors", errors);
      $display("TB_RESULT: FAIL");
    end
    $finish;
  end

  initial begin
    #400000000;
    $display("TIMEOUT");
    $display("TB_RESULT: FAIL");
    $finish;
  end

endmodule
