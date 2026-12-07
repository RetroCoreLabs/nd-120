//============================================================================
//! TDV2200 key-sequence expander - markers in, wire bytes out
//!
//! Part of the board-independent terminal core (Verilog/Terminals/).
//! Sibling of key_vt100.v. Ordinary bytes (including the TDV's bare C0
//! cursor/Home/Delete codes - see ps2_ascii_table_tdv.v) pass through
//! unchanged; a SEQUENCE MARKER (bit 7 set) becomes a wire byte sequence.
//! The markers (see ps2_ascii_table_tdv.v for which key sends which):
//!
//!   0x80-0xDF   ESC [ <2-digit n> _   n = bits 6:0, zero-padded; the
//!               special keys with Extended Control Mode On (shift = n+1).
//!   0xE0        the three bytes "000" - F5 (E51) with the mode Off
//!   0xE1        the two bytes "00"    - F6 (E52) with the mode Off
//!               (MEASURED on the real 9 S: RetroCore
//!               tdv2200-9s-hardware-facts.md, "Every key's host bytes").
//!   0xE2-0xFF   not used; sends nothing.
//!
//! 07-DEC-2026: the Alt+key family that used 0xE0-0xF8 (each its own
//! sequence: DO, COMMAND, FIND, SELECT, PUSH1-8 ...) is gone - those codes
//! matched no TDV key. Alt now reaches real TDV keys, which send plain
//! bytes or the ESC [ nn _ family above.
//!
//! Same FIFO/handshake reasoning as key_vt100.v: the UART needs ~870 us per
//! byte at 115200-8N1 and this expander hands it up to 5 at once.
//!
//! Written 31-AUG-2026.
//============================================================================

`default_nettype none

module key_tdv2200 (
    input wire clk,
    input wire rst_n,

    // From the keyboard decoder - strobes, no backpressure
    input wire       key_valid,   //! one clock per character produced (from ps2_decoder_tdv.ascii_valid)
    input wire [7:0] key_data,

    // To the console UART TX
    output reg        out_valid,  //! one clock, only while out_ready
    output reg  [7:0] out_data,
    input  wire       out_ready   //! the UART's "idle" flag
);

  localparam [7:0] ESC = 8'h1B;

  //! The ESC[nn_ family's marker is 8'h80|n; n runs up to 87 (E13 new
  //! paragraph with Shift, marker 0xD7). From 0xE0 up are the plain digit
  //! strings instead. key_data[7] alone (used by key_vt100.v's sibling
  //! logic) is not enough here because two marker shapes share the bit 7
  //! flag.
  localparam [7:0] STR_BASE = 8'hE0;
  localparam [7:0] STR_000  = 8'hE0;  //! "000"
  localparam [7:0] STR_00   = 8'hE1;  //! "00"

  //--------------------------------------------------------------------------
  // The FIFO - 16 bytes, pointers one bit wider than the index so full and
  // empty are distinct (same construction as byte_fifo.v / key_vt100.v).
  //--------------------------------------------------------------------------
  reg [7:0] s_mem[0:15];
  reg [4:0] s_wptr, s_rptr;

  wire s_empty = (s_wptr == s_rptr);
  wire s_full  = (s_wptr[4] != s_rptr[4]) && (s_wptr[3:0] == s_rptr[3:0]);

  //--------------------------------------------------------------------------
  // Push side - expands a marker over up to 5 clocks: the first byte now, up
  // to 4 more lined up in s_q0..s_q3 for the next PU_SEQ cycles, s_len says
  // how many of them are real (4 for the ESC[nn_ family, 2 or 1 for the
  // digit strings).
  //--------------------------------------------------------------------------
  localparam PU_IDLE = 1'b0;
  localparam PU_SEQ  = 1'b1;

  reg       s_push;
  reg [7:0] s_q0, s_q1, s_q2, s_q3;
  reg [2:0] s_idx;
  reg [2:0] s_len;

  //! ESC[nn_ family: n is 0..87 by construction (bits[6:0] of the marker
  //! when it is below STR_BASE); always two ASCII decimal digits,
  //! zero-padded.
  wire [6:0] s_n    = key_data[6:0];
  wire [7:0] s_tens = "0" + (s_n / 7'd10);
  wire [7:0] s_ones = "0" + (s_n % 7'd10);

  //--------------------------------------------------------------------------
  // Pop side - one UART handshake at a time (identical contract/timing to
  // key_vt100.v - see that file's header for the full reasoning).
  //--------------------------------------------------------------------------
  localparam [1:0] PO_IDLE = 2'd0;
  localparam [1:0] PO_TAKE = 2'd1;

  reg [1:0] s_pop;
  reg       s_po_seen;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_wptr    <= 5'd0;
      s_rptr    <= 5'd0;
      s_push    <= PU_IDLE;
      s_q0 <= 8'd0; s_q1 <= 8'd0; s_q2 <= 8'd0; s_q3 <= 8'd0;
      s_idx     <= 3'd0;
      s_len     <= 3'd0;
      s_pop     <= PO_IDLE;
      out_valid <= 1'b0;
      out_data  <= 8'd0;
    end else begin
      out_valid <= 1'b0;

      // ---- push ----
      case (s_push)
        PU_IDLE: begin
          if (key_valid && !s_full) begin
            if (!key_data[7]) begin
              s_mem[s_wptr[3:0]] <= key_data;
              s_wptr <= s_wptr + 5'd1;
            end else if (key_data < STR_BASE) begin
              // ESC[nn_ family - see the header.
              s_mem[s_wptr[3:0]] <= ESC;
              s_wptr <= s_wptr + 5'd1;
              s_push <= PU_SEQ;
              s_idx  <= 3'd0;
              s_len  <= 3'd4;
              s_q0   <= "[";
              s_q1   <= s_tens;
              s_q2   <= s_ones;
              s_q3   <= "_";
            end else if (key_data == STR_000 || key_data == STR_00) begin
              // "000" / "00": the first "0" now, the rest from the queue.
              s_mem[s_wptr[3:0]] <= "0";
              s_wptr <= s_wptr + 5'd1;
              s_push <= PU_SEQ;
              s_idx  <= 3'd0;
              s_len  <= (key_data == STR_000) ? 3'd2 : 3'd1;
              s_q0   <= "0";
              s_q1   <= "0";
            end
            // 0xE2-0xFF: not a marker any key sends - nothing.
          end
        end
        PU_SEQ: begin
          if (!s_full) begin
            s_mem[s_wptr[3:0]] <= (s_idx == 3'd0) ? s_q0
                                : (s_idx == 3'd1) ? s_q1
                                : (s_idx == 3'd2) ? s_q2 : s_q3;
            s_wptr <= s_wptr + 5'd1;
            if (s_idx == s_len - 3'd1) s_push <= PU_IDLE;
            else s_idx <= s_idx + 3'd1;
          end
        end
        default: s_push <= PU_IDLE;
      endcase

      // ---- pop ----
      case (s_pop)
        PO_IDLE: begin
          s_po_seen <= 1'b0;
          if (!s_empty && out_ready) begin
            out_valid <= 1'b1;
            out_data  <= s_mem[s_rptr[3:0]];
            s_pop     <= PO_TAKE;
          end
        end
        PO_TAKE: begin
          if (!s_po_seen) begin
            s_po_seen <= 1'b1;
          end else begin
            if (!out_ready) s_rptr <= s_rptr + 5'd1;
            s_pop <= PO_IDLE;
          end
        end
        default: s_pop <= PO_IDLE;
      endcase
    end
  end

endmodule

`default_nettype wire
