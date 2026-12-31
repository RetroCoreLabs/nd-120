/**************************************************************************
** PANEL_68705_P3 (the operator panel chip: MC6805_CORE + its ROM)       **
** against the ROM run in the instruction set emulator.                  **
**                                                                       **
** Code/68705/P3/p3_code/gen_p3_trace.py runs the ROM in the emulator    **
** p3_sim.py through reset, frames and every key, and writes             **
**   - the registers before every instruction (about 2.5 million), and   **
**   - what changes outside the chip and before which instruction, with  **
**     every byte the output latch and the LCD take.                     **
** This bench gives the Verilog chip the same changes at the same        **
** instructions and checks PC, A, X, the condition codes and the stack   **
** pointer before every instruction, every byte the processor writes     **
** (ports, registers, RAM, stack) and every latch and LCD byte.          **
** A chip that starts no instruction for 1000 clocks fails the test.     **
**                                                                       **
** What stands around the chip here is the emulator's model, word for    **
** word (p3_sim.py, "Test-bench assumptions"): PC1 high = port A shows   **
** the frame bits (pin high = 0) and the lock line, PC1 low = the keys;  **
** INT is high while a frame waits and falls at the PC0 pulse; the frame **
** steps to its next bit on the rising edge of PC1.                      **
***************************************************************************/
`timescale 1ns / 1ps
`default_nettype none

module PANEL_68705_P3_tb;
  reg clk = 1'b0;
  always #5 clk = ~clk;
  reg reset_n = 1'b0;

  reg  [5:0] keys = 6'd0;
  reg        lock = 1'b0;
  reg        int_pin = 1'b0;
  reg        frame_waiting = 1'b0;
  reg  [191:0] frame = 192'd0;
  integer    frame_left = 0;       // bits still to clock out
  wire [7:0] pb_out, pb_dir;
  wire [3:0] pc_out, pc_dir;
  wire       sync, fault;
  wire [10:0] dbg_pc;
  wire [7:0] dbg_a, dbg_x;
  wire [4:0] dbg_cc;
  wire [6:0] dbg_sp;

  // frame bit p (0..63, in clock order) of channel k: bit p%8 of byte 7 - p/8
  function frame_bit(input integer k, input integer p);
    integer index;
    reg [7:0] value;
    begin
      index = k * 8 + (7 - p / 8);
      value = frame[191 - index * 8 -: 8];
      frame_bit = value[p % 8];
    end
  endfunction

  wire [2:0] s_bits = (frame_left > 0) ? {frame_bit(2, 64 - frame_left), frame_bit(1, 64 - frame_left),
                                           frame_bit(0, 64 - frame_left)} : 3'b000;
  wire [7:0] pa_in = pc_out[1] ? {4'b0000, lock, ~s_bits} : {2'b00, keys};

  PANEL_68705_P3 DUT (
      .clk(clk), .reset_n(reset_n), .cyc_en(1'b1), .pa_in(pa_in), .int_pin(int_pin), .timer_pin(1'b0),
      .pb_out(pb_out), .pc_out(pc_out), .pb_dir(pb_dir), .pc_dir(pc_dir), .sync(sync), .dbg_pc(dbg_pc), .dbg_a(dbg_a), .dbg_x(dbg_x),
      .dbg_cc(dbg_cc), .dbg_sp(dbg_sp), .fault(fault)
  );

  // ---- what the chip does to the board -------------------------------------------------
  reg [7:0] host_q [0:255];
  reg [8:0] lcd_q  [0:1023];
  integer host_wr = 0, host_rd = 0, lcd_wr = 0, lcd_rd = 0;
  reg [3:0] pc_prev = 4'hF;
  // every write of the processor (address, byte), in order
  reg [18:0] write_q [0:15];
  integer write_wr = 0, write_rd = 0;
  always @(negedge clk) begin
    if (reset_n && DUT.s_we) begin
      write_q[write_wr % 16] = {DUT.s_addr, DUT.s_wdata};
      write_wr = write_wr + 1;
    end
  end
  always @(negedge clk) begin
    if (reset_n && pc_out !== pc_prev) begin
      if (pc_out[0] && !pc_prev[0]) begin
        host_q[host_wr % 256] = pb_out;
        host_wr = host_wr + 1;
        if (frame_waiting) begin
          int_pin = 1'b0;
          frame_waiting = 1'b0;
        end
      end
      if (pc_out[1] && !pc_prev[1] && frame_left > 0 && !frame_waiting) frame_left = frame_left - 1;
      if (!pc_out[3] && pc_prev[3]) begin
        lcd_q[lcd_wr % 1024] = {pc_out[2], pb_out};
        lcd_wr = lcd_wr + 1;
      end
      pc_prev = pc_out;
    end
  end

  // ---- the trace and the events --------------------------------------------------------
  integer ft, fe, got, errors = 0, count = 0, checked = 0, bytes_checked = 0;
  integer ev_n = -1;
  reg [7:0] ev_kind;
  reg [10:0] t_pc, w_addr;
  reg [7:0] t_a, t_x, t_cc, t_sp, value;
  integer bit_value;
  reg done = 1'b0;
  reg [1023:0] trace_name, events_name;

  task next_event;
    begin
      got = $fscanf(fe, "%d %c", ev_n, ev_kind);
      if (got != 2) ev_n = -1;
    end
  endtask

  task fail(input [255:0] what);
    begin
      errors = errors + 1;
      if (errors <= 10) $display("FAIL at instruction %0d (pc %03x): %0s", count, dbg_pc, what);
    end
  endtask

  initial begin
    if (!$value$plusargs("TRACE=%s", trace_name) || !$value$plusargs("EVENTS=%s", events_name)) begin
      $display("TB_RESULT: FAIL (give +TRACE= and +EVENTS=)");
      $finish;
    end
    ft = $fopen(trace_name, "r");
    fe = $fopen(events_name, "r");
    if (ft == 0 || fe == 0) begin
      $display("TB_RESULT: FAIL (trace or events file missing)");
      $finish;
    end
    next_event;
    repeat (4) @(posedge clk);
    // data sheet 8.1: RESET makes every port pin an input
    if (pb_dir !== 8'h00 || pc_dir !== 4'h0) begin
      errors = errors + 1;
      $display("FAIL: in RESET the chip drives pins: port B %02x, port C %x", pb_dir, pc_dir);
    end
    reset_n = 1'b1;
  end

  // No instruction of this processor takes more than 11 cycles. A chip that starts none for
  // 1000 clocks is stuck: say so and stop, never run on in silence.
  integer quiet = 0;
  always @(negedge clk) begin
    if (!reset_n || sync) quiet = 0;
    else quiet = quiet + 1;
    if (quiet == 1000) begin
      $display("FAIL: no instruction started for 1000 clocks after instruction %0d (pc %03x)", count, dbg_pc);
      $display("TB_RESULT: FAIL (%0d errors, %0d instructions, %0d bytes)", errors + 1, checked, bytes_checked);
      $finish;
    end
  end

  always @(negedge clk) begin
    if (reset_n && fault && !done) begin
      fail("the processor stopped at an opcode that is not modelled");
      done = 1'b1;
    end
    if (reset_n && sync && !done) begin
      // 1. the bytes the instruction before this one gave out, then the changes from outside
      while (ev_n == count && !done) begin
        case (ev_kind)
          "H": begin
            got = $fscanf(fe, "%h", value);
            if (host_rd >= host_wr) fail("a byte for the output latch is missing");
            else if (host_q[host_rd % 256] !== value) fail("wrong byte to the output latch");
            host_rd = host_rd + 1;
            bytes_checked = bytes_checked + 1;
          end
          "D": begin
            got = $fscanf(fe, "%d %h", bit_value, value);
            if (lcd_rd >= lcd_wr) fail("a byte for the LCD is missing");
            else if (lcd_q[lcd_rd % 1024] !== {bit_value[0], value}) fail("wrong byte to the LCD");
            lcd_rd = lcd_rd + 1;
            bytes_checked = bytes_checked + 1;
          end
          "W": begin
            got = $fscanf(fe, "%h %h", w_addr, value);
            if (write_rd >= write_wr) fail("a write is missing");
            else if (write_q[write_rd % 16] !== {w_addr, value}) begin
              errors = errors + 1;
              if (errors <= 10)
                $display("FAIL by instruction %0d: wrote %02x to %03x, the ROM in the emulator wrote %02x to %03x",
                         count, write_q[write_rd % 16][7:0], write_q[write_rd % 16][18:8], value, w_addr);
            end
            write_rd = write_rd + 1;
          end
          "I": begin got = $fscanf(fe, "%d", bit_value); int_pin = bit_value[0]; end
          "K": begin got = $fscanf(fe, "%h", value); keys = value[5:0]; end
          "L": begin got = $fscanf(fe, "%d", bit_value); lock = bit_value[0]; end
          "F": begin
            got = $fscanf(fe, "%h", frame);
            frame_left = 64;
            frame_waiting = 1'b1;
            int_pin = 1'b1;
          end
          default: done = 1'b1;   // E: the end
        endcase
        if (!done) next_event;
      end
      // 2. the registers before this instruction
      if (!done) begin
        got = $fscanf(ft, "%h %h %h %h %h", t_pc, t_a, t_x, t_cc, t_sp);
        if (got != 5) begin
          fail("the trace ended before the events");
          done = 1'b1;
        end else begin
          if (dbg_pc !== t_pc || dbg_a !== t_a || dbg_x !== t_x || dbg_cc !== t_cc[4:0] || dbg_sp !== t_sp[6:0]) begin
            errors = errors + 1;
            if (errors <= 10)
              $display("FAIL at instruction %0d: pc %03x a %02x x %02x cc %02x sp %02x, the ROM in the emulator: pc %03x a %02x x %02x cc %02x sp %02x",
                       count, dbg_pc, dbg_a, dbg_x, dbg_cc, dbg_sp, t_pc, t_a, t_x, t_cc, t_sp);
          end
          checked = checked + 1;
          count = count + 1;
          if (count % 20000 == 0 || $test$plusargs("STEP")) begin $display("progress %0d instructions at %0t", count, $time); $fflush; end
        end
      end
    end
    if (done || errors > 10) begin
      if (write_rd != write_wr && errors == 0) begin
        errors = errors + 1;
        $display("FAIL: %0d writes that the emulator did not make", write_wr - write_rd);
      end
      if (host_rd != host_wr || lcd_rd != lcd_wr) begin
        errors = errors + 1;
        $display("FAIL: bytes given out that the emulator did not give: latch %0d, LCD %0d", host_wr - host_rd, lcd_wr - lcd_rd);
      end
      // the program makes all of port B and port C outputs (its first two instructions)
      if (pb_dir !== 8'hFF || pc_dir !== 4'hF) begin
        errors = errors + 1;
        $display("FAIL: at the end the chip drives port B %02x, port C %x, not all pins", pb_dir, pc_dir);
      end
      if (errors == 0 && checked > 2000000 && bytes_checked > 250)
        $display("TB_RESULT: PASS (%0d instructions, %0d latch and LCD bytes)", checked, bytes_checked);
      else $display("TB_RESULT: FAIL (%0d errors, %0d instructions, %0d bytes)", errors, checked, bytes_checked);
      $finish;
    end
  end
endmodule

`default_nettype wire
