//============================================================================
//! The ND operator panel with the LCD (panel control board 324494, PCB 1834),
//! drawn below the console text in place of term_panel.
//!
//! Part of the board-independent terminal core (Verilog/Terminals/).
//!
//! WHAT IS REAL AND WHAT IS NOT
//!
//!   The LCD window is real: its 2 x 40 characters are what the panel chip's
//!   own program (MC68705P3 ROM, Verilog/OPERATOR-PANEL/circuit/) wrote into
//!   the LCD controller, read here cell by cell through `lcd_addr`/`lcd_char`.
//!
//!   The words around the LCD and on the keys are the print on the panel front
//!   (ND-06.026.1 Figure 60 and the photograph in Code/68705/, shortened to fit
//!   8-pixel cells: CACHE HIT for CACHE HIT RATE, RING for PROTECT RING, INT
//!   for INTERRUPT, PAGE for PAGING, TERM. for TERMINATE, and the level row's
//!   16 numbers as "15 ... 0").
//!
//!   The character SHAPES are the console font, not the dot patterns of the
//!   LCD's own character generator (HD44780, set A00, 5 x 7 dots). Code DBh,
//!   which that set shows as a hollow box and the panel program uses for the
//!   lit part of its two bars, is drawn as a hollow box. A code whose A00
//!   shape is not in the console font (below 20h, 5Ch, 7Eh and above, except
//!   DBh) is drawn as a chequered cell, so that it is seen and not mistaken
//!   for a letter.
//!
//!   Which legend is bright is OUR way of showing the state, taken from the
//!   panel chip's output byte: the upper key legends in normal mode, the lower
//!   ones in service mode (bit 4), LOCAL or REM. (bit 5), LISTEN ON or OFF
//!   (bit 6), LOCK (bit 7). How the board's 16 light bars are wired to that
//!   byte is not traced. RUNNING follows the CPU's run line. The lamps
//!   OPERATING and OPCOM have no known source and are not drawn. A key cap is
//!   drawn reversed while its key is held.
//!
//! Geometry, palette and pipeline depth are those of term_panel, so a board
//! can switch between the two with one multiplexer.
//============================================================================

`default_nettype none

module term_panel_1834 #(
    parameter FONT_FILE = "../font/font8x16.hex",
    parameter integer ORIGIN_X = 80,    //! logical pixels, mode 0
    parameter integer ORIGIN_Y = 420,
    parameter integer ORIGIN_X2 = 160,  //! logical (halved) pixels, mode 1
    parameter integer ORIGIN_Y2 = 440
) (
    input wire clk,                //! pixel clock
    input wire rst_n,              //! async reset, active low

    input wire [11:0] x,           //! visible pixel column
    input wire [11:0] y,           //! visible pixel row
    input wire        mode,        //! 0 = 1x glyphs, 1 = 2x
    input wire        enable,      //! 0 = draw nothing at all
    input wire        frame_tick,  //! one pulse per frame: the state below is taken over on it

    // ---- the LCD glass ---------------------------------------------------
    output wire [6:0] lcd_addr,    //! {line, column 0..39} of the cell wanted
    input  wire [7:0] lcd_char,    //! its character code, one clock after lcd_addr (this clock domain)
    input  wire       lcd_on,      //! the LCD's display-on bit (any clock domain)

    // ---- the panel's state (any clock domain) ------------------------------
    /* verilator lint_off UNUSEDSIGNAL */
    input wire [7:0] out_byte,     //! the panel chip's latched output byte (bits 7..4 are drawn)
    /* verilator lint_on UNUSEDSIGNAL */
    input wire [5:0] keys,         //! the six keys, 1 = held (bit 0 = leftmost)
    input wire       running,      //! CPU running

    output wire       active,      //! this pixel belongs to the panel
    output wire [2:0] colour       //! palette index, the same palette as term_panel
);

  localparam [2:0] C_BLACK   = 3'd0;
  localparam [2:0] C_FASCIA  = 3'd2;   //! the panel's near-black body
  localparam [2:0] C_SILK    = 3'd3;   //! print on the front, white
  localparam [2:0] C_LCD     = 3'd4;   //! LCD ground
  localparam [2:0] C_LCDINK  = 3'd5;   //! LCD dot
  localparam [2:0] C_LIT     = 3'd6;   //! lit legend
  localparam [2:0] C_DARK    = 3'd7;   //! unlit legend

  localparam integer PANEL_COLS = 80;
  localparam integer PANEL_ROWS = 5;

  //! The print on the front, one string per row of 80 cells. In rows 1 and 2
  //! the cells 1..40 are the LCD and are not taken from here.
  localparam [80*8-1:0] ROW0 =
      " UTILIZATION CACHE HIT   RING   INT  PAGE                         TELEFIX LISTEN";
  localparam [80*8-1:0] ROW1 =
      "                                          STOP START STOP | TERM. LOCAL   ON    ";
  localparam [80*8-1:0] ROW2 =
      "                                          STOP MCL   LOAD | OPCOM REM.    OFF   ";
  localparam [80*8-1:0] ROW3 =
      "                         15             0 RUNNING                           LOCK";
  localparam [80*8-1:0] ROW4 =
      "                           ACTIVE LEVEL                                         ";

  //--------------------------------------------------------------------------
  // The state, brought into this clock domain and held for a whole frame
  //--------------------------------------------------------------------------
  //! Bits 3..0 of the output byte (the STOP, MCL, LOAD and OPCOM pulses) are
  //! not drawn: they last a few milliseconds.
  reg [11:0] s_sync_a, s_sync_b;
  reg [11:0] r_state;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_sync_a <= 12'd0;
      s_sync_b <= 12'd0;
      r_state  <= 12'd0;
    end else begin
      s_sync_a <= {lcd_on, running, keys, out_byte[7:4]};
      s_sync_b <= s_sync_a;
      if (frame_tick) r_state <= s_sync_b;
    end
  end
  wire       w_service = r_state[0];
  wire       w_local   = r_state[1];
  wire       w_lis_off = r_state[2];
  wire       w_locked  = r_state[3];
  wire [5:0] w_keys    = r_state[9:4];
  wire       w_running = r_state[10];
  wire       w_lcd_on  = r_state[11];

  //--------------------------------------------------------------------------
  // Which panel cell is this pixel in (as term_panel)
  //--------------------------------------------------------------------------
  wire [11:0] s_lx = mode ? {1'b0, x[11:1]} : x;
  wire [11:0] s_ly = mode ? {1'b0, y[11:1]} : y;
  wire [11:0] s_org_x = mode ? ORIGIN_X2[11:0] : ORIGIN_X[11:0];
  wire [11:0] s_org_y = mode ? ORIGIN_Y2[11:0] : ORIGIN_Y[11:0];
  wire signed [12:0] s_px = $signed({1'b0, s_lx}) - $signed({1'b0, s_org_x});
  wire signed [12:0] s_py = $signed({1'b0, s_ly}) - $signed({1'b0, s_org_y});
  wire s_in_panel = enable &&
                    (s_px >= 0) && (s_px < $signed(13'd640)) &&   // PANEL_COLS * 8
                    (s_py >= 0) && (s_py < $signed(13'd80));      // PANEL_ROWS * 16

  // STAGE 1 - the cell position
  reg [6:0] r1_col;
  reg [2:0] r1_row;
  reg [2:0] r1_pixel_col;
  reg [3:0] r1_pixel_row;
  reg       r1_in_panel;
  always @(posedge clk) begin
    r1_col       <= s_px[9:3];
    r1_row       <= s_py[6:4];
    r1_pixel_col <= s_px[2:0];
    r1_pixel_row <= s_py[3:0];
    r1_in_panel  <= s_in_panel;
  end

  //--------------------------------------------------------------------------
  // What is in that cell
  //--------------------------------------------------------------------------
  wire s_lcd_row = (r1_row == 3'd1) || (r1_row == 3'd2);
  wire s_in_lcd  = s_lcd_row && (r1_col >= 7'd1) && (r1_col <= 7'd40);
  wire [5:0] s_lcd_col = r1_col[5:0] - 6'd1;
  assign lcd_addr = {r1_row == 3'd2, s_lcd_col};

  //! The printed character of a cell: character (79 - column) of the row's string.
  wire [9:0] s_bit = {3'd0, 7'd79 - r1_col} << 3;
  reg  [7:0] s_print;
  always @* begin
    case (r1_row)
      3'd0:    s_print = ROW0[s_bit +: 8];
      3'd1:    s_print = ROW1[s_bit +: 8];
      3'd2:    s_print = ROW2[s_bit +: 8];
      3'd3:    s_print = ROW3[s_bit +: 8];
      default: s_print = ROW4[s_bit +: 8];
    endcase
  end

  //! The six keys, by column: STOP 42-46, START/MCL 47-52, STOP/LOAD 53-57,
  //! TERM./OPCOM 60-65, LOCAL/REM. 66-73, LISTEN ON/OFF 74-79.
  wire s_key1 = (r1_col >= 7'd42) && (r1_col <= 7'd46);
  wire s_key2 = (r1_col >= 7'd47) && (r1_col <= 7'd52);
  wire s_key3 = (r1_col >= 7'd53) && (r1_col <= 7'd57);
  wire s_key4 = (r1_col >= 7'd60) && (r1_col <= 7'd65);
  wire s_key5 = (r1_col >= 7'd66) && (r1_col <= 7'd73);
  wire s_key6 = (r1_col >= 7'd74);
  wire s_upper = (r1_row == 3'd1);

  //! A held key: its cap is drawn reversed. The cap is the key's cells in
  //! rows 1 and 2 without the last one, which keeps two caps apart.
  wire s_cap = s_lcd_row && (
         (s_key1 && w_keys[0] && r1_col != 7'd46) ||
         (s_key2 && w_keys[1] && r1_col != 7'd52) ||
         (s_key3 && w_keys[2] && r1_col != 7'd57) ||
         (s_key4 && w_keys[3] && r1_col != 7'd65) ||
         (s_key5 && w_keys[4] && r1_col != 7'd73) ||
         (s_key6 && w_keys[5] && r1_col != 7'd79));

  //! The colour of the print in this cell.
  reg [2:0] s_ink;
  always @* begin
    s_ink = C_SILK;
    if (s_lcd_row) begin
      if (s_key1 || s_key2 || s_key3 || s_key4) s_ink = (s_upper != w_service) ? C_SILK : C_DARK;
      else if (s_key5)                          s_ink = (s_upper == w_local)   ? C_LIT  : C_DARK;
      else if (s_key6)                          s_ink = (s_upper != w_lis_off) ? C_LIT  : C_DARK;
    end else if (r1_row == 3'd3) begin
      if (r1_col >= 7'd42 && r1_col <= 7'd48) s_ink = w_running ? C_LIT : C_DARK;   // RUNNING
      else if (r1_col >= 7'd76)               s_ink = w_locked  ? C_LIT : C_DARK;   // LOCK
    end
  end

  // STAGE 2 - the printed character, and the flags that belong to the cell.
  // The LCD's character arrives from outside at the same moment.
  reg [7:0] r2_print;
  reg       r2_in_lcd, r2_cap, r2_in_panel;
  reg [2:0] r2_ink, r2_pixel_col;
  reg [3:0] r2_pixel_row;
  always @(posedge clk) begin
    r2_print     <= s_print;
    r2_in_lcd    <= s_in_lcd;
    r2_cap       <= s_cap;
    r2_in_panel  <= r1_in_panel;
    r2_ink       <= s_ink;
    r2_pixel_col <= r1_pixel_col;
    r2_pixel_row <= r1_pixel_row;
  end

  //! How an LCD code is drawn (header): 0 = from the font, 1 = hollow box, 2 = chequered.
  wire [7:0] s_code = !r2_in_lcd ? r2_print : (w_lcd_on ? lcd_char : 8'h20);
  wire [1:0] s_kind = (s_code == 8'hDB)                                       ? 2'd1
                    : (s_code < 8'h20 || s_code == 8'h5C || s_code >= 8'h7E) ? 2'd2
                                                                             : 2'd0;

  wire [7:0] s_font_pixels;
  font_rom #(
      .FONT_FILE(FONT_FILE)
  ) PANELFONT (
      .clk      (clk),
      .char_code({2'b00, s_code[6:0]}),  // page 0, US ASCII
      .row      (r2_pixel_row),
      .pixels   (s_font_pixels)
  );

  // STAGE 3 - beside the font ROM's output register
  reg [1:0] r3_kind;
  reg       r3_in_lcd, r3_cap, r3_in_panel;
  reg [2:0] r3_ink, r3_pixel_col;
  reg [3:0] r3_pixel_row;
  always @(posedge clk) begin
    r3_kind      <= s_kind;
    r3_in_lcd    <= r2_in_lcd;
    r3_cap       <= r2_cap;
    r3_in_panel  <= r2_in_panel;
    r3_ink       <= r2_ink;
    r3_pixel_col <= r2_pixel_col;
    r3_pixel_row <= r2_pixel_row;
  end

  //! The hollow box: rows 3 and 11 are its top and bottom, rows 4..10 its sides.
  wire [7:0] s_box = (r3_pixel_row == 4'd3 || r3_pixel_row == 4'd11) ? 8'h7E
                   : (r3_pixel_row >= 4'd4 && r3_pixel_row <= 4'd10) ? 8'h42
                                                                     : 8'h00;
  wire [7:0] s_chequer = r3_pixel_row[0] ? 8'h55 : 8'hAA;
  wire [7:0] s_glyph = (r3_kind == 2'd1) ? s_box
                     : (r3_kind == 2'd2) ? s_chequer
                                         : s_font_pixels;
  wire s_dot = s_glyph[3'd7 - r3_pixel_col] ^ r3_cap;

  assign active = r3_in_panel;
  assign colour = !r3_in_panel ? C_BLACK
                : r3_in_lcd    ? (s_dot ? C_LCDINK : C_LCD)
                : s_dot        ? r3_ink
                               : C_FASCIA;

endmodule

`default_nettype wire
