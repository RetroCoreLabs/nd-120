//============================================================================
//! Text screen - turns the character RAM into pixels
//!
//! Part of the board-independent terminal core (Verilog/Terminals/).
//!
//! Owns the VGA timing generator, the character RAM read port and the font
//! ROM, and produces one monochrome pixel per pixel clock plus the sync and
//! blanking signals. Colour is applied by the board (12-bit on the Nexys, the
//! framework video mixer on MiSTer) - this module says "ink or paper", which
//! is all a terminal needs and keeps it portable.
//!
//! THE PIPELINE (the part that is easy to get wrong):
//!
//!   t+0  address the character RAM with the cell containing pixel X
//!   t+1  character code is out; address the font ROM with it + the pixel row
//!   t+2  the font's 8-pixel row is out; select bit X[2:0] and emit it
//!
//! So the pixel emitted at time t belongs to the pixel position the counters
//! held at t-2. Everything that must line up with it - de, hsync, vsync and
//! the low 3 bits of x - is delayed by the same two clocks. Delaying sync
//! along with the data (rather than compensating the address) keeps the whole
//! frame internally consistent; it shifts the image 2 pixels, which no monitor
//! and no human can see.
//!
//! Hardware scrolling: the visible top line is `top_row`, not row 0. Scrolling
//! is then one register increment instead of moving 1920 words, and the screen
//! is a ring. terminal_ctrl owns that register and clears the newly exposed
//! line.
//!
//! Written 27-AUG-2026.
//============================================================================

`default_nettype none

module text_screen #(
    parameter integer COLS        = 80,
    parameter integer ROWS        = 24,
    parameter integer CELL_W      = 8,
    parameter integer CELL_H      = 16,
    parameter integer AWIDTH      = 11,
    //! Which font page a cell's graphics-attribute bit (RAM bit 12) selects.
    //! 2 = TDV2200 character set 2 (TDV build - reached by both ESC 6 and SS2),
    //! 3 = DEC Special Graphics (VT100 build) - the two builds never run at
    //! once, so this is fixed per instantiation, not a runtime signal. See
    //! terminal_top.v's select, and font/make_font.py for why the TDV set is
    //! on the proven-present page 2, not page 3.
    parameter integer GFX_PAGE    = 2,
    //! 1 = draw as the TDV 2200/9 S does (the TDV build). Then:
    //!   - glyphs come from font_rom_tdv, the terminal's own character ROM
    //!     U63 block 0 dot for dot (GFX_PAGE and font_rom are not used);
    //!   - the U63 block comes from attribute bits 7-6; `national` is not
    //!     used (the national letters are stored, not drawn, as the 9 S
    //!     stores them - see terminal_ctrl_tdv);
    //!   - underline and the line cursor sit on scan line 11, the cursor
    //!     shape is CURSOR_BLOCK, and blink follows the board's attribute
    //!     PROM (RetroCore TdvDisplay.cs, from U55).
    //! 0 = the VT100 build, exactly as before.
    parameter integer TDV          = 0,
    //! TDV only. 1 = block cursor: the whole cell inverted, steady. 0 = line
    //! cursor: scan line 11 inverted, shown while the blink phase is LOW
    //! (TdvDisplay.cs). On the real terminal a set-up switch picks it.
    parameter integer CURSOR_BLOCK = 0,
    //! Where the character grid sits inside the visible area. 80x25 of 8x16 is
    //! 640x400; centred in 800x600 that is (800-640)/2 = 80, (600-400)/2 = 100.
    parameter integer ORIGIN_X    = 80,
    parameter integer ORIGIN_Y    = 100,
    parameter         FONT_FILE   = "../font/font8x16.hex",

    // VGA mode - defaults are 800x600@60 from a 40.000 MHz pixel clock
    parameter integer H_VISIBLE     = 800,
    parameter integer H_FRONT_PORCH = 40,
    parameter integer H_SYNC        = 128,
    parameter integer H_BACK_PORCH  = 88,
    parameter integer V_VISIBLE     = 600,
    parameter integer V_FRONT_PORCH = 1,
    parameter integer V_SYNC        = 4,
    parameter integer V_BACK_PORCH  = 23,

    // Mode 1: 1920x1080@60 CVT-REDUCED BLANKING, glyphs doubled to 16x32.
    //
    // Reduced blanking, not the CEA-861 timings, and the reason is timing not
    // taste. Same visible 1920x1080, but 2080x1111 total instead of 2200x1125,
    // so 60 Hz needs 139.7 MHz instead of 148.5. The design was 0.171 ns short
    // at 148.5 after two rounds of pipelining; the lower clock buys 0.48 ns of
    // budget without touching the logic again. CVT-RB is a standard mode.
    parameter integer H2_VISIBLE     = 1920,
    parameter integer H2_FRONT_PORCH = 48,
    parameter integer H2_SYNC        = 32,
    parameter integer H2_BACK_PORCH  = 80,
    parameter integer V2_VISIBLE     = 1080,
    parameter integer V2_FRONT_PORCH = 3,
    parameter integer V2_SYNC        = 5,
    parameter integer V2_BACK_PORCH  = 23
) (
    input wire clk,    //! pixel clock
    input wire rst_n,  //! async reset, active low

    // Character RAM read port
    output wire [AWIDTH-1:0] ram_raddr,
    input  wire [      15:0] ram_rdata,

    // Screen state, driven by terminal_ctrl
    //! VT100 build only. Font page. 0 = US / ISO 646 IRV, 1 = Norwegian
    //! (NS 4551-1). It changes what six existing byte values LOOK like - it
    //! does not add characters. A cell whose graphics attribute bit is set
    //! overrides this and reads the GFX_PAGE font page (page 2 = TDV set 2,
    //! page 3 = DEC) instead. Not used by the TDV build (TDV = 1): there the
    //! national letters are stored by terminal_ctrl_tdv, as the 9 S does.
    input wire       national,

    //! DECSCNM - reverse the whole screen (ink and paper swap everywhere).
    input wire       rev_screen,
    //! Blink phase from terminal_ctrl; cells with the blink attribute show
    //! their glyph only while this is high.
    input wire       blink_on,

    //! Video mode. 0 = the H_*/V_* parameters at 1x glyphs; 1 = the H2_*/V2_*
    //! parameters at 2x glyphs. MUST be switched together with the pixel clock.
    //!
    //! WHY THE GLYPHS SCALE WITH IT. The grid is a FIXED 80x25 cells, so at 1x
    //! it is always 640x400 pixels no matter how big the screen is. Raising the
    //! resolution alone therefore makes the text SMALLER - a 640x400 island in
    //! a 1920x1080 field. Doubling the glyphs turns that into 1280x800, which
    //! is a sensible size on a 1080p panel. It costs nothing: the same font ROM
    //! is read, each pixel and each row simply lasts twice as long.
    input wire       mode,

    input wire [7:0] top_row,       //! which stored row is displayed at the top
    input wire [7:0] cursor_col,
    input wire [7:0] cursor_row,    //! cursor position in SCREEN coordinates
    input wire       cursor_enable, //! draw the cursor at all

    // Video out
    output wire pixel,      //! 1 = ink, 0 = paper
    //! 1 = this ink is LOW INTENSITY (the U55 LOWINT output, attribute 2 on
    //! the TDV build). Same alignment as `pixel`. Always 0 in the VT100
    //! build. The board draws such ink at a lower brightness.
    output wire dim,
    output wire hsync,
    output wire vsync,
    output wire de,         //! display enable, already aligned with `pixel`
    //! The two halves of `de`, same alignment. MiSTer wants only `de`; the
    //! MiSTer2MEGA65 framework wants hblank and vblank SEPARATELY (its analog
    //! path's video mixer derives its own de from them). Added 02-SEP-2026
    //! for the MEGA65 glue; every other user leaves them unconnected.
    output wire hblank,
    output wire vblank,
    output wire frame_end,  //! one pulse per frame, un-delayed (for blink)

    //! The raw pixel counters, un-delayed. Anything else drawing on this screen
    //! (the operator panel) works from these and applies the SAME two clocks of
    //! delay, which is how the two stay aligned without either knowing about
    //! the other.
    output wire [11:0] x_raw,
    output wire [11:0] y_raw
);

  wire [11:0] s_x;
  wire [11:0] s_y;

  assign x_raw = s_x;
  assign y_raw = s_y;
  wire        s_hsync_raw;
  wire        s_vsync_raw;
  wire        s_de_raw;
  wire        s_hblank_raw;
  wire        s_vblank_raw;

  vga_timing #(
      .H_VISIBLE    (H_VISIBLE),
      .H_FRONT_PORCH(H_FRONT_PORCH),
      .H_SYNC       (H_SYNC),
      .H_BACK_PORCH (H_BACK_PORCH),
      .V_VISIBLE    (V_VISIBLE),
      .V_FRONT_PORCH(V_FRONT_PORCH),
      .V_SYNC       (V_SYNC),
      .V_BACK_PORCH (V_BACK_PORCH),
      .H2_VISIBLE    (H2_VISIBLE),
      .H2_FRONT_PORCH(H2_FRONT_PORCH),
      .H2_SYNC       (H2_SYNC),
      .H2_BACK_PORCH (H2_BACK_PORCH),
      .V2_VISIBLE    (V2_VISIBLE),
      .V2_FRONT_PORCH(V2_FRONT_PORCH),
      .V2_SYNC       (V2_SYNC),
      .V2_BACK_PORCH (V2_BACK_PORCH)
  ) TIMING (
      .clk      (clk),
      .rst_n    (rst_n),
      .mode     (mode),
      .x        (s_x),
      .y        (s_y),
      .hsync    (s_hsync_raw),
      .vsync    (s_vsync_raw),
      .de       (s_de_raw),
      .hblank   (s_hblank_raw),
      .vblank   (s_vblank_raw),
      .line_end (),
      .frame_end(frame_end)
  );

  //--------------------------------------------------------------------------
  // Stage 0 - which cell does pixel (s_x, s_y) belong to
  //--------------------------------------------------------------------------

  // Position inside the character grid. Signed compare against the origin, so
  // the border around the grid is simply "outside".
  //! Centre the grid for whichever mode is running. Computed, never written
  //! down - the same lesson as the 108-vs-100 bug that shipped in terminal_top:
  //! a hand-maintained origin goes stale the moment anything around it changes.
  localparam integer ORIGIN2_X = (H2_VISIBLE - COLS * CELL_W * 2) / 2;

  //! NOT centred vertically, unlike mode 0, and that is deliberate.
  //!
  //! Centring 800 rows of text in 1080 leaves 140 above and 140 below - which
  //! in the panel's halved coordinates is only 70 logical rows, and the panel
  //! needs 80. It was therefore drawn past the bottom of the screen and simply
  //! disappeared at 1080p while working fine at 800x600.
  //!
  //! Sitting the text at y=40 leaves 240 physical rows underneath: the panel
  //! takes 160 of them and 40 remain as a bottom margin.
  localparam integer ORIGIN2_Y = 40;

  wire [11:0] s_origin_x = mode ? ORIGIN2_X[11:0] : ORIGIN_X[11:0];
  wire [11:0] s_origin_y = mode ? ORIGIN2_Y[11:0] : ORIGIN_Y[11:0];

  wire signed [12:0] s_grid_x = $signed({1'b0, s_x}) - $signed({1'b0, s_origin_x});
  wire signed [12:0] s_grid_y = $signed({1'b0, s_y}) - $signed({1'b0, s_origin_y});

  wire s_in_grid = (s_grid_x >= 0) && (s_grid_x < (mode ? COLS*CELL_W*2 : COLS*CELL_W)) &&
                   (s_grid_y >= 0) && (s_grid_y < (mode ? ROWS*CELL_H*2 : ROWS*CELL_H));

  wire [11:0] s_gx = s_grid_x[11:0];
  wire [11:0] s_gy = s_grid_y[11:0];

  wire [7:0] s_col;
  wire [7:0] s_screen_row;
  wire [3:0] s_pixel_row;
  //! Dot within the cell, 0..CELL_W-1. Four bits so a 9-dot TDV cell fits.
  wire [3:0] s_pixel_col;

  generate
    if (CELL_W == 8 && CELL_H == 16) begin : g_cell_shift
      //! At 2x, every cell is 16x32 instead of 8x16, so the divide moves up one bit
      //! and the font is indexed with the position SHIFTED RIGHT - which is the
      //! whole of pixel doubling: each font pixel is read twice in a row, and each
      //! font row is read on two consecutive scan lines.
      assign s_col        = mode ? s_gx[11:4] : s_gx[11:3];
      assign s_screen_row = mode ? s_gy[11:5] : s_gy[11:4];
      assign s_pixel_row  = mode ? s_gy[4:1]  : s_gy[3:0];
      assign s_pixel_col  = {1'b0, (mode ? s_gx[3:1] : s_gx[2:0])};
    end else begin : g_cell_count
      //! A cell that is not 8x16 - the TDV's 9x14 (8 dots and a blank ninth
      //! column, 14 scan lines) or 8x14 - cannot be cut out of the pixel
      //! position with shifts, and a divide by 9 or 14 for every pixel is far
      //! too slow at 140 MHz. So the cell and the dot inside it are COUNTED:
      //!
      //! Across: r_h* hold the position of the NEXT pixel. On the first pixel
      //! of the grid (s_grid_x == 0) the current position is forced to 0, so
      //! this works with the grid starting at x = 0 too (the MEGA65 does).
      //! At 2x each dot lasts two pixels (r_hsub).
      //!
      //! Down: r_v* are set on the SECOND-LAST clock of a line for the line
      //! that comes next. One clock before line_end, because the row base
      //! below (s_row_base) is registered from them: set on line_end, the
      //! first pixel of a grid that starts at x = 0 would still read the old
      //! row (text_screen_tdv_tb's corner DUT found exactly that).
      //! The next line is the grid's first when the frame ends and the grid
      //! starts at y = 0, or when this line is the one just above the grid.
      //! At 2x each scan line lasts two lines (r_vsub).
      reg [7:0] r_hcol;
      reg [3:0] r_hdot;
      reg       r_hsub;
      reg [7:0] r_vrow;
      reg [3:0] r_vscan;
      reg       r_vsub;

      wire       h_start = (s_grid_x == 13'sd0);
      wire [7:0] c_hcol  = h_start ? 8'd0 : r_hcol;
      wire [3:0] c_hdot  = h_start ? 4'd0 : r_hdot;
      wire       c_hsub  = h_start ? 1'b0 : r_hsub;

      localparam integer H_TOTAL1 = H_VISIBLE + H_FRONT_PORCH + H_SYNC + H_BACK_PORCH;
      localparam integer H_TOTAL2 = H2_VISIBLE + H2_FRONT_PORCH + H2_SYNC + H2_BACK_PORCH;
      localparam integer V_TOTAL1 = V_VISIBLE + V_FRONT_PORCH + V_SYNC + V_BACK_PORCH;
      localparam integer V_TOTAL2 = V2_VISIBLE + V2_FRONT_PORCH + V2_SYNC + V2_BACK_PORCH;
      wire v_step      = (s_x == (mode ? H_TOTAL2[11:0] - 12'd2 : H_TOTAL1[11:0] - 12'd2));
      wire v_last_line = (s_y == (mode ? V_TOTAL2[11:0] - 12'd1 : V_TOTAL1[11:0] - 12'd1));
      wire v_next_start = v_last_line ? (s_origin_y == 12'd0)
                                      : (s_grid_y == -13'sd1);

      always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          r_hcol <= 8'd0; r_hdot <= 4'd0; r_hsub <= 1'b0;
        end else if (mode && !c_hsub) begin
          r_hcol <= c_hcol; r_hdot <= c_hdot; r_hsub <= 1'b1;
        end else begin
          r_hsub <= 1'b0;
          if (c_hdot == CELL_W - 1) begin
            r_hdot <= 4'd0;
            r_hcol <= c_hcol + 8'd1;
          end else begin
            r_hdot <= c_hdot + 4'd1;
            r_hcol <= c_hcol;
          end
        end
      end

      always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          r_vrow <= 8'd0; r_vscan <= 4'd0; r_vsub <= 1'b0;
        end else if (v_step) begin
          if (v_next_start) begin
            r_vrow <= 8'd0; r_vscan <= 4'd0; r_vsub <= 1'b0;
          end else if (mode && !r_vsub) begin
            r_vsub <= 1'b1;
          end else begin
            r_vsub <= 1'b0;
            if (r_vscan == CELL_H - 1) begin
              r_vscan <= 4'd0;
              r_vrow  <= r_vrow + 8'd1;
            end else begin
              r_vscan <= r_vscan + 4'd1;
            end
          end
        end
      end

      assign s_col        = c_hcol;
      assign s_pixel_col  = c_hdot;
      assign s_screen_row = r_vrow;
      assign s_pixel_row  = r_vscan;
    end
  endgenerate

  // Hardware scroll: screen row N is stored row (top_row + N) mod ROWS.
  wire [8:0] s_sum_row    = {1'b0, top_row} + {1'b0, s_screen_row};
  wire [7:0] s_stored_row = (s_sum_row >= ROWS) ? (s_sum_row[7:0] - ROWS[7:0])
                                                : s_sum_row[7:0];

  // address = stored_row * COLS + col. COLS is 80 = 64 + 16, so the multiply is
  // two shifts and an add - no DSP, no multiplier inferred.
  //
  // THE ROW HALF IS REGISTERED, and that is what makes 148.4 MHz reachable.
  // Done in one lump this was the critical path of the whole design:
  //
  //   Source: TIMING/s_vcount_reg[1] -> Dest: CHARRAM address
  //   Data Path Delay: 7.623 ns   Logic Levels: 11 (CARRY4=7)
  //   Slack: -1.696 ns   (budget 6.737 ns)
  //
  // Subtracting the origin, deriving the text row, adding top_row, wrapping it
  // and multiplying by 80 is seven carry chains - and all of it recomputed for
  // every pixel, when the row only changes once every 16 SCANLINES.
  //
  // Registering it is free of artefacts because of WHEN y changes: the vertical
  // counter advances at the end of a line, during horizontal blanking, which is
  // hundreds of clocks before the next visible pixel. The register has long
  // settled by the time `de` rises. What is left in the per-pixel path is one
  // adder.
  reg [AWIDTH-1:0] s_row_base;
  always @(posedge clk) s_row_base <= ({s_stored_row, 6'b0} + {s_stored_row, 4'b0});

  assign ram_raddr = s_row_base + {{(AWIDTH-8){1'b0}}, s_col};

  //--------------------------------------------------------------------------
  // Stage 1 - character code out of the RAM, into the font ROM
  //--------------------------------------------------------------------------

  reg [3:0] s_pixel_row_d1;
  always @(posedge clk) s_pixel_row_d1 <= s_pixel_row;

  wire [7:0] s_font_pixels;

  //! WHICH FONT PAGE. The ROM holds four 128-glyph pages: page 0 is US /
  //! ISO 646 IRV, page 1 the Norwegian variant (six bytes draw AE OE AA
  //! ae oe aa and the currency sign instead of [ \ ] { | } and $ - see the
  //! long note in font/make_font.py), page 2 the DEC Special Graphics set
  //! the VT100 build draws boxes with, page 3 the TDV2200 character set 2 the
  //! TDV build draws boxes with. The cell's graphics attribute (bit 12, set
  //! by terminal_ctrl(_tdv) from its own charset state at write time) wins
  //! over `national`: a line-drawing cell is line drawing on both layouts.
  //! GFX_PAGE picks 2 or 3 - fixed per build, see the parameter comment.
  //!
  //! Bit 7 of the stored character is REPLACED, not ORed: the ND-120 is 7-bit,
  //! so bit 7 carries no information, and replacing it means a stray high byte
  //! cannot land on the wrong page.
  wire [1:0] s_font_page = ram_rdata[12] ? GFX_PAGE[1:0] : {1'b0, national};

  //! TDV CELL FORMAT: the cell holds the 9 S's own two
  //! bytes, {attribute[7:0], character[7:0]}, exactly as the real terminal
  //! stores them (spec host-sequences.json; RetroCore facts file: the 9 S
  //! attribute RAM is 8 bits). Character bit 7 is character set 2 (U63
  //! 0x80-0xFF): SS2 stores 'a' as E1. The attribute's low four bits go to
  //! the attribute PROM U55 below. Its bits 7-6 pick the U63 block (see
  //! font_rom_tdv): the national letters are stored by terminal_ctrl_tdv
  //! with attribute 40 and drawn from block 1, as the 9 S stores them (its
  //! national table at U93 2A2C). Which board signal selects the block is
  //! not on a schematic we have; that it is bits 7-6 is read from the
  //! firmware and the ROM contents together (font/tdv2200_u63_from_rom.py).
  //! Attribute bits 5-4 are stored and draw nothing here; what they do on
  //! the real board is not known.
  //!
  //! The NATIONAL letters are no longer swapped here. Until the national
  //! table moved to the store side, this stage drew six 7-bit codes
  //! (5B-5D, 7B-7D) as U63 block 0 letters when `national` was set; the
  //! 9 S itself never stores those codes for a Norwegian letter, so on the
  //! TDV build `national` is not used in this module any more (it reaches
  //! terminal_ctrl_tdv as the Nationality set-up instead). Bits 8-12 do not
  //! mean reverse/bold/underline/blink/graphics on this build; the VT100
  //! build keeps that layout.
  wire s_tdv_set2 = ram_rdata[7];

  generate
    if (TDV != 0) begin : g_font_tdv
      font_rom_tdv FONT (
          .clk   (clk),
          .page  (ram_rdata[15:14]),
          .gfx   (s_tdv_set2),
          .code  (ram_rdata[6:0]),
          .scan  (s_pixel_row_d1),
          .pixels(s_font_pixels)
      );
    end else begin : g_font_vga
      font_rom #(
          .FONT_FILE(FONT_FILE)
      ) FONT (
          .clk      (clk),
          .char_code({s_font_page, ram_rdata[6:0]}),
          .row      (s_pixel_row_d1),
          .pixels   (s_font_pixels)
      );
    end
  endgenerate

  //--------------------------------------------------------------------------
  // Delay lines - everything that must meet the pixel two clocks downstream
  //--------------------------------------------------------------------------

  reg [1:0] s_de_dly, s_hsync_dly, s_vsync_dly, s_in_grid_dly;
  reg [1:0] s_hblank_dly, s_vblank_dly;
  reg [3:0] s_pixel_col_d1, s_pixel_col_d2;
  //! Per-cell attributes. They arrive WITH the character code, one stage
  //! later than everything else, so they need one register to reach the
  //! output while the rest need two.
  reg s_reverse_d2, s_under_d2, s_blink_d2;
  reg [3:0] s_pixel_row_d2;  //! for the underline - drawn at one fixed row
  reg [1:0] s_cursor_dly;    //! this cell is the cursor cell

  // Is the cell being fetched at stage 0 the cursor cell? Compared in SCREEN
  // coordinates, so the cursor stays put when the screen scrolls under it.
  wire s_is_cursor_cell = cursor_enable && s_in_grid &&
                          (s_col == cursor_col) && (s_screen_row == cursor_row);

  always @(posedge clk) begin
    s_de_dly       <= {s_de_dly[0], s_de_raw};
    s_hsync_dly    <= {s_hsync_dly[0], s_hsync_raw};
    s_vsync_dly    <= {s_vsync_dly[0], s_vsync_raw};
    s_hblank_dly   <= {s_hblank_dly[0], s_hblank_raw};
    s_vblank_dly   <= {s_vblank_dly[0], s_vblank_raw};
    s_in_grid_dly  <= {s_in_grid_dly[0], s_in_grid};
    s_cursor_dly   <= {s_cursor_dly[0], s_is_cursor_cell};
    s_pixel_col_d1 <= s_pixel_col;
    s_pixel_col_d2 <= s_pixel_col_d1;
    s_reverse_d2   <= ram_rdata[8];
    s_under_d2     <= ram_rdata[10];
    s_blink_d2     <= ram_rdata[11];
    s_pixel_row_d2 <= s_pixel_row_d1;
  end

  //--------------------------------------------------------------------------
  // Stage 2 - pick the pixel out of the font row
  //--------------------------------------------------------------------------

  // MSB is the leftmost pixel, so column 0 selects bit 7. Dots 8 and up (the
  // TDV's blank ninth column) draw nothing from the glyph.
  wire s_glyph_bit_1 = !s_pixel_col_d2[3] && s_font_pixels[3'd7 - s_pixel_col_d2[2:0]];

  //! DOUBLE WIDTH (TDV attribute 0E, ELONG = bit 0 of the attribute PROM
  //! U55). Drawn AS RETROCORE'S PICTURE SHOWS IT (spec picture
  //! attr-double-width.png), NOT CHECKED AGAINST THE BOARD: the cells go
  //! in pairs, an even column (counted from 0) and the odd one after it.
  //! The character of the even cell is drawn over both, each dot twice;
  //! the character of the odd cell (a space, as the firmware stores it) is
  //! not drawn. The 9 S firmware always puts the characters of a
  //! double-width line in the even cells (U32 959F: column 2c - 1 from 1).
  //! The board halves the dot clock for such a cell (schematic, U79 / U87);
  //! which cell of a pair it loads is not established (BUGS.md T1.13).
  //! With a 9-dot cell the pair is 18 dots: 16 from the glyph, 2 blank.
  //! GUESS, NOT VALIDATED: an odd cell with attribute 0E beside an even
  //! cell without it shows the second half of that cell's character.
  reg       s_col0_d1, s_col0_d2;   //! the column is odd
  reg [7:0] s_font_hold;            //! the font row of the even cell before
  always @(posedge clk) begin
    s_col0_d1 <= s_col[0];
    s_col0_d2 <= s_col0_d1;
    if (!s_col0_d2) s_font_hold <= s_font_pixels;
  end
  //! The dot of the pair, 0 to 2 x CELL_W - 1, and the glyph dot under it.
  wire [4:0] s_pair_dot  = (s_col0_d2 ? CELL_W[4:0] : 5'd0) + {1'b0, s_pixel_col_d2};
  wire [3:0] s_wide_dot  = s_pair_dot[4:1];
  wire [7:0] s_wide_row  = s_col0_d2 ? s_font_hold : s_font_pixels;
  wire       s_glyph_bit_2 = !s_wide_dot[3] && s_wide_row[3'd7 - s_wide_dot[2:0]];
  wire       s_elong;
  wire       s_glyph_bit = s_elong ? s_glyph_bit_2 : s_glyph_bit_1;

  //! Underline: force pixel row 14 to ink - below the baseline of every glyph
  //! in the shipped font, the same row the VT100 used relative to its cell.
  //! Blink: while the phase is low the glyph (underline included) is hidden;
  //! reverse and the cursor still show, so a blinking reverse cell blinks
  //! between reverse-space and reverse-glyph, as a real terminal does.
  wire s_vt_glyph_pixel = (s_glyph_bit | (s_under_d2 && s_pixel_row_d2 == 4'd14))
                          && (!s_blink_d2 || blink_on);

  // Reverse video (per cell and DECSCNM whole-screen) and the cursor are all
  // "swap ink and paper". Doing the cursor this way means it works on top of
  // any character, needs no separate shape, and costs one XOR.
  wire s_vt_invert = s_reverse_d2 ^ s_cursor_dly[1] ^ rev_screen;

  //! TDV: the attribute PROM U55 itself (rtl/tdv_attr_prom.v, generated
  //! from the dump) decides, per cell and scan line, whether the dots are
  //! shown, inverted and at full or low intensity - underline, blink,
  //! inverse, invisible and both cursor shapes all come out of its table,
  //! as on the board (RetroCore TdvDisplay.cs, Render and PaintDots).
  //! It is addressed at stage 1 with the cell's attribute, the same time
  //! the font ROM is, and its registered output meets the font row at
  //! stage 2. VON (video on) is always 1: STX/ETX video off is not
  //! modelled. ELONG (double width, attribute E): see s_glyph_bit_2.
  //! The inversion covers the blank ninth column as well (an inverted
  //! cell) - GUESS, NOT MEASURED: RetroCore does not draw the ninth dot.
  localparam [3:0] TDV_UNDERLINE_SCAN = 4'd11;  //! UNLIEN (TdvDisplay.UnderlineScan)
  wire [3:0] s_u55_data;
  generate
    if (TDV != 0) begin : g_u55
      tdv_attr_prom U55 (
          .clk (clk),
          .addr({(CURSOR_BLOCK != 0) ? 1'b1 : 1'b0,         // BKCUR
                 1'b1,                                      // VON
                 !s_cursor_dly[0],                          // /CURSEN
                 (s_pixel_row_d1 == TDV_UNDERLINE_SCAN),    // UNLIEN
                 ram_rdata[11:8],                           // attribute bits 3-0
                 blink_on}),                                // BLKFRQ
          .data(s_u55_data)
      );
    end else begin : g_no_u55
      assign s_u55_data = 4'b1100;  // unused in the VT100 build
    end
  endgenerate

  assign s_elong     = (TDV != 0) && s_u55_data[0];
  wire s_u55_invert  = s_u55_data[1];
  wire s_u55_visible = s_u55_data[2];
  wire s_u55_normal  = s_u55_data[3];

  wire s_tdv_glyph_pixel = (s_glyph_bit && s_u55_visible) ^ s_u55_invert;
  wire s_tdv_invert      = rev_screen;

  wire s_glyph_pixel = (TDV != 0) ? s_tdv_glyph_pixel : s_vt_glyph_pixel;
  wire s_invert      = (TDV != 0) ? s_tdv_invert      : s_vt_invert;

  assign pixel = s_in_grid_dly[1] ? (s_glyph_pixel ^ s_invert) : 1'b0;
  assign dim   = (TDV != 0) && s_in_grid_dly[1] && !s_u55_normal;
  assign de    = s_de_dly[1];
  assign hsync = s_hsync_dly[1];
  assign vsync = s_vsync_dly[1];
  assign hblank = s_hblank_dly[1];
  assign vblank = s_vblank_dly[1];

endmodule

`default_nettype wire
