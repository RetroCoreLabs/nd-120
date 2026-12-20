"""Checks for the operator-panel ROM, run in the emulator of p3_sim.py.

    python test_p3_sim.py            run the checks
    python test_p3_sim.py --show     also print the LCD pictures

Frames are built from the character table of the ND-120 panel processor ROM
(../../MC68705U3_35C.BIN, two bytes per character code at 0x0D22), so every
check also shows that the two ROMs agree on the segment patterns.
"""

import sys
from pathlib import Path

import p3_sim

HERE = Path(__file__).resolve().parent
ROM = (HERE.parent / p3_sim.ROM_NAME).read_bytes()
U3_ROM = (HERE.parent.parent / "MC68705U3_35C.BIN").read_bytes()
SHOW = "--show" in sys.argv

SEVEN_SEG = {"0": 0x77, "1": 0x11, "2": 0x6B, "3": 0x3B, "4": 0x1D, "5": 0x3E, "6": 0x7E, "7": 0x13, "8": 0x7F, "9": 0x3F, " ": 0x00}
BINARY = {(0, 0): 0x50, (0, 1): 0x51, (1, 0): 0x54, (1, 1): 0x55}
checks = 0


def check(condition, message):
    global checks
    checks += 1
    if not condition:
        raise SystemExit("FAILED: " + message)


def channel1(codes):
    """Four characters as the panel processor ROM encodes them: (low, high) per character."""
    data = []
    for code in codes:
        code = code if isinstance(code, int) else ord(code)
        data += [U3_ROM[0x0D22 + 2 * code + 1], U3_ROM[0x0D22 + 2 * code]]
    return data


def digits(text_value, points=()):
    data = [SEVEN_SEG[character] for character in text_value]
    for index in points:
        data[index] |= 0x80
    return data


def binary_word(value):
    return [BINARY[((value >> (15 - 2 * index)) & 1, (value >> (14 - 2 * index)) & 1)] for index in range(8)]


def levels(active):
    return [0x50 | (0x04 if 15 - 2 * pair in active else 0) | (0x01 if 14 - 2 * pair in active else 0) for pair in range(8)]


def fresh_panel(lock=False):
    panel = p3_sim.Panel(ROM)
    panel.lock = lock
    panel.run_until(lambda: panel.pc == 0x0117)      # RESET waits for INT high, then low
    panel.int_pin = True
    panel.run_until(lambda: panel.pc == 0x011B)
    panel.int_pin = False
    panel.run_to_poll()
    return panel


def show(panel, title):
    if SHOW:
        line1, line2 = panel.lcd.lines()
        print(f"\n{title}\n  |{line1}|\n  |{line2}|")


def hold(panel, steps):
    for keys, count in steps:
        panel.keys = keys
        for _ in range(count):
            panel.step()
    panel.keys = 0
    panel.run_to_poll()


STATISTICS = (channel1([0x23, 0x28, 0x14, 0x3D]), digits("21121815", points=(3, 7)), levels({15, 10, 1, 0}))

# ---- reset ---------------------------------------------------------------
panel = fresh_panel()
check(panel.lcd.commands[:4] == [0x38, 0x0C, 0x06, 0x01], "LCD initialisation 38 0C 06 01")
check(panel.host_bytes[0] == 0x60, "status 0x60 latched at reset")

# ---- statistics picture ----------------------------------------------------
panel.send_frame(*STATISTICS)
show(panel, "statistics: utilisation 2/8, cache hit 7/8, ring 2, interrupt ON, paging ON, levels 15 10 1 0")
check(panel.lcd.lines() == [
    "##______    #######_    __2_   ON   ON  ",
    "DAY:21  TIME:12:18:15   |....|........||",
], "statistics picture, DAY/TIME form")
panel.send_frame(channel1([0x29, 0x21, 0x10, 0x3A]), digits("21121815", points=(3,)), levels(set()))
show(panel, "statistics: utilisation 8/8, cache hit 0/8, no ring, both OFF, UTC")
check(panel.lcd.lines() == [
    "########    ________    ____   OFF  OFF ",
    "DAY:21   UTC:12:18:15   ................",
], "statistics picture, UTC")
year_frame = (channel1([0x25, 0x25, 0x11, 0x3C]), digits("19880319"), levels({3}))
panel.send_frame(*year_frame)
panel.send_frame(*year_frame)               # the layout flags changed: the second frame is drawn on a cleared LCD
show(panel, "statistics: YEAR/MONTH form")
check(panel.lcd.lines()[1] == "YEAR:1988  MONTH:19     ............|...", "YEAR/MONTH form")

# ---- examine picture ---------------------------------------------------------
panel = fresh_panel()
panel.send_frame(*STATISTICS)
examine = (channel1("PEXM"), digits("00012345"), binary_word(0o123456))
panel.send_frame(*examine)
show(panel, "label PEXM after a statistics frame")
check(panel.lcd.lines() == [
    "ADDRESS:00012345                        ",
    "PEXM   :1.010.011.100.101.110           ",
], "examine picture with ADDRESS:")
panel = fresh_panel()
panel.send_frame(*STATISTICS)
panel.send_frame(channel1(" A  "), binary_word(0o000017), digits("  177777"))
show(panel, "label ' A  ' (starts with a space)")
check(panel.lcd.lines()[0].startswith("P COUNT:0.000.000.000.001.111"), "P COUNT: heading and binary digits in octal groups")
check(panel.lcd.lines()[1].startswith(" A     :  177777"), "label, colon at column 7, channel 3 digits")

# ---- text layout ---------------------------------------------------------------
panel = fresh_panel()
panel.send_frame(*STATISTICS)
blank = digits("        ")
panel.send_frame(channel1("    "), blank, blank)
message = "    ND-120 PANEL TEST    "
for start in range(1, len(message) - 3):
    panel.send_frame(channel1(message[start:start + 4]), blank, blank)
show(panel, "a text scrolled through the four characters")
check("ND-120 PANEL TEST" in panel.lcd.lines()[0], "scrolled text collected on line 1")
panel.send_frame(channel1("    "), digits("21121815", points=(3, 5, 7)), levels({4}))
panel.send_frame(channel1("    "), digits("21121815", points=(3, 5, 7)), levels({4}))
show(panel, "blank label, decimal point of channel 2 digit 5 set")
check(panel.lcd.lines()[1] == "DAY:21  TIME:12:18:15   ...........|....", "date/time line in the text layout")

# ---- keys ---------------------------------------------------------------------
def keys_case(steps, lock=False, pa6=False, pa7=False, timer_pulses=False, service=False):
    panel = fresh_panel(lock=lock)
    panel.timer_pulses = timer_pulses
    panel.send_frame(*STATISTICS)
    panel.pa6 = pa6
    panel.pa7 = pa7
    for _ in range(8):
        panel.send_frame(*STATISTICS)
    if service:
        hold(panel, [(0x20, 3000), (0x21, 3000)])
    panel.host_bytes.clear()
    hold(panel, steps)
    return panel.mem[0x14], panel.host_bytes


SHORT, LONG = 3000, 60000
check(keys_case([(0x01, SHORT)]) == (0x60, [0x61, 0x60, 0x60]), "key 1 STOP: code 1, code off, status")
check(keys_case([(0x01, SHORT)], lock=True) == (0xE0, [0xE0]), "key 1 STOP ignored when locked")
check(keys_case([(0x05, SHORT)], lock=True) == (0xE0, [0x61, 0x60, 0xE0]), "keys 1+3: STOP even when locked")
check(keys_case([(0x02, SHORT)]) == (0x60, [0x62, 0x60, 0x64, 0x60, 0x60]), "key 2 START: MCL then LOAD")
check(keys_case([(0x02, SHORT)], pa7=True) == (0x60, [0x60]), "START ignored while PA7 is high")
check(keys_case([(0x04, SHORT)]) == (0x60, []), "key 3 alone does nothing in normal mode")
check(keys_case([(0x08, SHORT)]) == (0x60, []), "key 4 does nothing in normal mode")
check(keys_case([(0x21, SHORT)]) == (0x60, []), "keys 6+1 pressed at the same instant are not a key")
check(keys_case([(0x20, SHORT), (0x21, SHORT)]) == (0x70, [0x70]), "key 6 held, key 1 added: service mode on")
check(keys_case([(0x20, SHORT), (0x21, SHORT)], service=True) == (0x60, [0x60]), "the same again: service mode off")
check(keys_case([(0x01, SHORT)], lock=True, service=True) == (0xF0, [0x71, 0x70, 0xF0]), "service mode STOP has no lock check")
check(keys_case([(0x02, SHORT)], service=True) == (0x70, [0x72, 0x70, 0x70]), "service mode key 2: MCL while held")
check(keys_case([(0x04, SHORT)], service=True) == (0x70, [0x74, 0x70, 0x70]), "service mode key 3: LOAD")
check(keys_case([(0x08, SHORT)], service=True) == (0x70, [0x78, 0x70, 0x70]), "service mode key 4: OPCOM")

# ---- Telefix --------------------------------------------------------------------
check(keys_case([], pa6=True)[0] == 0x60, "Telefix starts, no TIMER pulses: LOCAL, LISTEN OFF")
check(keys_case([], pa6=True, timer_pulses=True)[0] == 0x40, "Telefix starts, TIMER pulses: REMOTE, LISTEN OFF")
check(keys_case([(0x10, LONG)])[0] == 0x60, "key 5 ignored without Telefix")
check(keys_case([(0x10, LONG)], pa6=True)[0] == 0x40, "key 5 toggles LOCAL/REMOTE")
check(keys_case([(0x20, LONG)])[0] == 0x60, "key 6 ignored without Telefix")
check(keys_case([(0x20, LONG)], pa6=True)[0] == 0x20, "key 6 toggles LISTEN")

# ---- idle timer --------------------------------------------------------------------
panel = fresh_panel()
panel.send_frame(*STATISTICS)
hold(panel, [(0x20, 3000), (0x21, 3000)])
check(panel.mem[0x14] == 0x70 and panel.mem[0x11] == 0x50, "a key loads the idle timer with 0x50")
panel.mem[0x11] = 2                          # shorten the wait; the real count is 0x50
expected = panel.mem[0x10] + 256
frames = 0
while panel.mem[0x14] & 0x10:
    panel.send_frame(*STATISTICS)
    frames += 1
check(frames == expected, "service mode ends when the idle timer runs out, one count per frame")
clears = []
for number in range(3200):
    before = panel.lcd.commands.count(0x01)
    panel.send_frame(*STATISTICS)
    if panel.lcd.commands.count(0x01) != before:
        clears.append(number)
check(clears[1] - clears[0] == 1536, "statistics picture: LCD cleared every 6 x 256 frames")

print(f"{checks} checks passed")
