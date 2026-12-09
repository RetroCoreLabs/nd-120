/**************************************************************************
** ND-100 BUS TEST MEMORY CARD - SIMULATION ONLY                          **
**                                                                       **
** A tiny memory card on the ND-100 bus: WORDS words at physical word    **
** address MEM_BASE and up. It exists so a CPU memory read and write     **
** ANSWERED BY MEMORY on the bus can be recorded and drawn               **
** (docs/bus-waveform-docs-plan.md, Phase 2). The CPU board's own memory **
** never shows a CPU cycle on the bus, and nothing else in the           **
** simulation answers an off-board memory address, so without this card **
** only the time-out version of the cycle exists.                        **
**                                                                       **
** Instantiated by ND120_CORE only with INCLUDE_TESTDEV (define          **
** ND120_BUS_TESTDEV), so FPGA builds never get it.                      **
**                                                                       **
** Memory's side of the cycle, from ND-06.016 V.4 Case 1/2 and Figure    **
** V.5.1, as summarised in docs/nd100-bus-dma.md sections 4.1-4.5:       **
**   - start on BMEM~; take the address from BD~ at the BAPR~ edge;      **
**   - BINPUT~ high = read, low = write;                                 **
**   - read : after BDAP~ goes low (the master has freed BD~), drive the **
**            data onto BD~, then answer BDRY~;                          **
**   - write: when BDAP~ goes low the write data is on BD~: take it and  **
**            answer BDRY~ ("data accepted");                            **
**   - the master releases BDAP~ after BDRY~; then the card removes its  **
**     data and releases BDRY~ (the trailing edge of BDRY~ ends the      **
**     cycle). BDRY~ is the only control line memory ever drives.        **
**                                                                       **
** The tick timing is OURS, not a real ND memory card's: the read data   **
** goes onto BD~ on the first tick BDAP~ is seen low, and BDRY~ follows  **
** one tick later (one tick of data setup); on a write BDRY~ comes on    **
** the first tick BDAP~ is seen low. Release is on the first tick BDAP~  **
** is seen high again. A real card's access time is not modelled.       **
**                                                                       **
** All bus lines are active low, BD~ is inverted (a free bus reads all   **
** ones). Outputs drive their inactive level (1) when idle - wired-AND   **
** with the other bus agents, no z inside the FPGA.                      **
***************************************************************************/
module ND_BUS_TESTMEM #(
    parameter [23:0] MEM_BASE = 24'o20000000, //! physical word address of word 0 (4 MB: above every on-board memory)
    parameter        WORDS    = 8             //! number of words; MEM_BASE must be a multiple of WORDS
) (
    input  wire        sysclk,     //! System clock
    input  wire        sys_rst_n,  //! Reset (active low): the bus master clear the cards see
    // ND-100 bus lines as they stand on the backplane, WITHOUT this card's own drive
    input  wire [23:0] BD_n,       //! BD~ address/data lines (inverted)
    input  wire        BMEM_n,     //! BMEM~: this bus cycle accesses memory
    input  wire        BAPR_n,     //! BAPR~: address present (falling edge = take the address)
    input  wire        BINPUT_n,   //! BINPUT~: low = memory write, high = memory read
    input  wire        BDAP_n,     //! BDAP~: data present (write) / BD~ free (read), from the master
    // This card's drive onto the bus
    output reg  [23:0] BD_n_OUT,   //! BD~ driven by the card: read data, all ones when idle
    output reg         BDRY_n_OUT, //! BDRY~ driven by the card: data ready / data accepted
    // Seen by the test program through the bus test device (not bus lines)
    output reg  [7:0]  reads,      //! number of read cycles answered (wraps)
    output reg  [7:0]  writes      //! number of write cycles answered (wraps)
);
  localparam AW = (WORDS <= 2) ? 1 : $clog2(WORDS);

  reg [15:0]   s_mem [0:WORDS-1];
  reg          s_prev_bapr_n;
  reg          s_sel;        // this cycle is ours (address in our window, BMEM~ low)
  reg          s_write;      // direction taken with the address
  reg [AW-1:0] s_index;      // word within the window
  reg [1:0]    s_phase;      // 0 idle/waiting for BDAP~, 1 read data out, 2 answered

  wire [23:0] s_addr     = ~BD_n;
  wire        s_bapr_fall = (BAPR_n == 1'b0) && (s_prev_bapr_n == 1'b1);
  wire        s_hit       = (s_addr[23:AW] == MEM_BASE[23:AW]);

  integer i;
  always @(posedge sysclk or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
      s_prev_bapr_n <= 1'b1;
      s_sel         <= 1'b0;
      s_write       <= 1'b0;
      s_index       <= {AW{1'b0}};
      s_phase       <= 2'd0;
      BD_n_OUT      <= 24'hFFFFFF;
      BDRY_n_OUT    <= 1'b1;
      reads         <= 8'd0;
      writes        <= 8'd0;
      // Every word starts as 0, so a read before any write is defined
      for (i = 0; i < WORDS; i = i + 1) s_mem[i] <= 16'd0;
    end else begin
      s_prev_bapr_n <= BAPR_n;

      // Address cycle: take the address and the direction at the BAPR~ edge
      if (s_bapr_fall) begin
        s_sel   <= !BMEM_n && s_hit;
        s_write <= !BINPUT_n;
        s_index <= s_addr[AW-1:0];
        s_phase <= 2'd0;
      end

      // Data cycle
      if (s_sel && !BDAP_n) begin
        case (s_phase)
          2'd0: begin
            if (s_write) begin
              s_mem[s_index] <= ~BD_n[15:0];   // write data is on BD~ with BDAP~
              BDRY_n_OUT     <= 1'b0;          // data accepted
              writes         <= writes + 8'd1;
              s_phase        <= 2'd2;
            end else begin
              BD_n_OUT <= ~{8'd0, s_mem[s_index]}; // BD~ is free: put the data on it
              s_phase  <= 2'd1;
            end
          end
          2'd1: begin
            BDRY_n_OUT <= 1'b0;                // read data has been on BD~ one tick
            reads      <= reads + 8'd1;
            s_phase    <= 2'd2;
          end
          default: ;                           // answered: hold until BDAP~ goes away
        endcase
      end

      // The master released BDAP~ after our BDRY~: remove the data, release
      // BDRY~. Its trailing edge ends the bus cycle.
      if (s_sel && BDAP_n && s_phase == 2'd2) begin
        BD_n_OUT   <= 24'hFFFFFF;
        BDRY_n_OUT <= 1'b1;
        s_sel      <= 1'b0;
        s_phase    <= 2'd0;
      end
    end
  end
endmodule
