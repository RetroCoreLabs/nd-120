"""Reference vectors for the Verilog model of the panel processor (PANCAL_68705_U3.v).

Every step is given to the ROM (MC68705U3_35C.BIN in the emulator u3_sim.py) AND to the C
version (u3_panel), and the two must agree - so a vector is what the ROM does, not what this
script thinks. The scenarios are the ones of test_u3_c.py (same generator), plus the pictures.

    python gen_u3_vectors.py                       write the default file
    python gen_u3_vectors.py --scenarios 60 --out FILE
    python gen_u3_vectors.py --fixed               the build with the two ROM faults switched off

--fixed drives u3_panel_fixed (U3_FIX_YEAR_2000, U3_FIX_DECEMBER) alone: the ROM has the faults,
so it cannot be the reference there. Dates then also come from after 1999. The frame words are
made from the C version's 24 frame bytes by frame_words(); in the normal run every one of them is
checked against the words the ROM really put on port C, so that conversion is proven there.

File format, one item per line (hexadecimal unless said otherwise):

    R <16 digits>        power-on reset with these 16 clock chip registers (register 0 first)
    S hh                 port D status lines (bits 6..0)
    T n                  n timer interrupts (n decimal)
    B n hh hh ...        n bytes (n decimal) written with TRR PANC, in FIFO order
    A hh                 expected: an answer byte latched for the CPU (WMM~)
    W r v                expected: a write to clock chip register r, value v
    F w0 w1 ... w63      expected: one frame, the 64 values of port C at the 64 rising edges of PC7
    .                    end of the expected events of the step above

The expected events of one step come in the order the ROM makes them.
"""

import argparse
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import test_u3_c as t  # noqa: E402
from u3_sim import clocked_words  # noqa: E402

SIM = HERE.parents[3] / "Verilog" / "CPU-BOARD-3202" / "circuit" / "sim"
DEFAULT_OUT = SIM / "PANCAL_68705_U3_vectors.txt"
DEFAULT_OUT_FIXED = SIM / "PANCAL_68705_U3_fixed_vectors.txt"
U3_PANEL_FIXED = HERE / f"u3_panel_fixed{t.SUFFIX}"


def frame_words(frame_hex):
    """The 64 port C words of a frame, from its 24 bytes (channel 1, 2, 3; 8 bytes each).

    Word n < 32 = 0x80 | RAM byte n, whose bits 6, 5, 4 are channel 1, 2, 3 bit n and bits 2, 1, 0
    channel 1, 2, 3 bit n + 32; word n >= 32 = 0x80 | (channel 1, 2, 3 bit n) << 4..6.
    Channel bit n = byte 7 - n // 8 of the channel, bit n % 8 (the inverse of test_u3_c.channel).
    """
    frame = bytes.fromhex(frame_hex)

    def bit(channel, n):
        return (frame[8 * channel + 7 - n // 8] >> (n % 8)) & 1

    words = []
    for n in range(64):
        high = (bit(0, n) << 6) | (bit(1, n) << 5) | (bit(2, n) << 4)
        low = (bit(0, n + 32) << 2) | (bit(1, n + 32) << 1) | bit(2, n + 32) if n < 32 else 0
        words.append(0x80 | high | low)
    return words


class RomWords(t.RomPanel):
    """RomPanel that also keeps the 64 port C words of each frame."""

    def _run_to_idle(self):
        chip = self.chip
        frame_start = None
        steps = 0
        words_list = []
        while not (chip.pc == t.ADDRESS_IDLE and not chip.fifo):
            if chip.pc == t.ADDRESS_FRAME_START:
                frame_start = len(chip.portc_writes)
            elif chip.pc == t.ADDRESS_FRAME_END:
                before = chip.portc_writes[frame_start - 1][1]
                words = clocked_words([(0, before)] + chip.portc_writes[frame_start:])
                if len(words) != 64:
                    raise SystemExit(f"the ROM clocked {len(words)} words in one frame")
                chip.events.append(("frame", bytes(t.channel(words, 6) + t.channel(words, 5)
                                                   + t.channel(words, 4)).hex()))
                words_list.append(words)
                chip.portc_writes.clear()
                chip.portc_writes.append((0, chip.mem[0x02]))
            chip.step()
            steps += 1
            if steps > 5_000_000:
                raise SystemExit("the ROM did not come back to its main loop")
        events, chip.events = chip.events, []
        # attach the words to the frame events, in order
        out, index = [], 0
        for event in events:
            if event[0] == "frame":
                out.append(("frame", event[1], words_list[index]))
                index += 1
            else:
                out.append(event)
        return out


class Writer:
    def __init__(self, c_panel, fixed=False):
        self.c = c_panel
        self.fixed = fixed
        self.rom = None if fixed else RomWords()
        self.lines = []
        self.frames = 0

    def step(self, method, *arguments):
        from_c = getattr(self.c, method)(*arguments)
        if self.fixed:
            from_rom = [(e[0], e[1], frame_words(e[1])) if e[0] == "frame" else e for e in from_c]
        else:
            from_rom = getattr(self.rom, method)(*arguments)
            rom_plain = [event[:2] if event[0] == "frame" else event for event in from_rom]
            if from_c != rom_plain:
                raise SystemExit(f"C and ROM differ at {method} {arguments}:\n  C   {from_c}\n  ROM {rom_plain}")
            if self.c.ram() != self.rom.ram():
                raise SystemExit(f"C and ROM variables differ after {method} {arguments}")
            for event in from_rom:
                if event[0] == "frame" and frame_words(event[1]) != event[2]:
                    raise SystemExit(f"frame_words() is not what the ROM put on port C: {event[1]}")
        if method == "reset":
            self.lines.append("R " + "".join(f"{v:X}" for v in arguments[0]))
        elif method == "status":
            self.lines.append(f"S {arguments[0] & 0x7F:02x}")
        elif method == "tick":
            self.lines.append(f"T {arguments[0]}")
        else:
            self.lines.append(f"B {len(arguments[0])} " + " ".join(f"{v:02x}" for v in arguments[0]))
        if method in ("reset", "send"):
            for event in from_rom:
                if event[0] == "answer":
                    self.lines.append(f"A {event[1]:02x}")
                elif event[0] == "rtcwrite":
                    self.lines.append(f"W {event[1]:x} {event[2]:x}")
                else:
                    self.lines.append("F " + " ".join(f"{w:02x}" for w in event[2]))
                    self.frames += 1
            self.lines.append(".")


def random_rtc_fixed(rng):
    """For the fixed build: any year 00-99 on the chip (00-78 are 2000-2078 there)."""
    if rng.random() < 0.5:
        return t.random_rtc(rng)
    year = rng.randrange(100)
    month, day = rng.choice([(11, 30), (12, 31), (2, 28), (2, 29), (1, 31), (rng.randrange(1, 13), rng.randrange(1, 29))])
    hour, minute, second = rng.choice([(23, 59, 58), (23, 59, 59), (rng.randrange(24), rng.randrange(60), rng.randrange(60))])
    return t.rtc_for(year, month, day, hour, minute, second, rng.choice([year % 4, rng.randrange(4)]))


def scenario(writer, number, seed, actions):
    """The scenario of test_u3_c.py, written out."""
    rng = random.Random(seed * 100003 + number)
    writer.step("reset", random_rtc_fixed(rng) if writer.fixed else t.random_rtc(rng))
    writer.step("status", rng.randrange(128))
    for _ in range(actions):
        choice = rng.random()
        if choice < 0.20:
            writer.step("status", rng.randrange(128))
        elif choice < 0.50:
            writer.step("tick", rng.choice([1, 1, 2, 5, 16, 17, 40, 128, 130, 200, 400, 800, 801]))
        else:
            values = []
            for _ in range(rng.choice([1, 1, 1, 2, 3])):
                values += t.random_command(rng)
            if not writer.fixed and t.year_78(writer.c):       # the ROM never ends a clock read with year 78
                values = [0x0A, rng.randrange(256), rng.randrange(256)]
            if rng.random() < 0.03 and len(values) > 1:
                values = values[:-1]                           # a command cut short: the firmware reads FF
            writer.step("send", values)


def pictures(writer):
    for _title, values in t.PICTURES:
        writer.step("reset", t.rtc_for(*t.PICTURE_DATE))
        writer.step("status", t.PICTURE_STATUS)
        for step in (t.STATISTICS, 400, t.STATISTICS, values):
            if isinstance(step, int):
                writer.step("tick", step)
            elif step:
                writer.step("send", step)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--scenarios", type=int, default=30)
    parser.add_argument("--actions", type=int, default=40)
    parser.add_argument("--seed", type=int, default=11)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--fixed", action="store_true")
    arguments = parser.parse_args()
    out = arguments.out or (DEFAULT_OUT_FIXED if arguments.fixed else DEFAULT_OUT)

    c_panel = t.CPanel(U3_PANEL_FIXED) if arguments.fixed else t.CPanel()
    writer = Writer(c_panel, arguments.fixed)
    for number in range(arguments.scenarios):
        scenario(writer, number, arguments.seed, arguments.actions)
    pictures(writer)
    c_panel.close()
    flag = " --fixed" if arguments.fixed else ""
    source = ("# Made by u3_panel_fixed (the C version with U3_FIX_YEAR_2000 and U3_FIX_DECEMBER). Do not edit by hand."
              if arguments.fixed else
              "# Made from the ROM in the emulator; the C version agreed on every step. Do not edit by hand.")
    header = [f"# PANCAL_68705_U3 reference vectors: gen_u3_vectors.py{flag} --scenarios {arguments.scenarios} "
              f"--actions {arguments.actions} --seed {arguments.seed}", source]
    out.write_text("\n".join(header + writer.lines) + "\n", encoding="ascii", newline="\n")
    what = "fixed C build" if arguments.fixed else "ROM and C equal"
    print(f"{len(writer.lines)} lines, {writer.frames} frames, {what}: {out}")


if __name__ == "__main__":
    main()
