/**************************************************************************
** PANEL_LCD_SHADOW                                                      **
** A copy of the panel's LCD glass for a picture renderer that runs on   **
** another clock.                                                        **
**                                                                       **
** PANEL_BOARD_1834 answers "which character is at this position" on its **
** own clock. A screen renderer asks on the pixel clock. This module     **
** walks over the 80 positions on the board's clock, again and again,    **
** and writes each character into a small two-clock store; the renderer  **
** reads the store on its clock.                                         **
**                                                                       **
** One round takes 320 clocks. A character the panel chip has just       **
** written is in the store at the latest one round later.                **
**                                                                       **
** A read that falls on the very clock edge at which that cell is being  **
** rewritten can return a mix of the old and the new code. The picture   **
** then shows a wrong row of dots in one cell for one scan line.         **
***************************************************************************/
`default_nettype none

module PANEL_LCD_SHADOW (
    input wire clk,        //! the panel board's clock
    input wire reset_n,    //! 0 = reset

    // to PANEL_BOARD_1834 (its LCD read port)
    output wire       lcd_line,    //! 0 = upper line, 1 = lower line
    output wire [5:0] lcd_column,  //! 0..39
    input  wire [7:0] lcd_char,    //! the character there, one clock after the position

    // to the renderer
    input  wire       rd_clk,      //! the renderer's clock
    input  wire [6:0] rd_addr,     //! {line, column 0..39}
    output reg  [7:0] rd_char      //! the character there, one rd_clk later
);

  reg [7:0] s_store[0:127];

  // Each position is held for four clocks; the answer is taken on the last.
  reg       s_line;
  reg [5:0] s_column;
  reg [1:0] s_phase;

  assign lcd_line   = s_line;
  assign lcd_column = s_column;

  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      s_line   <= 1'b0;
      s_column <= 6'd0;
      s_phase  <= 2'd0;
    end else begin
      s_phase <= s_phase + 2'd1;
      if (s_phase == 2'd3) begin
        if (s_column == 6'd39) begin
          s_column <= 6'd0;
          s_line   <= !s_line;
        end else begin
          s_column <= s_column + 6'd1;
        end
      end
    end
  end

  always @(posedge clk) begin
    if (s_phase == 2'd3) s_store[{s_line, s_column}] <= lcd_char;
  end

  always @(posedge rd_clk) begin
    rd_char <= s_store[rd_addr];
  end

endmodule

`default_nettype wire
