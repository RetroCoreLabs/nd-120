# The ND-120 CPU board's A plug: operator panel and console

What travels between the ND-120 CPU board (3202D) and the operator panel (PCB 1834 with the MC68705P3)
on the board's A plug, with every pin the board uses, and what it takes to build a working replica of the
panel. The second part answers the question how the CPU runs when no panel is connected, and what makes
the 20 ms panel traffic.

Sources, and how each fact was got:

| Source | What it gave |
|---|---|
| 3202D schematic, sheet 2 "DELILAH TOP LEVEL - A PLUG" (`DesignDocuments/CPU-BOARD-3202/3202-REV-D-OCT-87-600DPI.pdf`) | every A-plug pin in the tables below, the pull-up packs RN1 and RN2. Read from the sheet image at 300 dpi; the PDF's OCR text layer is unusable |
| sheet 4 "C PLUG" | the ND-100 bus lines LOAD~, STOP~, RUN~ on the C plug |
| sheet 40 "PANEL PROC & CALENDAR" (also `Code/68705/3202D_PANCAL_SHEET40.png`) | DISP1..5 -> 7406 -> DP~1..5, the panel processor (MC68705U3) |
| sheet 42 "UART & IOR REG" | the console: SC2661 UART, RS-232 driver, 20 mA current loop, the status register |
| running both panel ROMs (`U3/u3_code/test_u3_frame.py`) | what DP~1..5 carry (`P3/P3-COMPLETE.MD` section 9) |
| ND-06.026.1 ND-110 Functional Description (NDInsight `Reference-Manuals`), sections "The Real-Time Clock" and 6.5.5 | the 20 ms clock, PANS/PANC, "Panel is installed" bit |

Anything not read from one of these is marked GUESS, NOT VALIDATED.

---

## 1. A-plug pins

Directions are seen from the CPU board. "Pull-up" says what the board does with the pin when nothing is
connected to it.

### 1.1 Panel display (frame from the panel processor on the CPU board)

| Pin | Signal | Dir | Pull-up | Driven by | Use |
|---|---|---|---|---|---|
| C25 | DP~1 | out | RN2 to the 12 V net | MC68705U3 PC3 (DISP1) through 7406 (35A), open collector | 0 in every frame |
| C26 | DP~2 | out | RN2 | U3 PC4 (DISP2) | frame channel 3 (digits / active levels) |
| C27 | DP~3 | out | RN2 | U3 PC5 (DISP3) | frame channel 2 (digits) |
| C28 | DP~4 | out | RN2 | U3 PC6 (DISP4) | frame channel 1 (characters / bars) |
| C29 | DP~5 | out | RN2 | U3 PC7 (DISP5) | frame clock: data is valid at its rising edge in the U3's terms, 64 edges per frame |

The frame format (bit order, the 64 words, what each channel holds) is in `P3/P3-COMPLETE.MD` section 9.
The 7406 inverts: a 1 on a U3 pin pulls the DP~ line low.

### 1.2 Panel switches and lamps

| Pin | Signal | Dir | Pull-up | Goes to on the board |
|---|---|---|---|---|
| C15 | LOAD~ (SWLD~) | in | none on sheet 2 | off sheet as LOAD~ |
| C16 | SWMCL~ | in | RN1 | master clear: also on the board switch SW3 (to ground), then the clear logic of sheet 38 (PWCL) |
| C17 | STOP~ (SWSTP~) | in | RN1 | off sheet as STOP~ |
| C19 | EAUTO~ | in | RN1 | status register on sheet 42 (AM29C821, IDB13) |
| C20 | LOCK~ | in | RN1 | status register on sheet 42 (IDB12) and the bus control logic |
| C21, C30 | CONSOLE~ | in | RN1 | status register on sheet 42 (IDB11); the two pins are joined |
| C18 | RUN~ | out | none | the stop flip-flop (STP) through a 7407 on sheet 4, the same net as RUN~ on C plug B14 |
| A15 | SWLD | out | - | tied to ground through R1 (1 kohm) |

The C plug (sheet 4) carries LOAD~ (B12), STOP~ (B16) and RUN~ (B14) of the ND-100 bus; LOAD~ there has a
pull-up (RN3). GUESS, NOT VALIDATED: the A-plug LOAD~ and STOP~ join those same bus nets, so the panel keys
act exactly as the bus lines do. The off-sheet names match, the connection itself was not traced.

GUESS, NOT VALIDATED (names only): the operator panel's output byte (`P3/P3-COMPLETE.MD` section 8: bit 0
STOP, bit 1 MCL, bit 2 LOAD, bit 3 OPCOM, bit 7 locked) drives STOP~, SWMCL~, LOAD~, CONSOLE~ and LOCK~,
and RUN~ lights the panel's RUNNING lamp.

Tried with the panel board in Verilog on the A plug of the whole machine in the simulator
(`Verilog/ND120_CORE.v`, define `ND120_PANEL_1834`): with bit 0 on STOP~ the STOP key stops the machine,
which holds that bit. With bit 1 on SWMCL~ the START key clears the machine: MCL~ on the C plug goes active
two clocks after the panel's output byte, and the machine comes back stopped at the OPCOM prompt, which holds
that bit too. Bits 2, 3 and 7 are still by name only.

### 1.3 Console terminal (terminal 1): RS-232 and 20 mA current loop

The console UART is an SC2661 (32H, sheet 42). Its transmit output (SO) drives a 75150 line driver (35G),
supplied from +12 V and -12 V. The two receive inputs meet at a 74F14 Schmitt trigger (7F) whose output RD
is the UART's RXD.

| Pin | Signal | Dir | Kind | Circuit (sheet 42 unless noted) |
|---|---|---|---|---|
| C7 | TXD | out | RS-232 | 75150 output; the same net as O2N (sheet 2) |
| C8 | RXD | in | RS-232 | 2.2 kohm (R3) into the 74F14 |
| A10 | O2N | out | current loop, output negative | 75150 output, 1000 pF (C8) to ground |
| A9 | O1P | out | current loop, output positive | 1 kohm (R5, R6) to the supply, diode D4 and 220 ohm (R7) to O2N |
| A7 | I1P | in | current loop, input positive | 5.6 kohm (R2) into the 74F14 node, diode D5, 2.2 kohm (R9, R10) from +12 V |
| A8 | 12VN (I2N) | - | current loop, input return | the -12 V net |
| C11 | DSR~ | in | RS-232 | joined to A12 (sheet 2) |
| A12 | DSR~ (DTR~) | out | RS-232 | pulled up by RN2 to the 12 V net: a fixed "ready" level |
| C9 | DSR~ (RTS~) | out | RS-232 | pulled up by RN2 to the 12 V net |
| B4, C23 | XTR | in | external baud clock | RN1 pull-up; the UART's RXC/TXC (sheet 42). Joined pins |
| C31 | 12V | - | supply | the +12 V net |

On the UART itself DCD, DSR and CTS are tied to ground (always active). The baud rate comes from the
4-position switch TH2, read with EAUTO~, LOCK~, CONSOLE~ and the UART's TBMT~/DA~ through the AM29C821
status register (33G) onto IDB15..IDB11 and IDB4..IDB1.

The 12 V and -12 V nets are made on the board by a VP12/12 DC-DC converter (34H) from the logic supply. So
C31 and A8 carry the board's own ±12 V out to the cable.

The exact current-loop wiring (which way current flows, the loop voltage, active or passive side) has to be
worked out from the component values above; that has NOT been done here.

### 1.4 Clock control, supply and ground

| Pin | Signal | Dir | Pull-up | Use |
|---|---|---|---|---|
| B3 | OSCCL~ | in | RN1 | oscillator clear: CLOSC = NOT (OSCCL~ AND power-on), sheet 38 |
| C6 | OC0 | in | RN1 | oscillator select bit 0 (sheet 38, chip 10F): picks XTAL1 or XTAL2 for OSC |
| A6 | OC1 | in | RN1 | oscillator select bit 1 |
| A31, C22 | supply | - | - | joined to a supply symbol (not labelled on the sheet) |
| C24 | supply | - | - | a separate supply flag (not labelled) |
| A1, B1, C1, C12, A16-A29, A32, B32, C32 | ground | - | - | all joined to ground |

OSCCL~, OC0 and OC1 are test and maintenance inputs; with nothing connected the pull-ups make OC0 = OC1 = 1
and OSCCL~ = 1 (inactive).

### 1.5 What a replica panel needs

To replace the operator panel completely, a replica has to:

1. **Receive the display frame** on DP~2, DP~3, DP~4 with DP~5 as the clock (`P3/P3-COMPLETE.MD` section 9).
   The lines are open-collector with pull-ups to +12 V on the CPU board: a receiver must accept 0 / 12 V.
2. **Drive the keys** as active-low, open-collector (or open-drain) lines: STOP~ (C17), LOAD~ (C15), SWMCL~
   (C16). Low = pressed. LOAD~ has no pull-up on the A plug.
3. **Drive the switch levels** LOCK~ (C20), CONSOLE~ (C21/C30), EAUTO~ (C19), low = active, the same way.
4. **Read RUN~** (C18), low while the CPU runs, for the RUNNING lamp.
5. **Pass the console line** through if the panel carries the terminal connector: TXD (C7), RXD (C8), DSR~,
   or the 20 mA loop O1P/O2N/I1P/12VN.
6. **Leave OSCCL~, OC0, OC1 unconnected** in normal use.
7. Use the A-plug ground pins.

How the original PCB 1834 turns its key matrix, its key switch and its LCD into these lines (the CY7C401
FIFO between DP~ and the P3, which output bit drives which line) is NOT known; see `P3/P3-COMPLETE.MD`
section 17.

### 1.6 How the two panel chips work together

Two MC68705s share the panel work: the MC68705U3 on the CPU board (sheet 40, ROM
`MC68705U3_35C.BIN`) and the MC68705P3 on the operator panel board PCB 1834 (ROM
`P3/PANEL-PCB1834-MC68705P3.BIN`). The information goes one way only, from the U3 to the P3.

| | U3 (CPU board) | P3 (panel board) |
|---|---|---|
| Talks to the CPU | yes: reads the PANC FIFO (RMM~), answers through the PANS latch and status lines | no path to PANS/PANC |
| Calendar chip MM58274 | yes | no |
| CPU statistics (ring, PONI, IONI, LHIT, LEV0) | yes, sampled on Port D 400 times a second | no, it shows what the U3 sends |
| LCD (HD44780) | no | yes: port B data, RS = PC2, E = PC3 |
| Keys and key switch | no: no input from the panel (Port D is CPU status and EMP~, PD6 is tied to ground, INT is tied off, TIMER is PANOSC; sheet 40) | yes: six keys on PA5..PA0, lock line |
| Output | DP~1..5: the 64-word frame | one latched byte (PC0): STOP, MCL, LOAD, OPCOM, local/remote, listen, locked |

The flow:

1. The U3 asks for work by pulsing STAT3 (panel request, PRQ); the microcode's operator-communication
   code (MOPC) answers by sending panel commands into the DGA FIFO (section 2). Programs may send more with
   TRR PANC, such as display text.
2. The U3 updates its RAM, builds a 32-byte picture of 7-segment patterns and clocks it out as 64 words on
   DP~5 (clock) and DP~4/3/2 (channels 1/2/3), section 1.1.
3. The lines reach the panel board on the A plug. GUESS, NOT VALIDATED: the CY7C401 FIFO on PCB 1834
   (64 x 4, exactly one frame) holds the frame until the P3 clocks it in with PC1 and sees INT.
   One wiring of this kind makes the two ROMs work together (`Verilog/OPERATOR-PANEL/circuit/PANEL_BOARD_1834.v`
   and its test): INT = DP~1, the store takes DP~4/3/2 at each falling edge of DP~5, shows its oldest word
   on PA0/PA1/PA2 and steps on the falling edge of PC1. It is proven by behaviour, not read off the board.
4. The P3 receives 3 x 64 bits, turns the segment patterns back into characters (`P3/P3-COMPLETE.MD`
   section 10) and draws one of its pictures on the LCD.
5. The P3 scans the keys and the key switch, debounces them and latches its output byte. GUESS, NOT
   VALIDATED (names only): that byte drives STOP~, SWMCL~, LOAD~, CONSOLE~ and LOCK~ on the A plug; the CPU
   board acts on them in hardware or software reads them through the console status register.
6. Nothing goes from the P3 back to the U3. The U3 never learns that a key was pressed; the CPU sees a key
   only through its switch line.

![The operator panel as drawn under the console text: the green LCD window with two lines of 40 characters on the left, the print of the panel front around it, the key legends to the right, with LOCAL, LISTEN OFF and RUNNING bright](../../Verilog/Terminals/docs/panel-1834.png)

How the panel looks on an FPGA board's screen. The picture is drawn by `Verilog/Terminals/rtl/term_panel_1834.v` in the simulator, in the Nexys 4 DDR's colours and
enlarged two times. The LCD holds a sample of the panel program's statistics
picture. The chequered cell at the end of line 2 is a character code the console
font does not have, put there to show how such a code is drawn.

GUESS, NOT VALIDATED: the frame carries 7-segment patterns because the U3's character table is a 7-segment
table, as for an LED digit display; the LCD panel's P3 decodes the segments back to text. So the same CPU
board can drive an LED panel or the LCD panel.

ND-100 and ND-110: the ND-110 Functional Description says the ND-110/CX CPU board includes the panel
processor, so an ND-110/CX most likely works the same way; whether its chip and ROM are the U3's was not
checked. For the older ND-100 it is not known: the panel control board ND-324494 has the CY7C401 FIFO and,
on its mirror page, "J1 - ND-100 (A) bus", and on a CPU without an on-board panel processor something on
the panel board would have to take the PANC commands, which the P3 ROM cannot do. An ND-100 CPU board
schematic or a real ND-324494 board would settle it.

### 1.7 LOCAL / REMOTE and LISTEN ON / OFF (Telefix)

**What they are.** The SINTRAN III System Supervisor (ND-30.003.7, section 2.1.2 and appendix K):

- TELEFIX mode "is only used for remote service diagnosis from the ND Service Centre. The console line into
  the CPU is connected to a modem when the TELEFIX mode is active". It is entered only when the modem
  receives a carrier (someone dialled in).
- REMOTE: "the ND Service Centre controls the input to the console line". LOCAL: "you control the input to
  the console line via the console terminal".
- LISTEN ON: "the ND Service Centre gets a copy of all information sent to the console terminal". LISTEN
  OFF: "no output goes to the ND Service Centre".
- "The mode LOCAL/LISTEN OFF corresponds to the normal operating mode (as TELEFIX is not used)." The manual
  warns to keep LOCAL/LISTEN OFF as the default so that nobody can dial in and take the machine.

**What the panel chip does** (read from the P3 ROM, `P3/P3-COMPLETE.MD` section 8):

| Event | Effect on the output byte |
|---|---|
| reset | 0x60: bit 5 = 1 (LOCAL), bit 6 = 1 (LISTEN OFF) |
| key 5 (TELEFIX LOCAL / REM.) | toggles bit 5, only while the Telefix line PA6 is high |
| key 6 (LISTEN ON / LISTEN OFF) | toggles bit 6, only while PA6 is high |
| PA6 rises (carrier) | bit 5 from the LOC / REM switch ST1 (read through the TIMER pin - inference, not traced); LISTEN stays OFF |
| PA6 falls (call ends) | back to LOCAL + LISTEN OFF |

**What they affect.**

- Not the CPU: the A plug of the CPU board (sheet 2, section 1) has no LOCAL/REMOTE or LISTEN line. The
  ND-120's console UART sees one console line (RS-232 or 20 mA loop, section 1.3) and nothing else.
- GUESS, NOT VALIDATED: they control the console line switching outside the CPU board, between the local
  console terminal and the modem. Which wire carries bits 5 and 6 to that hardware is not known.

**The Telefix hardware.** Two boards carry it, depending on the machine. From the Norsk Data hardware pages
(board descriptions and photos only, no schematics):

| | ND-324147, PCB 1844 "Telefix/Driver Comson" | ND-350309, PCB 5259 "David System plug board" |
|---|---|---|
| Where it sits | behind the operator panel, part of the panel assembly | on the backplane of the ND Compact (David) cabinet |
| Used in | variant B (fully equipped): panel ND-323166, ND-5000M. Variant A (almost no parts): panel ND-323165, ND-5000C | ND Compact; the ND-323165 page says the ND-5000C panel's logic is on this plug board |
| UARTs | 2 x IM6402 (variant B) | 2 x IM6402 |
| Other chips | WD1943 baud-rate generator (variant B) | MAX238 RS-232 drivers/receivers |
| Switches | Telefix Direct / Telefix Local; baud rate for the modem; baud rate for the terminal | Telefix Direct / Telefix; Telefix modem baud rate; ND-100 CPU console baud rate |
| Connectors | ND-100 (A) console and panel, key switch, LCD, buttons and LEDs (to ND-324494), power | ND-100 CPU console, ND-5000 CPU console, Telefix modem/printer, external display, SCSI, system bus A-D |

So on the ND-5000M the Telefix UARTs sit on the panel's own driver board; on the ND-5000C (Compact) the
panel's driver board is nearly empty and the same function is on the cabinet's plug board. Both have one
UART pair and separate speeds for modem and terminal, which fits a box that sits between the console
terminal, the modem and the CPU's console line. How the panel's LOCAL/REMOTE and LISTEN bits reach it is
not on either page.

**Documentation:**

- TELEFIX Reference Manual, ND-30.040.2 EN (Oct. 1985):
  <http://norsk-data.com/library/libhw/ND-30040-2-EN.pdf>; also ND-830040.2 EN,
  <http://norsk-data.com/library/libhw/ND-830040-2-EN.pdf>. Both are in the local mirror of the Norsk Data
  library. Read (OCR text) for this document. What it gives: section 3.3.1 "Remote site installation"
  puts the ND 103750 Telefix Adaptor between the CPU's terminal no. 1 (J1), the modem (J2) and the console
  terminal (J3), and points to the Service Handbook volume II page II-1-S1-1 for the adaptor; Telefix
  should use terminal line 1 (the console) so that OPCOM and PLACE-BINARY work; the program watches the
  modem's carrier and DTR. It says nothing about the operator panel, the LOCAL/REMOTE and LISTEN keys, or
  the CPU board's 20 mA loop (current loop is only mentioned as a wrong setting for the Telefix centre's
  own line, which must be V24).
- SINTRAN III System Supervisor, ND-30.003.7 EN, section 2.1.2 and appendix K (Telefix switch settings):
  in the NDInsight repository,
  <https://github.com/RetroCoreLabs/NDInsight/blob/main/Operations/SINTRAN/ND-30.003.007%20EN%20SINTRAN%20III%20System%20Supervisor.md>.
- Board pages: ND-324147 <http://norsk-data.com/hardware/nd-other/nd-324147.html>,
  ND-350309 <http://norsk-data.com/hardware/nd-other/nd-350309.html>,
  ND-323165 (ND-5000C panel) <http://norsk-data.com/hardware/nd-other/nd-323165.html>,
  ND-323166 (ND-5000M panel) <http://norsk-data.com/hardware/nd-other/nd-323166.html>,
  ND-324494 (PCB 1834, panel control) <http://norsk-data.com/hardware/nd-other/nd-324494.html>.
  The same pages, with photos, are in the local mirror of these sites.

For an emulator or a replica panel without a modem: the two bits do nothing; keep them at LOCAL + LISTEN OFF.

---

## 2. Does the CPU run without the external panel? What makes the 20 ms traffic?

### The question

The ND-120 has its panel processor (MC68705U3) and its calendar clock (MM58274) on the CPU board, and the
operator panel hangs on the A plug. Does the CPU work with no panel on the A plug, and what triggers the
20 ms panel traffic?

### What the sources say

**The 20 ms tick is not made by the panel.** The ND-110 Functional Description ("The Real-Time Clock",
section 6.5.5): the real-time clock is on the CPU board, at device registers 10-13 (octal), and gives a
clock pulse every 20 ms ("Writing to [11] causes the next clock pulse to occur exactly 20 ms later");
"The ND-110 CPU derives all its timing signals from a central clock which is controlled by a quartz
crystal." On the ND-120 board the timebase is the 39.3216 MHz crystal; the DGA counts it into the 20 ms
real-time clock (`Verilog/docs/nd120-facts.md`, "Interrupt sources (RTC and MOR)"). No A-plug pin takes
part.

**What the 20 ms handler does - read from the microcode listing** (`Code/Microcode/ND-120-DELILAH-L.LISTING.txt`,
`MS20` at 2333-2337 octal, "ENTERED FROM INTERRUPT VECTOR EVERY 20 MS"):

```
2333  MS20:  B,10 ... COMM,CLRTC                     clear the real-time clock (next tick in 20 ms)
2334         AB,STATUS ... JMP PUSH WSIOC            set the IOC status bit
2335         IDBS,MIPANS  ALUF,PASSD                 read PANS
             COND,F15     T,NEXT / F,JMP -> MOPC     bit 15 = 1: go on at 2336; bit 15 = 0: jump to MOPC
2336-2337    COMM,CONTINUE ...                       "MOPC SHOULD BE DRIVEN BY PANEL REQUEST FROM MEMORY
                                                      MANAGEMENT MODULE"
2340  PRQ:   IDBS,MIPANS                             "PANEL REQUEST, ENTERED FROM INTERRUPT VECTOR"
2341  MOPC:                                          "MAIN ENTRY POINT OF MOPC"
```

(The reading of the condition fields - T = condition true, F = condition false - is the listing's usual
pattern, for example `COND,IRQ ... F,JMP` at 000035; it was not checked against the sequencer RTL here.)

So:

- **Panel processor present (PANS bit 15 = 1, always on the ND-120):** the 20 ms tick does NOT run MOPC,
  the microprogram's operator-communication code. MOPC is entered from PRQ, the panel request interrupt.
  The U3 makes that request itself: in its idle loop it pulses STAT3 (PB4) once every 255 polls of EMP~,
  and the DGA turns the edge into PRQ (`U3/U3-COMPLETE.MD` section 2, PB4). MOPC then sends the panel
  commands through `DSPLY` (2502), for example the active levels at `VC417` (2540, "ACTIVITY EXAMINE
  (ACTIVE LEVELS)"). So on the ND-120 the U3 sets the pace of the panel traffic, not the 20 ms clock.
- **No panel processor (PANS bit 15 = 0):** the 20 ms tick jumps to MOPC itself, so the operator
  communication still runs, once every 20 ms.

The ND-110 Functional Description (6.5.5) says "The microprogram sends commands and data to the panel
processor every 20 ms during normal operation of the CPU." The ND-120 listing shows the requests come from
the panel processor; how often the U3's idle loop gets round to 255 polls has not been measured.

**PANS bit 15 says "panel installed", and on the ND-120 it is fixed at 1.** Manual: "Panel is installed.
This bit will be zero on machines that do not have the panel option." On the 3202D board (sheet 40) the bit
is PRES, made from the U3's PB7, which the U3 ROM always drives 0, through a 74F04 inverter: PRES = 1
always (`U3/U3-COMPLETE.MD` section 2, PB7). So the bit tells the CPU that the ON-BOARD panel processor is
there; it does not look at the A plug at all.

**With nothing on the A plug every input is in its inactive state.** RN1 pulls OSCCL~, OC0, OC1, XTR,
SWMCL~, EAUTO~, LOCK~, CONSOLE~ and STOP~ high (inactive). LOAD~ has no pull-up on the A plug; on the C plug
the bus LOAD~ has one (RN3). The DP~ outputs just drive their pull-ups. RUN~ drives nothing.

### Answer, as far as the sources go

- The CPU does not need the external panel: the 20 ms tick comes from the board's own crystal through the
  DGA, the panel processor that asks for and gets the panel traffic (PRQ, MOPC) sits on the CPU board, and
  every A-plug input reads "not pressed" when nothing is connected.
- Without a panel the U3 still gets its commands, still answers through PANS, and still clocks frames out on
  DP~1..5; they simply go nowhere.
- The machine can then only be started, stopped and loaded through the bus lines (LOAD~, STOP~ on the C
  plug), the board's master-clear switch SW3, the console (OPCOM), or power-on.

### Do the panel commands also go out on the A plug? Who answers?

No, and only the on-board panel processor answers.

- **Commands:** TRR PANC fills the FIFO in the DGA. Its output, the PA7..0 bus of sheet 40, goes only to
  the MC68705U3, the MM58274 and the 74LS374 answer latch (32B). None of the A-plug pins on sheet 2 carries
  that bus, the IDB or a command byte. The external panel never sees a command; it gets only the frame the
  U3 makes after each command (DP~1..5).
- **Answers:** PANS bits 7..0 come only from the 74LS374 (32B), clocked by the U3's WMM~ (PB0). PANS bits
  15..8 come from the 74LS244 (33B): STAT0..4 and READ from the U3, PRES, FUL~ from the DGA. Both chips are
  on sheet 40 with no wire to the A plug. So whatever the request, only the U3 answers.
- **What the external panel does reach:** its switch lines. STOP~, LOAD~ and SWMCL~ act in hardware;
  LOCK~, CONSOLE~ and EAUTO~ are read by software through the console status register (sheet 42, IOX),
  not through PANS.
- **The B plug** (backplane, not the panel cable) carries the internal bus XIDB 15..0 and the microcode
  command lines CSCOMM 4..0 (`Verilog/CPU-BOARD-3202/circuit/ND3202D.v`, B-plug outputs). So a card on the
  B plug could see the PANC bytes pass (microcode command LDPANC = 06,2). Nothing is known to do this.

GUESS, NOT VALIDATED: the panel control board ND-324494 (PCB 1834) has a CY7C401 FIFO and, on its mirror
page, "J1 - ND-100 (A) bus". On older ND-100 machines, which had no panel processor on the CPU board, that
board may have taken the PANC commands itself. On an ND-120 it receives only the U3's frame.

### On "the on-board clock is new for the ND-120"

The ND-110 Functional Description already says the ND-110/CX CPU "now includes CPU, memory management
system, cache memory and operator panel processor", with the real-time clock on the CPU board. Whether the
ND-110 board also carried the battery calendar chip (the MM58274 on 3202D sheet 40) was not checked; no
ND-110 board schematic was read.

---

## 3. The Verilog against the sheets

The port comments in `ND3202D.v`, `IO_37.v`, `IO_DCD_38.v` and `IO_PANCAL_40.v` now give the A-plug pins
of sheet 2 (LOCK~ C20; LOAD~, STOP~, RUN~ also on A C15 / C17 / C18; SWMCL~ C16 with RN1 and SW3; DP~1..5
and what each carries). The generated module pages (`<folder>/doc/*.md`) take the `//!` port comments and
have not been made again.

What the model still does differently:

| Verilog | Sheet | Difference |
|---|---|---|
| `ND120_CORE.v`: SWMCL_n, LOCK_n, LOAD_n, STOP_n tied to 1 | sheet 2: inputs from the panel | no panel keys or key switch reach the model |
| `IO_PANCAL_40.v`: DP_5_1_n = constant | sheet 40 + section 1.1 | the frame on DP~1..5 is modelled only with `ND120_PANEL_U3` (below); the default builds keep the constant |

### 3.1 The whole panel processor in Verilog (`ND120_PANEL_U3`)

`Verilog/CPU-BOARD-3202/circuit/PANCAL_68705_U3.v` is a state machine that does what the U3 ROM does: the
clock commands, the 64-word frame on DISP1-5 (DP~1..5 through the 7406), the load statistics from port D,
the calendar in the panel's RAM. The clock chip 34A is its own model, `MM58274.v`, written from the data
sheet. Sheet 40 picks it with the define `ND120_PANEL_U3`; without it the sheet is as before
(`ND120_PANEL_CLOCK` = clock path only, or the stub). `ND120_PANEL_U3_FIX` also switches off the ROM's
year-2000 and December faults, as `U3_FIX_YEAR_2000` / `U3_FIX_DECEMBER` in the C version.

How it is checked: `Code/68705/U3/u3_code/gen_u3_vectors.py` runs the ROM on the 68705 emulator and the
C version side by side (they must agree at every step), and writes what goes in and what comes out to
`Verilog/CPU-BOARD-3202/circuit/sim/PANCAL_68705_U3_vectors.txt`. The testbench
`PANCAL_68705_U3_tb.v` replays them and compares every answer byte, every clock-chip write and all 64 words
of every frame (1710 frames). `IO_PANCAL_40_u3_tb.v` checks the model on the sheet: setting and reading
the clock through the MM58274, one frame with the character table bytes of "ABCD" on DP~4, the active
levels, and STAT3 (never high without `ND120_PANEL_U3_STAT3`; with it 32 sysclk high, one period or a little more
apart, never while a command runs). `MM58274_tb.v` checks the clock chip against the data sheet. All are in
`make test`.

Where STAT3 goes (traced in the Verilog, not on the sheet pages): PB4 of the panel processor ->
`IO_37.v` -> the DGA input `XST_4_3` -> the edge detector in `DECODE_DGA_IDBS.v` (A282/A283/A285)
makes PRQN -> `DECODE_DGA_POW.v` makes PANN (`XPNN`) -> `PAN_n` through `CPU_15.v` and
`CPU_PROC_32.v` -> the interrupt controller of the CPU gate array -> the microcode at 2340 (PRQ),
which goes to MOPC. It does not go to the A plug. The idle pulse comes about every 5.1 ms: at most
about 195 panel requests a second, only while the panel processor has nothing to do.

What it does not do like the chip: the time a frame word takes is a setting (10 us a half-clock), not
measured; STAT3 is held low unless `ND120_PANEL_U3_STAT3` is also set (the ROM pulses it about every 5.1 ms while idle: 255 polls of 20 cycles (BRSET 10, DEC 6, BNE 4) at 1 us (4 MHz crystal / 4), plus the 400 Hz timer interrupt, see `Verilog/docs/panel-clock-68705.md`);
the timer is a model of TDR and the prescaler, not of the 68705 cycle by cycle. The header of
`PANCAL_68705_U3.v` lists each difference.

