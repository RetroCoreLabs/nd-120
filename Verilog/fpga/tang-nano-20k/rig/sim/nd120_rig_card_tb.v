/******************************************************************************
** nd120_rig_card_tb.v - self-checking test of the rig's card-glue model     **
**                                                                           **
** Drives the Pico side the way LOKI's nd_bus_gpio.c does (latch pulses are  **
** two gpio_put() calls back to back, so 2 ns wide here) and a scripted ND   **
** bus on the other side, and checks every behaviour listed in the module    **
** header of ../nd120_rig_card.v. Prints TB_RESULT: PASS / FAIL.             **
******************************************************************************/
`timescale 1ns/1ps
`default_nettype none

module nd120_rig_card_tb;
    reg clk = 0;
    always #18.5 clk = ~clk;          // 27 MHz, the Tang CPU clock
    reg rst_n = 1;              // falls at 1 ns: the pin-clocked latches reset on that edge

    reg [23:0] bus_bd_n = 24'hFFFFFF;
    reg bus_bapr_n = 1, bus_bioxe_n = 1, bus_bdap_n = 1, bus_bdry_n = 1;
    reg bus_bmem_n = 1, bus_binack_n = 1, bus_bmcl_n = 1, bus_binput_n = 1;
    reg bus_ingrant_n = 1, bus_inident_n = 1, bus_berror_n = 1;

    wire [23:0] card_bd_n;
    wire card_bapr_n, card_bdry_n, card_binput_n, card_bdap_n, card_breq_n;
    wire [3:0] card_bint_n;

    wire [7:0] io_dbus;
    reg  [7:0] pico_dbus = 8'h00;
    reg        pico_dbus_oe = 0;
    assign io_dbus = pico_dbus_oe ? pico_dbus : 8'bz;

    wire o_bapr, o_bioxe, o_bdap, o_bdry_in, o_bmem, o_binack, o_bmcl, o_binput;
    wire o_ingrant, o_inident, o_berror;
    reg i_oe_in0 = 1, i_oe_in1 = 1, i_oe_in2 = 1;
    reg i_le_out0 = 0, i_le_out1 = 0, i_le_out2 = 0, i_bd_oe_bus = 1, i_le_int = 0;
    reg i_oe_int = 1;   // /OE_INT idles high: interrupt latch off
    reg i_bapr_out = 1, i_bdry_out = 1, i_binput_out = 1, i_bdap_out = 1, i_breq_out = 1;

    nd120_rig_card dut (
        .clk(clk), .rst_n(rst_n),
        .bus_bd_n(bus_bd_n), .bus_bapr_n(bus_bapr_n), .bus_bioxe_n(bus_bioxe_n),
        .bus_bdap_n(bus_bdap_n), .bus_bdry_n(bus_bdry_n), .bus_bmem_n(bus_bmem_n),
        .bus_binack_n(bus_binack_n), .bus_bmcl_n(bus_bmcl_n), .bus_binput_n(bus_binput_n),
        .bus_ingrant_n(bus_ingrant_n), .bus_inident_n(bus_inident_n), .bus_berror_n(bus_berror_n),
        .card_bd_n(card_bd_n), .card_bapr_n(card_bapr_n), .card_bdry_n(card_bdry_n),
        .card_binput_n(card_binput_n), .card_bdap_n(card_bdap_n), .card_breq_n(card_breq_n),
        .card_bint_n(card_bint_n),
        .io_dbus(io_dbus),
        .o_bapr(o_bapr), .o_bioxe(o_bioxe), .o_bdap(o_bdap), .o_bdry_in(o_bdry_in),
        .o_bmem(o_bmem), .o_binack(o_binack), .o_bmcl(o_bmcl), .o_binput(o_binput),
        .o_ingrant(o_ingrant), .o_inident(o_inident), .o_berror(o_berror),
        .i_oe_in0(i_oe_in0), .i_oe_in1(i_oe_in1), .i_oe_in2(i_oe_in2),
        .i_le_out0(i_le_out0), .i_le_out1(i_le_out1), .i_le_out2(i_le_out2),
        .i_bd_oe_bus(i_bd_oe_bus), .i_le_int(i_le_int), .i_oe_int(i_oe_int),
        .i_bapr_out(i_bapr_out), .i_bdry_out(i_bdry_out), .i_binput_out(i_binput_out),
        .i_bdap_out(i_bdap_out), .i_breq_out(i_breq_out)
    );

    integer fails = 0;
    task check(input [255:0] what, input [31:0] got, input [31:0] want);
        if (got !== want) begin
            $display("FAIL %0s: got %o, want %o", what, got, want);
            fails = fails + 1;
        end else
            $display("ok   %0s = %o", what, got);
    endtask

    task ticks(input integer n); repeat (n) @(posedge clk); endtask

    // Pico: read the three input-latch bytes (as nd_bus_gpio.c does)
    task pico_read_latches(output [23:0] w);
        begin
            i_oe_in0 = 0; #20 w[7:0]   = io_dbus; i_oe_in0 = 1; #20;
            i_oe_in1 = 0; #20 w[15:8]  = io_dbus; i_oe_in1 = 1; #20;
            i_oe_in2 = 0; #20 w[23:16] = io_dbus; i_oe_in2 = 1; #20;
        end
    endtask

    // Pico: push a byte through U16 with a 2 ns LE_INT pulse (int_latch_flush)
    task pico_int_latch(input [7:0] v);
        begin
            pico_dbus = v; pico_dbus_oe = 1; #5;
            i_le_int = 1; #2 i_le_int = 0; #5;
            pico_dbus_oe = 0; #5;
        end
    endtask

    task pico_load_out(input [23:0] w);
        begin
            pico_dbus_oe = 1;
            pico_dbus = w[7:0];   #5 i_le_out0 = 1; #2 i_le_out0 = 0; #5;
            pico_dbus = w[15:8];  #5 i_le_out1 = 1; #2 i_le_out1 = 0; #5;
            pico_dbus = w[23:16]; #5 i_le_out2 = 1; #2 i_le_out2 = 0; #5;
            pico_dbus_oe = 0;
        end
    endtask

    reg [23:0] w;
    initial begin
        #1 rst_n = 0; ticks(3); rst_n = 1; ticks(3);

        // 1. Idle bus: every sniff wire 0, every card drive released.
        check("sniffs on an idle bus (all 0)",
              {o_bapr,o_bioxe,o_bdap,o_bdry_in,o_bmem,o_binack,o_bmcl,o_binput,
               o_ingrant,o_inident,o_berror}, 0);
        check("card BD released", card_bd_n, 24'o77777777);
        check("card BINT released", card_bint_n, 4'b1111);
        check("card strobes released",
              {card_bapr_n,card_bdry_n,card_binput_n,card_bdap_n,card_breq_n}, 5'b11111);

        // 2. Address cycle: BD holds the address when BAPR~ falls, then the
        //    master moves BD to data. The latches must keep the ADDRESS.
        @(negedge clk) bus_bd_n = ~24'o00001700;  bus_bmem_n = 1;
        @(negedge clk) bus_bapr_n = 0;
        ticks(2); check("sniff BAPR (BAPR~ low -> wire 1)", o_bapr, 1);
        @(negedge clk) bus_bd_n = ~24'o00054321;
        @(negedge clk) bus_bapr_n = 1;
        ticks(2);
        pico_read_latches(w);
        check("address taken at BAPR~ fall", w, ~24'o00001700 & 24'o77777777);

        // 3a. While /OE_INT is high (card latch still off, as at Pico reset)
        //     a CAP_STROBE pulse must NOT capture and a mask must NOT assert.
        pico_int_latch(8'h2F);
        pico_int_latch(8'h00);
        ticks(4);
        pico_read_latches(w);
        check("no capture while /OE_INT high", w, ~24'o00001700 & 24'o77777777);
        pico_int_latch(8'h0F); ticks(4);
        check("BINT released while /OE_INT high", card_bint_n, 4'b1111);
        pico_int_latch(8'h00);
        i_oe_int = 0; ticks(3);   // firmware enables the latch

        // 3. Data word: CAP_STROBE pulse (U16 bit 5, 0->1->0), 2 ns LE_INT edges.
        pico_int_latch(8'h20);
        pico_int_latch(8'h00);
        ticks(4);
        pico_read_latches(w);
        check("data taken on the CAP_STROBE pulse", w, ~24'o00054321 & 24'o77777777);

        // 4. A CAP_STROBE 0->1 load that is already 1 must NOT re-take the word.
        @(negedge clk) bus_bd_n = ~24'o00011111;
        pico_int_latch(8'h00); ticks(4);
        pico_read_latches(w);
        check("no pulse, no capture", w, ~24'o00054321 & 24'o77777777);

        // 5. Output latches: 2 ns LE_OUT pulses; /BD_OE_BUS gates the drive.
        pico_load_out(24'o12345670);
        ticks(4);
        check("BD not driven while /BD_OE_BUS high", card_bd_n, 24'o77777777);
        i_bd_oe_bus = 0; ticks(3);
        check("BD driven with the latched word", card_bd_n, 24'o12345670);
        i_bd_oe_bus = 1; ticks(3);
        check("BD released again", card_bd_n, 24'o77777777);

        // 6. Interrupt mask: bit n -> BINT(10+n) asserted (low).
        pico_int_latch(8'h05); ticks(4);
        check("BINT10 and BINT12 asserted", card_bint_n, 4'b1010);
        i_oe_int = 1; ticks(3);
        check("/OE_INT high releases a set mask", card_bint_n, 4'b1111);
        i_oe_int = 0; ticks(3);
        check("/OE_INT low brings it back", card_bint_n, 4'b1010);
        pico_int_latch(8'h00); ticks(4);
        check("BINT released", card_bint_n, 4'b1111);

        // 7. Pico drives (not inverted), through two flops.
        i_bdry_out = 0; i_breq_out = 0; ticks(3);
        check("Pico BDRY~/BREQ~ reach the bus", {card_bdry_n, card_breq_n}, 2'b00);
        i_bdry_out = 1; i_breq_out = 1; ticks(3);
        check("Pico BDRY~/BREQ~ released", {card_bdry_n, card_breq_n}, 2'b11);

        // 8. Every sniff follows its line, inverted.
        @(negedge clk) {bus_bioxe_n,bus_bdap_n,bus_bdry_n,bus_bmem_n,bus_binack_n,
                        bus_bmcl_n,bus_binput_n,bus_ingrant_n,bus_inident_n,bus_berror_n} = 10'b0;
        ticks(2);
        check("every sniff 1 when its line is asserted",
              {o_bioxe,o_bdap,o_bdry_in,o_bmem,o_binack,o_bmcl,o_binput,
               o_ingrant,o_inident,o_berror}, 10'b1111111111);

        if (fails == 0) $display("TB_RESULT: PASS (nd120_rig_card)");
        else            $display("TB_RESULT: FAIL (%0d checks)", fails);
        $finish;
    end
endmodule

`default_nettype wire
