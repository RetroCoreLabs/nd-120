`include "nd_storage_status.vh"
/**************************************************************************
** ND-100 FLOPPY DISK CONTROLLER, DMA INTERFACE (3112 / "new controller")**
**                                                                       **
** Register core, register semantics per the ND-11.021.01 controller     **
** manual (3106/3112). Full verified layout, both status words and the   **
** octal error table: docs/floppy-3112-register-spec-ND-11.021.md.       **
**                                                                       **
** IMPORTANT - TWO distinct status words (the manual is explicit; the    **
** nd100x C model and earlier revisions of this file conflated them):    **
**   HARDWARE STATUS WORD (§3.7) - what IOX +2 AND +4 return (§3.1 Note  **
**     1: reading either gives the same result). b1 RFT/intEnabled,      **
**     b2 deviceActive, b3 readyForTransfer, b4 OR-of-errors, b6 streamer**
**     active, b7 hardError, b14 streamer interface = 1 (hardware, set   **
**     on a 3106/3112 floppy-and-streamer card, ND-11.021 sec 3.7; TPE   **
**     tells a 3112 from a 3027 by it), b15 dualDensity = 1 ALWAYS       **
**     (SINTRAN detects the 3112 by this bit). NO error code.            **
**   STATUS WORD 1 (§3.4) - written back to command block CB+6 only.     **
**     b4 OR-of-errors, b5 deleted, b6 retry, b7 hardError, b8 unused,   **
**     b9-14 error code, b15 unused. The numeric error code lives ONLY   **
**     here, never in the IOX register.                                  **
**                                                                       **
** IOX 1560+0 R  read data (no documented idle constant; returns 1)     **
**         +2 R  read hardware status word (§3.7)                        **
**         +3 W  control word: b1 enableInterrupt, b2 activateAutoload,  **
**               b3 testMode, b4 deviceClear, b5 enableStreamer,         **
**               b8 executeCommand                                       **
**         +4 R  read hardware status word (same as +2, §3.1 Note 1)     **
**         +5 W  load pointer HIGH (command block address bits 16-23)    **
**         +7 W  load pointer LOW  (command block address bits 0-15)     **
** STATUS WORD 2 (§3.5.2.2, the format word: b1 bytes/sector, b2 double  **
**   sided, b3 double density, b9 selected unit) is delivered in memory  **
**   at CB+7, NOT at an IOX register.                                    **
**                                                                       **
** Command block, 12 words in ND memory at the pointer (DMA-fetched):    **
**   w0 command word: b0-5 function, b6-7 drive, b8-9 format,            **
**      b10 doubleSided, b11 doubleDensity                               **
**   w1 disk address (logical sector), w2 memAddr high (b23-16),         **
**   w3 memAddr low, w4 options (b15 = 1 word-count / 0 sector-count,    **
**      b7-0 = count HIGH byte -> 24-bit count),                         **
**   w5 word/sector count, w6 status1 (written back), w7 status2         **
**   (written back), w8/w9 last memory address (written back),           **
**   w10/w11 remaining words (written back)                              **
**                                                                       **
** Functions implemented (enough for boot + basic driver use):           **
**   0x00 READ DATA:  disk -> ND memory by DMA                           **
**   0x01 WRITE DATA: ND memory -> disk by DMA                           **
**   0x22 READ FORMAT: media format (disk_media_fmt) into status 2       **
**   0x38 IDENTIFY / others: no-op completion (status writeback only),   **
**        mirroring the C model's TODO stubs                             **
**                                                                       **
** Completion follows ND-11.021.01 chapter 1 ("When activating for       **
** read/write operations"): "When data transfer has terminated, the      **
** status block of 6 words is transferred to the ND-100 and placed in    **
** memory after the command block. Finally the "READY-FOR-TRANSFER"      **
** signal is set, which also gives an interrupt to the ND-100 (if        **
** interrupt is enabled)." So E_WBACK writes the six words first, with   **
** status word 1 at CB+6 already saying how the command ENDED (READY =   **
** 1, BUSY = 0, section 3.4 bits 3 and 2), and only after that block is  **
** in memory, and after the completion delay, does the register show     **
** ready for transfer (E_DELAY) - a driver that sees ready, or is woken  **
** by the interrupt, and reads FSTA1 in memory finds the finished word.  **
** (This file used to copy the nd100x C model's ReadEnd instead: a busy  **
** status block, then ready, then a second write of CB+6. That showed    **
** ready while CB+6 in memory still said busy; the manual wins over that **
** model.)                                                               **
**   BOOT MODE (control b2, used by '1560&'): the microcode mass boot    **
**        is the BPUN loader pointed at the device - per byte it writes  **
**        the control word (bit 2 = activate), polls status +2 for the   **
**        ready bit, and reads the next boot-stream WORD from +0 (the    **
**        diskette stores one stream byte per 16-bit word, low byte).    **
**        The controller serves the boot stream from its buffer,         **
**        refilling a 512-word chunk from the image whenever the         **
**        pointer crosses a chunk boundary. Reading +0 clears ready;     **
**        the next activate re-arms it. Device clear or a real           **
**        executeCommand leaves boot mode. Verified empirically: the     **
**        'DMA the block to memory 0' interpretation was WRONG (the      **
**        CPU never jumped; the microcode wants to read the stream).     **
**                                                                       **
** All memory traffic goes through the ND_DMA_MASTER client port         **
** (dma_*): the command-block fetch, the sector data both directions,    **
** and the status writeback - one word per bus allocation, exactly like  **
** the real controller.                                                  **
**                                                                       **
** Sector geometry per format (deviceFloppyDMA.c): 0 = 512, 1 = 256,     **
** 2 = 128, 3 = 1024 bytes per sector; 8 sectors per track model.        **
** Disk backend: same style as the PIO core - the backend moves one      **
** sector between the image and the internal buffer. A WRITE commits     **
** only the words loaded for the final (partial) sector, never a full    **
** sector of stale buffer.                                               **
**                                                                       **
** Robustness: DISK_TIMEOUT (default 0 = off) arms a watchdog on the     **
** backend so selecting an absent drive (adapter stays silent) completes **
** with DRIVE_NOT_READY instead of wedging. Error codes follow the       **
** octal table of ND-11.021.01 section 3.9 (oct 20 drive not ready,      **
** 40 bus error command fetch, 41 bus error status transfer, 42 bus      **
** error data transfer), not invented values. (This file used 41 for the **
** command fetch and 43 for the data transfer until 01-JAN-2027; in the  **
** manual 41 is the status transfer and 43 is "Illegal command".)        **
** A bus error in the status transfer (41) ends that transfer: the       **
** status words after the failed one are not written. The manual does    **
** not say; decided to follow the shared C card (portable/src/           **
** nd_floppy_dma.c and nd_dma.c). The command ends as every command:     **
** hard error, ready for transfer, interrupt if enabled.                 **
**                                                                       **
** Device clear (control word bit 4, ND-11.021.01 section 3.6 - the      **
** manual names the bit and says no more about it): the card says ready  **
** for transfer, not active, no error, leaves boot mode and gives up the **
** command under way. The clear wins over the engine in EVERY clock: in  **
** the clock the clear lands the engine takes no step, so it cannot ask  **
** for one more DMA cycle or sector, nor go on to its next state.        **
** Device clear and execute (bit 8) in the SAME control word: the clear  **
** is done first and then the command at the pointer is started, also    **
** when an older command was still running. The manual does not say;     **
** decided to follow the shared C card (portable/src/nd_floppy_dma.c,    **
** floppy_write()).                                                      **
** Device clear and autoload (bit 2) in the SAME control word, on a busy **
** card: the clear is done first and then the boot read is started from  **
** logical sector 0. The manual does not say; decided to follow the      **
** shared C card here too (floppy_write(), execute_autoload()).          **
**                                                                       **
** A sector that was given up (by a device clear, or by a master clear   **
** of the card) cannot be called back from the disk backend: the card    **
** has no line for that. The manual does not describe this port. The     **
** rule of the port is that the NEWEST disk_req is the one the backend   **
** answers (SD-FAT/circuit/nd_storage_floppy_adapter.v, "THE NEWEST      **
** REQUEST IS THE ONE THAT IS ANSWERED"), and the card keeps its half:   **
** it takes words for its sector buffer only while it waits for a sector **
** to read, and it takes neither a word nor a disk_done in the clock its **
** own disk_req is on the wire - the backend cannot have seen that       **
** request yet, so what is on the wire then is the old sector's.         **
**                                                                       **
** Ident code 021 (octal), interrupt level 11; interrupt on completion   **
** when enableInterrupt is set; IDENT clears pending + enable.           **
**                                                                       **
** Last reviewed: 13-JUL-2026                                            **
** Ronny Hansen                                                          **
***************************************************************************/

module ND_FLOPPY_DMA #(
    parameter [15:0] BASE_ADDR    = 16'o001560,
    parameter [15:0] IDENT_CODE   = 16'o000021,
    parameter [3:0]  INT_LEVEL    = 4'd11,
    parameter [15:0] DELAY_TICKS  = 16'd300, // nd100x IODELAY_FLOPPY
    // C2: watchdog on the disk backend. The adapter answers ONLY its own
    // drive (silence for any other unit), so selecting an absent drive
    // would wait on disk_done forever. When non-zero, a backend that does
    // not raise disk_done within this many sysclk ticks aborts the command
    // with DRIVE_NOT_READY (oct 20) instead of wedging. 0 = disabled (the
    // pre-fix behaviour); set it above the real backend's worst-case
    // per-sector latency (SD read/write) before enabling on hardware.
    parameter [15:0] DISK_TIMEOUT = 16'd0
) (
    input wire sysclk,
    input wire sys_rst_n,

    // Device bus (from ND_BUS_SLAVE) - IOX slave side
    input  wire [15:0] iox_addr,
    input  wire        iox_wr,
    input  wire [15:0] iox_wdata,
    input  wire        iox_rd,
    output reg  [15:0] iox_rdata,
    output wire        iox_sel,         // 1 = this core owns the captured IOX address
    output wire [3:0]  int_pending,
    input  wire        ident_strobe,
    input  wire [3:0]  ident_level,
    input  wire        ident_grant_in,
    output wire        ident_grant_out,
    output wire        ident_hit,
    output wire [15:0] ident_code,

    // DMA master client port (to ND_DMA_MASTER) - bus master side
    output reg         dma_req,
    output reg         dma_wr,
    output reg  [23:0] dma_addr,
    output reg  [15:0] dma_wdata,
    input  wire [15:0] dma_rdata,
    input  wire        dma_ack,
    input  wire        dma_err,
    input  wire        dma_busy,

    // Disk image backend (one sector per request, same style as the PIO)
    output reg         disk_req,
    output reg         disk_wr,        // 0 = image -> buffer, 1 = buffer -> image
    output wire [15:0] disk_lsect,     // logical sector (disk address word)
    output wire [1:0]  disk_format,
    output wire [1:0]  disk_drive,
    output wire [10:0] disk_wordcount, // words per sector
    input  wire        disk_done,
    input  wire        disk_err_in,
    // WHY the backend failed (nd_storage_status.vh), valid with disk_done
    // when disk_err_in. Mapped below onto codes from THIS controller's own
    // error enum (deviceFloppyDMA.h / nd_floppy_dma.h) - never a new one.
    input  wire [3:0]  disk_err_code,
    // Media format of the mounted image, derived from the image size by
    // the backend exactly like deviceFloppyDMA.c ExecuteFloppyGo/READ
    // FORMAT: {doubleDensity, doubleSided, bytesPerSector[1:0]}.
    // Size 315392 (8-inch) -> 4'b0000; size >= 1261568 (5.25" 1.2MB)
    // -> 4'b1111. Tie to 4'b1111 if unknown.
    input  wire [3:0]  disk_media_fmt,
    input  wire [9:0]  dbuf_addr,
    input  wire [15:0] dbuf_wdata,
    input  wire        dbuf_we,
    output reg  [15:0] dbuf_rdata
);

  // ---- registers ----
  reg        s_int_enabled;   // RSR1 b1
  reg        s_active;        // status b2
  reg        s_rft;           // status b3
  reg        s_hard_err;      // status b7
  reg [5:0]  s_err_code;      // Status Word 1 b9-14 (ND-11.021 §3.4/§3.9)

  // ==== BACKEND FAILURE -> ERROR CODE =====================================
  //
  // WHERE THESE CODES COME FROM: this controller does not report failures
  // as individual status BITS the way the SMD and Winchester cards do. It
  // reports a 6-bit NUMBER in STATUS WORD 1 bits 9-14 (ND-11.021.01 sec
  // 3.4/3.9, tabulated in docs/floppy-3112-register-spec-ND-11.021.md),
  // written back to the command block at CB+6 - never to an IOX register.
  // The legal values are exactly the enum in
  // Verilog/ND-BUS-DEVICES/portable/include/nd_floppy_dma.h, which is the
  // same table nd100x's deviceFloppyDMA.h uses:
  //
  //     0       FLOPPY_ERR_OK               transfer ok
  //     5       FLOPPY_ERR_CRC              CRC error - the media fault code
  //     oct 16  FLOPPY_ERR_WRITE_PROTECTED  write-protected diskette
  //     oct 20  FLOPPY_ERR_DRIVE_NOT_READY  drive not attached / not ready
  //     oct 40  ND-100 BUS ERROR COMMAND FETCH   (set at the CB fetch)
  //     oct 41  ND-100 BUS ERROR STATUS TRANSFER (set at the status block)
  //     oct 42  ND-100 BUS ERROR DATA TRANSFER   (set in the DMA path)
  //     oct 50  FLOPPY_ERR_NO_BOOTSTRAP     no bootstrap on the diskette
  //     oct 71  FLOPPY_ERR_RAM_ERROR        controller RAM error
  //
  // NOTHING outside that table may be produced here. This function chooses
  // AMONG those values, it never adds one, and the storage stack's reason
  // code itself never reaches the guest. That rule is stated in
  // Verilog/SD-FAT/circuit/nd_storage_status.vh: the SD-FAT stack is
  // clean-room and may carry a reason code, a reproduced ND card may not.
  //
  // WHERE THE REASON CODE COMES FROM: nd_storage_engine.v tags the failure
  // where it happens, and it travels engine -> nd_storage ->
  // nd_storage_floppy_adapter -> disk_err_code here.
  //
  // FULL MAPPING - all nine codes of nd_storage_status.vh:
  //
  //   NDS_ERR_NOCARD    oct 20  no SD card in the slot. From the guest's
  //                             side there is no diskette in the drive,
  //                             which is what DRIVE_NOT_READY reports.
  //   NDS_ERR_NOTOPEN   oct 20  FLOPPY1.IMG/FLOPPY2.IMG is not on the card
  //                             (or its mount failed): again, no diskette.
  //   NDS_ERR_TIMEOUT   oct 20  the backend never answered. This card has
  //                             no timeout code of its own, and the
  //                             existing DISK_TIMEOUT watchdog in this file
  //                             already reports oct 20 - kept identical.
  //   NDS_ERR_RANGE     oct 20  a sector past the end of the image. There
  //                             is no seek-error or address-mismatch code
  //                             in this card's table, so it falls back to
  //                             the general not-ready value rather than
  //                             borrow a code that means something else.
  //   NDS_ERR_WRPROT    oct 16  the write path is not built in.
  //   NDS_ERR_WRALIGN   oct 16  a partial/unaligned write was refused. Both
  //                             are "this diskette cannot be written",
  //                             which is exactly WRITE_PROTECTED, and it
  //                             correctly tells the driver the MEDIUM is
  //                             fine - retrying the read will work.
  //   NDS_ERR_CARDIO    5       the card answered but the data cannot be
  //   NDS_ERR_FATCHAIN  5       trusted (CMD17/CMD24 failure, CRC, card
  //                             stopped mid-block, broken/circular FAT
  //                             chain). nd_floppy_dma.h documents CRC
  //                             verbatim as "used for a media fault".
  //   NDS_ERR_NONE              never reaches this function (no error).
  //
  // The BOOT autoload path is NOT routed through here: a backend failure
  // during '1560&' must stay oct 50 NO_BOOTSTRAP + hard error + leave boot
  // mode, matching both authorities (nd_floppy_dma.c boot_fail() and
  // nd100x deviceFloppyDMA.c ExecuteAutoload). See E_DISK_RD below.
  //
  // WHY THIS EXISTS: before it, every backend failure reported the single
  // value oct 20, so a diagnostic could not tell a missing diskette from a
  // broken one, nor a refused write from a dead drive.
  // ========================================================================
  function [5:0] flp_err_code;
    input [3:0] code;
    begin
      case (code)
        // oct 20 DRIVE_NOT_READY - no medium, or no answer at all
        `NDS_ERR_NOCARD,
        `NDS_ERR_NOTOPEN,
        `NDS_ERR_TIMEOUT,
        `NDS_ERR_RANGE:   flp_err_code = 6'o20;
        // oct 16 WRITE_PROTECTED - the transfer was refused, medium is fine
        `NDS_ERR_WRPROT,
        `NDS_ERR_WRALIGN: flp_err_code = 6'o16;
        // 5 CRC - this card's media-fault code (CARDIO, FATCHAIN)
        default:          flp_err_code = 6'd5;
      endcase
    end
  endfunction
  reg [7:0]  s_ptr_hi;        // command block address b23-16
  reg [15:0] s_ptr_lo;        // command block address b15-0
  reg        s_test_mode;

  // ND-11.021 defines TWO distinct status words - see
  // docs/floppy-3112-register-spec-ND-11.021.md:
  //
  // (a) HARDWARE STATUS WORD (§3.7): returned by IOX +2 AND IOX +4 (§3.1
  //     Note 1 - "reading either status gives the same result"). bit 15 =
  //     Dual density controller (the always-1 bit SINTRAN uses to detect the
  //     3112 DMA controller); bit 4 = OR of errors; bit 7 = hard error.
  //     It carries NO numeric error code.
  wire s_or_err = (s_err_code != 6'd0) | s_hard_err;
  wire [15:0] s_hwstat = {1'b1,          // b15 dual density controller
                          1'b1,          // b14 streamer interface (present on a 3106/3112)
                          6'b0,          // b13-8 (b11 reserved)
                          s_hard_err,    // b7  hard error - DMA transfer
                          1'b0,          // b6  streamer active
                          1'b0,          // b5  not used
                          s_or_err,      // b4  OR of errors
                          s_rft,         // b3  device ready for transfer
                          s_active,      // b2  device active
                          s_int_enabled, // b1  RFT / interrupt enabled
                          1'b0};         // b0  not used
  //
  // (b) STATUS WORD 1 (§3.4): written back into the command block at CB+6.
  //     bit 8 not used, bits 9-14 = error code from controller, bit 15 not
  //     used. This is the ONLY place the numeric error code appears.
  wire [15:0] s_sw1 = {1'b0,             // b15 not used
                       s_err_code,       // b14-9 error code from controller
                       1'b0,             // b8  not used
                       s_hard_err,       // b7  hard error
                       1'b0,             // b6  retry on controller
                       1'b0,             // b5  deleted record
                       s_or_err,         // b4  OR of errors
                       s_rft,            // b3  device ready for transfer
                       s_active,         // b2  device active
                       s_int_enabled,    // b1  RFT / interrupt enabled
                       1'b0};            // b0  not used
  //
  // (c) STATUS WORD 1 AS IT IS WRITTEN TO MEMORY at the end of a command.
  //     ND-11.021.01 chapter 1: the status block goes to ND-100 memory
  //     first, "Finally the READY-FOR-TRANSFER signal is set". The card's
  //     own program sets ready for transfer as its last step (register
  //     NFINI, 57 hex, "RFT is always set when writing to this register"),
  //     so while the block is being written the register bits s_rft /
  //     s_active still say "active, not ready". The word in memory is read
  //     by the ND-100 only AFTER the command has ended, and says how it
  //     ended: bit 3 "device ready for transfer" = 1, bit 2 "device active"
  //     = 0 (section 3.4). So those two bits are NOT taken from the
  //     register here; every other bit is the same as s_sw1. The shared C
  //     card does the same (portable/src/nd_floppy_dma.c status_word1()).
  wire [15:0] s_sw1_end = {s_sw1[15:4],
                           1'b1,         // b3  device ready for transfer
                           1'b0,         // b2  device active
                           s_sw1[1:0]};

  // command block fields (fetched by DMA)
  reg [15:0] s_cb[0:5];       // w0-w5 (w6-w11 are write-back only)
  wire [5:0] s_func     = s_cb[0][5:0];
  wire [1:0] s_cb_drive = s_cb[0][7:6];
  wire [1:0] s_cb_fmt   = s_cb[0][9:8];
  wire [15:0] s_disk_addr = s_cb[1];
  wire [23:0] s_mem_addr0 = {s_cb[2][7:0], s_cb[3]};
  wire [15:0] s_count     = s_cb[5];

  // STATUS 2 (format word): a real latched register, NOT an echo of the
  // command-word format bits. Loaded at command decode with the selected
  // unit in bits 8-9 (deviceFloppyDMA.c line 371); READ FORMAT (0x22)
  // additionally loads the media format bits 0-3 from disk_media_fmt
  // (deviceFloppyDMA.c lines 528-540).
  reg [15:0] s_status2;

  // geometry: bytes per sector by format -> words per sector
  wire [10:0] s_words_per_sector = (s_cb_fmt == 2'd0) ? 11'd256 :
                                   (s_cb_fmt == 2'd1) ? 11'd128 :
                                   (s_cb_fmt == 2'd2) ? 11'd64  : 11'd512;

  // C1: command block word 4 (OPWCH) - transfer length control.
  //   b15 = 1 -> word count, 0 -> sector count (deviceFloppyDMA.c:298-300).
  //   b7-0  = count HIGH byte -> the count is 24-bit (line 301).
  // Total words to move: the 24-bit count directly in word-count mode, or
  // count * words-per-sector in sector-count mode (line 346-348). SINTRAN's
  // BFDIS driver issues sector-count transfers, so this path must exist.
  wire        s_is_wc = s_cb[4][15];
  wire [23:0] s_wc24  = {s_cb[4][7:0], s_cb[5]};
  wire [31:0] s_wtr   = s_is_wc ? {8'd0, s_wc24}
                                : ({8'd0, s_wc24} * {21'd0, s_words_per_sector});

  // ---- internal sector buffer (single synchronous-read BSRAM block) ----
  // Async-read arrays do NOT map to Gowin BSRAM (BSRAM-BUDGET.md Part 2), so
  // the buffer is a simple dual-port RAM: one muxed write port, one registered
  // read port (address muxed by engine state - see the RAM port block below
  // the register declarations). Writes were already synchronous; dbuf_rdata is
  // driven from the registered read there.
  reg [15:0] s_buffer[0:1023];

  // ---- address decode ----
  wire s_addressed = (iox_addr[15:3] == BASE_ADDR[15:3]);
  assign iox_sel = s_addressed;   // slave gates its BDRY response on this
  wire [2:0] s_reg = iox_addr[2:0];
  wire s_wr_here = iox_wr && s_addressed;

  // DEVICE CLEAR: a control word (IOX +3) with bit 4 set lands in this clock.
  // ND-11.021.01 section 3.6, hardware control word: "4 Device Clear" - that
  // line is all the manual says about it. What the clear does to the
  // registers is in the control word write below. This wire is also what
  // stops the engine for the clock of the clear, see "---- engine ----".
  wire s_dev_clear = s_wr_here && (s_reg == 3'd3) && iox_wdata[4];

  // ---- interrupt / ident (standard pattern) ----
  wire s_pending = s_int_enabled && s_rft;
  assign int_pending = {(INT_LEVEL == 4'd13) && s_pending,
                        (INT_LEVEL == 4'd12) && s_pending,
                        (INT_LEVEL == 4'd11) && s_pending,
                        (INT_LEVEL == 4'd10) && s_pending};
  wire s_ident_answer = ident_strobe && ident_grant_in &&
                        (ident_level == INT_LEVEL) && s_pending;
  assign ident_hit       = s_ident_answer;
  assign ident_code      = s_ident_answer ? IDENT_CODE : 16'd0;
  assign ident_grant_out = ident_grant_in && !s_ident_answer;

  // ---- IOX read mux ----
  always @(*) begin
    iox_rdata = 16'd0;
    if (iox_rd && s_addressed) begin
      case (s_reg)
        // +0 outside boot mode: the C model returns the constant 0x0001
        3'd0: iox_rdata = s_boot_active ? s_buf_dout : 16'd1;
        // §3.1 Note 1 + §3.7: +2 and +4 both return the hardware status word
        3'd2: iox_rdata = s_hwstat;
        3'd4: iox_rdata = s_hwstat;
        default: iox_rdata = 16'd0;
      endcase
    end
  end

  // ---- command engine ----
  localparam E_IDLE     = 4'd0;
  localparam E_CB_FETCH = 4'd1;   // DMA-read command block words 0-5
  localparam E_DISK_RD  = 4'd2;   // backend: image sector -> buffer
  localparam E_MEM_WR   = 4'd3;   // DMA-write buffer -> ND memory
  localparam E_MEM_RD   = 4'd4;   // DMA-read ND memory -> buffer
  localparam E_DISK_WR  = 4'd5;   // backend: buffer -> image sector
  localparam E_WBACK    = 4'd6;   // DMA-write status words 6-11
  localparam E_DELAY    = 4'd7;   // completion delay -> interrupt
  // (State 4'd8 used to be E_FINAL: a second write of CB+6 with the
  // completed status (READY=1, BUSY=0) AFTER ready, copied from the nd100x
  // C model's ReadEnd. It is gone: E_WBACK now writes the completed status
  // word before the card shows ready, ND-11.021.01 chapter 1.)

  reg [3:0]  s_eng;
  reg [2:0]  s_cb_idx;      // command-block word index during fetch
  reg [31:0] s_words_left;  // total transfer words remaining (C1: 24-bit
                            // count x words/sector can exceed 16 bits)
  reg [15:0] s_disk_to;     // C2: backend watchdog countdown
  reg [10:0] s_sec_idx;     // word index within the current sector
  reg [15:0] s_lsect;       // current logical sector
  reg [23:0] s_mem_ptr;     // current ND memory address
  reg [2:0]  s_wb_idx;      // writeback word index (0-5 -> w6-w11)
  reg [15:0] s_delay_cnt;
  reg        s_dma_wait;    // a dma_req is outstanding
  reg        s_autoload;    // a boot-chunk fetch is in flight
  reg        s_boot_active; // boot byte-server engaged
  reg [9:0]  s_bootptr;     // word index into the current boot chunk

  assign disk_lsect     = s_lsect;
  assign disk_format    = s_cb_fmt;
  assign disk_drive     = s_cb_drive;
  // C3: a WRITE commits exactly the words loaded for this sector (s_chunk_q),
  // NOT a full sector - otherwise a partial-sector tail leaks stale buffer
  // (previous sector or reset garbage) onto the disk. A READ fills the full
  // sector into the buffer (harmless; only s_chunk_q words reach memory).
  assign disk_wordcount = disk_wr ? s_chunk_q : s_words_per_sector;

  // words in the CURRENT sector transfer - latched at sector start
  // (computing it from the live word counter would shrink it mid-sector)
  reg [10:0] s_chunk_q;

  // one-clock req pulse toward the DMA master; response by dma_ack
  task automatic dma_issue(input wr, input [23:0] a, input [15:0] d);
    begin
      dma_req    <= 1'b1;
      dma_wr     <= wr;
      dma_addr   <= a;
      dma_wdata  <= d;
      s_dma_wait <= 1'b1;
    end
  endtask

  // ---- sector-buffer RAM ports (synchronous, BSRAM-inferable) -------------
  // WRITE port: backend fill (dbuf_we) or the E_MEM_RD DMA commit, muxed - the
  // two are mutually exclusive engine phases. READ port: one registered read
  // whose address follows the active consumer - E_MEM_WR walks the sector for
  // the DMA-out, E_DISK_WR serves the backend readout (dbuf_addr), otherwise
  // the boot-stream pointer. s_buf_valid marks s_buf_dout as current for the
  // address requested THIS cycle (s_buf_dout holds s_buffer[s_buf_raddr_q]);
  // consumers that need the freshest word gate on it, adding the one cycle of
  // read latency. The floppy adapter's F_PULL present/settle/sample walk
  // already tolerates the registered readout (nd_storage_floppy_adapter.v).
  wire        s_memrd_commit = (s_eng == E_MEM_RD) && s_dma_wait &&
                               dma_ack && !dma_err;
  // THE BACKEND'S WORDS ARE TAKEN ONLY FOR THE SECTOR THE CARD WAITS FOR.
  // A sector that was given up (device clear, master clear) is still
  // delivered by the backend until it sees the card's next disk_req; the
  // card has no line to stop it. Those words must not land in the buffer:
  // the next command may be collecting the words of a WRITE there (E_MEM_RD,
  // where dbuf_we used to win over the word from ND memory), and they must
  // not be left in it for a read either. So a word is taken only
  //   - in E_DISK_RD, the one state that waits for a sector to read, and
  //   - not in the clock the card's own disk_req is on the wire: the backend
  //     sees that pulse at the end of this clock, so a dbuf_we that is on
  //     the wire now was decided before it and is the old sector's.
  // The manual (ND-11.021.01) does not describe this port; the rule is the
  // port's own, see nd_storage_floppy_adapter.v.
  wire        s_fill      = dbuf_we && (s_eng == E_DISK_RD) && !disk_req;
  wire        s_buf_we    = s_fill | s_memrd_commit;
  wire [ 9:0] s_buf_waddr = s_fill ? dbuf_addr : s_sec_idx[9:0];
  wire [15:0] s_buf_wdata = s_fill ? dbuf_wdata : dma_rdata;
  // THE ANSWER TO A SECTOR: disk_done, but not in the clock the card's own
  // disk_req is on the wire (the first clock of E_DISK_RD / E_DISK_WR). Same
  // reason as for s_fill: the backend has not seen the request yet, so a
  // disk_done on the wire in that clock is the answer to a sector that was
  // given up. From the next clock on the backend has seen the new request
  // and answers nothing but that one.
  wire        s_disk_answer = disk_done && !disk_req;
  wire [ 9:0] s_buf_raddr = (s_eng == E_MEM_WR)  ? s_sec_idx[9:0] :
                            (s_eng == E_DISK_WR) ? dbuf_addr      :
                                                   s_bootptr;
  reg  [15:0] s_buf_dout;
  reg  [ 9:0] s_buf_raddr_q;
  wire        s_buf_valid = (s_buf_raddr_q == s_buf_raddr);

  always @(posedge sysclk) begin
    if (s_buf_we) s_buffer[s_buf_waddr] <= s_buf_wdata;
    s_buf_dout    <= s_buffer[s_buf_raddr];
    s_buf_raddr_q <= s_buf_raddr;
  end

  always @(*) dbuf_rdata = s_buf_dout;

  always @(posedge sysclk or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
      s_int_enabled <= 1'b0;
      s_active      <= 1'b0;
      s_rft         <= 1'b1;
      s_hard_err    <= 1'b0;
      s_err_code    <= 6'd0;
      s_ptr_hi      <= 8'd0;
      s_ptr_lo      <= 16'd0;
      s_test_mode   <= 1'b0;
      s_eng         <= E_IDLE;
      s_cb_idx      <= 3'd0;
      s_words_left  <= 32'd0;
      s_disk_to     <= 16'd0;
      s_sec_idx     <= 11'd0;
      s_lsect       <= 16'd0;
      s_mem_ptr     <= 24'd0;
      s_wb_idx      <= 3'd0;
      s_delay_cnt   <= 16'd0;
      s_chunk_q     <= 11'd0;
      s_dma_wait    <= 1'b0;
      s_autoload    <= 1'b0;
      s_boot_active <= 1'b0;
      s_bootptr     <= 10'd0;
      s_status2     <= 16'd0;
      dma_req       <= 1'b0;
      dma_wr        <= 1'b0;
      dma_addr      <= 24'd0;
      dma_wdata     <= 16'd0;
      disk_req      <= 1'b0;
      disk_wr       <= 1'b0;
    end else begin
      dma_req  <= 1'b0;
      disk_req <= 1'b0;

      // backend fill (dbuf_we) into the sector buffer is handled by the
      // synchronous RAM write port above (s_buf_we mux)

      // boot stream readout: +0 read consumes the word, clears ready
      if (s_boot_active && iox_rd && s_addressed && (s_reg == 3'd0)) begin
        s_bootptr <= s_bootptr + 10'd1;
        s_rft     <= 1'b0;
      end

      // ---- IOX register writes ----
      if (s_wr_here) begin
        case (s_reg)
          3'd3: begin  // control word
            s_int_enabled <= iox_wdata[1];
            s_test_mode   <= iox_wdata[3];
            if (iox_wdata[4]) begin  // device clear (= s_dev_clear)
              // The command under way is given up: s_eng goes to idle and
              // the wait for a DMA answer is dropped. The engine below takes
              // no step in this clock (s_dev_clear), so nothing it would
              // have assigned can win over these lines.
              s_rft         <= 1'b1;
              s_active      <= 1'b0;
              s_hard_err    <= 1'b0;
              s_err_code    <= 6'd0;
              s_boot_active <= 1'b0;
              s_eng         <= E_IDLE;
              s_dma_wait    <= 1'b0;
            end
            // autoload has PRIORITY over execute when both bits are set
            // (C model if/else order in FloppyDMA_Write)
            if (iox_wdata[2] && (s_eng == E_IDLE || iox_wdata[4])) begin
              // DEVICE CLEAR AND AUTOLOAD IN ONE CONTROL WORD, ON A BUSY CARD:
              // the clear above gives up what is running, and then THIS word's
              // autoload enters boot mode and asks for logical sector 0 of
              // unit 0. ND-11.021.01 section 3.6 names the bits ("4 Device
              // Clear", and the autoload bit 2) and does not say what both
              // together do. Decided to follow the shared C card (portable/
              // src/nd_floppy_dma.c, floppy_write(), REG_LOAD_CONTROL): it
              // does the clear first (boot_exit() leaves boot mode, a command
              // under way is given up), then execute_autoload() starts the
              // boot from the beginning. (Here the autoload used to be dropped
              // when the card was busy: the word cleared and started nothing.)
              // The lines of this branch are below the clear's, so they win:
              // active and not ready until the boot sector has come, and so
              // no ready and no interrupt in between. The engine takes no step
              // in this clock (s_dev_clear), so s_eng is E_DISK_RD next.
              // What was running can itself be an autoload sector read: then
              // s_boot_active is still 1 in this clock, and "s_eng != E_IDLE"
              // below makes the word start from sector 0 all the same. (The
              // engine is busy in this branch only when the word has the clear
              // bit.) The C card does that with its flag boot_stale: what the
              // old read brings is thrown away. Here the rule of the disk port
              // does it - the newest disk_req is the one that is answered, and
              // no word of an older sector is taken (s_fill, s_disk_answer) -
              // so an old sector is never served as boot data.
              // An autoload WITHOUT the clear bit on a busy card starts
              // nothing, as before.
              // On an IDLE card nothing is different: out of boot mode this
              // word starts the boot read; in boot mode, with a boot word
              // ready, it leaves boot mode and starts nothing. (The shared C
              // card starts the boot again there too; that is not decided for
              // this card.)
              // BOOT MODE activate: arm the next boot-stream word
              if (!s_boot_active || s_eng != E_IDLE) begin
                // first activate: fetch chunk 0 into the buffer
                s_boot_active <= 1'b1;
                s_bootptr     <= 10'd0;
                s_active      <= 1'b1;
                s_rft         <= 1'b0;
                s_hard_err    <= 1'b0;
                s_err_code    <= 6'd0;
                s_autoload    <= 1'b1;
                s_cb[0]       <= 16'h0300;  // format 3 (1024 B/sector)
                s_lsect       <= 16'd0;
                s_chunk_q     <= 11'd512;
                disk_req      <= 1'b1;
                disk_wr       <= 1'b0;
                s_disk_to     <= DISK_TIMEOUT;
                s_eng         <= E_DISK_RD;
              end else if (s_bootptr == 10'd512) begin
                // chunk exhausted: fetch the next one (re-assert the
                // boot geometry - a normal command may have changed
                // the format field in between)
                s_bootptr  <= 10'd0;
                s_active   <= 1'b1;
                s_rft      <= 1'b0;
                s_autoload <= 1'b1;
                s_cb[0]    <= 16'h0300;
                s_lsect    <= s_lsect + 16'd1;
                s_chunk_q  <= 11'd512;
                disk_req   <= 1'b1;
                disk_wr    <= 1'b0;
                s_disk_to  <= DISK_TIMEOUT;
                s_eng      <= E_DISK_RD;
              end else begin
                s_rft <= 1'b1;  // next word already buffered
              end
            end else if (iox_wdata[8] &&
                         (s_eng == E_IDLE || iox_wdata[4])) begin  // execute
              // DEVICE CLEAR AND EXECUTE IN ONE CONTROL WORD, ON A BUSY CARD:
              // the clear above gives the running command up, and then THIS
              // word's execute starts the command at the pointer. ND-11.021.01
              // section 3.6 names the bits ("4 Device Clear", "8 Execute
              // command") and does not say what both together do. Decided to
              // follow the shared C card (portable/src/nd_floppy_dma.c,
              // floppy_write(), REG_LOAD_CONTROL): it does the clear first,
              // then acts on the execute bit as in any control word, and
              // command_begins() lets the new command through because the old
              // one has been given up. (Here the execute used to be dropped
              // when the card was busy: the word cleared and started nothing.)
              // On an idle card nothing is different: the word starts the
              // command, as it did.
              // The clear's lines are above these, so for ready for transfer
              // and active these win: not ready, active - no ready, and so no
              // interrupt, between the two commands. The engine takes no step
              // in this clock (s_dev_clear), so s_eng is E_CB_FETCH next.
              // What is still under way for the old command: a DMA cycle runs
              // to its end in ND_DMA_MASTER and E_CB_FETCH waits for that
              // (dma_busy) before it asks for its first word, as the C card
              // waits for the old request to come back; a sector is handled
              // by the rule of the disk port (s_fill, s_disk_answer).
              // Autoload has priority over execute when both bits are set: a
              // word with autoload, clear and execute is taken by the if above,
              // on a busy card too, and starts the boot read, not the command.
              s_boot_active <= 1'b0;
              s_active   <= 1'b1;
              s_rft      <= 1'b0;
              s_hard_err <= 1'b0;
              s_err_code <= 6'd0;
              s_autoload <= 1'b0;
              s_cb_idx   <= 3'd0;
              s_eng      <= E_CB_FETCH;
            end
          end
          3'd5: s_ptr_hi <= iox_wdata[7:0];
          3'd7: s_ptr_lo <= iox_wdata;
          default: ;
        endcase
      end

      // ---- engine ----
      // The engine takes NO step in the clock a device clear lands.
      // Why: the control word write above and this case are in the same
      // clocked block, and the assignment written last wins. Without the
      // guard the clear set s_eng to idle and s_dma_wait to 0, and a state
      // that took a step in that same clock won over it: it asked for one
      // more DMA cycle or one more sector (dma_req, disk_req), or went on to
      // its next state, and the command that was to be given up carried on -
      // more words to ND memory, or an engine left waiting for a DMA answer
      // it had just been told to forget. Seen in sim/nd_floppy_dma_tb.v,
      // check 5h: a clear at every clock distance from the start of a command.
      // With the guard the clear's own assignments are the only ones in that
      // clock (and those of an autoload or execute bit in the same control
      // word, which start from an idle card as before).
      // What a clear cannot take back: a DMA cycle already asked for runs to
      // its end in ND_DMA_MASTER (at most one more word on the bus), and a
      // sector already asked for is finished by the backend; their answers
      // arrive at an idle engine, which does nothing with them.
      // And when the next command is already under way by then: the DMA
      // master is busy until its cycle has ended, and every state asks for a
      // new cycle only when it is not busy, so that answer is never taken for
      // a new word; the backend answers only the newest disk_req, and the
      // words and the disk_done of the old sector are not taken (s_fill,
      // s_disk_answer above).
      if (!s_dev_clear)
      case (s_eng)
        E_IDLE: ;

        // fetch command block words 0-5 by DMA
        E_CB_FETCH: begin
          if (!s_dma_wait && !dma_busy && s_cb_idx < 3'd6) begin
            dma_issue(1'b0, {s_ptr_hi, s_ptr_lo} + {21'd0, s_cb_idx}, 16'd0);
          end else if (s_dma_wait && dma_ack) begin
            s_dma_wait <= 1'b0;
            if (dma_err) begin
              // ND-100 BUS ERROR COMMAND FETCH = oct 40. ND-11.021.01 section
              // 3.9: "40 ND-100 Bus error command fetch", and 3.10: "If the
              // BERROR signal is true during a fetch of the command block from
              // the ND-100, the error code ND-100 Bus Error Command Fetch is
              // given." (This line had oct 41, which is the STATUS transfer.)
              // a genuine memory-contact failure -> also flag hard error b7
              s_hard_err <= 1'b1;
              s_err_code <= 6'o40;
              s_eng      <= E_WBACK;
              s_wb_idx   <= 3'd0;
              // The status block then says last memory address 0 and remaining
              // words 0: no command was read, so the two counters still hold
              // the numbers of the command BEFORE this one, and those used to
              // be written. ND-11.021.01 does not say what the block carries
              // after this error; decided to follow the shared C card
              // (portable/src/nd_floppy_dma.c, floppy_dma_complete(),
              // FLOPPY_PHASE_FETCH_CB: last_addr and remaining are set to 0).
              s_mem_ptr    <= 24'd0;
              s_words_left <= 32'd0;
            end else begin
              s_cb[s_cb_idx[2:0]] <= dma_rdata;
              s_cb_idx <= s_cb_idx + 3'd1;  // idx 6 = decode cycle below
            end
          end
          // decode once the last word has landed (registered s_cb ready
          // the cycle after the final ack)
          if (s_cb_idx == 3'd6) begin
            s_lsect      <= s_disk_addr;
            s_mem_ptr    <= s_mem_addr0;
            s_words_left <= s_wtr;   // C1: word- or sector-count transfer
            // status 2: selected unit in bits 8-9 (C model command setup);
            // READ FORMAT loads the media format bits on top - the 8-inch
            // format (all-zero descriptor) is a plain assignment in the C
            // model, so the unit bits are cleared for that case too
            if (s_func == 6'h22)
              s_status2 <= (disk_media_fmt == 4'b0000) ? 16'd0 :
                           ({6'd0, s_cb_drive, 8'd0} | {12'd0, disk_media_fmt});
            else
              s_status2 <= {6'd0, s_cb_drive, 8'd0};
            s_chunk_q    <= (s_wtr > {21'd0, s_words_per_sector}) ?
                            s_words_per_sector : s_wtr[10:0];
            s_sec_idx    <= 11'd0;
            if (s_func == 6'h00 && s_wtr != 32'd0) begin
              disk_req  <= 1'b1;
              disk_wr   <= 1'b0;
              s_disk_to <= DISK_TIMEOUT;
              s_eng     <= E_DISK_RD;
            end else if (s_func == 6'h01 && s_wtr != 32'd0) begin
              s_eng <= E_MEM_RD;
            end else begin
              // IDENTIFY and the other functions: complete with clean
              // status (the C model's stubs do the same)
              s_eng    <= E_WBACK;
              s_wb_idx <= 3'd0;
            end
          end
        end

        // wait for the backend to fill the buffer with one sector
        E_DISK_RD: begin
          if (s_disk_answer) begin
            if (disk_err_in) begin
              if (s_autoload) begin
                // BOOT autoload backend failure = boot_fail(). Match BOTH
                // authorities: the portable core nd_floppy_dma.c boot_fail()
                // (lines 603-617) and nd100x deviceFloppyDMA.c ExecuteAutoload
                // set NO_BOOTSTRAP (oct 50, deviceFloppyDMA.h
                // FLOPPY_ERR_NO_BOOTSTRAP) + hard error, and LEAVE boot mode
                // (boot_active := false). Releasing RFT in E_DELAY frees the
                // microcode's forever-poll on +2 instead of hanging silently;
                // clearing s_boot_active makes a later +0 read return the idle
                // constant 1 again (not stale buffer) and lets a fresh activate
                // re-enter boot cleanly. A normal (non-boot) read keeps oct 20.
                s_err_code    <= 6'o50;
                s_hard_err    <= 1'b1;
                s_boot_active <= 1'b0;
                s_autoload    <= 1'b0;
                s_delay_cnt   <= DELAY_TICKS;
                s_eng         <= E_DELAY;
              end else begin
                // backend not-ready / read failure. deviceFloppyDMA.c sets
                // only the code and always DRIVE_NOT_READY; here the reason
                // picks it, and a missing medium still lands on oct 20.
                s_err_code <= flp_err_code(disk_err_code);
                s_eng      <= E_WBACK;
                s_wb_idx   <= 3'd0;
              end
            end else if (s_autoload) begin
              // boot chunk buffered: serve it via +0 reads
              s_autoload <= 1'b0;
              s_active   <= 1'b0;
              s_rft      <= 1'b1;
              s_eng      <= E_IDLE;
            end else begin
              s_sec_idx <= 11'd0;
              s_eng     <= E_MEM_WR;
            end
          end else if (DISK_TIMEOUT != 16'd0) begin
            // C2 watchdog: backend never answered -> no wedge
            if (s_disk_to == 16'd1) begin
              if (s_autoload) begin
                // BOOT autoload timed out = boot_fail() (same authorities as
                // the disk_err_in branch above): NO_BOOTSTRAP (oct 50) + hard
                // error, leave boot mode, RFT released in E_DELAY. A normal
                // read keeps DRIVE_NOT_READY (oct 20).
                s_err_code    <= 6'o50;
                s_hard_err    <= 1'b1;
                s_boot_active <= 1'b0;
                s_autoload    <= 1'b0;
                s_delay_cnt   <= DELAY_TICKS;
                s_eng         <= E_DELAY;
              end else begin
                s_err_code <= 6'o20;  // DRIVE_NOT_READY, no wedge
                s_eng      <= E_WBACK;
                s_wb_idx   <= 3'd0;
              end
            end else if (s_disk_to != 16'd0) begin
              s_disk_to <= s_disk_to - 16'd1;
            end
          end
        end

        // DMA-write the buffered sector words to ND memory
        E_MEM_WR: begin
          if (!s_dma_wait && !dma_busy && s_buf_valid) begin
            // s_buf_dout is the registered read of s_buffer[s_sec_idx]
            dma_issue(1'b1, s_mem_ptr, s_buf_dout);
          end else if (s_dma_wait && dma_ack) begin
            s_dma_wait <= 1'b0;
            if (dma_err) begin
              // ND-100 BUS ERROR DATA TRANSFER = oct 42. ND-11.021.01 section
              // 3.9: "42 ND-100 Bus error data transfer". (This line had oct
              // 43, which the same table gives to "Illegal command".)
              s_hard_err <= 1'b1;
              s_err_code <= 6'o42;
              s_eng      <= E_WBACK;
              s_wb_idx   <= 3'd0;
            end else begin
            s_mem_ptr    <= s_mem_ptr + 24'd1;
            s_words_left <= s_words_left - 32'd1;
            if (s_sec_idx + 11'd1 >= s_chunk_q || s_words_left == 32'd1) begin
              if (s_words_left == 32'd1) begin
                if (s_autoload) begin
                  s_delay_cnt <= DELAY_TICKS;
                  s_eng       <= E_DELAY;
                end else begin
                  s_eng    <= E_WBACK;
                  s_wb_idx <= 3'd0;
                end
              end else begin
                s_lsect   <= s_lsect + 16'd1;
                s_chunk_q <= ((s_words_left - 32'd1) > {21'd0, s_words_per_sector}) ?
                             s_words_per_sector : s_words_left[10:0] - 11'd1;
                disk_req  <= 1'b1;
                disk_wr   <= 1'b0;
                s_disk_to <= DISK_TIMEOUT;
                s_eng     <= E_DISK_RD;
              end
            end else begin
              s_sec_idx <= s_sec_idx + 11'd1;
            end
            end
          end
        end

        // DMA-read ND memory words into the buffer (write function)
        E_MEM_RD: begin
          if (!s_dma_wait && !dma_busy) begin
            dma_issue(1'b0, s_mem_ptr, 16'd0);
          end else if (s_dma_wait && dma_ack) begin
            s_dma_wait <= 1'b0;
            if (dma_err) begin
              // ND-100 BUS ERROR DATA TRANSFER = oct 42. ND-11.021.01 section
              // 3.9: "42 ND-100 Bus error data transfer". (This line had oct
              // 43, which the same table gives to "Illegal command".)
              s_hard_err <= 1'b1;
              s_err_code <= 6'o42;
              s_eng      <= E_WBACK;
              s_wb_idx   <= 3'd0;
            end else begin
            // dma_rdata -> s_buffer[s_sec_idx] is committed by the synchronous
            // RAM write port above (s_memrd_commit qualifier)
            s_mem_ptr    <= s_mem_ptr + 24'd1;
            s_words_left <= s_words_left - 32'd1;
            if (s_sec_idx + 11'd1 >= s_chunk_q || s_words_left == 32'd1) begin
              disk_req  <= 1'b1;
              disk_wr   <= 1'b1;
              s_disk_to <= DISK_TIMEOUT;
              s_eng     <= E_DISK_WR;
            end else begin
              s_sec_idx <= s_sec_idx + 11'd1;
            end
            end
          end
        end

        // wait for the backend to write the buffer to the image
        E_DISK_WR: begin
          if (s_disk_answer) begin
            if (disk_err_in) begin
              // write failure: code only, like C, but the reason chooses it
              // (a refused unaligned write is WRITE_PROTECTED, not a dead drive)
              s_err_code <= flp_err_code(disk_err_code);
              s_eng      <= E_WBACK;
              s_wb_idx   <= 3'd0;
            end else if (s_words_left == 32'd0) begin
              s_eng    <= E_WBACK;
              s_wb_idx <= 3'd0;
            end else begin
              s_lsect   <= s_lsect + 16'd1;
              s_sec_idx <= 11'd0;
              s_chunk_q <= (s_words_left > {21'd0, s_words_per_sector}) ?
                           s_words_per_sector : s_words_left[10:0];
              s_eng     <= E_MEM_RD;
            end
          end else if (DISK_TIMEOUT != 16'd0) begin
            // C2 watchdog on the write backend
            if (s_disk_to == 16'd1) begin
              s_err_code <= 6'o20;
              s_eng      <= E_WBACK;
              s_wb_idx   <= 3'd0;
            end else if (s_disk_to != 16'd0) begin
              s_disk_to <= s_disk_to - 16'd1;
            end
          end
        end

        // DMA-write status words w6-w11 back into the command block.
        // ND-11.021.01 chapter 1: this block is in ND-100 memory BEFORE the
        // card shows ready for transfer. s_active stays 1 and s_rft stays 0
        // through this whole state; w6 is s_sw1_end, the status word 1 that
        // says how the command ended (ready, not active - see (c) above).
        E_WBACK: begin
          if (!s_dma_wait && !dma_busy) begin
            case (s_wb_idx)
              3'd0: dma_issue(1'b1, {s_ptr_hi, s_ptr_lo} + 24'd6, s_sw1_end);
              3'd1: dma_issue(1'b1, {s_ptr_hi, s_ptr_lo} + 24'd7, s_status2);
              3'd2: dma_issue(1'b1, {s_ptr_hi, s_ptr_lo} + 24'd8,
                              {8'd0, s_mem_ptr[23:16]});
              3'd3: dma_issue(1'b1, {s_ptr_hi, s_ptr_lo} + 24'd9,
                              s_mem_ptr[15:0]);
              3'd4: dma_issue(1'b1, {s_ptr_hi, s_ptr_lo} + 24'd10, 16'd0);
              default: dma_issue(1'b1, {s_ptr_hi, s_ptr_lo} + 24'd11,
                                 s_words_left[15:0]);
            endcase
          end else if (s_dma_wait && dma_ack) begin
            s_dma_wait <= 1'b0;
            if (dma_err) begin
              // ND-100 BUS ERROR STATUS TRANSFER = oct 41. ND-11.021.01
              // section 3.9: "41 ND-100 Bus error status transfer", and 3.10:
              // "During DMA transfers between the controller and the ND-100
              // memory, the ND-100 bus signal BERROR is watched. If the BERROR
              // signal is true during a transfer of the status to the ND-100,
              // the error code Bus Error Status Transfer is given."
              // (This state used to ignore dma_err: the command ended as if
              // the status block had been written.)
              // Where the ND-100 can see it: the block it would be read from
              // is the block that could not be written, so what is left is
              // the hardware status word (section 3.7) - bit 4 "OR of Errors"
              // follows from the error code (s_or_err), and bit 7 "Hard Error
              // - DMA Transfer" is set here like for the two other bus errors
              // of this card (40 and 42). The shared C card sets the same two
              // (nd_floppy_dma.c, FLOPPY_PHASE_WRITEBACK).
              // THE TRANSFER STOPS HERE: the status words after the failed
              // one are not written. The manual does not say; decided to
              // follow the shared C card. There the six status words are ONE
              // DMA request (nd_floppy_dma.c begin_writeback()), and the DMA
              // engine ends a request at its first bus error (nd_dma.c
              // take_word(): "Bus error/timeout ends the whole request
              // immediately"). The C card then does what every command end
              // does (floppy_dma_complete(), case FLOPPY_PHASE_WRITEBACK):
              // hard error, error code 41, not active, ready for transfer,
              // and the interrupt from "interrupt enabled AND ready". Here
              // that end is E_DELAY, as for every other command: the
              // completion delay, then ready and the interrupt condition.
              // (This state used to try all six words, whatever came back.)
              // NOT in the manual either, and as it was: status word 1, if it
              // went out before the failed word, does not carry this code.
              s_hard_err  <= 1'b1;
              s_err_code  <= 6'o41;
              s_delay_cnt <= DELAY_TICKS;
              s_eng       <= E_DELAY;
            end else
            if (s_wb_idx == 3'd5) begin
              // the sixth word is in memory: nothing more is written for
              // this command, what is left is the delay and then ready
              s_delay_cnt <= DELAY_TICKS;
              s_eng       <= E_DELAY;
            end
            s_wb_idx <= s_wb_idx + 3'd1;
          end
        end

        // completion delay, then ready + interrupt condition, then idle.
        // This is the LAST step of every command, ND-11.021.01 chapter 1:
        // "Finally the READY-FOR-TRANSFER signal is set, which also gives
        // an interrupt to the ND-100 (if interrupt is enabled)". A normal
        // command comes here from E_WBACK with its six status words already
        // in ND-100 memory; nothing is written to memory after this point.
        // The boot (autoload) failure paths come here without passing
        // E_WBACK: they have no command block, so no status block either.
        // A bus error in the status transfer comes here from the status word
        // that failed: the words after it are not written (see E_WBACK).
        E_DELAY: begin
          if (s_delay_cnt != 16'd0) s_delay_cnt <= s_delay_cnt - 16'd1;
          else begin
            s_active <= 1'b0;
            s_rft    <= 1'b1;
            s_eng    <= E_IDLE;
          end
        end

        default: s_eng <= E_IDLE;
      endcase

      // IDENT answered: clear the enable bit (standard rule)
      if (s_ident_answer) begin
        s_int_enabled <= 1'b0;
      end
    end
  end

endmodule
