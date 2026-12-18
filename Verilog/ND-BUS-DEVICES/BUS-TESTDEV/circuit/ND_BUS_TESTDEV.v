/**************************************************************************
** ND-BUS TEST DEVICE (simulation only)                                  **
**                                                                       **
** A small I/O card that exists only to make every kind of ND-100 bus    **
** cycle happen, a known number of times, so the cycles can be recorded  **
** and drawn (docs/bus-waveform-docs-plan.md, docs/bus-cycles/). It is   **
** NOT a real Norsk Data card and is never built into an FPGA image:     **
** ND120_CORE includes it only with INCLUDE_TESTDEV, which ND120_TOP     **
** sets only under the define ND120_BUS_TESTDEV.                         **
**                                                                       **
** It uses the same two blocks the real devices use: the IOX side comes  **
** from ND_BUS_SLAVE (shared, in ND120_CORE), and the bus-master side is **
** its own ND_DMA_MASTER, last in the DMA grant chain.                   **
**                                                                       **
** Registers (IOX, BASE_ADDR = 3000 octal; even = read, odd = write):    **
**   +0 read : data seed            +1 write: data seed                  **
**   +2 read : memory address        +3 write: memory address            **
**             (physical word address, bits 15-0; bits 23-16 from +7)    **
**   +4 read : status                +5 write: control                   **
**   +6 read : matches (0-4)         +7 write: address bits 23-16       **
**             (0 after reset; lets the device reach bus memory cards)   **
** Status: bit 0 interrupt enable, bit 1 error (a DMA word timed out),   **
**         bit 2 busy, bit 3 done.                                       **
** Control: bit 0 interrupt enable, bit 2 start, bit 4 clear.            **
**                                                                       **
** Start runs, through the DMA master:                                    **
**   4 memory writes: word address+i := seed+i      (i = 0..3)            **
**   4 memory reads : word address+i, compared with seed+i               **
** then sets done. "matches" counts the read-back words that were equal. **
** With interrupt enable set, done raises level INT_LEVEL; the IDENT     **
** answer (code IDENT_CODE) clears interrupt enable.                     **
***************************************************************************/
module ND_BUS_TESTDEV #(
    parameter [15:0] BASE_ADDR  = 16'o003000,
    parameter [15:0] IDENT_CODE = 16'o000177,
    parameter [3:0]  INT_LEVEL  = 4'd10
) (
    input  wire        sysclk,           //! CPU + bus + device clock (from ND120_CORE.s_dev_clk)
    input  wire        sys_rst_n,        //! active-low reset (BMCL, from ND120_CORE.s_card_rst_n)
    // IOX side (from / to ND_BUS_SLAVE)
    input  wire [15:0] iox_addr,         //! captured IOX address
    input  wire        iox_wr,           //! 1-cycle write strobe
    input  wire [15:0] iox_wdata,        //! write data, valid with iox_wr
    input  wire        iox_rd,           //! 1-cycle read strobe
    output wire [15:0] iox_rdata,        //! OR-bus read data, 0 when not addressed
    output wire        iox_sel,          //! 1 = this card owns the captured IOX address
    output wire [3:0]  int_pending,      //! {lvl13,lvl12,lvl11,lvl10}
    input  wire        ident_strobe,     //! 1-cycle IDENT poll
    input  wire [3:0]  ident_level,      //! level being polled, binary 10..13
    input  wire        ident_grant_in,   //! IDENT daisy chain in: 1 = we may answer
    output wire        ident_grant_out,  //! IDENT daisy chain out
    output wire        ident_hit,        //! OR-bus: we answered the IDENT
    output wire [15:0] ident_code,       //! OR-bus: our ident code when we answer
    // DMA side (to its own ND_DMA_MASTER)
    output reg         dma_req,          //! 1-cycle pulse: start one word transfer
    output reg         dma_wr,           //! with dma_req: 1 = memory write, 0 = memory read
    output reg  [23:0] dma_addr,         //! physical word address
    output reg  [15:0] dma_wdata,        //! write data
    input  wire [15:0] dma_rdata,        //! read data, valid with dma_ack
    input  wire        dma_ack,          //! 1-cycle pulse: transfer finished
    input  wire        dma_err,          //! with dma_ack: the transfer timed out
    input  wire        dma_busy          //! the DMA master is working
);
  reg  [15:0] s_seed;
  reg  [15:0] s_addr;
  reg  [7:0]  s_addr_hi;   // address bits 23-16 (register +7)
  reg         s_int_enabled;
  reg         s_error;
  reg         s_busy;
  reg         s_done;
  reg  [2:0]  s_matches;
  reg  [2:0]  s_index;        // word 0..3 of the current phase
  reg         s_read_phase;   // 0 = writing, 1 = reading back
  reg         s_waiting;      // a transfer is out, waiting for dma_ack

  wire [15:0] s_status = {12'd0, s_done, s_busy, s_error, s_int_enabled};

  // Address decode: BASE_ADDR .. BASE_ADDR+7
  wire s_addressed = (iox_addr[15:3] == BASE_ADDR[15:3]);
  assign iox_sel   = s_addressed;
  wire [2:0] s_reg = iox_addr[2:0];

  assign iox_rdata = !(iox_rd && s_addressed) ? 16'd0 :
                     (s_reg == 3'd0) ? s_seed :
                     (s_reg == 3'd2) ? s_addr :
                     (s_reg == 3'd4) ? s_status :
                     (s_reg == 3'd6) ? {13'd0, s_matches} : 16'd0;

  // Interrupt: pending while done and interrupt enable are both set
  wire s_pending = s_int_enabled && s_done;
  assign int_pending = {(INT_LEVEL == 4'd13) && s_pending,
                        (INT_LEVEL == 4'd12) && s_pending,
                        (INT_LEVEL == 4'd11) && s_pending,
                        (INT_LEVEL == 4'd10) && s_pending};

  // IDENT daisy chain: answer only with a pending interrupt on OUR level
  wire s_ident_answer = ident_strobe && ident_grant_in &&
                        (ident_level == INT_LEVEL) && s_pending;
  assign ident_hit       = s_ident_answer;
  assign ident_code      = s_ident_answer ? IDENT_CODE : 16'd0;
  assign ident_grant_out = ident_grant_in && !s_ident_answer;

  always @(posedge sysclk or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
      s_seed        <= 16'd0;
      s_addr        <= 16'd0;
      s_addr_hi     <= 8'd0;
      s_int_enabled <= 1'b0;
      s_error       <= 1'b0;
      s_busy        <= 1'b0;
      s_done        <= 1'b0;
      s_matches     <= 3'd0;
      s_index       <= 3'd0;
      s_read_phase  <= 1'b0;
      s_waiting     <= 1'b0;
      dma_req       <= 1'b0;
      dma_wr        <= 1'b0;
      dma_addr      <= 24'd0;
      dma_wdata     <= 16'd0;
    end else begin
      dma_req <= 1'b0;

      // IOX writes
      if (iox_wr && s_addressed) begin
        case (s_reg)
          3'd1: s_seed <= iox_wdata;
          3'd3: s_addr <= iox_wdata;
          3'd7: s_addr_hi <= iox_wdata[7:0];
          3'd5: begin
            s_int_enabled <= iox_wdata[0];
            if (iox_wdata[4]) begin                 // clear
              s_error   <= 1'b0;
              s_done    <= 1'b0;
              s_busy    <= 1'b0;
              s_matches <= 3'd0;
              s_waiting <= 1'b0;
            end else if (iox_wdata[2] && !s_busy) begin   // start
              s_error      <= 1'b0;
              s_done       <= 1'b0;
              s_busy       <= 1'b1;
              s_matches    <= 3'd0;
              s_index      <= 3'd0;
              s_read_phase <= 1'b0;
              s_waiting    <= 1'b0;
            end
          end
          default: ;
        endcase
      end

      // The transfer sequence: one word at a time through the DMA master
      if (s_busy) begin
        if (!s_waiting && !dma_busy) begin
          dma_req   <= 1'b1;
          dma_wr    <= !s_read_phase;
          dma_addr  <= {s_addr_hi, s_addr + {13'd0, s_index}};
          dma_wdata <= s_seed + {13'd0, s_index};
          s_waiting <= 1'b1;
        end else if (s_waiting && dma_ack) begin
          s_waiting <= 1'b0;
          if (dma_err)
            s_error <= 1'b1;
          if (s_read_phase && !dma_err && dma_rdata == s_seed + {13'd0, s_index})
            s_matches <= s_matches + 3'd1;
          if (s_index == 3'd3) begin
            s_index <= 3'd0;
            if (s_read_phase) begin
              s_busy <= 1'b0;
              s_done <= 1'b1;
            end else begin
              s_read_phase <= 1'b1;
            end
          end else begin
            s_index <= s_index + 3'd1;
          end
        end
      end

      // IDENT answered: clear interrupt enable (done stays readable)
      if (s_ident_answer)
        s_int_enabled <= 1'b0;
    end
  end

endmodule
