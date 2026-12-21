"""Check the two fixes of u3.c: U3_FIX_YEAR_2000 and U3_FIX_DECEMBER (program u3_panel_fixed).

    python test_u3_fixed.py

Part 1: the fixed build must still be the ROM wherever the fixes do not apply. The scenarios of
test_u3_c.py are run with dates before 2000 and without a November that ends, against the ROM in
the emulator: every frame, answer byte, clock chip write and variable must be equal.

Part 2: where the ROM is wrong, the fixed build is compared with Python's calendar:
  * the CPU sets the clock (four clock bytes) -> year, month, day, time, and the year digits
    written to the clock chip;
  * the clock chip holds a date -> the four clock bytes the CPU reads back;
  * the software clock across the end of November, the end of 1999, 29 February 2000 and the end
    of 2026;
  * the year picture on the operator panel (through ../../P3/p3_code/p3_panel, if built).

Not changed by these switches, and so still as in the ROM: the units digit of the seconds written
to the clock chip (0x0AA8). The checks here use second 0 where the chip is written and read back.
"""

import datetime
import subprocess
import sys
from pathlib import Path

import test_u3_c as base

HERE = Path(__file__).resolve().parent
SUFFIX = ".exe" if sys.platform.startswith("win") else ""
FIXED = HERE / f"u3_panel_fixed{SUFFIX}"
EPOCH = datetime.datetime(1979, 1, 1)
LAST = EPOCH + datetime.timedelta(days=32767, hours=12)     # 65535 half-days: the end of the clock format

checks = 0


def check(condition, message):
    global checks
    checks += 1
    if not condition:
        raise SystemExit("FAILED: " + message)


def clock_bytes(moment):
    """The ND-100 clock format: half-days since 1 January 1979 (16 bits), seconds in the half-day (16 bits)."""
    days = (moment.date() - EPOCH.date()).days
    half_days = 2 * days + (1 if moment.hour >= 12 else 0)
    seconds = (moment.hour % 12) * 3600 + moment.minute * 60 + moment.second
    return [half_days >> 8, half_days & 0xFF, seconds >> 8, seconds & 0xFF]


def chip_for(moment):
    return base.rtc_for(moment.year % 100, moment.month, moment.day, moment.hour, moment.minute, moment.second,
                        moment.year % 4)


def date_of(panel):
    ram = panel.ram()
    return tuple(int(ram[name], 16) for name in ("year", "month", "day", "hour", "minute", "second"))


def expected(moment):
    return (moment.year - 1900, moment.month, moment.day, moment.hour, moment.minute, moment.second)


def lcd_lines(frames):
    commands = ["reset"] + [f"frame {frame}" for frame in frames + frames[-1:] * 2] + ["lcd", "quit"]
    answer = subprocess.run([str(base.P3_PANEL)], input="\n".join(commands) + "\n", capture_output=True, text=True).stdout
    return [line[6:46] for line in answer.splitlines() if line.startswith("lcd")]


def same_as_rom(panel, scenarios=20, actions=40):
    frames = 0
    for number in range(scenarios):
        frames += base.scenario(number, 1, panel, actions, before_2000=True)
    print(f"part 1: {scenarios} scenarios, {scenarios * actions} steps, {frames} frames: the fixed build equals the ROM "
          "for dates before 2000 outside the end of November")


MOMENTS = [
    datetime.datetime(1979, 1, 1, 0, 0, 0),
    datetime.datetime(1987, 10, 21, 12, 18, 0),
    datetime.datetime(1987, 12, 1, 0, 0, 0),
    datetime.datetime(1999, 12, 31, 23, 59, 0),
    datetime.datetime(2000, 1, 1, 0, 0, 0),
    datetime.datetime(2000, 2, 29, 13, 5, 0),
    datetime.datetime(2001, 3, 1, 8, 0, 0),
    datetime.datetime(2026, 12, 20, 18, 30, 0),
    datetime.datetime(2026, 12, 21, 4, 9, 0),
    datetime.datetime(2048, 2, 29, 23, 59, 0),
    datetime.datetime(2068, 9, 17, 11, 59, 0),
]


def set_and_read(panel):
    for moment in MOMENTS:
        # the CPU sets the clock: byte 3 first, byte 0 last
        values = clock_bytes(moment)
        panel.reset(base.rtc_for(87, 1, 1, 0, 0, 0, 3))
        sequence = []
        for index in range(4):
            sequence += [0x04 | index, values[3 - index]]
        panel.send(sequence)
        check(date_of(panel) == expected(moment), f"set {moment}: variables are {date_of(panel)}")
        chip = panel.rtc()
        check((int(chip[13], 16), int(chip[12], 16)) == divmod(moment.year % 100, 10),
              f"set {moment}: year digits on the chip are {chip[13]}{chip[12]}")
        check((int(chip[11], 16), int(chip[10], 16)) == divmod(moment.month, 10), f"set {moment}: month on the chip")

        # the CPU reads the clock from the chip: byte 3 first
        panel.reset(chip_for(moment))
        sequence = []
        for index in range(4):
            sequence += [0x24 | index, 0x00]
        answers = [event[1] for event in panel.send(sequence) if event[0] == "answer"]
        check(answers == values[::-1], f"read {moment}: clock bytes {answers[::-1]}, expected {values}")
        check(date_of(panel) == expected(moment), f"read {moment}: variables are {date_of(panel)}")
    print(f"part 2: {len(MOMENTS)} dates from {MOMENTS[0].date()} to {MOMENTS[-1].date()} set and read back correctly "
          f"(the clock format ends {LAST:%d %B %Y})")


ROLLOVERS = [
    datetime.datetime(1987, 11, 30, 23, 59, 59),
    datetime.datetime(1999, 12, 31, 23, 59, 59),
    datetime.datetime(2000, 2, 28, 23, 59, 59),
    datetime.datetime(2000, 2, 29, 23, 59, 59),
    datetime.datetime(2026, 11, 30, 23, 59, 59),
    datetime.datetime(2026, 12, 31, 23, 59, 59),
    datetime.datetime(2027, 2, 28, 23, 59, 59),
]


def rollovers(panel):
    for moment in ROLLOVERS:
        panel.reset(chip_for(moment))
        panel.tick(400)                                         # one second
        after = moment + datetime.timedelta(seconds=1)
        check(date_of(panel) == expected(after), f"{moment} plus one second: variables are {date_of(panel)}")
        print(f"        {moment}  ->  {after}")
    print(f"part 2: {len(ROLLOVERS)} ends of month and year are right in the software clock")


def year_picture(panel):
    moment = datetime.datetime(2026, 12, 20, 18, 30, 15)
    frames = []
    panel.reset(chip_for(moment))
    panel.status(0x1E)
    for values in ([0x0A, 0x02, 0x80], [0x0F, 0x00, 0x10, 0x0A, 0x02, 0x80]):
        frames += [event[1] for event in panel.send(values) if event[0] == "frame"]
        panel.tick(200)                                         # half a second: the bars are counted
    digits = frames[-1][16:32]
    check(digits == "6b776b7e0080116b", f"year picture: channel 2 is {digits}")        # 2 0 2 6 . . 1 2
    if base.P3_PANEL.exists():
        lines = lcd_lines(frames)
        check(lines[1].startswith("YEAR:2026  MONTH:12"), f"year picture on the LCD: {lines[1]}")
        print(f"part 2: the year picture for {moment.date()}:\n        |{lines[0]}|\n        |{lines[1]}|")
    else:
        print("part 2: the year picture has the digits 2026 and 12 (p3_panel not built: LCD not shown)")


def main():
    panel = base.CPanel(FIXED)
    same_as_rom(panel)
    set_and_read(panel)
    rollovers(panel)
    year_picture(panel)
    panel.close()
    print(f"{checks} checks passed")


if __name__ == "__main__":
    main()
