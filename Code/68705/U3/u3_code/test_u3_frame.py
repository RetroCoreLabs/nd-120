"""The CPU-board panel ROM (MC68705U3) feeding the operator-panel ROM (MC68705P3).

    python test_u3_frame.py

Both ROMs run unmodified in the MC6805 emulator. A PANC command goes into the
U3's FIFO; the U3 runs its display pipeline and clocks Port C out (0x04A7). The
words seen at each rising edge of PC7 (DISP5 -> DP~5) are turned into a P3 frame
and given to the P3, whose LCD is then read.

What these checks establish (all measured by running the ROMs):
  * one display update = exactly 64 rising edges of PC7;
  * PC6 (DISP4 -> DP~4) carries P3 channel 1 bit for bit: the first word is
    bit 0 of byte index 7, as the P3 receives it (P3-COMPLETE.MD section 9);
  * PC5 (DISP3 -> DP~3) is P3 channel 2 and PC4 (DISP2 -> DP~2) is channel 3:
    with that order the statistics command gives the P3's date/time line and
    active-level bars, with the other order it gives nonsense;
  * PC3 (DISP1 -> DP~1) stays 0.
"""

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "P3" / "p3_code"))

import p3_sim  # noqa: E402
from u3_sim import U3, clocked_words, load_rom  # noqa: E402

U3_ROM = load_rom()
checks = 0


def check(condition, message):
    global checks
    checks += 1
    if not condition:
        raise SystemExit("FAILED: " + message)


def capture(*commands):
    """Boot the U3, send the commands, return the PC7-clocked words of the last update."""
    u3 = U3(U3_ROM)
    starts, ends = [], []

    def run(count):
        for _ in range(count):
            if u3.pc == 0x04A7:
                starts.append(len(u3.portc_writes))
            if u3.pc == 0x04D7:
                ends.append(len(u3.portc_writes))
            u3.step()

    run(300_000)
    for command in commands:
        u3.send(*command)
        run(300_000)
    check(not u3.fifo, "U3 took every FIFO byte")
    check(all(address >= 0x80 and address <= 0x8F for _, address, _ in u3.rom_writes), "only the reset clear touches ROM")
    before = u3.portc_writes[starts[-1] - 1][1]
    return clocked_words([(0, before)] + u3.portc_writes[starts[-1]:ends[-1]])


def channel(words, bit):
    """The 8 bytes of one Port C line, in the P3's RAM order (first word = index 7, bit 0)."""
    bits = [(word >> bit) & 1 for word in words]
    return [sum(bits[8 * (7 - index) + b] << b for b in range(8)) for index in range(8)]


def p3_lcd(channel1, channel2, channel3):
    panel = p3_sim.Panel(p3_sim.load_rom())
    panel.run_until(lambda: panel.pc == 0x0117)
    panel.int_pin = True
    panel.run_until(lambda: panel.pc == 0x011B)
    panel.int_pin = False
    panel.run_to_poll()
    panel.send_frame(channel1, channel2, channel3)
    return panel.lcd.lines()


# Text "ABCD" with command 6 (bytes: pos1, pos0, pos3, pos2).
words = capture((0x0E, ord("B"), ord("A"), ord("D"), ord("C")))
check(len(words) == 64, "64 PC7 clocks per update")
check(channel(words, 3) == [0] * 8, "PC3 stays 0")
table = []
for character in "ABCD":
    code = ord(character)
    table += [U3_ROM[0x0D22 + 2 * code + 1], U3_ROM[0x0D22 + 2 * code]]
check(channel(words, 6) == table, "PC6 = P3 channel 1, the character table bytes of ABCD")
check(p3_lcd(channel(words, 6), channel(words, 5), channel(words, 4))[0].endswith("ABCD"), "P3 shows ABCD")

# Command 1: four bytes, two 16-bit words shown as octal digits.
words = capture((0x09, 0x12, 0x34, 0x56, 0x70))
check(len(words) == 64, "64 PC7 clocks (command 1)")
lines = p3_lcd(channel(words, 6), channel(words, 5), channel(words, 4))
check("70126" in lines[0] and "32022" in lines[1], "P3 shows the octal words 070126 ($15,$16) and 032022 ($17,$18)")

# Command 2: the statistics picture. Channel 3 must be the active-level pairs (0x5X).
words = capture((0x0A, 0x00, 0x00))
check(len(words) == 64, "64 PC7 clocks (command 2)")
check(all(byte & 0xF0 == 0x50 for byte in channel(words, 4)), "PC4 carries the active-level bytes 0x5X (channel 3)")
lines = p3_lcd(channel(words, 6), channel(words, 5), channel(words, 4))
check(lines[1].startswith("DAY:00  TIME:00:00:01"), "P3 shows the date/time line from PC5 (channel 2)")

print(f"{checks} checks passed")
