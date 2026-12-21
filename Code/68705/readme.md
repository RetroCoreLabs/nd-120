# PROM Dumps

* ND-120 PANEL - ONBOARD PANEL CONTROLLER - MC68705U3
* ND-5000C Panel

## ND-120 CPU BOARD - ONBOARD PANEL CONTROLLER - MC68705-U3

The panel controller takes the PANC commands from the CPU, sends the display frame to the operator panel (64 clocks on Port C, out on A-plug pins DP~1..5; format in `P3/P3-COMPLETE.MD` section 9), and reads and writes the MM58274 calendar chip. The panel clock that SINTRAN uses is modelled in `Verilog/CPU-BOARD-3202/circuit/PANCAL_68705_CLOCK.v` (see `Verilog/docs/panel-clock-68705.md`).

### A plug: operator panel and console

[Every A-plug pin, the console UART and 20 mA loop, what a replica panel needs, and why the CPU runs without a panel](A-PLUG-PANEL-INTERFACE.md)

### Schematic

Sheet 40 of the CPU Board has the MC68705 connectins

![Schematich for 68705](3202D_PANCAL_SHEET40.png)


### U3 Block Diaggram

![68705 U3 Block Diaggram](68705U3_Block_Diagram.png)

### U3 PROM

[Binary PROM dump from MC68705-U3 on ND-120 CPU Board](MC68705U3_35C.BIN)

### U3 Analysis

[Complete firmware analysis, checked against the ROM](U3/U3-COMPLETE.MD) - ports, boot, timer ISR, the PANC command and response protocol, display, MM58274, RAM map. Earlier analysis notes were removed; section 17 of this file records what they got wrong.

### U3 Dissasembly

PROM dump reverse engineered with Ghidra

[68705-U3 Dissassembly PDF](U3/U3-Dissassembly.pdf)

### U3 C version

`U3/u3_code/u3.c` (with `u3.h` and the ROM's tables in `u3_tables.h`) is the firmware as C, routine by
routine: the panel commands, all pictures (statistics, memory and register examine, text, the OPCOM `F`
formats), the statistics counted from the status lines, the software clock, the clock chip and the four
ND-100 clock bytes. `make` in `U3/u3_code` builds `u3_panel`, which takes text commands on standard input
(`reset`, `rtc`, `status`, `tick`, `send`, `ram`) and prints each frame as the line that
`P3/p3_code/p3_panel` takes, so the two in a row are the whole panel from command bytes to LCD text.
`U3/u3_code/test_u3_c.py` gives the same inputs to `u3_panel` and to the ROM in the emulator
(`u3_sim.py`) and compares every frame, answer byte, clock chip write and variable; `make test` runs it
and prints the pictures. What the microprogram sends, the pictures and four faults found in the ROM are
in section 18 of the analysis. `u3_panel_fixed` is the same code compiled with `U3_FIX_YEAR_2000` and
`U3_FIX_DECEMBER`: dates after 1999 work and December is not skipped (`test_u3_fixed.py`, section 18.5).

`U3/u3_code/u3_display.c` (with `u3_display.h`) is a short cut: it builds the frame of the statistics
picture directly from values (bars, ring, interrupt, paging, day and time, active levels), without
commands and timer ticks. `test_u3_display.py` compares it with frames recorded from the ROM.

-----

## The ND-5000C PANEL - MC68705-P3

![Operator panel ND 323165 (PCB 1844) with LCD, keys and key switch; the panel control board PCB 1834 sits behind it](PANEL-PCB1834-FRONT.png)

### Panel Controller

The panel uses an MC68705P3 (not the same as the U3 on the ND-120 CPU board): 28 pins, three ports (A, B, C).
It sits on the panel control board PCB 1834 (ND 324494) together with the key membrane, the lamps and the
connector for the 2 x 40 character LCD. The same board is used in several operator panels delivered from 1985.

What the firmware does: it clocks in the segment data that the CPU board sends for the panel display, turns
it back into text and draws it on the LCD (UTILIZATION, CACHE HIT RATE, PROTECT RING, INTERRUPT, PAGING, date
and time, ACTIVE LEVEL; or the examine and message pictures); and it scans the six keys (STOP, START/MCL,
LOAD, OPCOM, TELEFIX LOCAL/REM., LISTEN ON/OFF) and latches the key codes and the panel state.

Reference NORSK-DATA.COM:

* [323165 - PCB 1844 - Panel Operator including display, ND-5000C](http://www.norsk-data.com/hardware/nd-other/nd-323165.html)
* [324494 - PCB 1834 - Panel Control](http://www.norsk-data.com/hardware/nd-other/nd-324494.html)
* [xxxxxx - PCB xxxx - LCDs](http://www.norsk-data.com/hardware/nd-other/nd-LCD.html)
* [324147 - PCB 1844 - Telefix/Driver Comson](http://www.norsk-data.com/hardware/nd-other/nd-324147.html)
* [CY7C401 - FIFO](http://www.norsk-data.com/library/libother/extern/CY7C401.pdf)

### P3 PROM

[Binary PROM dump from the MC68705P3](P3/PANEL-PCB1834-MC68705P3.BIN)

### P3 Analysis

[Firmware analysis](P3/P3-COMPLETE.MD) - hardware around the chip, pins, RAM, keys and modes, the frame
format, segment decoding, the LCD pictures, and how it was checked. Section 18 records what earlier
versions and notes had wrong.

### P3 Disassembly

[Annotated disassembly, PDF](P3/P3-Dissassembly.pdf) - exported from the Ghidra project: every instruction
with names and comments.

### P3 emulator and C version

`P3/p3_code/p3_sim.py` runs the ROM in an MC6805 emulator with models of the LCD, the keys and the frame
source; `P3/p3_code/test_p3_sim.py` holds the checks behind the analysis (`python test_p3_sim.py --show`
prints the LCD pictures).

`P3/p3_code/p3.c` (with `p3.h`) is the firmware as C, routine by routine. `make` in `P3/p3_code` builds
`p3_panel`, which takes text commands on standard input (`reset`, `frame`, `keys`, `set`, `lcd`, `host`,
`ram`) so the panel can be driven from a script. `P3/p3_code/test_p3_c.py` feeds the same random inputs to
`p3_panel` and to the ROM in the emulator and compares the LCD, the latched bytes and every variable;
`make test` runs it.

The older PDFs and the HTML mock-up in `P3/P3/` predate this analysis and do not match the ROM; see section
18 of the analysis.


-----

## Replica panel on a CYD (ESP32 touch display)

[`CYD/`](CYD/README.md): the two panel programs above (`u3.c`, `p3.c`) compiled into one firmware for a
"Cheap Yellow Display": the two LCD lines on top, the six keys with their lamps below, and a serial link
to the CPU side (ODIN's panel connector or the Nexys). The panel part is built and checked on the PC
(`make test` in `CYD`); the board file has not been compiled or run on a CYD yet, and the sender on the
CPU side is not written.

-----

# 6805 CPU doc

* MC68705P3, 18 page PDF - [MC68705PR 8-BIT EPROM Microcomputer Unit](6805/MC68705P3.PDF)
* 6805P_Oct84, 15 page PDF - [MC68(7)05P SERIES 8-BIT MICROCOMPUTERS](6805/6805P_Oct84.pdf)
* 6805_Users_Manual_2ed_1983, 263 page PDF - [M6805 HMOS/M146805 CMOS FAMILY USERS MANUAL](6805/6805_Users_Manual_2ed_1983.pdf)
* Motorola DL139, 995 page PDF (U3 from Page 3-684) -  [Microprocessor, Microcontroller and Peripheral - Volume I](6805/1988MicroprocessorMicrocontrollerandPeripheralDataVolume1.410212374.pdf) 

# Panel ECO

* [ECO-ND-100-766](PANEL-ECO/ECO-ND-100-766.pdf) (PDF; contents not summarised here)
