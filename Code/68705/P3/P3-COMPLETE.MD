# MC68705P3 operator panel controller - firmware analysis

**ROM image:** [`PANEL-PCB1834-MC68705P3.BIN`](PANEL-PCB1834-MC68705P3.BIN) (2048 bytes, the whole address space of the chip; SHA-256 `46044c2022a90a27453c4af22a929f98f267944f816bad2afa74f257967950a7`)
The file was named `ND-5000C-MC68705P3.BIN` until 2026-12-20. The dump came from an ND-5000C panel, but the board and its firmware are not specific to the ND-5000.
**Chip:** Motorola MC68705P3, 28 pins. Datasheet: [`../6805/MC68705P3.PDF`](../6805/MC68705P3.PDF)
**Board:** Norsk Data panel control board PCB 1834 (ND 324494). The board lists its MCU microprogram as 300365, and the chip on the photographed board carries the label 36500F. Which version label the dumped chip carried is not recorded.
**Listing:** [`P3-Dissassembly.pdf`](P3-Dissassembly.pdf) - the annotated disassembly, exported from the Ghidra project. Names in this document are the names in that listing.
**Emulator and checks:** [`p3_code/p3_sim.py`](p3_code/p3_sim.py), [`p3_code/test_p3_sim.py`](p3_code/test_p3_sim.py)
**C version:** [`p3_code/p3.c`](p3_code/p3.c) with the scriptable host program `p3_panel` ([`p3_code/p3_host.c`](p3_code/p3_host.c)); compared with the ROM by [`p3_code/test_p3_c.py`](p3_code/test_p3_c.py)

This document was rewritten on 2026-12-20. Every statement about what the firmware does was read from the
disassembly and then checked by running the unmodified ROM in an emulator (section 15). Statements about the
hardware around the chip come from the sources in section 16 and say so. Section 18 lists what the previous
version of this document had wrong.

## Contents

1. What the firmware does
2. Hardware around the chip
3. Memory map
4. Pins
5. RAM variables
6. Reset
7. Main loop and idle timer
8. Keys, modes and the output byte
9. Frame reception
10. Segment decoding
11. LCD pictures
12. LCD driver routines
13. Tables in the ROM
14. Routines (Ghidra names)
15. Validation
16. Sources outside the ROM
17. Open points
18. Corrections

---

## 1. What the firmware does

The chip is the controller of the Norsk Data operator panel with LCD that was delivered from 1985
(ND-100, ND-110/120 and ND-5000 cabinets). It has two jobs:

1. **Display.** It clocks in a frame of 3 x 64 bits and draws it on a 2 x 40 character LCD. The frame is
   the segment data of an LED display: four alphanumeric characters and two rows of eight 7-segment digits.
   The firmware turns the segment patterns back into text. The patterns are the ones the panel processor
   on the ND-120 CPU board (MC68705U3) holds in its ROM (section 15).
2. **Keys.** It scans six membrane keys, follows the Telefix line, and latches one byte for the rest of the
   panel: four key codes (STOP, MCL, LOAD, OPCOM) and four state bits (service mode, LOCAL/REMOTE,
   LISTEN ON/OFF, locked).

There is no command interpreter in this ROM. The earlier idea that PA5:0 carries a 6-bit command from the
ND-120 was wrong: PA5:0 are the keys.

---

## 2. Hardware around the chip

No schematic of PCB 1834 was found (section 17). What is known:

**Board, from the norsk-data.com hardware pages and the board photograph there** (section 16):

| Item | What the page or photo shows |
|---|---|
| Board | 324494, PCB 1834 "Panel Control", print C. "The panel controller with all the LEDs, driver for the external LCD and a connection to the membrane buttons. Used in various panel configurations for Satellites, Compacts and large cabinets." |
| MCU | MC68705P3S with label 36500F; microprogram part number 300365 |
| Other chips on the photo | CY7C401-10PC (FIFO), SN74LS374N, four SN74S240N, SN74LS00N, SN74LS04N, MM74C914N |
| Lamps | 16 light bars LD1-LD16 (8 x HLMP-2300, 8 x HLMP-2350) behind the legends of the membrane |
| ST1 | slide switch LOC / REM: "Default mode for the Telefix connection, Local or Remote" |
| ST2 | strap KEY / NO KEY: "Strap for external key switch or not" |
| Connectors | J1 ND-100 (A) bus, J2 external LCD, J3 membrane buttons |
| LCD | Optrex DMC 40218 or Seiko M4032: 2 x 40 characters, HD44780 controller with four HD44100 drivers, 14-pin connector (RS, R/W, E, DB0-DB7) |
| Panels using the board | 323165 (PCB 1844, ND-5000C; the photo in [`../PANEL-PCB1834-FRONT.png`](../PANEL-PCB1834-FRONT.png)), 323166 (ND-5000M), 323163 (PCB 1835, Compact) |

**Legends on the panel front** (photograph of the lit membrane, and Figure 60 of ND-06.026.1):

| Key (left to right) | 1 | 2 | 3 | lamps | 4 | 5 | 6 |
|---|---|---|---|---|---|---|---|
| Upper legend | STOP | START | STOP | RUNNING / OPERATING / OPCOM | TERMINATE | TELEFIX LOCAL | LISTEN ON |
| Lower legend | STOP | MCL | LOAD | | OPCOM | REM. | LISTEN OFF |

Below the LCD: UTILIZATION, CACHE HIT RATE, PROTECT RING, INTERRUPT, PAGING, and ACTIVE LEVEL 15 ... 0.
Key switch: OFF, ON, ON LOCK.

**What follows from the firmware together with those facts** (inference, not traced on a board):

- The six keys are PA0 (key 1, leftmost) to PA5 (key 6, rightmost). The manual's way into service mode,
  "press the rightmost field and keep pressed while pressing the leftmost", is port A = 0x20 followed by
  0x21 in the firmware; keys 5 and 6 are the ones that toggle the two Telefix bits.
- Port A shows two different things depending on PC1. Frame bits and the lock line are read only with PC1
  high (reset, frame reception); the keys are read only after PC1 has been set low (ScanKeys at 0x014B).
  A selector driven by PC1 fits; the chip that does it is not identified.
- The CY7C401 is a 64-word, 4-bit FIFO. A frame is exactly 64 clock pulses with three data bits each, so
  the FIFO is the likely frame store: filled by the CPU board, emptied by this chip with PC1. Not traced.
- The SN74LS374 is the likely latch behind PC0 (one byte, clocked by the rising edge).
- The frame data comes from the ND-100/110/120 CPU board. On the ND-120 the panel processor
  (MC68705U3, [`../U3/U3-COMPLETE.MD`](../U3/U3-COMPLETE.MD)) sends it on its Port C. Shown by running both
  ROMs (2026-12-20): after every panel command the U3 gives 64 rising edges on PC7, and the levels of
  PC6, PC5 and PC4 at those edges are channel 1, 2 and 3 of the frame, bit for bit in the order this
  chip clocks them in, with no inversion end to end. Fed into this ROM they give the documented picture
  (`DAY:21  TIME:12:18:45`, bars, ring, levels). The wiring in between (buffers, the FIFO) is still not
  traced. [`../U3/u3_code/u3.c`](../U3/u3_code/u3.c) is the sender's firmware as C, checked against the U3
  ROM; its program `u3_panel` prints every frame in the form that `p3_panel` takes
  (`../U3/U3-COMPLETE.MD` section 18).

---

## 3. Memory map

From the datasheet (page numbers are the printed ones; carried over from the previous version of this
document, not re-read in this pass):

| Range | Datasheet use | In this image |
|---|---|---|
| 0x0000-0x000B | ports, DDRs, timer | see section 4 |
| 0x0010-0x007F | RAM, 112 bytes; stack from 0x007F down (p.3-571, p.3-572) | variables 0x0010-0x004C (section 5) |
| 0x0080-0x00FF | page-zero user EPROM | tables, strings, start of code |
| 0x0100-0x0783 | user EPROM | code and tables |
| 0x0784 | mask option register (MOR) | 0x20: crystal oscillator, timer clock from the TIMER pin, prescaler /1 (p.3-576) |
| 0x0785-0x07F7 | bootstrap ROM | 0xFF in this image |
| 0x07F8-0x07FF | vectors | all four 0x00D6 |

Layout of the EPROM:

| Range | Contents |
|---|---|
| 0x0080-0x008A | KEYMAP_NORMAL |
| 0x008B-0x0097 | KEYMAP_SERVICE |
| 0x0098-0x00D5 | nine LCD strings, each ended by a double quote |
| 0x00D6-0x011E | RESET |
| 0x011F-0x0141 | MainLoop |
| 0x0142-0x01B6 | ScanKeys, key lookup, key_jump_table |
| 0x01B7-0x0237 | key handlers (`Keys::` in the listing) |
| 0x0238-0x025D | HostSendCode, HostSendByte, DelayLong |
| 0x025E-0x03CE | WaitFrameOrKey: wait, receive, decode the label, choose the layout |
| 0x03CF-0x041C | LcdPrint8Digits, RenderLabelAndCh3Digits |
| 0x041D-0x057B | RenderStatistics, RenderDateTimeLine |
| 0x057C-0x05D1 | LcdPrintLevelPair, LcdPrintBinaryPair, LcdPrintGroupDot |
| 0x05D2-0x0622 | LcdPutChar, LcdCommand, LcdPrintString, LcdClear |
| 0x0623-0x068F | SevenSegToAscii, AlphaSegToAscii |
| 0x0690-0x06BB | LcdGoto, LcdSetAddress |
| 0x06BC-0x06FC | ALPHA_HI_TABLE |
| 0x06FD-0x0758 | ALPHA_LO_GROUPS |
| 0x0759-0x077B | SEVENSEG_TABLE |
| 0x077C-0x0783 | eight bytes CF 4E 09 80 00 C5 00 00 that no instruction refers to |

---

## 4. Pins

Pin numbers are from the datasheet pinout (p.3-585), carried over from the previous version. The use is
what the code does with the pin.

| Pin | Name | Use in this firmware |
|---|---|---|
| 2 | INT | Polled with BIH/BIL, never an interrupt (the I bit is never cleared; the vector points to RESET). High = a frame is announced; the firmware then waits for low and clocks the frame in |
| 7 | TIMER | Counted by the timer data register (TCR = 0x78: interrupt masked, external clock, prescaler /1). The count is only tested for zero, at the moment the Telefix line rises: pulses = start in REMOTE |
| 8 | PC0 | Output. Rising edge clocks the output latch (the byte is on port B) |
| 9 | PC1 | Output. Frame bit clock: one low-high pulse per bit. Also selects what port A shows (section 2) |
| 10 | PC2 | Output. LCD RS |
| 11 | PC3 | Output. LCD E |
| 12-19 | PB0-PB7 | Outputs. LCD data bus, and the byte for the output latch |
| 20-22 | PA0-PA2 | Inputs. PC1 high: frame channels 1-3, pin high = bit 0. PC1 low: keys 1-3 |
| 23 | PA3 | Input. PC1 high: lock line of the key switch. PC1 low: key 4 |
| 24, 25 | PA4, PA5 | Inputs. Keys 5 and 6 |
| 26 | PA6 | Input. Telefix active (the manual: the modem receives a carrier) |
| 27 | PA7 | Input. When high, START is ignored. What drives it is not known |
| 1, 3, 4, 5, 6, 28 | VSS, VCC, EXTAL, XTAL, VPP, RESET | supply, oscillator, reset |

Port C has four bits only (p.3-570).

---

## 5. RAM variables

| Address | Name | Use |
|---|---|---|
| 0x0010 | idle_timer_lo | idle timer, low byte: one count per main-loop pass (one pass per frame) |
| 0x0011 | idle_timer_hi | idle timer, high byte: reload 6, or 0x50 after a key |
| 0x0012 | pa_snapshot | port A value being debounced |
| 0x0013 | debounce_count | debounce counter: 5 equal reads |
| 0x0014 | status_flags | status: bit 4 service mode, bit 5 LOCAL (0 = REMOTE), bit 6 LISTEN OFF (0 = ON), bit 7 locked |
| 0x0015 | pa_previous | port A value last accepted (PA6 level, PA7:6 after a key) |
| 0x0016 | key_code | key code = PA5:0 after debounce |
| 0x0017 | pa_changed | port A xor pa_previous (bit 6 = Telefix line changed) |
| 0x0018 | display_mode_prev | display_mode of the previous frame |
| 0x0019 | display_mode | layout flags of this frame: bit 0 statistics, bit 1 digit groups, bit 2 binary digits, bit 4 TIME/UTC shown, bit 5 text layout |
| 0x001A | rx_bit_count | bit counter while a byte is received |
| 0x001B | seg_lo | work: low byte of a character pattern, or a 7-segment pattern |
| 0x001C | seg_hi | work: high byte of a character pattern |
| 0x001D | decoded_char | result of AlphaSegToAscii |
| 0x001E | loop_count | loop / delay / time-out counter |
| 0x001F | saved_x | X saved across calls; index stepped by SevenSegToAscii |
| 0x0020 | pa_sample | port A sample of the current frame bit (bit 3 = lock line) |
| 0x0021 | rx_shift_ch1 | receive shift register, channel 1 (PA0) |
| 0x0022 | rx_shift_ch2 | receive shift register, channel 2 (PA1) |
| 0x0023 | rx_shift_ch3 | receive shift register, channel 3 (PA2) |
| 0x0024 | bit_group_count | bit counter for the dot between groups of three binary digits |
| 0x0025-0x0028 | label_char0..3 | the four decoded characters of channel 1 |
| 0x0029-0x002C | label_prev0..3 | the label of the previous frame |
| 0x002D-0x0034 | frame_ch1_0..7 | channel 1: four characters as (low, high) byte pairs |
| 0x0035-0x003C | frame_ch2_0..7 | channel 2: eight 7-segment digits; bit 7 of digits 3, 5 and 7 are flags |
| 0x003D-0x0044 | frame_ch3_0..7 | channel 3: eight 7-segment digits, or the 16 active levels |
| 0x0045 | digits_lcd_pos | LCD position for the channel 2 digits: 0x00 examine layout, 0x60 text layout |
| 0x0046 | lcd_ddram_addr | LCD DDRAM address last set |
| 0x0047 | lcd_scroll_offset | number of display shifts done (0..39), added to every position |
| 0x0048 | lcd_column | LCD address counter copy, for the wrap at column 40 |
| 0x0049 | lcd_char_temp | character being written |
| 0x004C | frame_timeout | outer time-out count for the wait for INT low: 0x30 after a pause, 1 after a time-out |

**status_flags (0x0014).** This is also the byte the output latch gets.

| Bit | Meaning | Changed by |
|---|---|---|
| 7 | 1 = locked (lock line high in the last frame sample) | ScanKeys, RESET |
| 6 | 1 = LISTEN OFF, 0 = LISTEN ON | key 6; set when the Telefix line falls |
| 5 | 1 = LOCAL, 0 = REMOTE | key 5; set or cleared when the Telefix line rises; set when it falls |
| 4 | 1 = service mode ("advanced mode" in the manuals) | key 6 held + key 1; cleared by the idle timer |
| 3-0 | not used in the variable; in the latched byte they are the key code |

Reset value 0x60: LOCAL, LISTEN OFF, normal mode. The manual calls LOCAL / LISTEN OFF "the normal operating
mode (as TELEFIX is not used)".

**display_mode (0x0019)** is built again for every frame and compared with the previous frame's value; a
difference clears the LCD before the frame is drawn.

| Bit | Set when |
|---|---|
| 0 | statistics picture (the whole byte is set to 1 at 0x041F) |
| 1 | the digit groups were drawn (0x03B0) |
| 2 | a digit was printed as two binary digits (0x03EB) |
| 4 | the TIME: or UTC: label was drawn (0x0507) |
| 5 | text layout (0x033F, 0x034B) |

---

## 6. Reset

RESET (0x00D6), reached through all four vectors:

1. DDRB = DDRC = 0xFF, DDRA = 0x00, TCR = 0x78, status_flags = 0x60, PC1 high.
2. Lock line (PA3) into status bit 7; the status byte is latched (HostSendByte).
3. digits_lcd_pos, display_mode_prev, pa_snapshot and the TDR are cleared. DelayLong.
4. LCD: 0x38 (8-bit bus, 2 lines), 0x0C (display on, no cursor), 0x06 (address counts up), 0x01 (clear).
5. Wait until the INT pin is high, then until it is low, then fall into MainLoop.

Two variables are used before they are written (seen in the emulator, which fills the RAM with 0xFF):

- `pa_sample` (0x0020): ScanKeys copies its bit 3 into the lock bit, but it is first written when a frame
  is received. Until the first frame the lock bit in status_flags is whatever the RAM holds.
- `display_mode` (0x0019): RESET clears display_mode_prev but not display_mode, so the first frame after
  power-on is compared against whatever the RAM holds. If that value has bit 5 set, the first label is
  treated as text layout.

---

## 7. Main loop and idle timer

```
MainLoop (0x011F):        pa_previous = pa_snapshot = pa_snapshot & 0xC0
main_pa_changed (0x0125): pa_snapshot = A; debounce_count = 5
main_idle_tick (0x012B):  if --idle_timer_lo == 0 and --idle_timer_hi == 0:
                              status bit 4 = 0                  (service mode off)
                              if display_mode bit 5 clear:      (not the text layout)
                                  clear the LCD; idle_timer_hi = 6
main_wait (0x013F):       WaitFrameOrKey
```

The loop makes one pass per frame (and passes at a much higher rate while a key is held). Measured in the
emulator with a stream of statistics frames:

- the LCD is cleared every 6 x 256 = 1536 frames, and drawn again by the next frame;
- a key sets idle_timer_hi to 0x50; service mode ends when the timer runs out, between 79 x 256 + 1 and
  80 x 256 frames later.

ND-30.003.7 says the panel "returns to normal mode if no function is selected within approximately 7
minutes". 80 x 256 = 20480 frames in 7 minutes is one frame every 20.5 ms. ND-06.026.1 says the microprogram
feeds the panel processor every 20 ms. So one frame per 20 ms fits both; the frame rate itself was not
measured.

In the text layout the reload to 6 does not happen: after the first time-out idle_timer_hi wraps to 0xFF.

---

## 8. Keys, modes and the output byte

### Scan and debounce (ScanKeys, 0x0142)

ScanKeys runs after every frame, and whenever port A & 0x3F is not zero while no frame is announced.

1. Status bit 7 = bit 3 of pa_sample (the lock line as sampled in the last frame).
2. PC1 low. Port A must read the same value 5 times in a row (one read per pass).
3. If PA6 differs from pa_previous, the Telefix line changed (next subsection). Otherwise PA5:0 is the key
   code; 0 means no key.
4. The key code is looked up in KEYMAP_NORMAL, or in KEYMAP_SERVICE when status bit 4 is set. Not found:
   ignored. A key also loads idle_timer_hi with 0x50.

After a pass that accepts a value without dispatching a key (scan_accept, 0x0175) debounce_count is left at
0, so it wraps: the next evaluation comes 256 equal reads later, or 5 reads after the next change.

### Key maps and handlers

| Port A | Keys | Normal mode (upper legends) | Service mode (lower legends) |
|---|---|---|---|
| 0x01 | 1 | **STOP**: code 1; nothing if locked | **STOP**: code 1, no lock check |
| 0x02 | 2 | **START**: code 2 (MCL), pause, code 4 (LOAD); nothing if PA7 is high | **MCL**: code 2 for as long as the key is down |
| 0x04 | 3 | nothing | **LOAD**: code 4 |
| 0x08 | 4 | nothing (the legend is TERMINATE) | **OPCOM**: code 8 |
| 0x10 | 5 | **LOCAL / REM.**: toggle status bit 5, only while PA6 is high | the same |
| 0x20 | 6 | **LISTEN ON / OFF**: on release toggle status bit 6, only while PA6 is high | the same |
| 0x05 | 1 + 3 | **STOP** even when locked (both keys carry the upper legend STOP) | not in the map |
| 0x20, then 0x21 | 6 held, then 1 | toggle service mode (status bit 4) | toggle service mode |

- Port A = 0x21 as a first debounced reading is in no map. Key 6 has to be down first; its handler
  (0x0213) then watches port A for 0x21. This is the order the manuals give.
- "START corresponds to MCL and LOAD" (ND-30.003.7): the firmware sends code 2, then code 4.
- "The operator functions STOP MCL LOAD OPCOM are directly available in the advanced mode": keys 1-4 send
  codes 1, 2, 4, 8.
- The firmware does not check the lock when entering service mode, and service-mode STOP has no lock
  check. ND-06.026.1 says the buttons are active "when the panel key is unlocked and the panel is in
  service mode"; if the lock blocks them, it is not this firmware that does it.

### The output byte

HostSendByte (0x023C) puts A on port B, takes PC0 low and high again, and waits. HostSendCode (0x0238)
first forms (A | status_flags) & 0x7F.

| Bit | Meaning |
|---|---|
| 0 | STOP |
| 1 | MCL |
| 2 | LOAD |
| 3 | OPCOM |
| 4 | service mode |
| 5 | 1 = LOCAL, 0 = REMOTE |
| 6 | 1 = LISTEN OFF, 0 = LISTEN ON |
| 7 | locked; 0 in every byte that carries a key code |

A key code is a pulse on the latch: the delay in HostSendByte leaves A = 0, so the second call in
SendCodeAndFinish (0x01C3) latches the flags without the code. Then the plain status byte follows (with the
lock bit), and the firmware waits until all keys are up. The status byte is also latched at reset and at
the start of every frame (0x0278). Byte sequences from the emulator (status 0x60):

| Action | Bytes latched |
|---|---|
| key 1, unlocked | 61 60 60 |
| key 1, locked | E0 |
| keys 1 + 3, locked | 61 60 E0 |
| key 2 (START) | 62 60 64 60 60 |
| key 2, PA7 high | 60 |
| key 6 held, then key 1 | 70 |
| service mode: key 2 (MCL), key 3, key 4 | 72 70 70, 74 70 70, 78 70 70 |

Which bits of the latch go to the ND-100 bus lines and which to the lamps is not traced.

### Telefix line (PA6)

| Event | Firmware | Manual (ND-30.003.7, appendix K.2) |
|---|---|---|
| PA6 rises | status bit 5 = 1 if the TDR is zero, 0 if pulses were counted on the TIMER pin since the wait began; bit 6 unchanged | "The switch SW determines the operational mode of Telefix when the modem receives a carrier": LOCAL -> LOCAL and LISTEN OFF, REMOTE -> REMOTE and LISTEN OFF |
| PA6 falls | status bits 5 and 6 set | LOCAL / LISTEN OFF is the mode when Telefix is not used |
| key 5, key 6 | toggle bit 5, bit 6; ignored while PA6 is low | "You can control the operating mode of the TELEFIX after your modem is dialled ... using the two rightmost function fields" |

So the TIMER pin most likely carries the position of the LOC / REM switch ST1 as pulses or no pulses. That
is an inference from the match in the table; the wiring is not traced. A change of PA6 is noticed by
ScanKeys only, so without a key it takes about six frames.

---

## 9. Frame reception

WaitFrameOrKey (0x025E):

```
status byte on port B (no strobe); TDR = 0
wait_poll (0x0266):   INT pin high -> frame_start; else port A & 0x3F != 0 -> ScanKeys; else loop
frame_start (0x0272): PC1 high; PC0 low, high (latches the status byte)
                      wait for INT low; time-out after frame_timeout outer passes of a delay loop
                      -> frame_timeout = 1, ScanKeys
rx_frame (0x0295):    X = 8
rx_bit (0x0297):      A = port A                         <- the bit is read first
                      PC1 low, PC1 high                  <- then the clock pulse
                      three shift registers shifted right; bit 7 = NOT PA0 / NOT PA1 / NOT PA2
                      after 8 bits: X = X - 1; frame_ch1[X], frame_ch2[X], frame_ch3[X] = the three bytes
                      until X = 0
```

- 64 clock pulses per frame, three data lines: 192 bits.
- **LSB first:** the registers are shifted right and the new bit goes into bit 7, so the first bit of a
  byte ends in bit 0.
- **Inverted:** pin high gives 0.
- **First byte to index 7**, last byte to index 0.
- The source must have the bit on the pin before PC1 falls and may change it after PC1 rises.
- frame_timeout is 0x30 after every DelayLong (reset, START) and 1 after a time-out.

| Channel | Pin | Buffer | Contents |
|---|---|---|---|
| 1 | PA0 | frame_ch1 (0x002D) | four characters, two bytes each: [0] low, [1] high of character 0, ... [6], [7] of character 3 |
| 2 | PA1 | frame_ch2 (0x0035) | eight 7-segment digits, [0] is the leftmost. Bit 7 (decimal point) of digits 3, 5, 7 are layout flags |
| 3 | PA2 | frame_ch3 (0x003D) | eight 7-segment digits; in the statistics picture two active levels per byte |

### Frame format, from the sender's side (the CPU-board chip, MC68705U3)

The frame is made by the panel processor on the CPU board (MC68705U3, chip 35C on sheet 40 of the
3202D schematic; its own document is `../U3/U3-COMPLETE.MD`). Shown by running both ROMs unmodified in
the emulator and giving the U3's Port C output to the P3: `../U3/u3_code/test_u3_frame.py` (15 checks).

**When:** after every panel command (TRR PANC) the U3 builds a 32-byte picture at RAM 0x27-0x46 and sends
it with the routine at 0x04A7 (called at 0x019E with interrupts off, after waiting for the timer to reload).
There is one frame per command, not a fixed rate.

**Lines:** Port C bits 3-7 go out through 7406 inverters as DP~1..DP~5 (sheet 40).

| U3 pin | Sheet 40 | Use in the frame | P3 side |
|---|---|---|---|
| PC7 | DISP5 -> DP~5 | clock: the U3 writes the data, then sets PC7; 64 rising edges per frame | - |
| PC6 | DISP4 -> DP~4 | data | channel 1 (PA0) |
| PC5 | DISP3 -> DP~3 | data | channel 2 (PA1) |
| PC4 | DISP2 -> DP~2 | data | channel 3 (PA2) |
| PC3 | DISP1 -> DP~1 | 0 in every run | not used by the frame data |

PC2..PC0 (STAT2..0, PANS bits 10:8) also change during the first half, because whole picture bytes are
written to the port; 0x04A7 saves Port C at the start (RAM 0x5A) and writes it back at the end.

**Order, 64 words:**

```
words  1-32: picture bytes 0x46, 0x45, ..., 0x27 as they are:
             PC6 = bit 6, PC5 = bit 5, PC4 = bit 4 (PC3 = bit 3)
words 33-64: picture bytes 0x46, 0x45, ..., 0x27 again, through the ROM table at 0x0086
             (= (byte AND 7) << 4 for every byte 0x00-0x7F, checked):
             PC6 = bit 2, PC5 = bit 1, PC4 = bit 0
```

So each line carries 64 bits. On the P3 side bit n (n = 0..63, in clock order) of a line is bit `n mod 8`
of byte `7 - n div 8` of that channel's buffer: the first word is bit 0 of index 7, the last word is bit 7
of index 0. Polarity: the 7406 inverts and the P3 reads pin high as 0, so a 1 written by the U3 arrives
as a 1 in the P3's buffer (checked: channel 1 for the text "ABCD" is `83 D5 3B 1D A8 54 3A 1D`, the
U3's character-table bytes for A, B, C, D, bit for bit).

**Checked pictures** (U3 command -> what the P3 shows):

| Command to the U3 | P3 LCD |
|---|---|
| 0x0E 'B' 'A' 'D' 'C' (text) | "ABCD" at the end of line 1 |
| 0x09 12 34 56 70 (two words) | line 1 `70126` (RAM 0x15/0x16), line 2 `32022` (0x17/0x18), octal |
| 0x0A 00 00 (statistics) | line 2 `DAY:00  TIME:00:00:01` and the active-level bars; channel 3 bytes are all 0x5X |

**The cable: the A plug of the CPU board.** Sheet 2 of the 3202D schematic ("DELILAH TOP LEVEL - A
PLUG", in `DesignDocuments/CPU-BOARD-3202/3202-REV-D-OCT-87-600DPI.pdf`) carries the panel lines. Read
from the sheet image (the PDF's OCR text is unusable):

| A plug pin | Signal | Direction | Use |
|---|---|---|---|
| C25 | DP~1 | CPU board -> panel | U3 PC3, 0 in every frame |
| C26 | DP~2 | CPU board -> panel | U3 PC4, frame channel 3 |
| C27 | DP~3 | CPU board -> panel | U3 PC5, frame channel 2 |
| C28 | DP~4 | CPU board -> panel | U3 PC6, frame channel 1 |
| C29 | DP~5 | CPU board -> panel | U3 PC7, frame clock |
| C17 | STOP~ (SWSTP~) | panel -> CPU board | |
| C16 | SWMCL~ | panel -> CPU board | |
| C15 | LOAD~ (SWLD~) | panel -> CPU board | |
| C19 | EAUTO~ | panel -> CPU board | |
| C20 | LOCK~ | panel -> CPU board | |
| C21, C30 | CONSOLE~ | panel -> CPU board | |
| C18 | RUN~ | CPU board -> panel | |
| C7, C8, C11, C9, A12 | TXD, RXD, DSR~, DSR~ (RTS~), DSR~ (DTR~) | both | console serial line |

The DP~ lines are pulled up by resistor pack RN2; on the sheet its common pin is on the 12 V net (C31) -
read from the image, not traced further. The same pins are named in the Verilog (`IO_PANCAL_40.v`,
`ND3202D.v`: "A PLUG ... C25..C29").

All A-plug pins (console, 20 mA loop, clock control, supply), what a replica panel needs and why the
CPU runs without a panel: `../A-PLUG-PANEL-INTERFACE.md`.

GUESS, NOT VALIDATED (names only, no wire traced): the output byte of section 8 (bit 0 STOP, bit 1 MCL,
bit 2 LOAD, bit 3 OPCOM, bit 7 locked) drives STOP~, SWMCL~, LOAD~, CONSOLE~ and LOCK~ on this plug, and
RUN~ lights the RUNNING lamp, which this firmware never drives.

**Not settled:** what sits between DP~1..5 and the P3. The P3 makes its own clock on PC1 and waits for INT,
while the U3 clocks the data out on DP~5 without waiting for anyone. 64 words of 4 bits is exactly the
size of the CY7C401 FIFO (64 x 4) on PCB 1834, so the FIFO holding one frame (DP~5 shifting it in, PC1
shifting it out to the P3, INT from the FIFO's status) fits, but it has NOT been checked against a
schematic or a board.

---

## 10. Segment decoding

### 7-segment digits (SevenSegToAscii, 0x0623; SEVENSEG_TABLE, 0x0759)

Bit 7 (decimal point) is dropped, the rest is looked up. Segment bits, from the digit shapes:
bit 0 = b, 1 = a, 2 = f, 3 = g, 4 = c, 5 = d, 6 = e.

| Pattern | 00 | 77 | 11 | 6B | 3B | 1D | 3E | 7E | 13 | 7F | 3F | 50 51 54 55 | 4F | 66 | other |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Result | space | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 0xFF = binary | space | space | space |

0x4F is the shape of "P", 0x66 the shape of "C"; both are shown as a space.

The four binary patterns have the two lower vertical segments lit (c, e) and show two bits with the two
upper vertical segments: f (bit 2) is the left bit, b (bit 0) the right bit. LcdPrint8Digits prints such a
digit as two characters 0/1 (LcdPrintBinaryPair, 0x0597) and puts a dot before every third bit, counted
from 1. Eight binary digits therefore give a 16-bit word in octal groups: `b.bbb.bbb.bbb.bbb.bbb`.

The routine also adds 1 to the caller's index (saved_x), which is how the callers walk a buffer.

### Alphanumeric characters (AlphaSegToAscii, 0x0641)

Input: seg_lo and seg_hi, the two bytes of one character. ALPHA_HI_TABLE (0x06BC) is searched for seg_hi
(pairs key, value; key 0xFE ends it). A value with bit 7 set is the character itself (the bit is removed).
A value with bit 7 clear is the offset of a group in ALPHA_LO_GROUPS (0x06FD), which is searched for seg_lo
(pairs key, ASCII; 0xFF ends the group). Not found: space.

| seg_hi | seg_lo | Result |
|---|---|---|
| 08 | any | 0 (bar pattern) |
| 0E | any | 0 (bar pattern) |
| 0F | any | 0 (bar pattern) |
| 8F | any | 0 (bar pattern) |
| EF | any | 0 (bar pattern) |
| FF | any | 0 (bar pattern) |
| 00 | 00 space, 20 `.`, 80 `,` | (group at 0x06FD) |
| D5 | 81 `P`, 83 `A`, 85 `R` | (group at 0x0751) |
| D4 | 2B `S`, 80 `F`, A8 `E` | (group at 0x0749) |
| 22 | 10 `Y`, 44 `X` | (group at 0x0729) |
| 40 | any | `L` |
| 63 | any | `M` |
| 1C | 10 `T`, 38 `I`, B0 `J` | (group at 0x071B) |
| 1D | 3A `D`, 3B `B` | (group at 0x0723) |
| 41 | AA `U`, C6 `W` | (group at 0x0743) |
| 0D | 0B `9`, 1A `0`, 1B `8` | (group at 0x0713) |
| 03 | any | `1` |
| 05 | 02 `7`, 0B `3`, 19 `2` | (group at 0x0705) |
| 09 | any | `4` |
| 0C | 0B `5`, 1B `6` | (group at 0x070D) |
| 02 | any | `/` |
| 16 | any | `Z` |
| 54 | A8 `C`, AB `G` | (group at 0x072F) |
| 55 | 11 `?`, AA `O`, AE `Q` | (group at 0x0735) |
| 61 | any | `N` |
| 80 | any | `-` |
| 42 | any | `V` |
| 88 | any | `+` |
| 95 | any | `@` |
| AA | any | `*` |
| C1 | any | `H` |
| C2 | any | `K` |

Six high bytes give the result 0. They are the bar patterns of the statistics picture (section 11), and a
result of 0 for character 0 is what selects that picture. ALPHA_LO_GROUPS + 0x40 holds six 0xFF bytes that
no table entry points to.

---

## 11. LCD pictures

Positions are LCD addresses: 0x00-0x27 line 1, 0x40-0x67 line 2. All pictures below are the output of the
emulator (`python test_p3_sim.py --show`), `#` standing for the character 0xDB.

### Which picture

After every frame (frame_done, 0x02DE):

1. If display_mode differs from display_mode_prev: clear the LCD, lcd_scroll_offset = 0.
2. display_mode = 0. Character 0 of channel 1 is decoded.
3. Result 0 -> **statistics picture**.
4. Otherwise all four characters are decoded into label_char0..3, and:
   - the previous frame was not text layout (bit 5 of display_mode_prev clear) and the label is not blank
     -> **examine picture**;
   - the label is blank, or the previous frame was text layout -> **text layout**.

So the examine picture is entered from the statistics picture, and stays as long as the label is not blank.
Once a blank label has been seen the text layout stays until a statistics frame arrives.

### Statistics picture (RenderStatistics, 0x041D)

```
          0         1         2         3
          0123456789012345678901234567890123456789
line 1:   ##______    #######_    __2_   ON   ON
line 2:   DAY:21  TIME:12:18:15   |....|........||
legends:  UTILIZATION CACHE HIT   RING   INT  PAGING        (printed on the panel front)
                                  ACTIVE LEVEL 15 ...... 0
```

| Field | Position | Source | Rule |
|---|---|---|---|
| UTILIZATION bar | line 1, col 0-7 | channel 1 character 0 | 8 elements, left to right: hi.1, lo.0, lo.2, lo.4, lo.6, hi.7, hi.5, hi.4. Set = 0xDB, clear = `_` |
| CACHE HIT RATE bar | line 1, col 12-19 | character 1 | the same |
| PROTECT RING | line 1, col 24-27 | character 2 | hi.0 -> `0`, lo.1 -> `1`, lo.7 -> `2`, hi.6 -> `3`, else `_` |
| INTERRUPT | line 1, col 31-33 | character 3 | lo.7 set: `ON `, else `OFF` |
| PAGING | line 1, col 36-38 | character 3 | lo.4 set: `ON `, else `OFF` |
| date and time | line 2, col 0 | channel 2 | RenderDateTimeLine, below |
| ACTIVE LEVEL 15..0 | line 2, col 24-39 (col 23 is a space) | channel 3 | two levels per byte, byte 0 = levels 15 and 14: bit 2 then bit 0; set = `\|`, clear = `.` |

0xDB is the katakana "ro" in the standard (A00) HD44780 character set; it looks like a hollow box.

### Date and time line (RenderDateTimeLine, 0x04D6)

Digits d0..d7 are the eight digits of channel 2.

| Decimal point of d3 | Decimal point of d7 | Line 2 from column 0 |
|---|---|---|
| set | set | `DAY:` d0 d1 `  TIME:` d2 d3 `:` d4 d5 `:` d6 d7 |
| set | clear | `DAY:` d0 d1 `   UTC:` d2 d3 `:` d4 d5 `:` d6 d7 |
| clear | - | `YEAR:` d0 d1 d2 d3 `  MONTH:` d6 d7 (d4 and d5 are skipped) |

Then the active levels as in the table above. The line is drawn by the statistics picture always, and by
the text layout when the decimal point of d5 is set.

### Examine picture (label_examine_layout, 0x03A2)

```
line 1:   ADDRESS:00012345
line 2:   PEXM   :1.010.011.100.101.110
```

- Line 1, col 0: `ADDRESS:`, or `P COUNT:` if the label starts with a space; then the eight digits of
  channel 2.
- Line 2, col 0: the four label characters; `:` at col 7; then the eight digits of channel 3.

### Text layout

- Blank label: nothing on line 1.
- Label changed since the previous frame (label_changed, 0x035B): the firmware assumes the sender scrolls a
  text through the four characters. If the text moved one place (label_char0 = label_prev[1]) there is
  one new character; for any other change all four characters count as new. For each new character it
  shifts the whole display one place left (LCD command 0x18), adds 1 to lcd_scroll_offset (40 wraps to
  0), and writes the character at the last visible column of line 1. A text scrolled one place per frame
  is thus collected into a readable line:

```
line 1:                      ND-120 PANEL TEST
```

- Line 2: the date and time line if the decimal point of d5 is set; otherwise the eight digits of channel 3
  at col 0 and the eight digits of channel 2 at col 32, without headings.

The search for the move is written as a loop over n = 1, 2, 3 (0x035F-0x0367), but only the first pass
compares label_char0: the loop puts X into A (TXA at 0x0364) before it jumps back, so the later passes
compare label_prev[n] with the number n. A move of two or three places is therefore never recognised.
Whether that was intended is not known; the C version keeps it.

ND-06.026.1 section 6.5.5 describes the sender's side: a program can put a message of up to 40 characters
on the display, "shown four characters at a time", and have the panel processor rotate it.

### What stays on the glass

A frame is drawn over the previous one. The LCD is cleared only when display_mode changes, and by the idle
timer. A change that keeps display_mode the same (a shorter number, DAY form to YEAR form within the same
flags) leaves old characters until the next clear; a change of form that alters the flags is cleaned up one
frame later.

---

## 12. LCD driver routines

| Routine | What it does |
|---|---|
| LcdCommand (0x05FC) | port B = A; RS low; E high, low; RS high; short delay. Returns A = 0 |
| LcdPutChar (0x05D2) | at lcd_column 0x28 or 0x68 first sets the address back to the start of the same line; port B = character; E high, low; lcd_column + 1. Returns A = 0x5F (`_`), which the bar code uses as the "off" character |
| LcdPrintString (0x060C) | prints from X up to the double quote |
| LcdClear (0x0618) | command 0x01 and a delay |
| LcdGoto (0x0690) | A = address. Adds lcd_scroll_offset modulo 40 within the line, so positions stay where they are on the glass after display shifts; then LcdSetAddress |
| LcdSetAddress (0x06B0) | stores the address in lcd_ddram_addr and lcd_column, sends 0x80 \| address |

Commands sent anywhere in the ROM: 0x38, 0x0C, 0x06, 0x01, 0x18, 0x80 \| address. RS rests high, so
characters need only the E pulse.

---

## 13. Tables in the ROM

**KEYMAP_NORMAL (0x0080):** `01 01  02 00  10 05  20 06  05 07  FF` - pairs (port A value, handler number).
**KEYMAP_SERVICE (0x008B):** `01 01  02 02  04 03  08 04  10 05  20 06  FF`.
**key_jump_table (0x01A7):** eight BRA instructions, handler numbers 0-7:
0 START (0x01DB), 1 STOP (0x01D1), 2 MCL (0x01ED), 3 LOAD (0x01FD), 4 OPCOM (0x0201), 5 LOCAL/REM. (0x0205),
6 LISTEN (0x0213), 7 STOP without lock check (0x01D7).

**Strings (0x0098-0x00D5):**

| Address | String | Used for |
|---|---|---|
| 0x0098 | `ON ` | INTERRUPT, PAGING |
| 0x009C | `OFF` | INTERRUPT, PAGING |
| 0x00A0 | `DAY:` | date line |
| 0x00A5 | `  TIME:` | date line |
| 0x00AD | `   UTC:` | date line |
| 0x00B5 | `ADDRESS:` | examine picture |
| 0x00BE | `P COUNT:` | examine picture, label starting with a space |
| 0x00C7 | `YEAR:` | date line |
| 0x00CD | `  MONTH:` | date line |

**Vectors (0x07F8-0x07FF):** timer, INT, SWI and reset all point to RESET (0x00D6). The timer interrupt is
masked (TCR bit 6) and the I bit is never cleared, so only reset is ever taken.

---

## 14. Routines (Ghidra names)

| Address | Name | Earlier name | Purpose |
|---|---|---|---|
| 0x00D6 | RESET | RESET | section 6 |
| 0x011F | MainLoop | UpdateTimersAndWait | section 7 |
| 0x0142 | ScanKeys | ProcessData | debounce, Telefix line, key dispatch |
| 0x01B7 | Keys::WaitReleased | cmd_handler_10 | loop until PA5:0 = 0; returns A = 0 |
| 0x01C0 | Keys::SendCodeAndFinish | CompleteCommandProcessing | code pulse, status byte, wait for release |
| 0x01D1 | Keys::Key1_STOP | cmd_conditional_update | |
| 0x01DB | Keys::Key2_START_MclThenLoad | cmd_display_update | |
| 0x01ED | Keys::Service_Key2_MCL | cmd_multi_stage_update | |
| 0x01FD | Keys::Service_Key3_LOAD | cmd_handler_56 | |
| 0x0201 | Keys::Service_Key4_OPCOM | cmd_handler_5a | |
| 0x0205 | Keys::Key5_TelefixLocalRemote | cmd_handler_5e | |
| 0x0213 | Keys::Key6_TelefixListen_OrServiceMode | cmd_handler_6c | |
| 0x0238 | HostSendCode | OutputToDisplayDriver | |
| 0x023C | HostSendByte | WriteToDisplayPort | returns A = 0, X = 0 |
| 0x024B | Util::DelayLong | cmd_handler_a4 | delay; frame_timeout = 0x30 |
| 0x025E | WaitFrameOrKey | WaitForData | section 9, and the choice of picture |
| 0x03CF | LcdPrint8Digits | DisplayTimeData | X = buffer; eight digits |
| 0x03F4 | RenderLabelAndCh3Digits | ShowMessageAndTime | line 2 of the examine picture and text layout |
| 0x041D | RenderStatistics | ShowSystemStatusDisplay | |
| 0x04D6 | RenderDateTimeLine (label) | - | |
| 0x057C | LcdPrintLevelPair | DisplayBinaryBars | two active levels |
| 0x0597 | LcdPrintBinaryPair | DisplayBinaryDigits | two binary digits |
| 0x05C8 | LcdPrintGroupDot | DisplayDecimalPoint | the dot between groups of three bits |
| 0x05D2 | LcdPutChar | OutputCharacterToDisplay | |
| 0x05FC | LcdCommand | SendDisplayCommand | |
| 0x060C | LcdPrintString | DisplayStringUntilQuote | |
| 0x0618 | LcdClear | InitDisplayClearPulse | |
| 0x0623 | SevenSegToAscii | LookupCharacterCode | |
| 0x0641 | AlphaSegToAscii | DecodeCharacterFromTable | |
| 0x0690 | LcdGoto | CalculateDisplayPosition | |
| 0x06B0 | LcdSetAddress | SetDisplayAddressAndWrite | |

---

## 15. Validation

**Emulator.** [`p3_code/p3_sim.py`](p3_code/p3_sim.py) is an MC6805 instruction-set emulator with models of
the LCD, the output latch, the frame source, the keys and the pins. It runs the ROM unmodified; three delay
loops can be skipped, leaving the registers as the real loops do. Its assumptions about the hardware are
listed at the top of the file (what port A shows for PC1 high and low; how the INT pin behaves around a
frame).

[`p3_code/test_p3_sim.py`](p3_code/test_p3_sim.py) runs 33 checks: reset, the three forms of the statistics
picture, the examine picture with both headings, binary digits, the text layout, every key in both modes,
the lock, PA7, the Telefix line with and without TIMER pulses, the service-mode time-out and the periodic
clear. All pass. Every picture and byte sequence in this document is its output.

```
cd Code/68705/P3/p3_code
python test_p3_sim.py --show
```

**C version.** [`p3_code/p3.c`](p3_code/p3.c) is the firmware as C: the same routines, variables and order
of port accesses as the ROM, with the names of the listing. It reaches the hardware through six `p3_hal_*`
functions ([`p3_code/p3.h`](p3_code/p3.h)). [`p3_code/p3_host.c`](p3_code/p3_host.c) supplies them with the
same models as the emulator and makes the program `p3_panel`, which is driven by text commands on standard
input:

```
cd Code/68705/P3/p3_code
make
./p3_panel
reset
ok
frame 010fffefb188914d6b1111eb117f11be5450515050505055
ok
lcd
lcd1 |##______    #######_    __2_   ON   ON  |
lcd2 |DAY:21  TIME:12:18:15   |....|........|||
ok
keys 20 300 21 40
ok
host
host 60 e0 70
ok
```

| Command | Meaning |
|---|---|
| `reset` | power-on and RESET; must come first |
| `set lock\|pa6\|pa7\|timer 0\|1` | the lock line, the Telefix line, PA7, pulses on the TIMER pin |
| `frame HEX` | one frame, 48 hex digits: channel 1, 2, 3, eight bytes each, as they end up in RAM |
| `keys MASK READS ...` | key steps: PA5..PA0 = MASK (hex) for READS reads of port A by the firmware; then all keys up |
| `lcd`, `lcdhex` | the two LCD lines, as text (0xDB shown as `#`) or hex |
| `host`, `host clear` | the bytes latched by PC0 |
| `ram` | all firmware variables |
| `quit` | |

Every command is answered by its output lines and then `ok`. `CPanel` in `test_p3_c.py` is a ready-made
Python wrapper around it.

[`p3_code/test_p3_c.py`](p3_code/test_p3_c.py) gives the same random inputs to `p3_panel` and to the ROM in the
emulator - frames of every kind including pure noise, key sequences, changes of the lock, Telefix, PA7 and
TIMER inputs - and compares the LCD, the latched bytes and all 28 variables after every step. 300 scenarios
with about 15000 steps (seeds 1 and 2026) show no difference. `make test` runs both test scripts.

**Cross-check with the ND-120 panel processor ROM.** The test frames are built from the character table in
[`../MC68705U3_35C.BIN`](../MC68705U3_35C.BIN) (two bytes per character code at 0x0D22, first byte = high).
Decoding that table with the tables of this ROM:

- 44 of the 64 codes 0x20-0x5F come back as the same character: `*+-./0123456789?@ABCDEFGHIJKLMNOPQRSTUVWXYZ` and space.
- Codes 0x21-0x29 are the bar patterns; through the bit order of section 11 they give bars of 0 to 8
  elements growing from the left.
- Codes 0x11, 0x12, 0x14, 0x18 give exactly one of `0`, `1`, `2`, `3` in the ring field; 0x10 gives none.
- Codes 0x3A-0x3D give INTERRUPT/PAGING = OFF/OFF, OFF/ON, ON/OFF, ON/ON.
- The digit patterns at 0x0CF8 + 0x10..0x19 of that ROM are the ten digit keys of SEVENSEG_TABLE, and
  0x0CF8 + 4..7 are the four binary patterns.

So the two ROMs agree on every pattern this firmware gives a meaning to. The comma differs (0x00/0x40 in
the U3 table, 0x00/0x80 here), and `[ \ ] _ ; =` have no entry here.

Not validated: anything electrical, the real frame timing, and the assumptions of the emulator about the
hardware.

---

## 16. Sources outside the ROM

| Source | What was taken from it |
|---|---|
| ND-30.003.7 EN, SINTRAN III System Supervisor, section 2.1.2 "All ND computers from 1985" | the three modes (normal, advanced, TELEFIX); START = MCL and LOAD; how to enter advanced mode; return to normal mode after about 7 minutes; LISTEN ON/OFF, REMOTE/LOCAL; the display fields |
| the same, appendix K.2 "Telefix switch settings on the new operator panel" | the LOCAL / REMOTE switch and the mode it gives when the modem receives a carrier |
| ND-06.026.1 EN, ND-110 Functional Description, section 7.1 and Figures 60, 61 | the legends of the keys and lamps; service mode; what MCL, STOP, LOAD, OPCOM do; the display layout |
| the same, section 6.5.5 "Panel processor programming specification" | PANS/PANC, the 20 ms stream from the microprogram, messages shown four characters at a time |
| norsk-data.com hardware pages for 324494 (PCB 1834), 323165, 323166, 323163, 324147, the LCDs; and their photographs | the board, its chips, ST1, ST2, connectors, light bars, the lit legends, the LCD types |
| [`../U3/U3-COMPLETE.MD`](../U3/U3-COMPLETE.MD) and [`../MC68705U3_35C.BIN`](../MC68705U3_35C.BIN) | the segment tables of the ND-120 panel processor |

Looked at without result:

- ND Service Handbook volume II part 3 (NDSH02-03), the only service handbook part with OCR text: parts
  lists only, nothing on this board. The other nine parts (NDSH01-01 to NDSH03-03 and the addendum) are
  scans without a text layer and were not read.
- `CPU-100-1834-0000.pdf` in the sintran.com document archive is a SINTRAN order form for the CPU with
  serial number 100-1834, not a drawing of PCB 1834. Four more files are named the same way with 1834x
  and 1844x; they were not opened.

---

## 17. Open points

- No schematic of PCB 1834. Not traced: what drives the INT pin, PA6, PA7 and the TIMER pin; the selector
  behind port A; which latch bits go to the bus lines and which to the lamps; the role of the FIFO
  (the frame itself, as the U3 sends it, is in section 9).
- Key 4 in normal mode (TERMINATE) does nothing in this firmware. Whether hardware acts on it is not known.
- The lamps RUNNING, OPERATING and OPCOM are not driven by this firmware.
- What the CPU board sends for the label in the examine picture, and when it sets the decimal-point flags,
  is in the U3 ROM and the microcode, not here.
- The frame rate was not measured; 20 ms is what fits the manual's 7 minutes (section 7).
- Pin numbers and the datasheet figures in sections 3 and 4 were carried over, not re-read.

---

## 18. Corrections

### To the first text of 2026-12-20

| Was | Is |
|---|---|
| The scroll search finds "the smallest n in 1..3 with label_char0 = label_prev[n]" | Only a move of one place is found (section 11). Found while translating the routine to C |

### To the previous version of this document (rewritten 2026-12-20)

| Was | Is |
|---|---|
| PA5:0 = a 6-bit command code from the ND-120, through the CY7C401 FIFO | PA5:0 are the six keys. There is no command path in the ROM |
| "CY7C401 FIFO: 512 x 9-bit" | The CY7C401 is a 64-word, 4-bit FIFO; its likely role is the frame store (section 2) |
| Frame bits arrive MSB first (corrected to LSB first in part of the text on the same day) | LSB first throughout |
| Channel 1 = time data, channel 2 = display mode and label, channel 3 = status | Channel 1 = four characters / bar patterns, channel 2 and 3 = eight digits each (section 9) |
| Only key 0x08 in the character table gives the result 0 | Six high bytes do: 08, 0E, 0F, 8F, EF, FF |
| "TCR = 0x78 (timer: prescaler /128, internal clock)" in the boot section | External clock on the TIMER pin, prescaler /1, as the register table already said |
| CompleteCommandProcessing "sends two response strobes" described as the code twice in places | Code, then flags without the code, then the status byte |
| cmd_handler_5e "toggle STATUS_FLAGS.5 if STATUS_FLAGS.6 + PA_PREV bit 6 set" | Only pa_previous bit 6 is tested |
| Status bits 6, 5, 4 as "display mode flag", "ON flag", "refresh inhibit" | LISTEN OFF, LOCAL, service mode (section 5) |
| "0xDB - full block character" | 0xDB looks like a hollow box in the A00 character set; the full block is 0xFF |
| Mode A / Mode B descriptions of the pictures, "bars from STAT_DATA_BUF" | Section 11; the bars come from channel 1, the active levels from channel 3 |
| Section "Not yet checked in this pass" (YEAR/MONTH tail, bar and binary bit choice, character tables) | All checked: sections 10 and 11 |
| "PA7 = /IRQ" in places, "IRQ pin" | PA7 is an ordinary input; the frame signal is the INT pin |
| Timing remarks "synchronize with ND-120 20 ms cycle" stated as fact | The ROM shows only one loop pass per frame; 20 ms is an inference (section 7) |
| Role: "ND-5000C external operator panel ... bidirectional CY7C401 FIFO interface to ND-120 main CPU" | The panel control board used in several panels; one-way frame in, one latch byte out |

### To the earlier files (kept from the previous version, shortened)

The files `C-code-p3.md`, `p3_code/mc68705_readme.md` and the eight notes of the former `P3/P3/` folder were
removed earlier. Their main errors: pin numbers (a VBB pin, PC4-PC7, wrong numbers throughout); "HD44100H /
CD4035 / PC0 display strobe" for the display side (the LCD is HD44780-type with RS on PC2 and E on PC3; PC0
is the output latch clock); a "1200 Hz timer interrupt" (there is no interrupt at all); "128+ dispatch
codes" (eight handlers); "Return Home 0x02" (never sent; 0x18 is); PANC/PANS formats and clock commands
ascribed to this chip (they belong to the CPU board's panel processor).

### Files in this folder that are older than this analysis

| File | Status |
|---|---|
| `P3/command_analysis.pdf`, `P3/ghidra_hardware_docs.pdf`, `P3/ghidra_updates.pdf`, `P3/mc68705p3_pinout.pdf` | printed copies (June 2025) of the notes described above; they contain those errors |
| `P3/nd100_panel.html` | a mock-up of the display from the same time; not derived from the ROM |
| `p3_code/p3.c`, `p3.h`, `Makefile` | rewritten 2026-12-20 (section 15). The June 2025 draft built on the command-code idea is gone, with its `test_p3.c` and `mc68705_readme.pdf` |

---

*ROM read in Ghidra; behaviour checked in the emulator; 2026-12-20.*
