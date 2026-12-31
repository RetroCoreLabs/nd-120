/**************************************************************************
** ND operator panel (panel control board ND-324494, PCB 1834)           **
** PANEL_BOARD_1834                                                      **
** The panel board as seen from its plugs: the display lines DP~5..1 of  **
** the CPU board's A plug in, the six keys and the key switch in, the    **
** 2 x 40 LCD and one output byte out.                                   **
**                                                                       **
** Inside: the chip MC68705P3 with its own ROM (PANEL_68705_P3), the LCD **
** controller (HD44780_2X40), a 64-word frame store and the output       **
** latch.                                                                **
**                                                                       **
** HOW THE WIRING BETWEEN THE PLUGS AND THE CHIP WAS FOUND                **
** No schematic of PCB 1834 exists and no board was traced. The wiring   **
** here is the one that makes the two ROMs work together: the frames the **
** CPU-board chip's ROM (MC68705U3) sends come out as the right picture  **
** on the LCD when the panel chip's ROM runs on this wiring              **
** (sim/PANEL_BOARD_1834_tb.v). It is proven by behaviour, not read off  **
** the board: a replica of the real PCB cannot be built from this file.  **
**                                                                       **
** What the two ROMs fix (Code/68705/P3/P3-COMPLETE.MD sections 6, 9;    **
** Code/68705/U3/U3-COMPLETE.MD, routine 0x04A7):                        **
**  - The sender holds its five display pins high between frames. In a   **
**    frame DISP1 is low for the whole frame, DISP5 gives 64 rising      **
**    edges and DISP4/3/2 carry one bit each per edge. The 7406 on the   **
**    CPU board inverts: DP~1 is HIGH for the whole frame, the data is   **
**    valid at the FALLING edge of DP~5.                                 **
**  - The receiver waits for its INT pin to be high, then for it to be   **
**    low, and only then reads 64 words: port A first, then a low-high   **
**    pulse on PC1, 64 times; a pin that is high is a 0 bit.             **
**  So: INT = DP~1 (high while a frame comes in); a store of 64 words    **
**  takes DP~4/3/2 at each falling edge of DP~5 and shows its oldest     **
**  word on PA0/PA1/PA2 (PA0 = DP~4 = channel 1, PA1 = DP~3 = channel 2, **
**  PA2 = DP~2 = channel 3, line levels as they are); a FALLING edge of  **
**  PC1 steps to the next word. It cannot be the rising edge: when a     **
**  frame is announced the ROM first takes PC1 from low to high (0x0272) **
**  and reads the first word after that, so a step on that edge loses    **
**  one word of every frame (tried: the picture comes out wrong). The    **
**  board has a 64 x 4 FIFO chip (CY7C401), which fits this.             **
**  - Port A is shared (the ROM reads the keys with PC1 low and the      **
**    frame with PC1 high): PC1 low = keys on PA5..PA0, 1 = pressed;     **
**    PC1 high = frame word on PA2..PA0 and the key-switch lock line on  **
**    PA3 (1 = locked).                                                  **
**  - The output byte is port B at the rising edge of PC0. Bits (set by  **
**    the ROM): 0 STOP, 1 MCL, 2 LOAD, 3 OPCOM, 4 service mode, 5 LOCAL, **
**    6 LISTEN OFF, 7 locked.                                            **
**                                                                       **
** ASSUMED, NOT KNOWN: a pin of ports B and C that the chip does not     **
** drive (all of them from RESET until the program sets the direction    **
** registers, its first two instructions) is read as high by the board.  **
** With that the latch, the store and the LCD see no edge before the     **
** program's own first write. What the real latch holds between power-on **
** and that first write (18 instructions) is not known; here it is 0.    **
**                                                                       **
** SEEN WITH THE WHOLE MACHINE IN THE SIMULATOR (the Verilog of the      **
** CPU-board chip sending, one frame every 20 ms):                       **
**  - Each frame, the store is empty when the next one starts; the LCD   **
**    is what the panel ROM draws from the same frames in the emulator.  **
**  - The first frame after power-on is read one word off. The CPU board **
**    sends frames while the panel chip is still in its start-up wait    **
**    (0.7 s); the store keeps the first one. After the wait the ROM     **
**    takes PC1 low once without reading a frame, which drops one word,  **
**    so its first read gets 63 old words and one new: one wrong picture **
**    and the 'locked' bit of the output byte high, both for one frame   **
**    period (20 ms). Whether the real board does this too is not known. **
**  - Frames must not come faster than the panel ROM reads them (it      **
**    takes about 5 ms to take a frame out and 15 ms in all): a frame    **
**    that starts while the ROM is taking words out is mixed into the    **
**    one being read, and the store never lines up again.                **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/

`default_nettype none

module PANEL_BOARD_1834 (
    input wire clk,
    input wire reset_n,       //! power-on reset of the board: 0 = reset
    input wire cyc_en,        //! one pulse per processor cycle of the panel chip

    input wire [4:0] dp_5_1_n,  //! A plug C29..C25: DP~5 (frame clock), DP~4, DP~3, DP~2 (channels 1, 2, 3), DP~1 (high during a frame)

    input wire [5:0] keys,      //! the six keys, 1 = pressed: bit 0 STOP, 1 START/MCL, 2 LOAD, 3 OPCOM, 4 LOCAL/REM., 5 LISTEN ON/OFF
    input wire       lock,      //! key switch: 1 = locked
    input wire       pa6,       //! panel chip pin PA6: 1 = Telefix in use (LOCAL/REM. and LISTEN keys work only then)
    input wire       pa7,       //! panel chip pin PA7: 1 = START is ignored
    input wire       timer_pin, //! panel chip pin TIMER

    output reg [7:0] out_byte,  //! the latched output byte (header)

    // the LCD glass, for a renderer (HD44780_2X40)
    input  wire       lcd_line,
    input  wire [5:0] lcd_column,
    output wire [7:0] lcd_char,
    output wire       lcd_cursor,
    output wire       lcd_on,

    output wire fault           //! the panel chip met an opcode that is not modelled, or the LCD a function set that is not
);

  wire [7:0] s_pb_out, s_pb_dir;
  wire [3:0] s_pc_out, s_pc_dir;
  // a pin the chip does not drive is read as high (header: assumed)
  wire [7:0] s_pb = s_pb_out | ~s_pb_dir;
  wire [3:0] s_pc = s_pc_out | ~s_pc_dir;
  wire       s_pc0 = s_pc[0];
  wire       s_pc1 = s_pc[1];

  // ---- the display lines, taken into this clock -----------------------------
  reg [4:0] s_dp_a, s_dp_b;
  reg       s_dp5_c;         // DP~5 one clock before s_dp_b
  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      s_dp_a <= 5'b00000;
      s_dp_b <= 5'b00000;
      s_dp5_c <= 1'b0;
    end else begin
      s_dp_a <= dp_5_1_n;
      s_dp_b <= s_dp_a;
      s_dp5_c <= s_dp_b[4];
    end
  end
  wire s_dp5_fall = s_dp5_c && !s_dp_b[4];

  // ---- the frame store: 64 words of three bits ------------------------------
  reg [2:0] s_store[0:63];
  reg [5:0] s_wr, s_rd;
  reg [6:0] s_count;
  reg       s_pc1_d;
  wire      s_pc1_fall = !s_pc1 && s_pc1_d;
  wire      s_push = s_dp5_fall && (s_count != 7'd64);
  wire      s_pop  = s_pc1_fall && (s_count != 7'd0);

  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      s_wr    <= 6'd0;
      s_rd    <= 6'd0;
      s_count <= 7'd0;
      s_pc1_d <= 1'b1;
    end else begin
      s_pc1_d <= s_pc1;
      if (s_push) s_wr <= s_wr + 6'd1;
      if (s_pop) s_rd <= s_rd + 6'd1;
      if (s_push && !s_pop) s_count <= s_count + 7'd1;
      else if (s_pop && !s_push) s_count <= s_count - 7'd1;
    end
  end
  always @(posedge clk) if (s_push) s_store[s_wr] <= s_dp_b[3:1];   // {DP~4, DP~3, DP~2}

  wire [2:0] s_word = (s_count != 7'd0) ? s_store[s_rd] : 3'b111;   // an empty store shows the idle level of the lines

  // ---- port A: keys with PC1 low, frame word and lock line with PC1 high ----
  wire [5:0] s_pa_low = s_pc1 ? {2'b00, lock, s_word[0], s_word[1], s_word[2]} : keys;
  //                               PA3    PA2 = DP~2  PA1 = DP~3  PA0 = DP~4
  wire [7:0] s_pa = {pa7, pa6, s_pa_low};

  // ---- the chip ---------------------------------------------------------------
  wire s_chip_fault;
  /* verilator lint_off PINCONNECTEMPTY */
  PANEL_68705_P3 CHIP (
      .clk      (clk),
      .reset_n  (reset_n),
      .cyc_en   (cyc_en),
      .pa_in    (s_pa),
      .int_pin  (s_dp_b[0]),   // DP~1
      .timer_pin(timer_pin),
      .pb_out   (s_pb_out),
      .pc_out   (s_pc_out),
      .pb_dir   (s_pb_dir),
      .pc_dir   (s_pc_dir),
      .sync     (),
      .dbg_pc   (),
      .dbg_a    (),
      .dbg_x    (),
      .dbg_cc   (),
      .dbg_sp   (),
      .fault    (s_chip_fault)
  );

  // ---- the output latch: port B at the rising edge of PC0 --------------------
  reg s_pc0_d;
  always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      s_pc0_d  <= 1'b1;
      out_byte <= 8'h00;
    end else begin
      s_pc0_d <= s_pc0;
      if (s_pc0 && !s_pc0_d) out_byte <= s_pb;
    end
  end

  // ---- the LCD: data = port B, RS = PC2, E = PC3, written only ---------------
  wire s_lcd_not_modelled;
  HD44780_2X40 LCD (
      .clk         (clk),
      .reset_n     (reset_n),
      .e           (s_pc[3]),
      .rs          (s_pc[2]),
      .rw          (1'b0),
      .db          (s_pb),
      .rd_line     (lcd_line),
      .rd_column   (lcd_column),
      .rd_char     (lcd_char),
      .rd_cursor   (lcd_cursor),
      .rd_cg_addr  (6'd0),
      .rd_cg_data  (),
      .display_on  (lcd_on),
      .cursor_on   (),
      .blink_on    (),
      .not_modelled(s_lcd_not_modelled)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  assign fault = s_chip_fault | s_lcd_not_modelled;

endmodule

`default_nettype wire
