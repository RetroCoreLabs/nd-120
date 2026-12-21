# Replica operator panel for the ND-120 on a CYD

A replica of the ND operator panel (the 2 x 40 character LCD and its six keys) on a "Cheap Yellow
Display", the ESP32-2432S028R: a 320 x 240 touch screen with an ESP32. It hangs on a serial link to
the CPU side: ODIN's panel connector J4, or the Nexys board.

It does not imitate the panel, it runs it: the two original panel programs, translated to C and
compared with their ROMs, are compiled into the firmware.

| Original chip | Program here | Checked by |
|---|---|---|
| MC68705U3 on the CPU board (panel processor) | [`../U3/u3_code/u3.c`](../U3/u3_code/u3.c), with the year-2000 and December faults switched off ([`U3-COMPLETE.MD`](../U3/U3-COMPLETE.MD) section 18.5) | `../U3/u3_code/test_u3_c.py`, `test_u3_fixed.py` |
| MC68705P3 on the panel (LCD and keys) | [`../P3/p3_code/p3.c`](../P3/p3_code/p3.c) | `../P3/p3_code/test_p3_c.py` |

**State, 2026-12-21.** The panel itself (`src/panel_core.c`, `src/panel_ui.c`) is built for the PC and
passes its checks (`make test`, 27 checks). The board file `src/main.cpp` and `platformio.ini` have NOT
been compiled or run on a CYD: no ESP32 tool chain was installed when they were written. The link has no
sender yet on ODIN or the Nexys; `tools/link_demo.py` plays that part from a PC and is not run against a
board either.

## The screen

![The statistics picture](doc/screen-statistics.png)

![Memory examine in service mode](doc/screen-service-mode.png)

These pictures are the output of the PC build (each pixel doubled).

- **LCD**: the two lines of the original, 40 characters of 8 x 16 pixels, drawn exactly as the operator
  panel program writes them. While it shows the statistics picture, the legends that are printed on the
  front of the original panel are drawn above and below it.
- **Lamps**: RUN (from the link), LOCK and SERVICE (from the panel program's output byte), LINK (a status
  byte arrived in the last half second).
- **Keys**, left to right as on the original. The upper word is the key's use in normal mode, the lower
  one its use in service mode; the one in force is bright.

| Key | Normal mode | Service mode | Lamp |
|---|---|---|---|
| 1 | STOP (not when locked) | STOP | red: the machine stands |
| 2 | START: master clear, then load | MCL, as long as it is held | green: runs (service mode: MCL is being sent) |
| 3 | - | LOAD | yellow while LOAD is being sent |
| 4 | - | OPCOM | yellow while OPCOM is being sent |
| 5 | LOCAL / REM. | the same | yellow: LOCAL |
| 6 | LISTEN ON / OFF | the same | green: LISTEN ON |

**Service mode** is "hold key 6, press key 1" on the original. A resistive touch screen takes one finger,
so here it is: **hold LISTEN for 1.5 seconds**. The same again leaves it. The original's second chord
(keys 1 and 3 together: STOP even when locked) cannot be made with one finger and is left out.

What the keys do is decided by the original program, not by this firmware; see
[`../P3/P3-COMPLETE.MD`](../P3/P3-COMPLETE.MD) section 8. Two settings are made for it in
`src/panel_core.c`:

- `PANEL_TELEFIX_PRESENT` = 1: the panel chip is told a Telefix board is there. Without that the
  original program does not let LOCAL/REM. and LISTEN change anything.
- The key switch (LOCK) does not exist on a CYD: `panel_core_set_lock(0)`.

Two things the original program does and this replica therefore does too: the first frame after power-on
is reported as "locked", and the keys react slowly until five frames have come in (0.1 s on a machine
that sends them every 20 ms).

## The link

115200 baud, 8 data bits, no parity, 1 stop bit, 3.3 V logic, on the CYD's connector P1 (GPIO 1 = TX,
GPIO 3 = RX; the same port as the USB socket). Defined in [`src/panel_link.h`](src/panel_link.h);
[`tools/panel_link.py`](tools/panel_link.py) is the same in Python.

Every byte has its top bit set and carries its kind in its top bits. There are no messages to get out of
step with: a receiver can start at any byte. Bytes below 0x80 are ignored; the ESP32 prints ASCII text on
this line when it starts.

**CPU side to panel**

| Byte | Meaning | When |
|---|---|---|
| `10LHIPrr` | status: L = LEV0, H = LHIT, I = IONI, P = PONI, rr = protect ring (port D bits 5-0 of the panel processor, sheet 40) | 400 times a second. It is also the panel processor's timer tick: the bars, the afterglow and the panel's clock count these bytes |
| `1100hhhh`, `1101llll` | one byte written to the panel processor (`COMM,LDPANC` in the microprogram): high half, low half | every such byte, in the order written, clock commands included |
| `11100000` | hello | any time; the panel answers with its output byte |
| `11100001` | restart: both panel programs start again | at power-on of the machine |
| `1111000R` | RUN lamp, R = 1 while the CPU runs | when it changes, and at least ten times a second |

**Panel to CPU side**

| Bytes | Meaning | When |
|---|---|---|
| `1100hhhh`, `1101llll`, `1110cccc` | the output byte of the operator panel chip; cccc = hhhh xor llll xor 1111 | each time the chip latches it: at every frame, and around every key |

The output byte: bit 0 STOP, bit 1 MCL, bit 2 LOAD, bit 3 OPCOM, bit 4 service mode, bit 5 LOCAL,
bit 6 LISTEN OFF, bit 7 locked. A key is a short pulse on its bit: the byte with the bit set, then
without. The receiver takes a byte only when all three link bytes arrive in order with the right
cccc, and holds it as the original panel's output latch does.

**What the CPU side has to do** (not written yet, neither for ODIN nor for the Nexys):

1. Send the status byte 400 times a second and the RUN lamp byte.
2. Copy every byte that goes into the panel processor's FIFO onto the link as two half-bytes.
3. Tell the panel the time. The clock stays on the CPU side (`PANCAL_68705_CLOCK.v`); the panel's own
   clock is only what its LCD shows. The panel takes the time from clock *write* commands (PFUNC 4 to 7,
   bytes `04 ss`, `05 ss`, `06 dd`, `07 dd`: seconds in the half-day low and high, half-days since
   1 January 1979 low and high). The CPU side sends that sequence itself at start, after a hello, and
   about once a minute. Clock *read* commands may be copied to the panel as they are; they change nothing
   there.
4. Take the output byte and act on it: STOP, MCL, LOAD and OPCOM as the panel lines of the A plug
   ([`../A-PLUG-PANEL-INTERFACE.md`](../A-PLUG-PANEL-INTERFACE.md) section 1.2).
5. Run without a panel: nothing on the link is needed by the CPU.

At most about 1000 bytes a second go to the panel (400 status bytes, a few commands of up to six bytes
every 20 ms as two link bytes each) and about 200 come back; the line carries 11 520.

A byte lost on the way to the panel can leave a command unfinished. The panel drops an unfinished command
after 0.2 s and takes the next one whole.

## Files

| File | What it is |
|---|---|
| `src/panel_link.h` | the link bytes |
| `src/panel_core.c`, `.h` | the two panel programs, the LCD model, and what stands between them and the link. Portable C |
| `src/panel_ui.c`, `.h` | the screen: what is drawn where, which key a finger is on. Portable C |
| `src/font8x16.h` | the 8 x 16 font, written by `tools/make_font.py` from the console font of this repository (`Verilog/Terminals/font/font8x16.hex`) |
| `src/firmware_u3.c`, `src/firmware_p3.c` | one line each: they compile `u3.c` and `p3.c` from their own folders |
| `src/main.cpp`, `platformio.ini` | the board: ILI9341 screen (TFT_eSPI), XPT2046 touch, serial port. Not built yet |
| `sim/sim_main.c` | the PC build `cyd_sim`: a picture in memory for a screen, text commands for the link and the finger |
| `test_cyd_sim.py` | the checks, below |
| `tools/panel_link.py` | the CPU side of the link in Python |
| `tools/link_demo.py` | plays the CPU side from a PC over the CYD's USB cable (needs pyserial). Not run against a board yet |

## Checks on the PC

`make test` builds `cyd_sim` and runs `test_cyd_sim.py`. `u3_panel_fixed` and `p3_panel` must be built
first (`make` in `../U3/u3_code` and in `../P3/p3_code`).

1. **Pictures.** Five command sequences (statistics, year and month, memory examine, register examine, a
   text moved through the four characters) go over the link into `cyd_sim` and, as text commands, through
   `u3_panel_fixed` into `p3_panel`. The LCD lines are equal.
2. **Keys.** A finger on each key: STOP, START (master clear then load), LOAD and OPCOM doing nothing
   outside service mode, LOCAL/REM., LISTEN, the long LISTEN into service mode, MCL, LOAD, OPCOM and STOP
   there, and out again. Checked on the output bytes the panel sends.
3. **Link.** Hello, the link going quiet, ASCII text on the line, a command cut short, restart.

`python test_cyd_sim.py --screens DIR` also writes the screen as BMP files.

## Building for the board

Not done yet. With PlatformIO installed: `pio run -t upload` in this folder. Things to expect on a first
build, since `main.cpp` has never met a compiler or a board:

- the touch calibration numbers (`TOUCH_X_LEFT` and so on in `main.cpp`) are typical values, not measured;
- some CYD boards need the other ILI9341 driver setting or inverted colours (`platformio.ini`);
- while the USB cable is plugged in, the PC's serial adapter and the CPU side share the RX line.
