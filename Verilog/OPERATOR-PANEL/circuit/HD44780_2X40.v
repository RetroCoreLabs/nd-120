/**************************************************************************
** ND operator panel (panel control board ND-324494, PCB 1834)           **
** HD44780_2X40                                                          **
** The controller of the panel's LCD module (Optrex DMC 40218 or Seiko   **
** M4032: 2 lines of 40 characters, HD44780 with four HD44100 drivers),  **
** as far as a write-only host can see it.                               **
**                                                                       **
** Source: Hitachi HD44780U data sheet (ADE-207-272), pages given below. **
**  - Instructions: Table 6 and "Instruction Description" (p. 24-29).    **
**  - Power-on state: "Initializing by Internal Reset Circuit" (p. 23):  **
**    display clear, DL = 1, N = 0, F = 0, D = C = B = 0, I/D = 1, S = 0.**
**  - Display data RAM: 80 characters; with two lines the addresses are  **
**    00H-27H (line 1) and 40H-67H (line 2) (p. 11, p. 29).              **
**  - Display shift: each line moves only sideways, as a ring of its 40  **
**    addresses, both lines together; the address counter does not       **
**    change (p. 27, Figure 5: after one shift left position 1 shows     **
**    address 01H / 41H, after one shift right 27H / 67H).               **
**  - Clear display: 20H in every DDRAM address, address counter 0, the  **
**    shift undone, I/D = 1, S unchanged (p. 26).                        **
**  - Return home: address counter 0, the shift undone (p. 26).          **
**                                                                       **
** WHAT IS NOT LIKE THE CHIP (each one says why):                        **
**  - No read path (busy flag, address counter, data): the panel chip's  **
**    port B is an output for good and its program waits in delay loops. **
**    R/W = 1 strobes do nothing here.                                   **
**  - No busy time: an instruction is done on the clock after E falls.   **
**  - The byte is taken when E goes from 1 to 0. The panel program holds **
**    RS and the data steady from before E rises until after it falls,   **
**    so the edge chosen makes no difference to it.                      **
**  - Only what the panel uses is modelled: 8-bit bus, two lines.        **
**    A function set with DL = 0 or N = 0 sets `not_modelled` (kept      **
**    until reset) and the display is drawn as if N = 1.                 **
**  - Address counter past the end of a line: the data sheet says the    **
**    cursor "moves to the second line when it passes the 40th digit of  **
**    the first line" (p. 27), so 27H + 1 = 40H. For 67H + 1 the pages   **
**    above give no value; it goes to 00H here, and 00H - 1 = 67H,       **
**    40H - 1 = 27H (the same ring backwards). The panel program sets    **
**    the address itself before column 40 wraps.                         **
**  - DDRAM addresses 28H-3FH and 68H-7FH hold nothing: a write there is **
**    dropped.                                                           **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/

`default_nettype none

module HD44780_2X40 (
    input wire       clk,
    input wire       reset_n,  //! power-on reset of the module: 0 = reset

    input wire       e,        //! E pin
    input wire       rs,       //! RS pin: 0 = instruction, 1 = data
    input wire       rw,       //! R/W pin: 0 = write (1 = read, not modelled)
    input wire [7:0] db,       //! DB7..DB0 as driven by the host

    // What is on the glass, for a renderer: ask for a position, the answer
    // comes on the next clock.
    input  wire       rd_line,    //! 0 = upper line, 1 = lower line
    input  wire [5:0] rd_column,  //! 0..39, left to right as seen
    output reg  [7:0] rd_char,    //! character code shown at that position
    output reg        rd_cursor,  //! 1 = the address counter points at that position (DDRAM)

    input  wire [5:0] rd_cg_addr, //! CGRAM address 0..63 (character 0..7, row 0..7)
    output reg  [4:0] rd_cg_data, //! the five dots of that row, bit 4 = left

    output reg display_on,        //! D
    output reg cursor_on,         //! C
    output reg blink_on,          //! B
    output reg not_modelled       //! a function set this model does not cover was written (header)
);

  reg [7:0] s_ddram[0:79];   // line 1 = 0..39, line 2 = 40..79
  reg [4:0] s_cgram[0:63];
  reg [6:0] s_ac;            // address counter
  reg       s_ac_cg;         // 1 = the address counter addresses CGRAM
  reg       s_id;            // I/D: 1 = count up
  reg       s_s;             // S: 1 = the display shifts with every DDRAM write
  reg [5:0] s_shift;         // 0..39: position 1 shows address s_shift of each line

  // ---- the write strobe: E from 1 to 0 with R/W = 0 --------------------
  reg  s_e_d;
  wire s_strobe = s_e_d && !e && !rw;
  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) s_e_d <= 1'b0;
    else s_e_d <= e;
  end

  wire s_instr = s_strobe && !rs;
  wire s_data  = s_strobe && rs;
  // Table 6: the highest 1 bit names the instruction
  wire s_i_ddaddr = s_instr && db[7];
  wire s_i_cgaddr = s_instr && (db[7:6] == 2'b01);
  wire s_i_func   = s_instr && (db[7:5] == 3'b001);
  wire s_i_shift  = s_instr && (db[7:4] == 4'b0001);
  wire s_i_disp   = s_instr && (db[7:3] == 5'b00001);
  wire s_i_entry  = s_instr && (db[7:2] == 6'b000001);
  wire s_i_home   = s_instr && (db[7:1] == 7'b0000001);
  wire s_i_clear  = s_instr && (db == 8'h01);

  // ---- DDRAM address <-> cell -------------------------------------------
  function [6:0] cell_of(input [6:0] a);   // 127 = no cell
    begin
      if (a <= 7'h27) cell_of = a;
      else if (a >= 7'h40 && a <= 7'h67) cell_of = a - 7'h40 + 7'd40;
      else cell_of = 7'd127;
    end
  endfunction

  function [6:0] ac_up(input [6:0] a);
    begin
      if (a == 7'h27) ac_up = 7'h40;
      else if (a == 7'h67) ac_up = 7'h00;
      else ac_up = a + 7'd1;
    end
  endfunction

  function [6:0] ac_down(input [6:0] a);
    begin
      if (a == 7'h40) ac_down = 7'h27;
      else if (a == 7'h00) ac_down = 7'h67;
      else ac_down = a - 7'd1;
    end
  endfunction

  wire [5:0] s_shift_left  = (s_shift == 6'd39) ? 6'd0 : s_shift + 6'd1;
  wire [5:0] s_shift_right = (s_shift == 6'd0) ? 6'd39 : s_shift - 6'd1;

  wire [6:0] s_wr_cell = cell_of(s_ac);

  // ---- registers ----------------------------------------------------------
  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      s_ac         <= 7'd0;
      s_ac_cg      <= 1'b0;
      s_id         <= 1'b1;
      s_s          <= 1'b0;
      s_shift      <= 6'd0;
      display_on   <= 1'b0;
      cursor_on    <= 1'b0;
      blink_on     <= 1'b0;
      not_modelled <= 1'b0;
    end else begin
      if (s_i_clear) begin
        s_ac    <= 7'd0;
        s_ac_cg <= 1'b0;
        s_shift <= 6'd0;
        s_id    <= 1'b1;
      end else if (s_i_home) begin
        s_ac    <= 7'd0;
        s_ac_cg <= 1'b0;
        s_shift <= 6'd0;
      end else if (s_i_entry) begin
        s_id <= db[1];
        s_s  <= db[0];
      end else if (s_i_disp) begin
        display_on <= db[2];
        cursor_on  <= db[1];
        blink_on   <= db[0];
      end else if (s_i_shift) begin
        // Table 7: S/C = db[3], R/L = db[2]
        if (db[3]) s_shift <= db[2] ? s_shift_right : s_shift_left;
        else if (!s_ac_cg) s_ac <= db[2] ? ac_up(s_ac) : ac_down(s_ac);
        else s_ac <= {1'b0, db[2] ? s_ac[5:0] + 6'd1 : s_ac[5:0] - 6'd1};
      end else if (s_i_func) begin
        if (!db[4] || !db[3]) not_modelled <= 1'b1;   // DL = 0 or N = 0
      end else if (s_i_cgaddr) begin
        s_ac    <= {1'b0, db[5:0]};
        s_ac_cg <= 1'b1;
      end else if (s_i_ddaddr) begin
        s_ac    <= db[6:0];
        s_ac_cg <= 1'b0;
      end else if (s_data) begin
        if (s_ac_cg) s_ac <= {1'b0, s_id ? s_ac[5:0] + 6'd1 : s_ac[5:0] - 6'd1};
        else begin
          s_ac <= s_id ? ac_up(s_ac) : ac_down(s_ac);
          // Entry mode S = 1: the whole display moves, left when counting up (p. 26)
          if (s_s) s_shift <= s_id ? s_shift_left : s_shift_right;
        end
      end
    end
  end

  // DDRAM: one block per cell (clear display loads all of them at once)
  genvar g;
  generate
    for (g = 0; g < 80; g = g + 1) begin : g_dd
      always @(posedge clk or negedge reset_n) begin
        if (!reset_n) s_ddram[g] <= 8'h20;
        else if (s_i_clear) s_ddram[g] <= 8'h20;
        else if (s_data && !s_ac_cg && s_wr_cell == g) s_ddram[g] <= db;
      end
    end
  endgenerate

  // CGRAM: not cleared by anything (its power-on content is undefined on the chip; 0 here)
  integer k;
  initial for (k = 0; k < 64; k = k + 1) s_cgram[k] = 5'd0;
  always @(posedge clk) if (s_data && s_ac_cg) s_cgram[s_ac[5:0]] <= db[4:0];

  // ---- what is on the glass ------------------------------------------------
  wire [6:0] s_rd_sum  = {1'b0, rd_column} + {1'b0, s_shift};
  wire [5:0] s_rd_addr = (s_rd_sum >= 7'd40) ? s_rd_sum[5:0] - 6'd40 : s_rd_sum[5:0];  // within the line
  wire [6:0] s_rd_cell = rd_line ? {1'b0, s_rd_addr} + 7'd40 : {1'b0, s_rd_addr};

  always @(posedge clk) begin
    rd_char    <= s_ddram[s_rd_cell];
    rd_cursor  <= !s_ac_cg && (s_wr_cell == s_rd_cell);
    rd_cg_data <= s_cgram[rd_cg_addr];
  end

endmodule

`default_nettype wire
