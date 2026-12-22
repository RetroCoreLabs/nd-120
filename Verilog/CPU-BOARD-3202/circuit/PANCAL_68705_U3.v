/**************************************************************************
** ND120 CPU, MM&M                                                       **
** PANCAL_68705_U3                                                       **
** The panel processor MC68705U3 (35C on sheet 40) as logic: the WHOLE   **
** firmware, clock commands AND display - the operator panel frame on    **
** DISP1-5 (port C), the load statistics, the panel's own calendar.      **
**                                                                       **
** Source: the ROM MC68705U3_35C.BIN, by way of its C translation        **
** Code/68705/U3/u3_code/u3.c, which is checked against the ROM in an    **
** emulator (test_u3_c.py). Every routine below names the ROM address    **
** of the routine it translates, as u3.c does. This module is checked    **
** against the ROM through reference vectors (gen_u3_vectors.py ->       **
** sim/PANCAL_68705_U3_vectors.txt, made by the ROM and agreed by the C  **
** version): every frame (all 8 port C lines at each of the 64 clocks),  **
** every answer byte and every clock chip write, in order.               **
**                                                                       **
** The other model, PANCAL_68705_CLOCK.v, answers the clock commands     **
** only and leaves the display lines still. Both stay; IO_PANCAL_40      **
** picks this one when ND120_PANEL_U3 is defined.                        **
**                                                                       **
** WHAT IS NOT LIKE THE CHIP (each one says why):                        **
**  - The firmware's steps take sysclk cycles, not 6805 instruction      **
**    time. Two waits stand in for the time the CPU can see:             **
**    PIPE_CYCLES = the display pipeline before STAT4 drops (the same    **
**    hold the clock model uses, which SINTRAN and TPE are proven with), **
**    HALF_WORD_CYCLES = each half of one DISP5 clock. The chip's own    **
**    timing has NOT been measured; these are settings, not facts.       **
**  - The timer: TDR counts the prescaler steps 3, 2, 1, 0; at 0 the      **
**    interrupt is due and TDR is 3 again at once (the ROM's ISR reloads **
**    it as its first act, 0x08CA). The ISR itself runs only between     **
**    commands and while a frame waits for its sync (due ones are        **
**    counted); on the chip it can land in the middle of a command. The  **
**    C version and its ROM comparison make the same choice.             **
**  - After STAT4 drops the ROM waits for TDR == 3 (just reloaded) and   **
**    then sends the frame with interrupts off (0x0197, 0x019E). That is **
**    modelled: the frame is built, STAT4 drops, then it waits for       **
**    TDR == 3 (running any due ISR meanwhile) before DISP5 moves.      **
**  - PB4 STAT3 (the panel request, PRQ): with STAT3_PULSE = 0 (the      **
**    default) it stays 0, as in the clock model. With STAT3_PULSE = 1   **
**    it pulses as in the ROM's idle loop (0x014E-0x0161): high for      **
**    STAT3_HIGH_CYCLES (BSET 4 .. BCLR 4, 7 chip cycles) when the main  **
**    loop is entered with the FIFO empty, and again every               **
**    STAT3_PERIOD_CYCLES while it stays empty (255 polls of BRSET 10 +  **
**    DEC 6 + BNE 4 cycles, + 29 for the loop top = 5129 cycles = 5.1 ms **
**    at 4 MHz / 4; 6805 HMOS data sheet tables 10-3, 10-4, 10-7). Time  **
**    spent in the timer interrupt is not added (the chip adds it). The  **
**    320-cycle wait after a frame (0x01A5) is not modelled. See IO_37.v **
**    and Code/68705/A-PLUG-PANEL-INTERFACE.md section 2.                **
**  - The clock chip MM58274 is outside: RTC_* is a register bus to it   **
**    (the chip shares port A with the FIFO on the board; that sharing   **
**    cannot be seen by the CPU).                                        **
**  - A data byte is read when the FIFO has one, or after HOLD_CYCLES    **
**    anyway (then the chip reads whatever the FIFO gives), so a byte    **
**    the CPU writes a little late is not lost. The ROM does not wait.   **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/

/* verilator lint_off UNUSEDSIGNAL */  // CLK or CLK_EN is unused depending on the build mode
module PANCAL_68705_U3 #(
    parameter integer HOLD_CYCLES      = 200_000,  //! wait for a data byte before reading anyway
    parameter integer PIPE_CYCLES      = 200_000,  //! display pipeline time before STAT4 drops
    parameter integer HALF_WORD_CYCLES = 8,        //! sysclk per half of one DISP5 clock
    // The two faults of the ROM that u3.c can switch off, with the same meaning (u3.c, top):
    //   FIX_YEAR_2000: the year's two digits are year mod 100, a year below 79 read from the
    //                  clock chip is 20xx, the panel shows "20" from 2000 on;
    //   FIX_DECEMBER:  the software clock goes from 30 November to 1 December.
    // 0 = as the ROM (what the reference vectors check), 1 = as u3_panel_fixed.
    parameter integer FIX_YEAR_2000    = 0,
    parameter integer FIX_DECEMBER     = 0,
    // STAT3 idle pulse (header): 0 = STAT3 stays 0, 1 = pulsed as by the ROM's idle loop
    parameter integer STAT3_PULSE         = 0,
    parameter integer STAT3_PERIOD_CYCLES = 5129,  //! sysclk from one pulse to the next while idle (5129 chip cycles)
    parameter integer STAT3_HIGH_CYCLES   = 32     //! sysclk STAT3 is high (the chip: 7 cycles; long enough for the DGA edge detector)
) (
    input        sysclk,
    input        CLEAR_n,   //! 68705 RESET pin: the firmware starts again (ROM 0x0110)
    input        CLK,       //! board CLK = the DGA FIFO clock (latch mode)
    input        CLK_EN,    //! CLK-rise clock-enable pulse (FPGA_FF_MODE, else 0)
    input        EMP_n,     //! PD7: DGA FIFO not empty
    input  [6:0] PORT_D,    //! PD6:0 = PD6 (ground), LEV0, LHIT, IONI, PONI, PCR1, PCR0
    input  [7:0] PA_IN,     //! PA7:0 as driven by the DGA while RMM~ is low
    input        PRESCALER_TICK, //! one sysclk pulse per timer prescaler step: PANOSC / 32 = 1200 a second on the board

    output reg       RMM_n,     //! PB3: FIFO read strobe to the DGA
    output reg       WMM_n,     //! PB0: 74LS374 clock - answer byte latched on the rise
    output           READ,      //! PB6: 1 = answer byte is clock data (PANS bit 13)
    output           STAT4,     //! PB5: 1 = command answered (PANS bit 12 via DGA VAL)
    output           STAT3,     //! PB4: panel request to the DGA (PRQ); 0 unless STAT3_PULSE = 1
    output     [2:0] STAT_2_0,  //! PC2:0 (PANS bits 10:8) - the PFUNC echo, and frame data during a frame
    output     [4:0] DISP_5_1,  //! PC7:3 = DISP5..DISP1 to the 7406 drivers (DP~5..DP~1 on the A plug)
    output reg [7:0] PA_OUT,    //! PA7:0 while the 68705 drives it (answer byte)
    output reg       PA_DRIVE,  //! 1 while PA_OUT is on the bus

    output reg [3:0] RTC_ADDR,  //! MM58274 register (PA7:4 on the board)
    output reg [3:0] RTC_WDATA, //! MM58274 data to write (PA3:0)
    output reg       RTC_WR,    //! one sysclk: write RTC_WDATA to RTC_ADDR (PB1 WR~)
    output reg       RTC_RD,    //! one sysclk: RTC_RDATA is taken at its end (PB2 RD~)
    input      [3:0] RTC_RDATA, //! MM58274 register RTC_ADDR, read

    output reg [15:0] ACTLV,    //! the active levels of the last command 0x0A (low byte first)
    output            IDLE      //! observation: in the main loop, nothing waiting (tests)
);

  // BEGIN GENERATED u3_rom
  // Data tables of the panel processor ROM MC68705U3_35C.BIN, 0x0CF8..0x0F43, byte for byte.
  // GENERATED by Code/68705/U3/u3_code/gen_u3_tables.py from the ROM dump - do not edit.
  // u3_rom(a) = ROM byte at 0x0CF8 + a. The firmware indexes the tables with an 8-bit register,
  // so a look-up past the end of one table reads the next one, exactly as here.
  function [7:0] u3_rom(input [9:0] a);
    case (a)
      10'h001: u3_rom = 8'h20;   // 0x0CF9
      10'h002: u3_rom = 8'h28;   // 0x0CFA
      10'h003: u3_rom = 8'h2a;   // 0x0CFB
      10'h004: u3_rom = 8'h50;   // 0x0CFC
      10'h005: u3_rom = 8'h51;   // 0x0CFD
      10'h006: u3_rom = 8'h54;   // 0x0CFE
      10'h007: u3_rom = 8'h55;   // 0x0CFF
      10'h008: u3_rom = 8'h5f;   // 0x0D00
      10'h009: u3_rom = 8'h66;   // 0x0D01
      10'h00a: u3_rom = 8'h6e;   // 0x0D02
      10'h00b: u3_rom = 8'h4e;   // 0x0D03
      10'h00c: u3_rom = 8'h5d;   // 0x0D04
      10'h00d: u3_rom = 8'h08;   // 0x0D05
      10'h00e: u3_rom = 8'h44;   // 0x0D06
      10'h00f: u3_rom = 8'h4f;   // 0x0D07
      10'h010: u3_rom = 8'h77;   // 0x0D08
      10'h011: u3_rom = 8'h11;   // 0x0D09
      10'h012: u3_rom = 8'h6b;   // 0x0D0A
      10'h013: u3_rom = 8'h3b;   // 0x0D0B
      10'h014: u3_rom = 8'h1d;   // 0x0D0C
      10'h015: u3_rom = 8'h3e;   // 0x0D0D
      10'h016: u3_rom = 8'h7e;   // 0x0D0E
      10'h017: u3_rom = 8'h13;   // 0x0D0F
      10'h018: u3_rom = 8'h7f;   // 0x0D10
      10'h019: u3_rom = 8'h3f;   // 0x0D11
      10'h01a: u3_rom = 8'h3a;   // 0x0D12
      10'h01b: u3_rom = 8'h3a;   // 0x0D13
      10'h01c: u3_rom = 8'h52;   // 0x0D14
      10'h01d: u3_rom = 8'h3a;   // 0x0D15
      10'h01e: u3_rom = 8'h3a;   // 0x0D16
      10'h01f: u3_rom = 8'h57;   // 0x0D17
      10'h020: u3_rom = 8'h52;   // 0x0D18
      10'h021: u3_rom = 8'h57;   // 0x0D19
      10'h022: u3_rom = 8'h43;   // 0x0D1A
      10'h023: u3_rom = 8'h44;   // 0x0D1B
      10'h024: u3_rom = 8'h44;   // 0x0D1C
      10'h025: u3_rom = 8'h44;   // 0x0D1D
      10'h026: u3_rom = 8'h43;   // 0x0D1E
      10'h027: u3_rom = 8'h41;   // 0x0D1F
      10'h028: u3_rom = 8'h44;   // 0x0D20
      10'h029: u3_rom = 8'h41;   // 0x0D21
      10'h02c: u3_rom = 8'h55;   // 0x0D24
      10'h02d: u3_rom = 8'h11;   // 0x0D25
      10'h02e: u3_rom = 8'h55;   // 0x0D26
      10'h02f: u3_rom = 8'h11;   // 0x0D27
      10'h030: u3_rom = 8'h55;   // 0x0D28
      10'h031: u3_rom = 8'h11;   // 0x0D29
      10'h032: u3_rom = 8'h55;   // 0x0D2A
      10'h033: u3_rom = 8'h11;   // 0x0D2B
      10'h034: u3_rom = 8'h55;   // 0x0D2C
      10'h035: u3_rom = 8'h11;   // 0x0D2D
      10'h036: u3_rom = 8'h55;   // 0x0D2E
      10'h037: u3_rom = 8'h11;   // 0x0D2F
      10'h038: u3_rom = 8'h55;   // 0x0D30
      10'h039: u3_rom = 8'h11;   // 0x0D31
      10'h03a: u3_rom = 8'h4d;   // 0x0D32
      10'h03b: u3_rom = 8'h9a;   // 0x0D33
      10'h03c: u3_rom = 8'h41;   // 0x0D34
      10'h03d: u3_rom = 8'h82;   // 0x0D35
      10'h03e: u3_rom = 8'h45;   // 0x0D36
      10'h03f: u3_rom = 8'h99;   // 0x0D37
      10'h040: u3_rom = 8'h45;   // 0x0D38
      10'h041: u3_rom = 8'h8b;   // 0x0D39
      10'h042: u3_rom = 8'h49;   // 0x0D3A
      10'h043: u3_rom = 8'h83;   // 0x0D3B
      10'h044: u3_rom = 8'h4c;   // 0x0D3C
      10'h045: u3_rom = 8'h83;   // 0x0D3D
      10'h046: u3_rom = 8'h4c;   // 0x0D3E
      10'h047: u3_rom = 8'h9b;   // 0x0D3F
      10'h048: u3_rom = 8'h45;   // 0x0D40
      10'h049: u3_rom = 8'h82;   // 0x0D41
      10'h04a: u3_rom = 8'h88;   // 0x0D42
      10'h04b: u3_rom = 8'h11;   // 0x0D43
      10'h04c: u3_rom = 8'h8d;   // 0x0D44
      10'h04d: u3_rom = 8'h11;   // 0x0D45
      10'h04e: u3_rom = 8'h88;   // 0x0D46
      10'h04f: u3_rom = 8'h1b;   // 0x0D47
      10'h050: u3_rom = 8'h8d;   // 0x0D48
      10'h051: u3_rom = 8'h1b;   // 0x0D49
      10'h052: u3_rom = 8'h88;   // 0x0D4A
      10'h053: u3_rom = 8'hb1;   // 0x0D4B
      10'h054: u3_rom = 8'h8d;   // 0x0D4C
      10'h055: u3_rom = 8'hb1;   // 0x0D4D
      10'h056: u3_rom = 8'h88;   // 0x0D4E
      10'h057: u3_rom = 8'hbb;   // 0x0D4F
      10'h058: u3_rom = 8'h8d;   // 0x0D50
      10'h059: u3_rom = 8'hbb;   // 0x0D51
      10'h05a: u3_rom = 8'hd8;   // 0x0D52
      10'h05b: u3_rom = 8'h11;   // 0x0D53
      10'h05c: u3_rom = 8'hdd;   // 0x0D54
      10'h05d: u3_rom = 8'h11;   // 0x0D55
      10'h05e: u3_rom = 8'hd8;   // 0x0D56
      10'h05f: u3_rom = 8'h1b;   // 0x0D57
      10'h060: u3_rom = 8'hdd;   // 0x0D58
      10'h061: u3_rom = 8'h1b;   // 0x0D59
      10'h062: u3_rom = 8'hd8;   // 0x0D5A
      10'h063: u3_rom = 8'hb1;   // 0x0D5B
      10'h064: u3_rom = 8'hdd;   // 0x0D5C
      10'h065: u3_rom = 8'hb1;   // 0x0D5D
      10'h066: u3_rom = 8'hd8;   // 0x0D5E
      10'h067: u3_rom = 8'hbb;   // 0x0D5F
      10'h068: u3_rom = 8'hdd;   // 0x0D60
      10'h069: u3_rom = 8'hbb;   // 0x0D61
      10'h06c: u3_rom = 8'h08;   // 0x0D64
      10'h06e: u3_rom = 8'h0e;   // 0x0D66
      10'h070: u3_rom = 8'h0f;   // 0x0D68
      10'h071: u3_rom = 8'h01;   // 0x0D69
      10'h072: u3_rom = 8'h0f;   // 0x0D6A
      10'h073: u3_rom = 8'h07;   // 0x0D6B
      10'h074: u3_rom = 8'h0f;   // 0x0D6C
      10'h075: u3_rom = 8'h1f;   // 0x0D6D
      10'h076: u3_rom = 8'h0f;   // 0x0D6E
      10'h077: u3_rom = 8'h7f;   // 0x0D6F
      10'h078: u3_rom = 8'h8f;   // 0x0D70
      10'h079: u3_rom = 8'hff;   // 0x0D71
      10'h07a: u3_rom = 8'hef;   // 0x0D72
      10'h07b: u3_rom = 8'hff;   // 0x0D73
      10'h07c: u3_rom = 8'hff;   // 0x0D74
      10'h07d: u3_rom = 8'hff;   // 0x0D75
      10'h07e: u3_rom = 8'haa;   // 0x0D76
      10'h07f: u3_rom = 8'h55;   // 0x0D77
      10'h080: u3_rom = 8'h88;   // 0x0D78
      10'h081: u3_rom = 8'h11;   // 0x0D79
      10'h083: u3_rom = 8'h40;   // 0x0D7B
      10'h084: u3_rom = 8'h80;   // 0x0D7C
      10'h085: u3_rom = 8'h01;   // 0x0D7D
      10'h087: u3_rom = 8'h20;   // 0x0D7F
      10'h088: u3_rom = 8'h02;   // 0x0D80
      10'h089: u3_rom = 8'h40;   // 0x0D81
      10'h08a: u3_rom = 8'h0d;   // 0x0D82
      10'h08b: u3_rom = 8'h1a;   // 0x0D83
      10'h08c: u3_rom = 8'h03;   // 0x0D84
      10'h08d: u3_rom = 8'h02;   // 0x0D85
      10'h08e: u3_rom = 8'h05;   // 0x0D86
      10'h08f: u3_rom = 8'h19;   // 0x0D87
      10'h090: u3_rom = 8'h05;   // 0x0D88
      10'h091: u3_rom = 8'h0b;   // 0x0D89
      10'h092: u3_rom = 8'h09;   // 0x0D8A
      10'h093: u3_rom = 8'h03;   // 0x0D8B
      10'h094: u3_rom = 8'h0c;   // 0x0D8C
      10'h095: u3_rom = 8'h0b;   // 0x0D8D
      10'h096: u3_rom = 8'h0c;   // 0x0D8E
      10'h097: u3_rom = 8'h1b;   // 0x0D8F
      10'h098: u3_rom = 8'h05;   // 0x0D90
      10'h099: u3_rom = 8'h02;   // 0x0D91
      10'h09a: u3_rom = 8'h0d;   // 0x0D92
      10'h09b: u3_rom = 8'h1b;   // 0x0D93
      10'h09c: u3_rom = 8'h0d;   // 0x0D94
      10'h09d: u3_rom = 8'h0b;   // 0x0D95
      10'h0a0: u3_rom = 8'h0d;   // 0x0D98
      10'h0a1: u3_rom = 8'h11;   // 0x0D99
      10'h0a2: u3_rom = 8'h40;   // 0x0D9A
      10'h0a3: u3_rom = 8'h80;   // 0x0D9B
      10'h0a4: u3_rom = 8'h4d;   // 0x0D9C
      10'h0a5: u3_rom = 8'h91;   // 0x0D9D
      10'h0a8: u3_rom = 8'h55;   // 0x0DA0
      10'h0a9: u3_rom = 8'h11;   // 0x0DA1
      10'h0aa: u3_rom = 8'h95;   // 0x0DA2
      10'h0ab: u3_rom = 8'hba;   // 0x0DA3
      10'h0ac: u3_rom = 8'hd5;   // 0x0DA4
      10'h0ad: u3_rom = 8'h83;   // 0x0DA5
      10'h0ae: u3_rom = 8'h1d;   // 0x0DA6
      10'h0af: u3_rom = 8'h3b;   // 0x0DA7
      10'h0b0: u3_rom = 8'h54;   // 0x0DA8
      10'h0b1: u3_rom = 8'ha8;   // 0x0DA9
      10'h0b2: u3_rom = 8'h1d;   // 0x0DAA
      10'h0b3: u3_rom = 8'h3a;   // 0x0DAB
      10'h0b4: u3_rom = 8'hd4;   // 0x0DAC
      10'h0b5: u3_rom = 8'ha8;   // 0x0DAD
      10'h0b6: u3_rom = 8'hd4;   // 0x0DAE
      10'h0b7: u3_rom = 8'h80;   // 0x0DAF
      10'h0b8: u3_rom = 8'h54;   // 0x0DB0
      10'h0b9: u3_rom = 8'hab;   // 0x0DB1
      10'h0ba: u3_rom = 8'hc1;   // 0x0DB2
      10'h0bb: u3_rom = 8'h83;   // 0x0DB3
      10'h0bc: u3_rom = 8'h1c;   // 0x0DB4
      10'h0bd: u3_rom = 8'h38;   // 0x0DB5
      10'h0be: u3_rom = 8'h1c;   // 0x0DB6
      10'h0bf: u3_rom = 8'hb0;   // 0x0DB7
      10'h0c0: u3_rom = 8'hc2;   // 0x0DB8
      10'h0c1: u3_rom = 8'h84;   // 0x0DB9
      10'h0c2: u3_rom = 8'h40;   // 0x0DBA
      10'h0c3: u3_rom = 8'ha8;   // 0x0DBB
      10'h0c4: u3_rom = 8'h63;   // 0x0DBC
      10'h0c5: u3_rom = 8'h82;   // 0x0DBD
      10'h0c6: u3_rom = 8'h61;   // 0x0DBE
      10'h0c7: u3_rom = 8'h86;   // 0x0DBF
      10'h0c8: u3_rom = 8'h55;   // 0x0DC0
      10'h0c9: u3_rom = 8'haa;   // 0x0DC1
      10'h0ca: u3_rom = 8'hd5;   // 0x0DC2
      10'h0cb: u3_rom = 8'h81;   // 0x0DC3
      10'h0cc: u3_rom = 8'h55;   // 0x0DC4
      10'h0cd: u3_rom = 8'hae;   // 0x0DC5
      10'h0ce: u3_rom = 8'hd5;   // 0x0DC6
      10'h0cf: u3_rom = 8'h85;   // 0x0DC7
      10'h0d0: u3_rom = 8'hd4;   // 0x0DC8
      10'h0d1: u3_rom = 8'h2b;   // 0x0DC9
      10'h0d2: u3_rom = 8'h1c;   // 0x0DCA
      10'h0d3: u3_rom = 8'h10;   // 0x0DCB
      10'h0d4: u3_rom = 8'h41;   // 0x0DCC
      10'h0d5: u3_rom = 8'haa;   // 0x0DCD
      10'h0d6: u3_rom = 8'h42;   // 0x0DCE
      10'h0d7: u3_rom = 8'hc0;   // 0x0DCF
      10'h0d8: u3_rom = 8'h41;   // 0x0DD0
      10'h0d9: u3_rom = 8'hc6;   // 0x0DD1
      10'h0da: u3_rom = 8'h22;   // 0x0DD2
      10'h0db: u3_rom = 8'h44;   // 0x0DD3
      10'h0dc: u3_rom = 8'h22;   // 0x0DD4
      10'h0dd: u3_rom = 8'h10;   // 0x0DD5
      10'h0de: u3_rom = 8'h16;   // 0x0DD6
      10'h0df: u3_rom = 8'h68;   // 0x0DD7
      10'h0e0: u3_rom = 8'hdc;   // 0x0DD8
      10'h0e1: u3_rom = 8'h99;   // 0x0DD9
      10'h0e2: u3_rom = 8'h57;   // 0x0DDA
      10'h0e3: u3_rom = 8'hea;   // 0x0DDB
      10'h0e4: u3_rom = 8'h13;   // 0x0DDC
      10'h0e5: u3_rom = 8'h43;   // 0x0DDD
      10'h0e8: u3_rom = 8'h38;   // 0x0DE0
      10'h0e9: u3_rom = 8'h3e;   // 0x0DE1
      10'h0ea: u3_rom = 8'h3c;   // 0x0DE2
      10'h0eb: u3_rom = 8'h3e;   // 0x0DE3
      10'h0ec: u3_rom = 8'h3c;   // 0x0DE4
      10'h0ed: u3_rom = 8'h3e;   // 0x0DE5
      10'h0ee: u3_rom = 8'h3e;   // 0x0DE6
      10'h0ef: u3_rom = 8'h3c;   // 0x0DE7
      10'h0f0: u3_rom = 8'h3e;   // 0x0DE8
      10'h0f1: u3_rom = 8'h3c;   // 0x0DE9
      10'h0f2: u3_rom = 8'h3e;   // 0x0DEA
      10'h0f8: u3_rom = 8'h3e;   // 0x0DF0
      10'h0fa: u3_rom = 8'h76;   // 0x0DF2
      10'h0fc: u3_rom = 8'hb4;   // 0x0DF4
      10'h0fe: u3_rom = 8'hf0;   // 0x0DF6
      10'h0ff: u3_rom = 8'h01;   // 0x0DF7
      10'h100: u3_rom = 8'h2e;   // 0x0DF8
      10'h101: u3_rom = 8'h01;   // 0x0DF9
      10'h102: u3_rom = 8'h6a;   // 0x0DFA
      10'h103: u3_rom = 8'h01;   // 0x0DFB
      10'h104: u3_rom = 8'ha8;   // 0x0DFC
      10'h105: u3_rom = 8'h01;   // 0x0DFD
      10'h106: u3_rom = 8'he6;   // 0x0DFE
      10'h107: u3_rom = 8'h02;   // 0x0DFF
      10'h108: u3_rom = 8'h22;   // 0x0E00
      10'h109: u3_rom = 8'h02;   // 0x0E01
      10'h10a: u3_rom = 8'h60;   // 0x0E02
      10'h10b: u3_rom = 8'h02;   // 0x0E03
      10'h10c: u3_rom = 8'h9c;   // 0x0E04
      10'h112: u3_rom = 8'h3e;   // 0x0E0A
      10'h114: u3_rom = 8'h78;   // 0x0E0C
      10'h116: u3_rom = 8'hb6;   // 0x0E0E
      10'h118: u3_rom = 8'hf2;   // 0x0E10
      10'h119: u3_rom = 8'h01;   // 0x0E11
      10'h11a: u3_rom = 8'h30;   // 0x0E12
      10'h11b: u3_rom = 8'h01;   // 0x0E13
      10'h11c: u3_rom = 8'h6c;   // 0x0E14
      10'h11d: u3_rom = 8'h01;   // 0x0E15
      10'h11e: u3_rom = 8'haa;   // 0x0E16
      10'h11f: u3_rom = 8'h01;   // 0x0E17
      10'h120: u3_rom = 8'he8;   // 0x0E18
      10'h121: u3_rom = 8'h02;   // 0x0E19
      10'h122: u3_rom = 8'h24;   // 0x0E1A
      10'h123: u3_rom = 8'h02;   // 0x0E1B
      10'h124: u3_rom = 8'h62;   // 0x0E1C
      10'h125: u3_rom = 8'h02;   // 0x0E1D
      10'h126: u3_rom = 8'h9e;   // 0x0E1E
      10'h129: u3_rom = 8'h0e;   // 0x0E21
      10'h12a: u3_rom = 8'h10;   // 0x0E22
      10'h12b: u3_rom = 8'h1c;   // 0x0E23
      10'h12c: u3_rom = 8'h20;   // 0x0E24
      10'h12d: u3_rom = 8'h2a;   // 0x0E25
      10'h12e: u3_rom = 8'h30;   // 0x0E26
      10'h12f: u3_rom = 8'h38;   // 0x0E27
      10'h130: u3_rom = 8'h40;   // 0x0E28
      10'h131: u3_rom = 8'h46;   // 0x0E29
      10'h132: u3_rom = 8'h50;   // 0x0E2A
      10'h133: u3_rom = 8'h54;   // 0x0E2B
      10'h134: u3_rom = 8'h60;   // 0x0E2C
      10'h135: u3_rom = 8'h62;   // 0x0E2D
      10'h136: u3_rom = 8'h70;   // 0x0E2E
      10'h137: u3_rom = 8'h70;   // 0x0E2F
      10'h138: u3_rom = 8'h80;   // 0x0E30
      10'h139: u3_rom = 8'h7e;   // 0x0E31
      10'h13a: u3_rom = 8'h90;   // 0x0E32
      10'h13b: u3_rom = 8'h8c;   // 0x0E33
      10'h13c: u3_rom = 8'ha0;   // 0x0E34
      10'h13d: u3_rom = 8'h9a;   // 0x0E35
      10'h13e: u3_rom = 8'hb0;   // 0x0E36
      10'h140: u3_rom = 8'h1f;   // 0x0E38
      10'h141: u3_rom = 8'h1c;   // 0x0E39
      10'h142: u3_rom = 8'h1f;   // 0x0E3A
      10'h143: u3_rom = 8'h1e;   // 0x0E3B
      10'h144: u3_rom = 8'h1f;   // 0x0E3C
      10'h145: u3_rom = 8'h1e;   // 0x0E3D
      10'h146: u3_rom = 8'h1f;   // 0x0E3E
      10'h147: u3_rom = 8'h1f;   // 0x0E3F
      10'h148: u3_rom = 8'h1e;   // 0x0E40
      10'h149: u3_rom = 8'h1f;   // 0x0E41
      10'h14a: u3_rom = 8'h1e;   // 0x0E42
      10'h14b: u3_rom = 8'h1f;   // 0x0E43
      10'h14f: u3_rom = 8'h01;   // 0x0E47
      10'h151: u3_rom = 8'h02;   // 0x0E49
      10'h153: u3_rom = 8'h03;   // 0x0E4B
      10'h155: u3_rom = 8'h04;   // 0x0E4D
      10'h157: u3_rom = 8'h05;   // 0x0E4F
      10'h159: u3_rom = 8'h06;   // 0x0E51
      10'h15b: u3_rom = 8'h07;   // 0x0E53
      10'h15d: u3_rom = 8'h08;   // 0x0E55
      10'h15f: u3_rom = 8'h09;   // 0x0E57
      10'h160: u3_rom = 8'h01;   // 0x0E58
      10'h162: u3_rom = 8'h01;   // 0x0E5A
      10'h163: u3_rom = 8'h01;   // 0x0E5B
      10'h164: u3_rom = 8'h01;   // 0x0E5C
      10'h165: u3_rom = 8'h02;   // 0x0E5D
      10'h166: u3_rom = 8'h01;   // 0x0E5E
      10'h167: u3_rom = 8'h03;   // 0x0E5F
      10'h168: u3_rom = 8'h01;   // 0x0E60
      10'h169: u3_rom = 8'h04;   // 0x0E61
      10'h16a: u3_rom = 8'h01;   // 0x0E62
      10'h16b: u3_rom = 8'h05;   // 0x0E63
      10'h16c: u3_rom = 8'h01;   // 0x0E64
      10'h16d: u3_rom = 8'h06;   // 0x0E65
      10'h16e: u3_rom = 8'h01;   // 0x0E66
      10'h16f: u3_rom = 8'h07;   // 0x0E67
      10'h170: u3_rom = 8'h01;   // 0x0E68
      10'h171: u3_rom = 8'h08;   // 0x0E69
      10'h172: u3_rom = 8'h01;   // 0x0E6A
      10'h173: u3_rom = 8'h09;   // 0x0E6B
      10'h174: u3_rom = 8'h02;   // 0x0E6C
      10'h176: u3_rom = 8'h02;   // 0x0E6E
      10'h177: u3_rom = 8'h01;   // 0x0E6F
      10'h178: u3_rom = 8'h02;   // 0x0E70
      10'h179: u3_rom = 8'h02;   // 0x0E71
      10'h17a: u3_rom = 8'h02;   // 0x0E72
      10'h17b: u3_rom = 8'h03;   // 0x0E73
      10'h17c: u3_rom = 8'h02;   // 0x0E74
      10'h17d: u3_rom = 8'h04;   // 0x0E75
      10'h17e: u3_rom = 8'h02;   // 0x0E76
      10'h17f: u3_rom = 8'h05;   // 0x0E77
      10'h180: u3_rom = 8'h02;   // 0x0E78
      10'h181: u3_rom = 8'h06;   // 0x0E79
      10'h182: u3_rom = 8'h02;   // 0x0E7A
      10'h183: u3_rom = 8'h07;   // 0x0E7B
      10'h184: u3_rom = 8'h02;   // 0x0E7C
      10'h185: u3_rom = 8'h08;   // 0x0E7D
      10'h186: u3_rom = 8'h02;   // 0x0E7E
      10'h187: u3_rom = 8'h09;   // 0x0E7F
      10'h188: u3_rom = 8'h03;   // 0x0E80
      10'h18a: u3_rom = 8'h03;   // 0x0E82
      10'h18b: u3_rom = 8'h01;   // 0x0E83
      10'h18c: u3_rom = 8'h03;   // 0x0E84
      10'h18d: u3_rom = 8'h02;   // 0x0E85
      10'h18e: u3_rom = 8'h03;   // 0x0E86
      10'h18f: u3_rom = 8'h03;   // 0x0E87
      10'h190: u3_rom = 8'h03;   // 0x0E88
      10'h191: u3_rom = 8'h04;   // 0x0E89
      10'h192: u3_rom = 8'h03;   // 0x0E8A
      10'h193: u3_rom = 8'h05;   // 0x0E8B
      10'h194: u3_rom = 8'h03;   // 0x0E8C
      10'h195: u3_rom = 8'h06;   // 0x0E8D
      10'h196: u3_rom = 8'h03;   // 0x0E8E
      10'h197: u3_rom = 8'h07;   // 0x0E8F
      10'h198: u3_rom = 8'h03;   // 0x0E90
      10'h199: u3_rom = 8'h08;   // 0x0E91
      10'h19a: u3_rom = 8'h03;   // 0x0E92
      10'h19b: u3_rom = 8'h09;   // 0x0E93
      10'h19c: u3_rom = 8'h04;   // 0x0E94
      10'h19e: u3_rom = 8'h04;   // 0x0E96
      10'h19f: u3_rom = 8'h01;   // 0x0E97
      10'h1a0: u3_rom = 8'h04;   // 0x0E98
      10'h1a1: u3_rom = 8'h02;   // 0x0E99
      10'h1a2: u3_rom = 8'h04;   // 0x0E9A
      10'h1a3: u3_rom = 8'h03;   // 0x0E9B
      10'h1a4: u3_rom = 8'h04;   // 0x0E9C
      10'h1a5: u3_rom = 8'h04;   // 0x0E9D
      10'h1a6: u3_rom = 8'h04;   // 0x0E9E
      10'h1a7: u3_rom = 8'h05;   // 0x0E9F
      10'h1a8: u3_rom = 8'h04;   // 0x0EA0
      10'h1a9: u3_rom = 8'h06;   // 0x0EA1
      10'h1aa: u3_rom = 8'h04;   // 0x0EA2
      10'h1ab: u3_rom = 8'h07;   // 0x0EA3
      10'h1ac: u3_rom = 8'h04;   // 0x0EA4
      10'h1ad: u3_rom = 8'h08;   // 0x0EA5
      10'h1ae: u3_rom = 8'h04;   // 0x0EA6
      10'h1af: u3_rom = 8'h09;   // 0x0EA7
      10'h1b0: u3_rom = 8'h05;   // 0x0EA8
      10'h1b2: u3_rom = 8'h05;   // 0x0EAA
      10'h1b3: u3_rom = 8'h01;   // 0x0EAB
      10'h1b4: u3_rom = 8'h05;   // 0x0EAC
      10'h1b5: u3_rom = 8'h02;   // 0x0EAD
      10'h1b6: u3_rom = 8'h05;   // 0x0EAE
      10'h1b7: u3_rom = 8'h03;   // 0x0EAF
      10'h1b8: u3_rom = 8'h05;   // 0x0EB0
      10'h1b9: u3_rom = 8'h04;   // 0x0EB1
      10'h1ba: u3_rom = 8'h05;   // 0x0EB2
      10'h1bb: u3_rom = 8'h05;   // 0x0EB3
      10'h1bc: u3_rom = 8'h05;   // 0x0EB4
      10'h1bd: u3_rom = 8'h06;   // 0x0EB5
      10'h1be: u3_rom = 8'h05;   // 0x0EB6
      10'h1bf: u3_rom = 8'h07;   // 0x0EB7
      10'h1c0: u3_rom = 8'h05;   // 0x0EB8
      10'h1c1: u3_rom = 8'h08;   // 0x0EB9
      10'h1c2: u3_rom = 8'h05;   // 0x0EBA
      10'h1c3: u3_rom = 8'h09;   // 0x0EBB
      10'h1c4: u3_rom = 8'h06;   // 0x0EBC
      10'h1c6: u3_rom = 8'h06;   // 0x0EBE
      10'h1c7: u3_rom = 8'h01;   // 0x0EBF
      10'h1c8: u3_rom = 8'h06;   // 0x0EC0
      10'h1c9: u3_rom = 8'h02;   // 0x0EC1
      10'h1ca: u3_rom = 8'h06;   // 0x0EC2
      10'h1cb: u3_rom = 8'h03;   // 0x0EC3
      10'h1cc: u3_rom = 8'h06;   // 0x0EC4
      10'h1cd: u3_rom = 8'h04;   // 0x0EC5
      10'h1ce: u3_rom = 8'h06;   // 0x0EC6
      10'h1cf: u3_rom = 8'h05;   // 0x0EC7
      10'h1d0: u3_rom = 8'h06;   // 0x0EC8
      10'h1d1: u3_rom = 8'h06;   // 0x0EC9
      10'h1d2: u3_rom = 8'h06;   // 0x0ECA
      10'h1d3: u3_rom = 8'h07;   // 0x0ECB
      10'h1d4: u3_rom = 8'h06;   // 0x0ECC
      10'h1d5: u3_rom = 8'h08;   // 0x0ECD
      10'h1d6: u3_rom = 8'h06;   // 0x0ECE
      10'h1d7: u3_rom = 8'h09;   // 0x0ECF
      10'h1d8: u3_rom = 8'h07;   // 0x0ED0
      10'h1da: u3_rom = 8'h07;   // 0x0ED2
      10'h1db: u3_rom = 8'h01;   // 0x0ED3
      10'h1dc: u3_rom = 8'h07;   // 0x0ED4
      10'h1dd: u3_rom = 8'h02;   // 0x0ED5
      10'h1de: u3_rom = 8'h07;   // 0x0ED6
      10'h1df: u3_rom = 8'h03;   // 0x0ED7
      10'h1e0: u3_rom = 8'h07;   // 0x0ED8
      10'h1e1: u3_rom = 8'h04;   // 0x0ED9
      10'h1e2: u3_rom = 8'h07;   // 0x0EDA
      10'h1e3: u3_rom = 8'h05;   // 0x0EDB
      10'h1e4: u3_rom = 8'h07;   // 0x0EDC
      10'h1e5: u3_rom = 8'h06;   // 0x0EDD
      10'h1e6: u3_rom = 8'h07;   // 0x0EDE
      10'h1e7: u3_rom = 8'h07;   // 0x0EDF
      10'h1e8: u3_rom = 8'h07;   // 0x0EE0
      10'h1e9: u3_rom = 8'h08;   // 0x0EE1
      10'h1ea: u3_rom = 8'h07;   // 0x0EE2
      10'h1eb: u3_rom = 8'h09;   // 0x0EE3
      10'h1ec: u3_rom = 8'h08;   // 0x0EE4
      10'h1ee: u3_rom = 8'h08;   // 0x0EE6
      10'h1ef: u3_rom = 8'h01;   // 0x0EE7
      10'h1f0: u3_rom = 8'h08;   // 0x0EE8
      10'h1f1: u3_rom = 8'h02;   // 0x0EE9
      10'h1f2: u3_rom = 8'h08;   // 0x0EEA
      10'h1f3: u3_rom = 8'h03;   // 0x0EEB
      10'h1f4: u3_rom = 8'h08;   // 0x0EEC
      10'h1f5: u3_rom = 8'h04;   // 0x0EED
      10'h1f6: u3_rom = 8'h08;   // 0x0EEE
      10'h1f7: u3_rom = 8'h05;   // 0x0EEF
      10'h1f8: u3_rom = 8'h08;   // 0x0EF0
      10'h1f9: u3_rom = 8'h06;   // 0x0EF1
      10'h1fa: u3_rom = 8'h08;   // 0x0EF2
      10'h1fb: u3_rom = 8'h07;   // 0x0EF3
      10'h1fc: u3_rom = 8'h08;   // 0x0EF4
      10'h1fd: u3_rom = 8'h08;   // 0x0EF5
      10'h1fe: u3_rom = 8'h08;   // 0x0EF6
      10'h1ff: u3_rom = 8'h09;   // 0x0EF7
      10'h200: u3_rom = 8'h09;   // 0x0EF8
      10'h202: u3_rom = 8'h09;   // 0x0EFA
      10'h203: u3_rom = 8'h01;   // 0x0EFB
      10'h204: u3_rom = 8'h09;   // 0x0EFC
      10'h205: u3_rom = 8'h02;   // 0x0EFD
      10'h206: u3_rom = 8'h09;   // 0x0EFE
      10'h207: u3_rom = 8'h03;   // 0x0EFF
      10'h208: u3_rom = 8'h09;   // 0x0F00
      10'h209: u3_rom = 8'h04;   // 0x0F01
      10'h20a: u3_rom = 8'h09;   // 0x0F02
      10'h20b: u3_rom = 8'h05;   // 0x0F03
      10'h20c: u3_rom = 8'h09;   // 0x0F04
      10'h20d: u3_rom = 8'h06;   // 0x0F05
      10'h20e: u3_rom = 8'h09;   // 0x0F06
      10'h20f: u3_rom = 8'h07;   // 0x0F07
      10'h210: u3_rom = 8'h09;   // 0x0F08
      10'h211: u3_rom = 8'h08;   // 0x0F09
      10'h212: u3_rom = 8'h09;   // 0x0F0A
      10'h213: u3_rom = 8'h09;   // 0x0F0B
      10'h214: u3_rom = 8'h01;   // 0x0F0C
      10'h215: u3_rom = 8'h02;   // 0x0F0D
      10'h216: u3_rom = 8'h04;   // 0x0F0E
      10'h217: u3_rom = 8'h08;   // 0x0F0F
      10'h240: u3_rom = 8'h25;   // 0x0F38
      default: u3_rom = 8'h00;
    endcase
  endfunction
  // END GENERATED u3_rom

  // Table offsets from 0x0CF8 (u3_tables.h)
  localparam [9:0] T_DIGIT     = 10'h000;  // 0x0CF8
  localparam [9:0] T_LABEL_32  = 10'h01A;  // 0x0D12
  localparam [9:0] T_LABEL_10  = 10'h022;  // 0x0D1A
  localparam [9:0] T_CHARACTER = 10'h02A;  // 0x0D22
  localparam [9:0] T_MLENGTH   = 10'h0E6;  // 0x0DDE
  localparam [9:0] T_MSTART    = 10'h0F3;  // 0x0DEB
  localparam [9:0] T_HSTART    = 10'h127;  // 0x0E1F
  localparam [9:0] T_MDAYS     = 10'h13F;  // 0x0E37
  localparam [9:0] T_DECIMAL   = 10'h14C;  // 0x0E44
  localparam [9:0] T_RING      = 10'h214;  // 0x0F0C

  function [7:0] t_digit(input [7:0] x);  t_digit = u3_rom(T_DIGIT + {2'b00, x});   endfunction
  function [7:0] t_dec(input [7:0] x);    t_dec   = u3_rom(T_DECIMAL + {2'b00, x}); endfunction
  function [7:0] f_octal(input [7:0] v);  f_octal = t_digit({5'd0, v[2:0]} + 8'h10); endfunction
  function [7:0] f_decimal(input [7:0] i); f_decimal = t_digit(t_dec(i) + 8'h10);   endfunction
  // YEAR_TWO_DIGITS (u3.c): the year itself, or year mod 100 with FIX_YEAR_2000
  function [7:0] year_two_digits(input [7:0] y);
    if (FIX_YEAR_2000 == 0)  year_two_digits = y;
    else if (y >= 8'd200)    year_two_digits = y - 8'd200;
    else if (y >= 8'd100)    year_two_digits = y - 8'd100;
    else                     year_two_digits = y;
  endfunction

  /*******************************************************************************
   ** The firmware's variables (u3.h u3_ram_t; RAM address in the comment)      **
   *******************************************************************************/
  reg [7:0] character [0:3];   // 0x10
  reg [7:0] data      [0:4];   // 0x14
  reg [7:0] status;            // 0x19
  reg [7:0] config_b;          // 0x1A
  reg [7:0] mode;              // 0x1B
  reg [7:0] command;           // 0x1C
  reg [7:0] format;            // 0x1D
  reg [7:0] shift;             // 0x1E
  reg [7:0] year, month, day, hour, minute, second, leap;   // 0x20..0x26
  reg [7:0] clock_bytes [0:3]; // 0x47
  reg [7:0] history_ticks;     // 0x5B
  reg [7:0] half_second_ticks; // 0x5C
  reg [7:0] half_seconds;      // 0x5D
  reg [7:0] history [0:17];    // 0x5E
  reg [7:0] port_d_sample;     // 0x70
  reg [7:0] bar_ticks;         // 0x71
  reg [7:0] hit_count;         // 0x72
  reg [7:0] busy_count;        // 0x73
  reg [7:0] port_b;            // PB: bit 5 STAT4, bit 6 READ
  reg [7:0] port_c;            // PC between frames: bits 2..0 = STAT2..0

  wire [7:0] s_year2 = year_two_digits(year);

  assign STAT4 = port_b[5];

  // ---- STAT3 idle pulse (0x014E-0x0161), only with STAT3_PULSE = 1 ----
  // r_loop_top: the next S_IDLE cycle is at 0x014E (after reset or a command), or the
  // 255 polls have run out; then the chip pulses STAT3 - if the FIFO is still empty.
  reg        r_loop_top = 1'b1;
  reg [31:0] r_poll     = 32'd0;     // sysclk spent polling since the last pulse
  reg [31:0] r_high     = 32'd0;     // sysclk STAT3 has still to stay high
  assign STAT3 = (STAT3_PULSE != 0) && (r_high != 32'd0);
  assign READ  = port_b[6];

  localparam [7:0] MODE_STATISTICS = 8'h02, MODE_DATE = 8'h04, MODE_WIDE = 8'h08, MODE_LABELLED = 8'h10;
  localparam [7:0] FORMAT_DECODED = 8'h01, FORMAT_BINARY = 8'h02, FORMAT_HOLD = 8'h08, FORMAT_AFTERGLOW = 8'h10;

  /*******************************************************************************
   ** Port C: the variable, or the frame word while a frame goes out            **
   *******************************************************************************/
  reg       r_ser;
  reg [7:0] r_word;
  wire [7:0] s_port_c = r_ser ? r_word : port_c;
  assign STAT_2_0 = s_port_c[2:0];
  assign DISP_5_1 = s_port_c[7:3];

  /*******************************************************************************
   ** FIFO clock event (same as PANCAL_68705_CLOCK)                             **
   *******************************************************************************/
`ifdef FPGA_FF_MODE
  wire s_fifo_evt = CLK_EN;
`else
  reg  r_clk_d = 1'b0;
  always @(posedge sysclk) r_clk_d <= CLK;
  wire s_fifo_evt = CLK & ~r_clk_d;
`endif

  /*******************************************************************************
   ** The three channels of the frame, from the variables (0x01B4, 0x01ED,      **
   ** 0x037B). Combinational; taken into r_frame in one state.                  **
   *******************************************************************************/
  reg [7:0] ch1 [0:7];
  reg [7:0] up  [0:7];
  reg [7:0] lo  [0:7];
  reg       blank;
  reg [7:0] tv [0:3];
  reg [7:0] hi_b, lo_b;
  integer   k;

  always @* begin
    // ---- channel 1: Characters (0x01B4) ----
    for (k = 0; k < 4; k = k + 1) begin
      ch1[2*k+1] = u3_rom(T_CHARACTER + {2'b00, character[k][6:0], 1'b0});
      ch1[2*k]   = u3_rom(T_CHARACTER + {2'b00, character[k][6:0], 1'b1});
    end

    // ---- channel 2: UpperDigits (0x01ED) ----
    for (k = 0; k < 8; k = k + 1) up[k] = 8'h00;
    tv[0] = day; tv[1] = hour; tv[2] = minute; tv[3] = second;
    hi_b = data[1]; lo_b = data[2];
    blank = 1'b0;
    if (mode & MODE_STATISTICS) begin
      if (mode & MODE_DATE) begin                       // YearAndMonth 0x0323
        if (year >= 8'h4F && (FIX_YEAR_2000 == 0 || year < 8'd100)) begin up[0] = 8'h11; up[1] = 8'h3F; end
        else                                                          begin up[0] = 8'h6B; up[1] = 8'h77; end
        up[2] = f_decimal({s_year2[6:0], 1'b0});
        up[3] = f_decimal({s_year2[6:0], 1'b1});
        up[4] = 8'h00;
        up[5] = 8'h80;
        up[6] = f_decimal({month[6:0], 1'b0});
        up[7] = f_decimal({month[6:0], 1'b1});
      end else begin                                    // DayAndTime 0x02E7
        for (k = 0; k < 4; k = k + 1) begin
          up[2*k]   = f_decimal({tv[k][6:0], 1'b0});
          up[2*k+1] = f_decimal({tv[k][6:0], 1'b1});
        end
        up[7] = up[7] | 8'h80;
        up[5] = up[5] | 8'h80;
        up[3] = up[3] | 8'h80;
      end
    end else if (format & (FORMAT_DECODED | FORMAT_BINARY)) begin   // TwoBitsPerPlace 0x02AA
      for (k = 0; k < 4; k = k + 1) begin
        up[7-k] = t_digit({6'd0, lo_b[2*k+1 -: 2]} + 8'd4);
        up[3-k] = t_digit({6'd0, hi_b[2*k+1 -: 2]} + 8'd4);
      end
    end else if (mode & MODE_WIDE) begin               // 0x0205: two dashes
      up[3] = 8'h08;
      up[4] = 8'h08;
    end else begin                                      // 0x0213: eight octal digits
      up[7] = f_octal(data[2]);
      up[6] = f_octal(data[2] >> 3);
      up[5] = f_octal({data[1][5:0], 2'b00} | (data[2] >> 6));
      up[4] = f_octal(data[1] >> 1);
      up[3] = f_octal(data[1] >> 4);
      up[2] = f_octal({data[0][6:0], 1'b0} | (data[1] >> 7));
      up[1] = f_octal(data[0] >> 2);
      up[0] = f_octal(data[0] >> 5);
      blank = 1'b1;                                     // BlankLeadingZeros 0x028B, from 0
      for (k = 0; k < 7; k = k + 1) begin
        if (blank && up[k] == 8'h77) up[k] = 8'h00;
        else blank = 1'b0;
      end
      if (mode & MODE_LABELLED) begin                   // 0x029F
        up[0] = 8'h4F;
        up[1] = 8'h66;
        up[3] = up[3] | 8'h80;
      end
    end

    // ---- channel 3: LowerDigits (0x037B) ----
    for (k = 0; k < 8; k = k + 1) lo[k] = 8'h00;
    hi_b = data[3]; lo_b = data[4];
    if ((mode & MODE_STATISTICS) || (format & (FORMAT_DECODED | FORMAT_BINARY))) begin
      for (k = 0; k < 4; k = k + 1) begin               // TwoBitsPerPlace 0x043C
        lo[7-k] = t_digit({6'd0, lo_b[2*k+1 -: 2]} + 8'd4);
        lo[3-k] = t_digit({6'd0, hi_b[2*k+1 -: 2]} + 8'd4);
      end
    end else begin
      lo[7] = f_octal(data[4]);
      lo[6] = f_octal(data[4] >> 3);
      lo[5] = f_octal({data[3][5:0], 2'b00} | (data[4] >> 6));
      lo[4] = f_octal(data[3] >> 1);
      lo[3] = f_octal(data[3] >> 4);
      if (mode & MODE_WIDE) begin                       // 0x03FD: 24 bits
        lo[2] = f_octal({data[2][6:0], 1'b0} | (data[3] >> 7));
        lo[1] = f_octal(data[2] >> 2);
        lo[0] = f_octal(data[2] >> 5);
        blank = 1'b1;                                   // 0x03EB, from 0
        for (k = 0; k < 7; k = k + 1) begin
          if (blank && lo[k] == 8'h77) lo[k] = 8'h00;
          else blank = 1'b0;
        end
      end else begin                                    // 0x03D9: 16 bits
        lo[2] = t_digit({7'd0, data[3][7]} + 8'h10);
        lo[1] = 8'h00;
        lo[0] = 8'h00;
        blank = 1'b1;                                   // 0x042B, from 2
        for (k = 2; k < 7; k = k + 1) begin
          if (blank && lo[k] == 8'h77) lo[k] = 8'h00;
          else blank = 1'b0;
        end
      end
    end
  end

  /*******************************************************************************
   ** The frame (0x04A7): 64 words. Word n < 32 is RAM byte n of the picture    **
   ** (bits 6,5,4 = channel 1,2,3 bit n; bits 2,1,0 = channel 1,2,3 bit n+32),  **
   ** word n >= 32 is (that byte & 7) << 4 through the ROM table at 0x0086.     **
   ** Channel bit n = frame byte (7 - n/8) of the channel, bit n%8.             **
   *******************************************************************************/
  reg [191:0] r_frame;        // byte i at [8*i +: 8]: ch1 0..7, ch2 8..15, ch3 16..23
  reg [5:0]   r_n;

  // bit n of a channel: frame byte (base - n/8), bit n%8; base = 7, 15, 23 for channel 1, 2, 3
  function frame_bit(input [191:0] f, input [4:0] base, input [5:0] n);
    reg [4:0] byte_index;
    begin
      byte_index = base - {2'b00, n[5:3]};
      frame_bit  = f[{byte_index, n[2:0]}];
    end
  endfunction

  function [7:0] frame_word(input [191:0] f, input [5:0] n);
    begin
      if (!n[5])
        frame_word = {1'b1, frame_bit(f, 5'd7, n), frame_bit(f, 5'd15, n), frame_bit(f, 5'd23, n), 1'b0,
                      frame_bit(f, 5'd7, {1'b1, n[4:0]}), frame_bit(f, 5'd15, {1'b1, n[4:0]}),
                      frame_bit(f, 5'd23, {1'b1, n[4:0]})};
      else
        frame_word = {1'b1, frame_bit(f, 5'd7, n), frame_bit(f, 5'd15, n), frame_bit(f, 5'd23, n), 4'b0000};
    end
  endfunction

  /*******************************************************************************
   ** State machine                                                             **
   *******************************************************************************/
  localparam [5:0]
    S_RESET   = 6'd0,  S_RCC_A  = 6'd1,  S_RCC_D  = 6'd2,  S_IDLE   = 6'd3,
    S_TMR1    = 6'd4,  S_TMR2   = 6'd5,  S_TMR3   = 6'd6,  S_TMR4   = 6'd7,
    S_FIFO_W  = 6'd8,  S_FIFO_R = 6'd9,  S_FIFO_G = 6'd10, S_CMD    = 6'd11,
    S_CLKR1   = 6'd12, S_CLKR2  = 6'd13, S_CLKR3  = 6'd14, S_CLKW1  = 6'd15,
    S_CLKW2   = 6'd16, S_CLKW3  = 6'd17, S_CLKDONE= 6'd18, S_DISP_R = 6'd19,
    S_DISP_G  = 6'd20, S_DISP_A = 6'd21, S_AFTER1 = 6'd22, S_AFTER2 = 6'd23,
    S_ANS_LO  = 6'd24, S_ANS_HI = 6'd25, S_C2D_Y  = 6'd26, S_C2D_M  = 6'd27,
    S_C2D_H   = 6'd28, S_C2D_MI = 6'd29, S_D2C_Y  = 6'd30, S_D2C_1  = 6'd31,
    S_D2C_2   = 6'd32, S_WCC    = 6'd33, S_WCC_GAP= 6'd34, S_PIPE   = 6'd35,
    S_FRAME   = 6'd36, S_SER_LO = 6'd37, S_SER_HI = 6'd38, S_SYNC   = 6'd39;

  reg [5:0]  r_state;
  reg [5:0]  r_ret_fifo, r_ret_rcc, r_ret_ans, r_ret_c2d, r_ret_d2c, r_ret_wcc;
  reg [7:0]  r_byte;              // the byte the FIFO read gave
  reg [31:0] r_wait;
  reg [15:0] r_ticks;             // timer interrupts due
  reg [7:0]  r_tdr;               // TDR, the 6805 timer data register
  reg [5:0]  r_ret_tmr;
  reg [3:0]  r_step;              // clock chip read step / write step low bits
  reg [4:0]  r_wstep;
  reg [7:0]  r_units;
  reg [7:0]  r_cmd;               // the whole command byte
  reg [2:0]  r_count, r_need;     // display command: bytes read / bytes it takes
  reg [7:0]  r_buf [0:4];
  reg [15:0] r_rest, r_length, r_secs, r_half;
  reg [7:0]  r_cnt;

  assign IDLE = (r_state == S_IDLE) && (r_ticks == 16'd0) && !EMP_n;

  // The clock chip registers in the order ReadClockChip (0x0AC0) reads them.
  function [3:0] rcc_reg(input [3:0] s);
    case (s)
      4'd0: rcc_reg = 4'h0;  4'd1: rcc_reg = 4'hF;  4'd2: rcc_reg = 4'hC;  4'd3: rcc_reg = 4'hD;
      4'd4: rcc_reg = 4'hA;  4'd5: rcc_reg = 4'hB;  4'd6: rcc_reg = 4'h8;  4'd7: rcc_reg = 4'h9;
      4'd8: rcc_reg = 4'h6;  4'd9: rcc_reg = 4'h7;  4'd10: rcc_reg = 4'h4; 4'd11: rcc_reg = 4'h5;
      4'd12: rcc_reg = 4'h2; 4'd13: rcc_reg = 4'h3; default: rcc_reg = 4'h0;
    endcase
  endfunction

  // WriteClockChip (0x09EE): the byte put on port A for write number s (register << 4 | value).
  function [7:0] wcc_byte(input [4:0] s);
    case (s)
      5'd0:  wcc_byte = 8'h0F;                                   // control: stop
      5'd1:  wcc_byte = 8'hF0;
      5'd2:  wcc_byte = 8'h05;
      5'd3:  wcc_byte = {4'h0, leap[1:0], 2'b00} | 8'hF1;        // leap year counter, 24-hour mode
      5'd4:  wcc_byte = t_dec({s_year2[6:0], 1'b0}) | 8'hD0;
      5'd5:  wcc_byte = t_dec({s_year2[6:0], 1'b1}) | 8'hC0;
      5'd6:  wcc_byte = t_dec({month[6:0], 1'b0})  | 8'hB0;
      5'd7:  wcc_byte = t_dec({month[6:0], 1'b1})  | 8'hA0;
      5'd8:  wcc_byte = t_dec({day[6:0], 1'b0})    | 8'h90;
      5'd9:  wcc_byte = t_dec({day[6:0], 1'b1})    | 8'h80;
      5'd10: wcc_byte = t_dec({hour[6:0], 1'b0})   | 8'h70;
      5'd11: wcc_byte = t_dec({hour[6:0], 1'b1})   | 8'h60;
      5'd12: wcc_byte = t_dec({minute[6:0], 1'b0}) | 8'h50;
      5'd13: wcc_byte = t_dec({minute[6:0], 1'b1}) | 8'h40;
      5'd14: wcc_byte = t_dec({second[6:0], 1'b0}) | 8'h30;
      5'd15: wcc_byte = t_dec(second)              | 8'h20;      // 0x0AA8: the ROM leaves out "times 2, plus 1"
      default: wcc_byte = 8'h01;                                 // control: run
    endcase
  endfunction

  function [2:0] display_bytes(input [2:0] c);   // data bytes of display command 0-7
    case (c)
      3'd0: display_bytes = 3'd5; 3'd1: display_bytes = 3'd4; 3'd2: display_bytes = 3'd2;
      3'd3: display_bytes = 3'd3; 3'd4: display_bytes = 3'd1; 3'd5: display_bytes = 3'd1;
      3'd6: display_bytes = 3'd4; default: display_bytes = 3'd2;
    endcase
  endfunction

  // ---- combinational helpers of the timer interrupt and the commands ----
  wire [7:0] s_wcc = wcc_byte(r_wstep);
  wire [7:0] s_pd = {1'b0, PORT_D};
  wire [7:0] s_status_new = {2'b00, s_pd[3:2], 4'b0000} |
                            (s_pd[2] ? u3_rom(T_RING + {8'd0, s_pd[1:0]}) : 8'h00);   // SampleStatus 0x09D4
  wire [7:0] s_status_held = (~history[17] & history[2]) | s_status_new;           // HoldStatus 0x06B2

  wire [7:0] s_num0 = {4'b0000, config_b[4:3], config_b[1:0]};               // ((config & 0x18) >> 1) | (config & 3)

  // ---- the arithmetic of four states, worked out here so the state machine only stores ----
  reg [23:0] c_dec_value;                // DecodeField 0x066B
  reg [15:0] c_one_bit;
  reg [7:0]  c_mix [0:1];                // MixWithHistory 0x0694
  reg [7:0]  c_glow;
  reg [7:0]  c_idx, c_hour, c_min;       // DateToClockBytes 0x0803
  reg [15:0] c_d2c_half, c_d2c_secs, c_minval;
  integer    b, m;

  always @* begin
    // DecodeField: one bit of 16 for the 4-bit field at "shift"
    c_dec_value = {((mode & MODE_WIDE) ? data[2] : 8'h00), data[3], data[4]};
    c_dec_value = (shift >= 8'd24) ? 24'd0 : (c_dec_value >> shift);
    c_one_bit   = 16'd1 << c_dec_value[3:0];
    // MixWithHistory, high byte (0) and low byte (1)
    for (m = 0; m < 2; m = m + 1) begin
      c_glow   = (format & FORMAT_AFTERGLOW) ? (~history[15+m] & history[m]) : 8'h00;
      c_mix[m] = data[3+m];
      if (format & FORMAT_HOLD) c_mix[m] = (~history[15+m] | history[m]) & c_mix[m];
      c_mix[m] = c_mix[m] | c_glow;
    end
    // DateToClockBytes, after the year loop: half-days of the month and day
    c_idx      = (leap == 8'd0) ? (month + 8'd13) : month;     // the leap-year half of the table
    c_idx      = {c_idx[6:0], 1'b0};
    c_d2c_half = r_half + {u3_rom(T_MSTART + {2'b00, c_idx}), u3_rom(T_MSTART + {2'b00, c_idx + 8'd1})}
                        + {8'd0, (day - 8'd1) << 1};
    // ... and the seconds in the half-day
    c_hour = (hour >= 8'd12) ? hour - 8'd12 : hour;
    c_idx  = {c_hour[6:0], 1'b0};
    c_d2c_secs = {u3_rom(T_HSTART + {2'b00, c_idx}), u3_rom(T_HSTART + {2'b00, c_idx + 8'd1})};
    c_min    = minute;
    c_minval = 16'd60;
    for (b = 0; b < 6; b = b + 1) begin    // minutes times 60, six bits of the minutes
      if (c_min[0]) c_d2c_secs = c_d2c_secs + c_minval;
      c_min    = c_min >> 1;
      c_minval = c_minval << 1;
    end
    c_d2c_secs = c_d2c_secs + {8'd0, second};
  end

  integer i;
  initial begin
    r_state  = S_RESET;
    RMM_n    = 1'b1;
    WMM_n    = 1'b1;
    PA_DRIVE = 1'b0;
    PA_OUT   = 8'h00;
    RTC_WR   = 1'b0;
    RTC_RD   = 1'b0;
    RTC_ADDR = 4'h0;
    RTC_WDATA= 4'h0;
    r_ser    = 1'b0;
    r_word   = 8'h00;
    port_b   = 8'h2F;
    port_c   = 8'hF8;
    r_ticks  = 16'd0;
    r_tdr    = 8'd3;
    r_ret_tmr = S_IDLE;
    ACTLV    = 16'd0;
  end

  always @(posedge sysclk) begin
    RTC_WR <= 1'b0;
    RTC_RD <= 1'b0;
    // the timer: TDR counts the prescaler steps down; reaching 0 makes an interrupt due and the
    // ISR's reload (0x08CA) makes it 3 again. Due interrupts are counted, -1 when S_TMR1 takes one.
    if (PRESCALER_TICK) r_tdr <= (r_tdr == 8'd1) ? 8'd3 : r_tdr - 8'd1;
    if (r_high != 32'd0) r_high <= r_high - 32'd1;
    r_ticks <= r_ticks + {15'd0, PRESCALER_TICK && r_tdr == 8'd1} - {15'd0, r_state == S_TMR1};

    if (!CLEAR_n) begin
      r_state  <= S_RESET;
      RMM_n    <= 1'b1;
      WMM_n    <= 1'b1;
      PA_DRIVE <= 1'b0;
      r_ser    <= 1'b0;
      r_ticks  <= 16'd0;
      r_tdr    <= 8'd3;                    // the reset code loads TDR = 3
      r_loop_top <= 1'b1;
      r_poll   <= 32'd0;
      r_high   <= 32'd0;
      port_b   <= 8'h2F;
      port_c   <= 8'hF8;
      ACTLV    <= 16'd0;
    end else begin
      case (r_state)
        // ================= RESET (0x0110): clear the variables, read the clock chip =========
        S_RESET: begin
          for (i = 0; i < 4; i = i + 1) begin character[i] <= 8'h00; clock_bytes[i] <= 8'h00; end
          for (i = 0; i < 5; i = i + 1) data[i] <= 8'h00;
          for (i = 0; i < 18; i = i + 1) history[i] <= 8'h00;
          status <= 8'h00; config_b <= 8'h00; mode <= 8'h00; command <= 8'h00;
          format <= 8'h00; shift <= 8'h00;
          year <= 8'h00; month <= 8'h00; day <= 8'h00; hour <= 8'h00; minute <= 8'h00;
          second <= 8'h00; leap <= 8'h00;
          port_d_sample <= 8'h00; hit_count <= 8'h00; busy_count <= 8'h00;
          history_ticks     <= 8'd16;
          half_second_ticks <= 8'd200;
          half_seconds      <= 8'd2;
          bar_ticks         <= 8'h80;
          port_b <= 8'h2F;
          port_c <= 8'hF8;
          r_ser  <= 1'b0;
          RMM_n  <= 1'b1;
          WMM_n  <= 1'b1;
          PA_DRIVE <= 1'b0;
          r_step    <= 4'd0;
          r_ret_rcc <= S_IDLE;
          r_state   <= S_RCC_A;
        end

        // ================= ReadClockChip (0x0AC0) ==========================================
        S_RCC_A: begin
          RTC_ADDR <= rcc_reg(r_step);
          r_state  <= S_RCC_D;
        end
        S_RCC_D: begin                       // RD~ for one cycle; the value is taken at its end
          RTC_RD <= 1'b1;
          case (r_step)
            4'd1:  leap   <= {6'd0, RTC_RDATA[3:2]};
            4'd2, 4'd4, 4'd6, 4'd8, 4'd10, 4'd12: r_units <= {4'd0, RTC_RDATA};
            4'd3:  year   <= ({4'd0, RTC_RDATA} << 3) + ({4'd0, RTC_RDATA} << 1) + r_units;
            4'd5:  month  <= ({4'd0, RTC_RDATA} << 3) + ({4'd0, RTC_RDATA} << 1) + r_units;
            4'd7:  day    <= ({4'd0, RTC_RDATA} << 3) + ({4'd0, RTC_RDATA} << 1) + r_units;
            4'd9:  hour   <= ({4'd0, RTC_RDATA} << 3) + ({4'd0, RTC_RDATA} << 1) + r_units;
            4'd11: minute <= ({4'd0, RTC_RDATA} << 3) + ({4'd0, RTC_RDATA} << 1) + r_units;
            4'd13: second <= ({4'd0, RTC_RDATA} << 3) + ({4'd0, RTC_RDATA} << 1) + r_units;
            default: ;
          endcase
          if (r_step == 4'd14) begin
            r_step  <= 4'd0;
            r_state <= RTC_RDATA[3] ? S_RCC_A : r_ret_rcc;   // the time moved while it was read: again
            if (!RTC_RDATA[3] && FIX_YEAR_2000 != 0 && year < 8'h4F)
              year <= year + 8'd100;                         // 00-78 on the chip: 2000-2078
          end else begin
            r_step  <= r_step + 4'd1;
            r_state <= S_RCC_A;
          end
        end

        // ================= main loop (0x014E) ==============================================
        S_IDLE: begin
          if (STAT3_PULSE != 0 && !EMP_n && r_ticks == 16'd0) begin
            if (r_loop_top || r_poll >= STAT3_PERIOD_CYCLES - 1) begin
              r_high     <= STAT3_HIGH_CYCLES;   // BSET 4,PORTB ... BCLR 4,PORTB
              r_poll     <= 32'd0;
              r_loop_top <= 1'b0;
            end else r_poll <= r_poll + 32'd1;
          end
          if (EMP_n) r_loop_top <= 1'b1;         // a command: the loop starts again at 0x014E after it
          if (r_ticks != 16'd0) begin
            r_ret_tmr <= S_IDLE;
            r_state   <= S_TMR1;
          end else if (EMP_n) begin
            r_ret_fifo <= S_CMD;
            r_wait     <= 32'd0;
            r_state    <= S_FIFO_W;
          end
        end

        // ================= timer interrupt (0x08C8) ========================================
        S_TMR1: begin                        // SampleStatus 0x09D4 + HoldStatus 0x06B2
          port_d_sample <= s_pd;
          status        <= s_status_held;
          history[2]    <= s_status_held;
          r_state       <= S_TMR2;
        end
        S_TMR2: begin
          if (mode & MODE_STATISTICS) begin  // CountBars 0x0985
            if (bar_ticks == 8'd1) begin
              bar_ticks    <= 8'h80;
              character[1] <= (hit_count  == 8'd0) ? 8'h21 : ((hit_count  >> 5) + 8'd1 + 8'h21);
              character[0] <= (busy_count == 8'd0) ? 8'h21 : ((busy_count >> 5) + 8'd1 + 8'h21);
              hit_count    <= (hit_count  >> 1) + {7'd0, s_pd[4]};
              busy_count   <= (busy_count >> 1) + {7'd0, ~s_pd[5]};
            end else begin
              bar_ticks    <= bar_ticks - 8'd1;
              hit_count    <= hit_count  + {7'd0, s_pd[4]};
              busy_count   <= busy_count + {7'd0, ~s_pd[5]};
            end
          end
          if (history_ticks == 8'd1) begin   // ShiftHistory 0x0948
            for (i = 17; i >= 3; i = i - 1) history[i] <= history[i-3];
            history_ticks <= 8'd16;
          end else begin
            history_ticks <= history_ticks - 8'd1;
          end
          r_state <= S_TMR3;
        end
        S_TMR3: begin
          r_state <= r_ret_tmr;
          if (half_second_ticks == 8'd1) begin
            half_second_ticks <= 8'd200;
            if (half_seconds == 8'd1) begin
              half_seconds <= 8'd2;
              r_state      <= S_TMR4;
            end else begin
              half_seconds <= half_seconds - 8'd1;
            end
          end else begin
            half_second_ticks <= half_second_ticks - 8'd1;
          end
        end
        S_TMR4: begin                        // ClockSecond 0x08F9
          r_state <= r_ret_tmr;
          if (second + 8'd1 < 8'd60) second <= second + 8'd1;
          else begin
            second <= 8'd0;
            if (minute + 8'd1 < 8'd60) minute <= minute + 8'd1;
            else begin
              minute <= 8'd0;
              if (hour + 8'd1 < 8'd24) hour <= hour + 8'd1;
              else begin
                hour <= 8'd0;
                // days in this month, 29 for February in a leap year
                if ((day + 8'd1) <= ((u3_rom(T_MDAYS + {2'b00, month}) == 8'd28 && leap == 8'd0)
                                     ? 8'd29 : u3_rom(T_MDAYS + {2'b00, month})))
                  day <= day + 8'd1;
                else begin
                  day <= 8'd1;
                  // 0x0933, as in the ROM: after November comes January of the next year
                  // (FIX_DECEMBER: 12 >= month instead of 12 > month)
                  if ((month + 8'd1 < 8'd12) || (FIX_DECEMBER != 0 && month + 8'd1 == 8'd12)) month <= month + 8'd1;
                  else begin
                    month <= 8'd1;
                    year  <= year + 8'd1;
                    leap  <= (leap + 8'd1 > 8'd3) ? 8'd0 : leap + 8'd1;
                  end
                end
              end
            end
          end
        end

        // ================= one byte from the FIFO (0x09BC) =================================
        S_FIFO_W: begin
          if (EMP_n || r_wait >= HOLD_CYCLES) begin
            RMM_n   <= 1'b0;
            r_state <= S_FIFO_R;
          end else begin
            r_wait <= r_wait + 32'd1;
          end
        end
        S_FIFO_R: if (s_fifo_evt) r_state <= S_FIFO_G;
        S_FIFO_G: begin
          r_byte  <= PA_IN;
          RMM_n   <= 1'b1;
          r_wait  <= 32'd0;
          r_state <= r_ret_fifo;
        end

        // ================= TakeCommand (0x04D8) ============================================
        S_CMD: begin
          r_cmd   <= r_byte;
          command <= r_byte;
          if (!r_byte[3]) begin              // ClockCommand 0x06BE
            command <= {5'd0, r_byte[2:0]};
            port_c  <= {port_c[7:3], r_byte[2:0]};
            if (!r_byte[2]) begin
              r_wait  <= 32'd0;
              r_state <= S_PIPE;             // 0-3: nothing more
            end else begin
              port_b[5] <= 1'b0;
              command   <= {6'd0, r_byte[1:0] ^ 2'b11};
              port_b[6] <= r_byte[5];
              r_ret_fifo <= r_byte[5] ? S_CLKR1 : S_CLKW1;
              r_wait     <= 32'd0;
              r_state    <= S_FIFO_W;
            end
          end else begin
            r_need  <= display_bytes(r_byte[2:0]);
            r_count <= 3'd0;
            r_state <= S_DISP_R;
          end
        end

        // ---- clock read (0x06FA) ----
        S_CLKR1: begin                       // the byte is read and dropped
          if (command == 8'd3) begin
            r_step    <= 4'd0;
            r_ret_rcc <= S_CLKR2;
            r_state   <= S_RCC_A;
          end else begin
            r_state <= S_CLKR3;
          end
        end
        S_CLKR2: begin                       // DateToClockBytes 0x0803
          year     <= year - 8'h4F;
          leap     <= 8'd3;
          r_half   <= 16'd0;
          r_length <= 16'd730;
          r_cnt    <= 8'd0;
          r_ret_d2c <= S_CLKR3;
          r_state  <= S_D2C_Y;
        end
        S_CLKR3: begin
          PA_OUT    <= clock_bytes[command[1:0]];
          PA_DRIVE  <= 1'b1;
          WMM_n     <= 1'b0;
          r_wait    <= 32'd0;
          r_ret_ans <= S_CLKDONE;
          r_state   <= S_ANS_LO;
        end

        // ---- clock write (0x06E1) ----
        S_CLKW1: begin
          clock_bytes[command[1:0]] <= r_byte;
          PA_OUT    <= r_byte;
          PA_DRIVE  <= 1'b1;
          WMM_n     <= 1'b0;
          r_wait    <= 32'd0;
          r_ret_ans <= S_CLKW2;
          r_state   <= S_ANS_LO;
        end
        S_CLKW2: begin
          port_b[5] <= 1'b1;
          r_wait    <= 32'd0;
          if (command == 8'd0) begin         // the last byte written: set the clock
            r_rest   <= {clock_bytes[0], clock_bytes[1]};
            r_length <= 16'd730;
            year <= 8'd0; month <= 8'd0; day <= 8'd0; hour <= 8'd0; minute <= 8'd0; second <= 8'd0;
            leap <= 8'd3;
            r_ret_c2d <= S_CLKW3;
            r_state   <= S_C2D_Y;
          end else begin
            r_state <= S_PIPE;
          end
        end
        S_CLKW3: begin
          r_wstep   <= 5'd0;
          r_ret_wcc <= S_PIPE;
          r_state   <= S_WCC;
        end
        S_CLKDONE: begin
          port_b[5] <= 1'b1;
          r_wait    <= 32'd0;
          r_state   <= S_PIPE;
        end

        // ---- the answer byte: WMM~ low, then high = the 74LS374 latches (0x09C5) ----
        S_ANS_LO: begin
          if (r_wait >= 32'd3) begin
            WMM_n   <= 1'b1;
            r_wait  <= 32'd0;
            r_state <= S_ANS_HI;
          end else r_wait <= r_wait + 32'd1;
        end
        S_ANS_HI: begin
          if (r_wait >= 32'd3) begin
            PA_DRIVE <= 1'b0;
            r_wait   <= 32'd0;
            r_state  <= r_ret_ans;
          end else r_wait <= r_wait + 32'd1;
        end

        // ================= ClockBytesToDate (0x0715) =======================================
        S_C2D_Y: begin
          if (r_rest >= r_length) begin
            r_rest <= r_rest - r_length;
            year   <= year + 8'd1;
            if ((leap + 8'd1) & 8'h04) begin r_length <= 16'd732; leap <= 8'd0; end
            else                       begin r_length <= 16'd730; leap <= leap + 8'd1; end
          end else begin
            year     <= year + 8'h4F;
            month    <= 8'd1;
            r_length <= 16'd62;              // January
            r_state  <= S_C2D_M;
          end
        end
        S_C2D_M: begin
          if (r_rest >= r_length) begin
            r_rest  <= r_rest - r_length;
            month   <= month + 8'd1;
            r_length <= {8'd0, u3_rom(T_MLENGTH + {2'b00, month + 8'd1})
                               + (((month + 8'd1) == 8'd2 && leap == 8'd0) ? 8'd2 : 8'd0)};
          end else begin
            if (r_rest[0]) hour <= 8'd12;    // second half of the day
            day     <= {1'b0, r_rest[7:1]} + 8'd1;
            r_secs  <= {clock_bytes[2], clock_bytes[3]};
            r_state <= S_C2D_H;
          end
        end
        S_C2D_H: begin
          if (r_secs >= 16'd3600) begin
            r_secs <= r_secs - 16'd3600;
            hour   <= hour + 8'd1;
          end else r_state <= S_C2D_MI;
        end
        S_C2D_MI: begin
          if (r_secs >= 16'd60) begin
            r_secs <= r_secs - 16'd60;
            minute <= minute + 8'd1;
          end else begin
            second  <= r_secs[7:0];
            r_state <= r_ret_c2d;
          end
        end

        // ================= DateToClockBytes (0x0803) =======================================
        S_D2C_Y: begin                       // with year 78 the ROM never leaves this loop: nor does this
          r_cnt <= r_cnt + 8'd1;
          if ((r_cnt + 8'd1) > year) begin
            r_state <= S_D2C_1;
          end else begin
            r_half <= r_half + r_length;
            if ((leap + 8'd1) & 8'h04) begin r_length <= 16'd732; leap <= 8'd0; end
            else                       begin r_length <= 16'd730; leap <= leap + 8'd1; end
          end
        end
        S_D2C_1: begin
          clock_bytes[0] <= c_d2c_half[15:8];
          clock_bytes[1] <= c_d2c_half[7:0];
          r_state <= S_D2C_2;
        end
        S_D2C_2: begin
          if (hour >= 8'd12) begin           // second half of the day: one half-day more
            clock_bytes[1] <= clock_bytes[1] + 8'd1;
            if (clock_bytes[1] == 8'hFF) clock_bytes[0] <= clock_bytes[0] + 8'd1;
          end
          clock_bytes[2] <= c_d2c_secs[15:8];
          clock_bytes[3] <= c_d2c_secs[7:0];
          year    <= year + 8'h4F;
          r_state <= r_ret_d2c;
        end

        // ================= WriteClockChip (0x09EE) =========================================
        S_WCC: begin
          RTC_ADDR  <= s_wcc[7:4];
          RTC_WDATA <= s_wcc[3:0];
          RTC_WR    <= 1'b1;
          r_state   <= S_WCC_GAP;
        end
        S_WCC_GAP: begin
          if (r_wstep == 5'd16) r_state <= r_ret_wcc;
          else begin
            r_wstep <= r_wstep + 5'd1;
            r_state <= S_WCC;
          end
        end

        // ================= display commands (0x051B .. 0x0627) =============================
        S_DISP_R: begin
          if (r_count == r_need) r_state <= S_DISP_A;
          else begin
            r_ret_fifo <= S_DISP_G;
            r_wait     <= 32'd0;
            r_state    <= S_FIFO_W;
          end
        end
        S_DISP_G: begin
          r_buf[r_count] <= r_byte;
          r_count <= r_count + 3'd1;
          r_state <= S_DISP_R;
        end
        S_DISP_A: begin
          r_state <= S_AFTER1;
          case (r_cmd[2:0])
            3'd0: begin                      // CommandExamine 0x051B
              data[0] <= r_buf[0]; data[2] <= r_buf[1]; data[1] <= r_buf[2];
              data[4] <= r_buf[3]; data[3] <= r_buf[4];
              mode <= mode & ~(MODE_STATISTICS | MODE_WIDE | MODE_LABELLED);
              character[0] <= "P";
              if (config_b & 8'h04) begin    // "PT" and a number from the config byte
                character[1] <= "T";
                character[3] <= (s_num0 < 8'd8) ? (s_num0 + "0") : s_num0;
                character[2] <= 8'h00;
              end else begin
                character[1] <= "E";
                character[2] <= "X";
                character[3] <= "M";
              end
            end
            3'd1: begin                      // CommandTwoNumbers 0x0575
              data[4] <= r_buf[0]; data[3] <= r_buf[1]; data[2] <= r_buf[2]; data[1] <= r_buf[3];
              data[0] <= 8'h00;
              mode <= (mode | MODE_LABELLED) & ~(MODE_STATISTICS | MODE_WIDE);
            end
            3'd2: begin                      // CommandStatistics 0x0594
              data[4] <= r_buf[0]; data[3] <= r_buf[1];
              ACTLV   <= {r_buf[1], r_buf[0]};
              mode    <= (mode | MODE_STATISTICS) & ~(MODE_LABELLED | MODE_WIDE);
              format  <= FORMAT_AFTERGLOW;
              shift   <= 8'h00;
              character[2] <= {4'd0, status[3:0]} + 8'h10;           // ring
              character[3] <= {6'd0, status[5:4]} + 8'h3A;           // interrupt system and paging
            end
            3'd3: begin                      // CommandWideNumber 0x05C3
              mode <= (mode | MODE_WIDE) & ~(MODE_STATISTICS | MODE_LABELLED);
              data[2] <= r_buf[0]; data[1] <= 8'h00; data[0] <= 8'h00;
              data[4] <= r_buf[1]; data[3] <= r_buf[2];
            end
            3'd4: begin                      // CommandFixedLabel 0x05DF
              character[3] <= u3_rom(T_LABEL_32 + {6'd0, r_buf[0][1:0], 1'b0});
              character[2] <= u3_rom(T_LABEL_32 + {6'd0, r_buf[0][1:0], 1'b1});
              character[1] <= u3_rom(T_LABEL_10 + {6'd0, r_buf[0][4:3], 1'b0});
              character[0] <= u3_rom(T_LABEL_10 + {6'd0, r_buf[0][4:3], 1'b1});
            end
            3'd5: config_b <= r_buf[0];      // CommandConfig 0x0608
            3'd6: begin                      // CommandText 0x0610
              character[1] <= r_buf[0]; character[0] <= r_buf[1];
              character[3] <= r_buf[2]; character[2] <= r_buf[3];
            end
            default: begin                   // CommandFormat 0x0627
              if ((r_buf[1] & 8'hF0) == 8'h40) begin
                format  <= r_buf[0];
                shift   <= r_buf[1];
                r_state <= S_RESET;          // 0x0637: JMP 0x0110, no frame
              end else begin
                mode   <= (mode & ~MODE_DATE) | (((r_buf[1] & 8'hF0) == 8'h10) ? MODE_DATE : 8'h00);
                shift  <= ({r_buf[1][5:0], 2'b00} | {6'd0, r_buf[0][7:6]}) & 8'h3F;
                format <= r_buf[0] & 8'h3F;
              end
            end
          endcase
        end

        // ---- AfterDisplayCommand (0x04ED) ----
        S_AFTER1: begin                      // DecodeField 0x066B
          if (format & FORMAT_DECODED) begin
            data[3] <= c_one_bit[15:8];
            data[4] <= c_one_bit[7:0];
          end
          r_state <= S_AFTER2;
        end
        S_AFTER2: begin                      // MixWithHistory 0x0694, high byte then low byte
          for (i = 0; i < 2; i = i + 1) begin
            history[i] <= c_mix[i];
            data[3+i]  <= c_mix[i];
          end
          r_wait  <= 32'd0;
          r_state <= S_PIPE;
        end

        // ================= SendFrame (0x0164-0x01A1) =======================================
        S_PIPE: begin
          if (r_wait >= PIPE_CYCLES) r_state <= S_FRAME;
          else r_wait <= r_wait + 32'd1;
        end
        S_FRAME: begin
          for (i = 0; i < 8; i = i + 1) begin
            r_frame[8*i +: 8]      <= ch1[i];
            r_frame[8*(i+8) +: 8]  <= up[i];
            r_frame[8*(i+16) +: 8] <= lo[i];
          end
          port_b[5] <= 1'b0;                 // 0x0195 BCLR 5,PORTB
          r_n     <= 6'd0;
          r_wait  <= 32'd0;
          r_state <= S_SYNC;
        end
        S_SYNC: begin                        // 0x0197: wait for TDR == 3; the ISR may run meanwhile
          if (r_ticks != 16'd0) begin
            r_ret_tmr <= S_SYNC;
            r_state   <= S_TMR1;
          end else if (r_tdr == 8'd3) begin
            r_state <= S_SER_LO;             // 0x019E: SEI, JSR 0x04A7
          end
        end
        S_SER_LO: begin                      // the word with PC7 low ...
          if (r_wait == 32'd0) begin
            r_ser  <= 1'b1;
            r_word <= frame_word(r_frame, r_n) & 8'h7F;
          end
          if (r_wait >= HALF_WORD_CYCLES - 1) begin
            r_wait  <= 32'd0;
            r_state <= S_SER_HI;
          end else r_wait <= r_wait + 32'd1;
        end
        S_SER_HI: begin                      // ... then BSET 7,PORTC: the rising edge
          if (r_wait == 32'd0) r_word <= frame_word(r_frame, r_n);
          if (r_wait >= HALF_WORD_CYCLES - 1) begin
            r_wait <= 32'd0;
            if (r_n == 6'd63) begin
              r_ser   <= 1'b0;               // 0x04D3: port C back as it was
              r_state <= S_IDLE;
            end else begin
              r_n     <= r_n + 6'd1;
              r_state <= S_SER_LO;
            end
          end else r_wait <= r_wait + 32'd1;
        end

        default: r_state <= S_RESET;
      endcase
    end
  end

  /* verilator lint_on UNUSEDSIGNAL */

endmodule
