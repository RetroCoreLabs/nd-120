/*
 * The serial link between the CPU side (ODIN's J4, or the Nexys board) and the replica panel.
 * 115200 baud, 8 data bits, no parity, 1 stop bit, 3.3 V. Described in ../README.md.
 *
 * Every byte of the protocol has its top bit set, and its kind is in its top bits, so there is
 * no message framing to lose: a receiver can start listening at any byte. Bytes below 0x80 are
 * not part of the protocol and are ignored (the ESP32 prints ASCII boot text on this line).
 *
 * CPU side -> panel
 *   10LHIPrr    status, sent 400 times a second; it is also the panel processor's timer tick
 *               L = LEV0, H = LHIT, I = IONI, P = PONI, rr = protect ring
 *               (bits 5..0 are port D of the panel processor, MC68705U3)
 *   1100hhhh    one byte written to the panel processor (COMM,LDPANC): high half,
 *   1101llll    then low half. Every byte, in the order written, clock commands included.
 *   11100000    hello: the panel answers with its output byte
 *   11100001    restart: the panel restarts both panel programs (power-on of the machine)
 *   1111000R    RUN lamp: R = 1 while the CPU runs. Sent when it changes and at least ten
 *               times a second, so a panel plugged in later shows it too.
 *
 * panel -> CPU side
 *   1100hhhh 1101llll 1110cccc
 *               the output byte of the operator panel chip (MC68705P3), each time that chip
 *               latches it: bit 0 STOP, 1 MCL, 2 LOAD, 3 OPCOM, 4 service mode, 5 LOCAL,
 *               6 LISTEN OFF, 7 locked.  cccc = hhhh xor llll xor 1111; a receiver uses a byte
 *               only when all three arrive in this order with the right cccc.
 */
#ifndef PANEL_LINK_H
#define PANEL_LINK_H

#define LINK_KIND_MASK      0xC0
#define LINK_STATUS         0x80      /* (byte & LINK_KIND_MASK) == LINK_STATUS */
#define LINK_STATUS_LINES   0x3F

#define LINK_TAG_MASK       0xF0
#define LINK_HIGH_HALF      0xC0
#define LINK_LOW_HALF       0xD0
#define LINK_CHECK          0xE0      /* panel -> CPU side */
#define LINK_HELLO          0xE0      /* CPU side -> panel */
#define LINK_RESTART        0xE1      /* CPU side -> panel */
#define LINK_RUN_LAMP       0xF0      /* CPU side -> panel; bit 0 = the lamp */

#define LINK_CHECK_OF(high, low)  (((high) ^ (low) ^ 0x0F) & 0x0F)

#endif
