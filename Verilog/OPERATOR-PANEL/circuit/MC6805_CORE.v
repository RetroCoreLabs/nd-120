/**************************************************************************
** ND operator panel (panel control board ND-324494, PCB 1834)           **
** MC6805_CORE                                                           **
** The processor of the MC6805 family (HMOS), as far as the operator     **
** panel program uses it. It runs the ROM of the chip unchanged.         **
**                                                                       **
** Sources:                                                              **
**  - Motorola M6805 HMOS / M146805 CMOS family, data sheet of October   **
**    1984 (Code/68705/6805/6805P_Oct84.pdf): tables 10-1 to 10-5 give   **
**    the opcodes, the lengths and the number of cycles of every         **
**    instruction; they are the CYCLES function below, entry by entry.   **
**  - Code/68705/P3/p3_code/p3_sim.py: the instruction set emulator the  **
**    ROM analysis was made with. Every instruction here does what that  **
**    emulator does; sim/PANEL_68705_P3_tb.v runs both on the same       **
**    inputs and compares all registers after every instruction.         **
**                                                                       **
** One step of the state machine is one processor cycle (CYC_EN = one    **
** pulse per cycle; the chip's cycle is its crystal divided by 4). An    **
** instruction takes the number of cycles of the data sheet.             **
**                                                                       **
** WHAT IS NOT LIKE THE CHIP (each one says why):                        **
**  - WHERE inside an instruction a memory access falls is not the       **
**    chip's: the accesses are made in the first cycles and the rest of  **
**    the instruction's time is waited out. The data sheet gives the     **
**    count, not the cycle of each access.                               **
**  - Interrupts are not taken, SWI, STOP and WAIT do not exist. The     **
**    panel program never clears the interrupt mask and all its vectors  **
**    point at RESET. An opcode that is not modelled, and CLI, stop the  **
**    processor and raise FAULT - nothing is passed over in silence.     **
**  - A and X are 0 after reset (the chip leaves them undefined), as in  **
**    the emulator.                                                      **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/

`default_nettype none

module MC6805_CORE #(
    parameter integer ADDR_BITS = 11   //! address bits of the chip: 11 = 2 KB (MC68705P3)
) (
    input  wire                 clk,
    input  wire                 reset_n,  //! RESET pin: 0 = held in reset; the program starts at the reset vector after it
    input  wire                 cyc_en,   //! one pulse per processor cycle
    input  wire                 int_pin,  //! INT pin as BIH / BIL see it: 1 = high

    output reg  [ADDR_BITS-1:0] addr,     //! memory address of this cycle
    output reg  [7:0]           wdata,    //! byte to write
    output reg                  we,       //! 1 = write WDATA to ADDR in this cycle (with CYC_EN)
    output reg                  rd,       //! 1 = the byte at ADDR is read as data in this cycle (not an opcode or operand byte)
    input  wire [7:0]           rdata,    //! byte at ADDR (same cycle)

    output wire                 sync,     //! 1 in the cycle that fetches an opcode
    output wire [ADDR_BITS-1:0] dbg_pc,   //! program counter (tests)
    output wire [7:0]           dbg_a,    //! accumulator (tests)
    output wire [7:0]           dbg_x,    //! index register (tests)
    output wire [4:0]           dbg_cc,   //! condition codes H I N Z C (tests)
    output wire [6:0]           dbg_sp,   //! stack pointer, 0x60..0x7F (tests)
    output reg                  fault     //! 1 = stopped at an opcode that is not modelled
);

  localparam [3:0] S_VEC1 = 4'd0,   // read the high byte of the reset vector
                   S_VEC2 = 4'd1,   // read the low byte
                   S_FETCH = 4'd2,  // opcode
                   S_OP1 = 4'd3,    // first operand byte
                   S_OP2 = 4'd4,    // second operand byte
                   S_RD = 4'd5,     // read the operand from memory
                   S_WR = 4'd6,     // write the result
                   S_EX = 4'd7,     // work on registers only
                   S_PSH1 = 4'd8,   // push the low byte of the return address
                   S_PSH2 = 4'd9,   // push the high byte, jump
                   S_PUL = 4'd10,   // pull one byte
                   S_PAD = 4'd11,   // wait out the rest of the instruction's cycles
                   S_FAULT = 4'd12;

  reg [3:0]           state;
  reg [ADDR_BITS-1:0] pc;
  reg [7:0]           a, x;
  reg [4:0]           sp;            // the stack pointer's five moving bits: address {2'b11, sp}
  reg                 h, i, n, z, c;
  reg [7:0]           ir;            // opcode
  reg [7:0]           b1;            // first operand byte
  reg [ADDR_BITS-1:0] ea;            // effective address
  reg [7:0]           tmp;           // byte read from memory
  reg [3:0]           left;          // cycles of this instruction still to come after this one
  reg [2:0]           pulls;         // bytes still to pull (RTS 2, RTI 5)

  assign sync   = (state == S_FETCH);
  assign dbg_pc = pc;
  assign dbg_a  = a;
  assign dbg_x  = x;
  assign dbg_cc = {h, i, n, z, c};
  assign dbg_sp = {2'b11, sp};

  // Number of cycles of the instruction with opcode o: data sheet tables 10-1 to 10-5.
  // 0 = not an instruction of this model.
  function [3:0] cycles(input [7:0] o);
    begin
      cycles = 4'd0;
      case (o[7:4])
        4'h0: cycles = 4'd10;                                  // BRSET / BRCLR (table 10-4)
        4'h1: cycles = 4'd7;                                   // BSET / BCLR
        4'h2: cycles = 4'd4;                                   // branches (table 10-3)
        4'h3: cycles = 4'd6;                                   // read-modify-write, direct (table 10-2)
        4'h4, 4'h5: cycles = 4'd4;                             // on A, on X
        4'h6: cycles = 4'd7;                                   // indexed, 8-bit offset
        4'h7: cycles = 4'd6;                                   // indexed, no offset
        4'h8: cycles = (o[3:0] == 4'h0) ? 4'd9 :               // RTI (table 10-5)
                       (o[3:0] == 4'h1) ? 4'd6 : 4'd0;         // RTS
        4'h9: cycles = 4'd2;                                   // TAX CLC SEC CLI SEI RSP NOP TXA
        4'hA: cycles = (o[3:0] == 4'hD) ? 4'd8 : 4'd2;         // immediate; BSR
        4'hB: cycles = (o[3:0] == 4'hC) ? 4'd3 : (o[3:0] == 4'hD) ? 4'd7 :
                       (o[3:0] == 4'h7 || o[3:0] == 4'hF) ? 4'd5 : 4'd4;   // direct (table 10-1)
        4'hC: cycles = (o[3:0] == 4'hC) ? 4'd4 : (o[3:0] == 4'hD) ? 4'd8 :
                       (o[3:0] == 4'h7 || o[3:0] == 4'hF) ? 4'd6 : 4'd5;   // extended
        4'hD: cycles = (o[3:0] == 4'hC) ? 4'd5 : (o[3:0] == 4'hD) ? 4'd9 :
                       (o[3:0] == 4'h7 || o[3:0] == 4'hF) ? 4'd7 : 4'd6;   // indexed, 16-bit offset
        4'hE: cycles = (o[3:0] == 4'hC) ? 4'd4 : (o[3:0] == 4'hD) ? 4'd8 :
                       (o[3:0] == 4'h7 || o[3:0] == 4'hF) ? 4'd6 : 4'd5;   // indexed, 8-bit offset
        4'hF: cycles = (o[3:0] == 4'hC) ? 4'd3 : (o[3:0] == 4'hD) ? 4'd7 :
                       (o[3:0] == 4'h7 || o[3:0] == 4'hF) ? 4'd5 : 4'd4;   // indexed, no offset
        default: cycles = 4'd0;
      endcase
    end
  endfunction

  // Is o an instruction of this model? (The same set as the emulator p3_sim.py.)
  function known(input [7:0] o);
    begin
      case (o[7:4])
        4'h0, 4'h1, 4'h2: known = 1'b1;
        4'h3, 4'h4, 4'h5, 4'h6, 4'h7:
          known = !(o[3:0] == 4'h1 || o[3:0] == 4'h2 || o[3:0] == 4'h5 || o[3:0] == 4'hB || o[3:0] == 4'hE);
        4'h8: known = (o[3:0] == 4'h0 || o[3:0] == 4'h1);
        4'h9: known = (o[3:0] == 4'h7 || o[3:0] == 4'h8 || o[3:0] == 4'h9 || o[3:0] == 4'hB ||
                       o[3:0] == 4'hC || o[3:0] == 4'hD || o[3:0] == 4'hF);   // CLI (9A) is not: see the header
        4'hA: known = !(o[3:0] == 4'h7 || o[3:0] == 4'hC || o[3:0] == 4'hF);
        default: known = 1'b1;
      endcase
    end
  endfunction

  // Branch condition of opcode 0x2n (data sheet table 10-3).
  function taken(input [3:0] cond, input f_c, input f_z, input f_h, input f_n, input f_i, input f_int);
    begin
      case (cond)
        4'h0: taken = 1'b1;            // BRA
        4'h1: taken = 1'b0;            // BRN
        4'h2: taken = !(f_c || f_z);   // BHI
        4'h3: taken = f_c || f_z;      // BLS
        4'h4: taken = !f_c;            // BCC
        4'h5: taken = f_c;             // BCS
        4'h6: taken = !f_z;            // BNE
        4'h7: taken = f_z;             // BEQ
        4'h8: taken = !f_h;            // BHCC
        4'h9: taken = f_h;             // BHCS
        4'hA: taken = !f_n;            // BPL
        4'hB: taken = f_n;             // BMI
        4'hC: taken = !f_i;            // BMC
        4'hD: taken = f_i;             // BMS
        4'hE: taken = !f_int;          // BIL
        default: taken = f_int;        // BIH
      endcase
    end
  endfunction

  // ---- read-modify-write group (0x3n..0x7n), on the value v ---------------------------
  // The value worked on: A or X for the register forms (state S_EX), else the byte read from
  // memory. One driver, outside the address block below: that block reads rmw_r, so a value
  // set twice in one pass there makes the two blocks wake each other for ever in a simulator.
  wire [7:0] rmw_v = (state == S_EX) ? ((ir[7:4] == 4'h4) ? a : x) : tmp;
  reg [7:0] rmw_r;       // the result
  reg       rmw_c;       // carry after it
  reg       rmw_store;   // 0 for TST
  always @* begin
    rmw_r     = rmw_v;
    rmw_c     = c;
    rmw_store = 1'b1;
    case (ir[3:0])
      4'h0: begin rmw_r = 8'd0 - rmw_v;             rmw_c = (rmw_v != 8'd0); end   // NEG
      4'h3: begin rmw_r = ~rmw_v;                   rmw_c = 1'b1;            end   // COM
      4'h4: begin rmw_r = {1'b0, rmw_v[7:1]};       rmw_c = rmw_v[0];        end   // LSR
      4'h6: begin rmw_r = {c, rmw_v[7:1]};          rmw_c = rmw_v[0];        end   // ROR
      4'h7: begin rmw_r = {rmw_v[7], rmw_v[7:1]};   rmw_c = rmw_v[0];        end   // ASR
      4'h8: begin rmw_r = {rmw_v[6:0], 1'b0};       rmw_c = rmw_v[7];        end   // LSL
      4'h9: begin rmw_r = {rmw_v[6:0], c};          rmw_c = rmw_v[7];        end   // ROL
      4'hA: rmw_r = rmw_v - 8'd1;                                                  // DEC
      4'hC: rmw_r = rmw_v + 8'd1;                                                  // INC
      4'hD: rmw_store = 1'b0;                                                      // TST
      4'hF: rmw_r = 8'd0;                                                          // CLR
      default: ;
    endcase
  end

  // ---- register / memory group (0xAn..0xFn), with the operand m ------------------------
  reg  [7:0] alu_m;
  wire [7:0] alu_left   = (ir[3:0] == 4'h3) ? x : a;                        // CPX works on X
  wire       alu_borrow = (ir[3:0] == 4'h2) ? c : 1'b0;                     // SBC
  wire       alu_cin    = (ir[3:0] == 4'h9) ? c : 1'b0;                     // ADC
  wire [8:0] alu_diff   = {1'b0, alu_left} - {1'b0, alu_m} - {8'd0, alu_borrow};
  wire [8:0] alu_sum    = {1'b0, a} + {1'b0, alu_m} + {8'd0, alu_cin};
  /* verilator lint_off UNUSEDSIGNAL */   // only the carry out of bit 3 is used
  wire [4:0] alu_half   = {1'b0, a[3:0]} + {1'b0, alu_m[3:0]} + {4'd0, alu_cin};
  /* verilator lint_on UNUSEDSIGNAL */

  // One register/memory instruction with the operand in alu_m (not JMP, JSR, STA, STX).
  task do_alu;
    begin
      case (ir[3:0])
        4'h0, 4'h2: begin a <= alu_diff[7:0]; c <= alu_diff[8]; n <= alu_diff[7]; z <= (alu_diff[7:0] == 8'd0); end  // SUB SBC
        4'h1, 4'h3: begin                     c <= alu_diff[8]; n <= alu_diff[7]; z <= (alu_diff[7:0] == 8'd0); end  // CMP CPX
        4'h4: begin a <= a & alu_m; n <= a[7] & alu_m[7]; z <= ((a & alu_m) == 8'd0); end                            // AND
        4'h5: begin                 n <= a[7] & alu_m[7]; z <= ((a & alu_m) == 8'd0); end                            // BIT
        4'h6: begin a <= alu_m;     n <= alu_m[7];        z <= (alu_m == 8'd0);       end                            // LDA
        4'h8: begin a <= a ^ alu_m; n <= a[7] ^ alu_m[7]; z <= ((a ^ alu_m) == 8'd0); end                            // EOR
        4'h9, 4'hB: begin                                                                                            // ADC ADD
          a <= alu_sum[7:0]; c <= alu_sum[8]; h <= alu_half[4]; n <= alu_sum[7]; z <= (alu_sum[7:0] == 8'd0);
        end
        4'hA: begin a <= a | alu_m; n <= a[7] | alu_m[7]; z <= ((a | alu_m) == 8'd0); end                            // ORA
        4'hE: begin x <= alu_m;     n <= alu_m[7];        z <= (alu_m == 8'd0);       end                            // LDX
        default: ;
      endcase
    end
  endtask

  // ---- address, data and strobes of this cycle ---------------------------------------
  wire [ADDR_BITS-1:0] stack_addr = {{(ADDR_BITS - 7) {1'b0}}, 2'b11, sp};
  wire [ADDR_BITS-1:0] pull_addr  = {{(ADDR_BITS - 7) {1'b0}}, 2'b11, sp + 5'd1};
  wire [7:0]           bit_mask   = 8'd1 << ir[3:1];
  wire [15:0]          pc16       = {{(16 - ADDR_BITS) {1'b0}}, pc};

  always @* begin
    addr    = pc;
    wdata   = 8'd0;
    we      = 1'b0;
    rd      = 1'b0;
    alu_m   = rdata;
    case (state)
      S_VEC1: addr = {ADDR_BITS{1'b1}} - 1'b1;
      S_VEC2: addr = {ADDR_BITS{1'b1}};
      S_RD: begin
        addr = ea;
        rd   = 1'b1;
      end
      S_WR: begin
        addr = ea;
        if (ir[7:4] == 4'h1) begin                                // BSET / BCLR
          we    = 1'b1;
          wdata = ir[0] ? (tmp & ~bit_mask) : (tmp | bit_mask);
        end else if (ir[7:4] <= 4'h7) begin                       // read-modify-write
          we    = rmw_store;
          wdata = rmw_r;
        end else begin                                            // STA / STX
          we    = 1'b1;
          wdata = (ir[3:0] == 4'h7) ? a : x;
        end
      end
      S_PSH1: begin
        addr  = stack_addr;
        we    = 1'b1;
        wdata = pc16[7:0];
      end
      S_PSH2: begin
        addr  = stack_addr;
        we    = 1'b1;
        wdata = pc16[15:8];
      end
      S_PUL: addr = pull_addr;
      default: ;
    endcase
  end

  // ---- where an instruction goes once its address is known (0xBn..0xFn) ----------------
  // JMP is done at once, JSR pushes, STA / STX write, everything else reads.
  // "last" = this cycle is the last one of the instruction.
  wire last = (left == 4'd1);
  wire [3:0] s_done = last ? S_FETCH : S_PAD;

  wire [ADDR_BITS-1:0] rel_target = pc + {{(ADDR_BITS - 8) {rdata[7]}}, rdata} + 1'b1;   // branch: from the address after the offset byte
  wire [15:0]          ext16      = {b1, rdata};
  /* verilator lint_off UNUSEDSIGNAL */   // the sums are 16 bits wide, the chip has ADDR_BITS of address
  wire [15:0]          ix2_16     = ext16 + {8'd0, x};
  wire [15:0]          ix1_16     = {8'd0, rdata} + {8'd0, x};   // one byte offset + X: 9 bits of sum, the bits above are 0
  /* verilator lint_on UNUSEDSIGNAL */

  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      state <= S_VEC1;
      pc    <= {ADDR_BITS{1'b0}};
      a     <= 8'd0;
      x     <= 8'd0;
      sp    <= 5'h1F;
      h     <= 1'b0;
      i     <= 1'b1;
      n     <= 1'b0;
      z     <= 1'b0;
      c     <= 1'b0;
      ir    <= 8'd0;
      b1    <= 8'd0;
      ea    <= {ADDR_BITS{1'b0}};
      tmp   <= 8'd0;
      left  <= 4'd0;
      pulls <= 3'd0;
      fault <= 1'b0;
    end else if (cyc_en) begin
      if (left != 4'd0) left <= left - 4'd1;
      case (state)
        S_VEC1: begin
          pc[ADDR_BITS-1:8] <= rdata[ADDR_BITS-9:0];
          state <= S_VEC2;
        end
        S_VEC2: begin
          pc[7:0] <= rdata;
          state   <= S_FETCH;
        end

        S_FETCH: begin
          ir   <= rdata;
          pc   <= pc + 1'b1;
          left <= cycles(rdata) - 4'd1;
          if (!known(rdata) || cycles(rdata) == 4'd0) begin
            fault <= 1'b1;
            state <= S_FAULT;
          end else begin
            case (rdata[7:4])
              4'h4, 4'h5, 4'h9: state <= S_EX;
              4'h7: begin
                ea    <= {{(ADDR_BITS - 8) {1'b0}}, x};
                state <= S_RD;
              end
              4'h8: begin
                pulls <= (rdata[3:0] == 4'h0) ? 3'd5 : 3'd2;
                state <= S_PUL;
              end
              4'hF: begin
                ea <= {{(ADDR_BITS - 8) {1'b0}}, x};
                if (rdata[3:0] == 4'hC) state <= S_EX;                              // JMP ,X
                else if (rdata[3:0] == 4'hD) state <= S_PSH1;                       // JSR ,X
                else if (rdata[3:0] == 4'h7 || rdata[3:0] == 4'hF) state <= S_WR;   // STA / STX ,X
                else state <= S_RD;
              end
              default: state <= S_OP1;
            endcase
          end
        end

        S_OP1: begin
          b1 <= rdata;
          pc <= pc + 1'b1;
          case (ir[7:4])
            4'h0, 4'h1, 4'h3: begin                                // direct
              ea    <= {{(ADDR_BITS - 8) {1'b0}}, rdata};
              state <= S_RD;
            end
            4'h2: begin                                            // branch
              if (taken(ir[3:0], c, z, h, n, i, int_pin)) pc <= rel_target;
              state <= s_done;
            end
            4'h6: begin                                            // indexed, 8-bit offset
              ea    <= ix1_16[ADDR_BITS-1:0];
              state <= S_RD;
            end
            4'hA: begin
              if (ir[3:0] == 4'hD) begin                           // BSR
                ea    <= rel_target;
                state <= S_PSH1;
              end else begin                                       // immediate
                do_alu;
                state <= s_done;
              end
            end
            4'hC, 4'hD: state <= S_OP2;                            // 16-bit address follows
            default: begin                                         // 0xB direct, 0xE indexed with 8-bit offset
              ea <= (ir[7:4] == 4'hB) ? {{(ADDR_BITS - 8) {1'b0}}, rdata} : ix1_16[ADDR_BITS-1:0];
              if (ir[3:0] == 4'hC) state <= S_EX;
              else if (ir[3:0] == 4'hD) state <= S_PSH1;
              else if (ir[3:0] == 4'h7 || ir[3:0] == 4'hF) state <= S_WR;
              else state <= S_RD;
            end
          endcase
        end

        S_OP2: begin
          pc <= pc + 1'b1;
          if (ir[7:4] == 4'h0) begin                               // BRSET / BRCLR: the offset
            if (c != ir[0]) pc <= rel_target;                      // C holds the bit: BRSET (even) branches on 1, BRCLR on 0
            state <= s_done;
          end else begin
            ea <= (ir[7:4] == 4'hC) ? ext16[ADDR_BITS-1:0] : ix2_16[ADDR_BITS-1:0];
            if (ir[3:0] == 4'hC) state <= S_EX;
            else if (ir[3:0] == 4'hD) state <= S_PSH1;
            else if (ir[3:0] == 4'h7 || ir[3:0] == 4'hF) state <= S_WR;
            else state <= S_RD;
          end
        end

        S_RD: begin
          tmp <= rdata;
          if (ir[7:4] == 4'h0) begin                               // BRSET / BRCLR: the bit goes to C
            c     <= rdata[ir[3:1]];
            state <= S_OP2;
          end else if (ir[7:4] <= 4'h7) begin                      // BSET / BCLR, read-modify-write
            state <= S_WR;
          end else begin
            do_alu;
            state <= s_done;
          end
        end

        S_WR: begin
          if (ir[7:4] == 4'h1) begin
            // BSET / BCLR change no flag
          end else if (ir[7:4] <= 4'h7) begin
            c <= rmw_c;
            n <= rmw_r[7];
            z <= (rmw_r == 8'd0);
          end else if (ir[3:0] == 4'h7) begin                      // STA
            n <= a[7];
            z <= (a == 8'd0);
          end else begin                                           // STX
            n <= x[7];
            z <= (x == 8'd0);
          end
          state <= s_done;
        end

        S_EX: begin
          if (ir[7:4] == 4'h4 || ir[7:4] == 4'h5) begin            // read-modify-write on A or X
            c <= rmw_c;
            n <= rmw_r[7];
            z <= (rmw_r == 8'd0);
            if (rmw_store) begin
              if (ir[7:4] == 4'h4) a <= rmw_r;
              else x <= rmw_r;
            end
          end else if (ir[7:4] == 4'h9) begin
            case (ir[3:0])
              4'h7: x <= a;          // TAX
              4'h8: c <= 1'b0;       // CLC
              4'h9: c <= 1'b1;       // SEC
              4'hB: i <= 1'b1;       // SEI
              4'hC: sp <= 5'h1F;     // RSP
              4'hF: a <= x;          // TXA
              default: ;             // NOP
            endcase
          end else begin
            pc <= ea;                // JMP
          end
          state <= s_done;
        end

        S_PSH1: begin
          sp    <= sp - 5'd1;
          state <= S_PSH2;
        end
        S_PSH2: begin
          sp    <= sp - 5'd1;
          pc    <= ea;
          state <= s_done;
        end

        S_PUL: begin
          sp    <= sp + 5'd1;
          pulls <= pulls - 3'd1;
          case (pulls)
            3'd5: {h, i, n, z, c} <= rdata[4:0];                   // RTI: condition codes
            3'd4: a <= rdata;
            3'd3: x <= rdata;
            3'd2: pc[ADDR_BITS-1:8] <= rdata[ADDR_BITS-9:0];       // RTS starts here: high byte
            default: pc[7:0] <= rdata;
          endcase
          if (pulls == 3'd1) state <= s_done;
        end

        S_PAD: if (last) state <= S_FETCH;

        default: ;                                                 // S_FAULT: stopped
      endcase
    end
  end

endmodule

`default_nettype wire
