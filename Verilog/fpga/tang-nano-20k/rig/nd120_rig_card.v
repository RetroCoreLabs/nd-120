`timescale 1ns/1ps
/******************************************************************************
** nd120_rig_card.v - the LOKI card's bus glue, modelled in the Tang fabric  **
**                                                                           **
** On the bring-up rig the Olimex Pico runs the real LOKI firmware and       **
** drives the same pins it drives on the card. The chips that sit between   **
** those pins and the ND bus on the card are not on the rig, so this module **
** stands in for them, between the Pico wires and the ND-120 core's bus     **
** ports (ND120_CORE *_IN / *_OUT).                                          **
**                                                                           **
** What is modelled, and where the behaviour comes from (LOKI repository):  **
**  - U1-U3  3x 74LVC574 input latches. Clock = LATCH_CLK = BAPR_IN XOR      **
**           CAP_STROBE (U19 74LVC1G86). The address is taken when BAPR~     **
**           falls; firmware pulses CAP_STROBE to take a data word.          **
**           docs/BUS-INTERFACE-HW.md "Capturing the data word".             **
**           /OE_IN_0..2 put one byte on DBUS (low = enabled).               **
**  - output 3x 74LVC574: the RISING edge of LE_OUT_0..2 loads one byte of  **
**           DBUS (src/hal/rp2350-card/nd_bus_pins.h: "RISING edge loads",   **
**           idle 0). /BD_OE_BUS low drives the word onto BD.                **
**  - U16    interrupt/config latch, loaded from DBUS on the RISING edge of **
**           LE_INT: bits 0-3 = assert BINT10-13, bit 5 = CAP_STROBE.        **
**           (BUS-INTERFACE-HW.md table "U16 bit"; nd_bus_gpio.c             **
**           int_latch_flush.) /OE_INT (rig wire 33, idle 1) gates U16:    **
**           1 = BINT10-13 released and CAP_STROBE held low (R46), as    **
**           while the card firmware has not yet enabled the latch.       **
**  - 74LVC14 inverters in front of the eleven sniff pins: a sniff wire is   **
**           1 when its bus line is ASSERTED (low), so all are 0 on an idle  **
**           bus (nd_bus_pins.h "POLARITY AT THE GPIO PINS").                **
**  - The Pico's five bus drives (BAPR BDRY BINPUT BDAP BREQ) are NOT        **
**           inverted: wire 0 = the Pico asserts the line.                   **
**                                                                           **
** How the fabric does it:                                                   **
**  - LE_OUT_0..2 and LE_INT are used as clocks, as on the real 574s. The   **
**    firmware's pulses are two gpio_put() calls back to back (a few ns     **
**    wide, nd_bus_gpio.c), far shorter than one CPU clock, so sampling     **
**    them with the CPU clock would miss them.                              **
**  - Every other Pico wire is synchronised into the CPU clock (two flops)  **
**    before it reaches the core or the latch logic. The core's own bus     **
**    receivers do the same on a real board (BIF_BCTL_SYNC_8).              **
**  - The input latches are clocked in the CPU clock domain: they take BD   **
**    on the tick LATCH_CLK is first seen high. BAPR~ comes from the core   **
**    (same clock), so the address capture is on the exact tick BAPR~ falls;**
**    a CAP_STROBE pulse is seen 2-3 ticks after the LE_INT edge, while     **
**    the firmware holds the data (rule 2 of BUS-INTERFACE-HW.md). A pulse   **
**    shorter than a CPU clock is still seen: LE_INT flips a toggle flop    **
**    and the CPU-clock side reacts to the toggle, not to the level.        **
**    NOT modelled: a CAP_STROBE pulse while BAPR~ is low (the doc says it **
**    should never happen; on the card the XOR would then clock on the      **
**    pulse's trailing edge).                                               **
**                                                                           **
** All bus-side signals are ND bus LEVELS (active low, 1 = released).       **
** DBUS carries the bus level of BD, not inverted (the firmware complements).**
******************************************************************************/
`default_nettype none

module nd120_rig_card (
    input  wire        clk,          // CPU clock (the core's clk_cpu)
    input  wire        rst_n,

    // ---- the ND bus, as the card sees it (merged wired-AND levels) ---------
    input  wire [23:0] bus_bd_n,     // BD as on the backplane
    input  wire        bus_bapr_n,
    input  wire        bus_bioxe_n,
    input  wire        bus_bdap_n,
    input  wire        bus_bdry_n,
    input  wire        bus_bmem_n,
    input  wire        bus_binack_n,
    input  wire        bus_bmcl_n,
    input  wire        bus_binput_n,
    input  wire        bus_ingrant_n,  // the grant coming INTO the card (CPU OUTGRANT~)
    input  wire        bus_inident_n,  // the ident token INTO the card (CPU OUTIDENT~)
    input  wire        bus_berror_n,

    // ---- what the card drives onto the bus (levels, 1 = released) ----------
    output wire [23:0] card_bd_n,
    output wire        card_bapr_n,
    output wire        card_bdry_n,
    output wire        card_binput_n,
    output wire        card_bdap_n,
    output wire        card_breq_n,
    output wire [3:0]  card_bint_n,  // {BINT13,BINT12,BINT11,BINT10}

    // ---- Pico wires (names as in nd120_tang20k_rig.cst) --------------------
    inout  wire [7:0]  io_dbus,
    output reg         o_bapr, o_bioxe, o_bdap, o_bdry_in,
    output reg         o_bmem, o_binack, o_bmcl, o_binput,
    output reg         o_ingrant, o_inident, o_berror,
    input  wire        i_oe_in0, i_oe_in1, i_oe_in2,
    input  wire        i_le_out0, i_le_out1, i_le_out2,
    input  wire        i_bd_oe_bus,
    input  wire        i_le_int,
    input  wire        i_oe_int,     // /OE_INT: 0 = U16 outputs on, 1 = off
    input  wire        i_bapr_out, i_bdry_out, i_binput_out, i_bdap_out, i_breq_out
);

    // ======================================================================
    // Pin-clocked latches (the Pico's own edges, as on the real 574s)
    // ======================================================================
    reg [23:0] out_word;             // output latches, bus level of BD
    always @(posedge i_le_out0 or negedge rst_n)
        if (!rst_n) out_word[7:0]   <= 8'hFF; else out_word[7:0]   <= io_dbus;
    always @(posedge i_le_out1 or negedge rst_n)
        if (!rst_n) out_word[15:8]  <= 8'hFF; else out_word[15:8]  <= io_dbus;
    always @(posedge i_le_out2 or negedge rst_n)
        if (!rst_n) out_word[23:16] <= 8'hFF; else out_word[23:16] <= io_dbus;

    reg [7:0] int_latch;             // U16
    reg       cap_toggle;            // flips on every CAP_STROBE 0->1 load
    always @(posedge i_le_int or negedge rst_n)
        if (!rst_n) begin
            int_latch  <= 8'h00;     // R46 holds CAP_STROBE low from power-up
            cap_toggle <= 1'b0;
        end else begin
            int_latch <= io_dbus;
            // CAP_STROBE only reaches the latch clock while U16 is enabled.
            if (io_dbus[5] && !int_latch[5] && !i_oe_int)
                cap_toggle <= ~cap_toggle;
        end

    // ======================================================================
    // Into the CPU clock: two flops on every Pico wire and latch output
    // ======================================================================
    reg [1:0] s_bapr, s_bdry, s_binput, s_bdap, s_breq, s_bdoe, s_cap, s_oeint;
    reg [23:0] s_word0, s_word1;
    reg [3:0]  s_int0, s_int1;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            s_bapr <= 2'b11; s_bdry <= 2'b11; s_binput <= 2'b11;
            s_bdap <= 2'b11; s_breq <= 2'b11; s_bdoe <= 2'b11; s_cap <= 2'b00;
            s_oeint <= 2'b11;
            s_word0 <= 24'hFFFFFF; s_word1 <= 24'hFFFFFF;
            s_int0 <= 4'h0; s_int1 <= 4'h0;
        end else begin
            s_bapr   <= {s_bapr[0],   i_bapr_out};
            s_bdry   <= {s_bdry[0],   i_bdry_out};
            s_binput <= {s_binput[0], i_binput_out};
            s_bdap   <= {s_bdap[0],   i_bdap_out};
            s_breq   <= {s_breq[0],   i_breq_out};
            s_bdoe   <= {s_bdoe[0],   i_bd_oe_bus};
            s_oeint  <= {s_oeint[0],  i_oe_int};
            s_cap    <= {s_cap[0],    cap_toggle};
            s_word0  <= out_word;    s_word1 <= s_word0;
            s_int0   <= int_latch[3:0]; s_int1 <= s_int0;
        end

    assign card_bapr_n   = s_bapr[1];
    assign card_bdry_n   = s_bdry[1];
    assign card_binput_n = s_binput[1];
    assign card_bdap_n   = s_bdap[1];
    assign card_breq_n   = s_breq[1];
    assign card_bd_n     = s_bdoe[1] ? 24'hFFFFFF : s_word1;   // /BD_OE_BUS low = drive
    assign card_bint_n   = s_oeint[1] ? 4'hF : ~s_int1;   // /OE_INT high: all released

    // ======================================================================
    // Input latches U1-U3: LATCH_CLK = BAPR_IN XOR CAP_STROBE
    // ======================================================================
    reg        bapr_in_d;            // BAPR_IN (1 = BAPR~ asserted), last tick
    reg        cap_seen;             // last cap_toggle value acted on
    reg [23:0] in_word;
    wire       bapr_in = ~bus_bapr_n;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            bapr_in_d <= 1'b0;
            cap_seen  <= 1'b0;
            in_word   <= 24'hFFFFFF;
        end else begin
            bapr_in_d <= bapr_in;
            if (bapr_in && !bapr_in_d)              // BAPR~ falls: the address
                in_word <= bus_bd_n;
            else if (s_cap[1] != cap_seen)          // CAP_STROBE pulse: the data
                in_word <= bus_bd_n;
            if (s_cap[1] != cap_seen)
                cap_seen <= s_cap[1];
        end

    reg [7:0] dbus_slice;
    always @(*) begin
        if      (!i_oe_in0) dbus_slice = in_word[7:0];
        else if (!i_oe_in1) dbus_slice = in_word[15:8];
        else if (!i_oe_in2) dbus_slice = in_word[23:16];
        else                dbus_slice = 8'h00;
    end
    assign io_dbus = (!i_oe_in0 || !i_oe_in1 || !i_oe_in2) ? dbus_slice : 8'bz;

    // ======================================================================
    // Sniffs: the 74LVC14 inverters (wire 1 = line asserted)
    // ======================================================================
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            o_bapr <= 1'b0; o_bioxe <= 1'b0; o_bdap <= 1'b0; o_bdry_in <= 1'b0;
            o_bmem <= 1'b0; o_binack <= 1'b0; o_bmcl <= 1'b0; o_binput <= 1'b0;
            o_ingrant <= 1'b0; o_inident <= 1'b0; o_berror <= 1'b0;
        end else begin
            o_bapr    <= ~bus_bapr_n;
            o_bioxe   <= ~bus_bioxe_n;
            o_bdap    <= ~bus_bdap_n;
            o_bdry_in <= ~bus_bdry_n;
            o_bmem    <= ~bus_bmem_n;
            o_binack  <= ~bus_binack_n;
            o_bmcl    <= ~bus_bmcl_n;
            o_binput  <= ~bus_binput_n;
            o_ingrant <= ~bus_ingrant_n;
            o_inident <= ~bus_inident_n;
            o_berror  <= ~bus_berror_n;
        end

endmodule

`default_nettype wire
