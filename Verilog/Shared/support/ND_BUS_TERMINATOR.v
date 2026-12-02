/**************************************************************************
** ND-100 BUS LINE TERMINATOR (backplane)                                **
**                                                                       **
** One active-low ND-100 bus line as the BACKPLANE holds it: the         **
** wired-AND of every driver on the line, high when nobody drives.       **
**                                                                       **
** Each driver gives its driven value DRIVE_n[i] and its output enable   **
** OE[i]. A driver that is off (a 3-state output switched off, or an     **
** open-collector output that is not pulling low) does not touch the     **
** line. The line reads 0 when any enabled driver drives 0, and 1 when   **
** nobody pulls it low.                                                  **
**                                                                       **
** The "1 when nobody drives" IS the backplane terminator, and this      **
** module is the one place in the design that stands for it:            **
**  - ND-80.001.2, printed page 40: crate positions 0 and 23 (the two    **
**    ends of the bus) are "used for bus terminations" (OCR text).       **
**  - Photos of backwiring 322650 show dual terminator packs marked      **
**    "BI 899-5 R220/330" and "14-3- 181/391G" (180/390 ohm), recorded   **
**    in the ND-Schematics project's BUGS.md; the photo files are not    **
**    located.                                                           **
**  - The 3202D CPU board has NO pull-up on BIOXE~, BINACK~, BERROR~ or  **
**    BDRY~ (sheets 4 and 7).                                            **
** POLARITY AND LINE LIST NOT PROVEN: which resistor of each pair goes   **
** to +5 V, and which lines each pack terminates, are open (the wanted   **
** source, ND-06.017.01, was not found). A split 220/330 terminator      **
** with 220 to +5 V idles at about 3 V, which reads high; that is the    **
** inference this module encodes. See Verilog/docs/nd-bus-termination.md **
** and Verilog/TODO.md "ND bus termination".                             **
**                                                                       **
** Two drivers both enabled, one at 0 and one at 1, is a real bus fight  **
** on the hardware; here the 0 wins, as it does on open-collector lines. **
**                                                                       **
** No pullup, tri1 or z: this is plain logic, so it builds the same in   **
** every FPGA flow.                                                      **
***************************************************************************/

module ND_BUS_TERMINATOR #(
    parameter integer N = 1  //! number of drivers on the line
) (
    input  wire [N-1:0] DRIVE_n,  //! driven value of each driver (active low), meaningful only while its OE is 1
    input  wire [N-1:0] OE,       //! output enable of each driver: 1 = drives the line, 0 = let go
    output wire         LINE_n    //! the line as the backplane holds it: 1 when nobody drives it low
);

  // A driver pulls the line low only when it is enabled AND drives 0.
  assign LINE_n = &(~OE | DRIVE_n);

endmodule
