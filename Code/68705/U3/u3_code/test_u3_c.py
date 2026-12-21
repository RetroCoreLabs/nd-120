"""Compare the C version of the panel processor firmware (u3.c) with the ROM.

The same clock chip contents, status lines, timer ticks and panel commands go
to u3_panel (u3.c + u3_host.c, compiled) and to the ROM MC68705U3_35C.BIN in
the emulator (u3_sim.py). After every step these must be equal:

  * every frame sent to the operator panel (24 bytes),
  * every answer byte to the CPU and every write to the clock chip, in order,
  * the firmware's variables.

    python test_u3_c.py                  40 random scenarios, then the pictures
    python test_u3_c.py --scenarios 300  more
    python test_u3_c.py --seed 7         another series

Build first (make). At the end the pictures of the display commands are shown
as the operator panel draws them: u3_panel's frames go through
../../P3/p3_code/p3_panel (the operator panel firmware as C) if that is built.

How the ROM is driven: the emulator's own timer is switched off and a timer
interrupt is raised only while the ROM waits in its main loop, so that a tick
never lands in the middle of a command. The C code has the same order by
construction (u3_timer_tick and u3_poll are separate calls). On the real chip
a tick can interrupt a command; that interleaving is not compared here.

The class CPanel below is also the example of how to drive u3_panel from a
script.
"""

import argparse
import random
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from u3_sim import U3, clocked_words, load_rom  # noqa: E402

U3_ROM = load_rom()
SUFFIX = ".exe" if sys.platform.startswith("win") else ""
U3_PANEL = HERE / f"u3_panel{SUFFIX}"
P3_PANEL = HERE.parent.parent / "P3" / "p3_code" / f"p3_panel{SUFFIX}"

RAM_FIELDS = [                      # name, address, length
    ("character", 0x10, 4), ("data", 0x14, 5), ("status", 0x19, 1), ("config", 0x1A, 1), ("mode", 0x1B, 1),
    ("command", 0x1C, 1), ("format", 0x1D, 1), ("shift", 0x1E, 1), ("year", 0x20, 1), ("month", 0x21, 1),
    ("day", 0x22, 1), ("hour", 0x23, 1), ("minute", 0x24, 1), ("second", 0x25, 1), ("leap", 0x26, 1),
    ("clock_bytes", 0x47, 4), ("history_ticks", 0x5B, 1), ("half_second_ticks", 0x5C, 1), ("half_seconds", 0x5D, 1),
    ("history", 0x5E, 18), ("port_d_sample", 0x70, 1), ("bar_ticks", 0x71, 1), ("hit_count", 0x72, 1),
    ("busy_count", 0x73, 1), ("port_b", 0x01, 1), ("port_c", 0x02, 1),
]

DATA_BYTES = {0: 5, 1: 4, 2: 2, 3: 3, 4: 1, 5: 1, 6: 4, 7: 2}     # display commands 0x08-0x0F

ADDRESS_IDLE = 0x0158               # main loop: is there a byte in the FIFO?
ADDRESS_FRAME_START = 0x04A7
ADDRESS_FRAME_END = 0x04D7
ADDRESS_TIMER_RTI = 0x08F8


class CPanel:
    """u3_panel as a child process."""

    def __init__(self, program=U3_PANEL):
        if not program.exists():
            raise SystemExit(f"{program.name} is not built - run make in {HERE.name}")
        self.process = subprocess.Popen([str(program)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def command(self, line):
        self.process.stdin.write(line + "\n")
        self.process.stdin.flush()
        answer = []
        while True:
            reply = self.process.stdout.readline()
            if not reply:
                raise SystemExit(f"u3_panel ended during: {line}")
            reply = reply.rstrip("\n")
            if reply == "ok":
                return answer
            if reply.startswith("error"):
                raise SystemExit(f"u3_panel: {reply} (command: {line})")
            answer.append(reply)

    def reset(self, rtc):
        self.command("rtc " + "".join(f"{value:X}" for value in rtc))
        return self._events(self.command("reset"))

    def status(self, value):
        self.command(f"status {value:02x}")
        return []

    def tick(self, count):
        self.command(f"tick {count}")
        return []

    def send(self, values):
        return self._events(self.command("send " + bytes(values).hex()))

    def ram(self):
        return dict(item.split("=") for item in self.command("ram")[0].split()[1:])

    def rtc(self):
        return self.command("rtc")[0].split()[1]

    @staticmethod
    def _events(lines):
        events = []
        for line in lines:
            words = line.split()
            if words[0] == "frame":
                events.append(("frame", words[1]))
            elif words[0] == "answer":
                events.append(("answer", int(words[1], 16)))
            elif words[0] == "rtcwrite":
                events.append(("rtcwrite", int(words[1], 16), int(words[2], 16)))
        return events

    def close(self):
        self.process.stdin.write("quit\n")
        self.process.stdin.close()
        self.process.wait(timeout=10)


class RomChip(U3):
    """The emulator of u3_sim.py, with the answer bytes and clock chip writes recorded."""

    def __init__(self):
        super().__init__(U3_ROM, timer_instructions=10 ** 15)    # no timer of its own
        self.events = []

    def write(self, address, value):
        if address & self.ADDRESS_MASK == 0x01:
            falling = self.mem[0x01] & ~value
            if falling & 0x01:                                   # WMM~: answer byte to the CPU
                self.events.append(("answer", self.mem[0x00]))
            if falling & 0x02:                                   # write strobe of the clock chip
                register, nibble = self.mem[0x00] >> 4, self.mem[0x00] & 0x0F
                self.rtc[register] = nibble
                self.events.append(("rtcwrite", register, nibble))
        super().write(address, value)


class RomPanel:
    """The ROM, with the same methods as CPanel."""

    def __init__(self):
        self.chip = None
        self.port_d = 0

    def _run_to_idle(self):
        chip = self.chip
        frame_start = None
        steps = 0
        while not (chip.pc == ADDRESS_IDLE and not chip.fifo):
            if chip.pc == ADDRESS_FRAME_START:
                frame_start = len(chip.portc_writes)
            elif chip.pc == ADDRESS_FRAME_END:
                before = chip.portc_writes[frame_start - 1][1]
                words = clocked_words([(0, before)] + chip.portc_writes[frame_start:])
                if len(words) != 64:
                    raise SystemExit(f"the ROM clocked {len(words)} words in one frame")
                chip.events.append(("frame", bytes(channel(words, 6) + channel(words, 5) + channel(words, 4)).hex()))
                chip.portc_writes.clear()
                chip.portc_writes.append((0, chip.mem[0x02]))
            chip.step()
            steps += 1
            if steps > 5_000_000:
                raise SystemExit("the ROM did not come back to its main loop")
        events, chip.events = chip.events, []
        return events

    def reset(self, rtc):
        self.chip = RomChip()
        self.chip.rtc = list(rtc)
        self.chip.port_d = self.port_d
        self.chip.portc_writes.append((0, 0))
        return self._run_to_idle()

    def status(self, value):
        self.port_d = value & 0x7F
        self.chip.port_d = self.port_d
        return []

    def tick(self, count):
        chip = self.chip
        for _ in range(count):
            chip.mem[0x09] |= 0x80                               # timer flag: the interrupt is taken
            steps = 0
            while chip.pc != ADDRESS_TIMER_RTI:
                chip.step()
                steps += 1
                if steps > 100_000:
                    raise SystemExit("the ROM did not take the timer interrupt")
            chip.step()
        return []

    def send(self, values):
        self.chip.send(*values)
        return self._run_to_idle()

    def ram(self):
        return {name: bytes(self.chip.mem[address:address + length]).hex() for name, address, length in RAM_FIELDS}

    def rtc(self):
        return "".join(f"{value:X}" for value in self.chip.rtc)


def channel(words, bit):
    """The 8 bytes of one Port C line, in the operator panel's order (first word = index 7, bit 0)."""
    bits = [(word >> bit) & 1 for word in words]
    return [sum(bits[8 * (7 - index) + b] << b for b in range(8)) for index in range(8)]


def rtc_for(year, month, day, hour, minute, second, leap):
    """The 16 registers of the clock chip for a date (year = two digits)."""
    rtc = [0] * 16
    for register, value in ((2, second), (4, minute), (6, hour), (8, day), (10, month), (12, year)):
        rtc[register] = value % 10
        rtc[register + 1] = value // 10
    rtc[15] = (leap << 2) | 1
    return rtc


def random_rtc(rng, before_2000=False):
    """before_2000: only what the fixed build (test_u3_fixed.py) must do exactly as the ROM does."""
    kind = rng.random()
    if before_2000:
        year = rng.choice([79, 80, 84, 87, 88, 91, 96, 98])
        month, day = rng.choice([(10, 31), (12, 31), (2, 28), (2, 29), (1, 31), (4, 30), (6, 15)])
        hour, minute, second = rng.choice([(23, 59, 58), (23, 59, 59), (11, 59, 59), (0, 59, 59), (7, 12, 59)])
        return rtc_for(year, month, day, hour, minute, second, rng.choice([year % 4, rng.randrange(4)]))
    if kind < 0.15:                                             # anything at all, but not year 78 (the ROM hangs)
        while True:
            rtc = [rng.randrange(16) for _ in range(16)]
            rtc[0] &= 0x07                                      # "data changed" flag clear
            if rtc[13] * 10 + rtc[12] != 78:
                return rtc
    year = rng.choice([79, 80, 84, 87, 88, 91, 96, 99])
    if kind < 0.55:                                             # just before something rolls over
        month, day = rng.choice([(11, 30), (12, 31), (2, 28), (2, 29), (1, 31), (4, 30), (6, 15)])
        hour, minute, second = rng.choice([(23, 59, 58), (23, 59, 59), (11, 59, 59), (0, 59, 59), (7, 12, 59)])
    else:
        month, day = rng.randrange(1, 13), rng.randrange(1, 29)
        hour, minute, second = rng.randrange(24), rng.randrange(60), rng.randrange(60)
    return rtc_for(year, month, day, hour, minute, second, rng.choice([year % 4, rng.randrange(4)]))


def random_command(rng, before_2000=False):
    kind = rng.random()
    if kind < 0.62:                                             # display command
        number = rng.choice([0, 0, 1, 2, 2, 2, 3, 4, 5, 6, 6, 7, 7])
        data = [rng.randrange(256) for _ in range(DATA_BYTES[number])]
        if number == 6:
            data = [rng.choice([0x20] + list(range(0x10, 0x60))) for _ in range(4)]
        if number == 7:
            data[0] = rng.choice([0x00, 0x01, 0x02, 0x08, 0x10, 0x18, 0x11, 0x19, rng.randrange(256)])
            data[1] = rng.choice([0x00, 0x00, 0x10, 0x01, 0x02, 0x03, rng.randrange(256)])
            if data[1] & 0xF0 == 0x40 and rng.random() < 0.8:  # the restart, but not too often
                data[1] &= 0x0F
        return [0x08 | number | rng.choice([0x00, 0x00, 0x10, 0x80, 0xF0])] + data
    if kind < 0.74:                                             # the CPU sets the clock: four bytes
        values = [rng.randrange(256) for _ in range(4)]
        if before_2000:
            values[0] = rng.randrange(0x3A)                     # a date before April 1999
        if rng.random() < 0.7:
            values[0] = rng.randrange(0x3A if before_2000 else 0x40)   # a date before 2001
            seconds = rng.randrange(43200)
            values[2], values[3] = seconds >> 8, seconds & 0xFF
        sequence = []
        for index in range(4):                                  # byte index 3 first, 0 last
            sequence += [0x04 | (index), values[3 - index]]
        return sequence
    if kind < 0.84:                                             # the CPU reads the clock: four bytes
        sequence = []
        for index in range(4):
            sequence += [0x24 | index, rng.randrange(256)]
        return sequence
    if kind < 0.92:                                             # one clock byte, read or written
        return [rng.choice([0x24] if before_2000 else [0x04, 0x24]) | rng.randrange(4) | rng.choice([0x00, 0x40, 0x80]),
                rng.randrange(256)]
    return [rng.randrange(4) | rng.choice([0x00, 0x10, 0x20, 0x40, 0x80, 0xF0])]   # nothing: one byte only


def year_78(panel):
    """True if the clock chip holds year 78: a clock read would then never end in the ROM."""
    rtc = panel.rtc()
    return int(rtc[13], 16) * 10 + int(rtc[12], 16) == 78


def scenario(number, seed, c_panel, actions, before_2000=False):
    rng = random.Random(seed * 100003 + number)
    rom_panel = RomPanel()
    history = []
    frames = 0

    def both(method, *arguments):
        nonlocal frames
        history.append((method, arguments))
        from_c = getattr(c_panel, method)(*arguments)
        from_rom = getattr(rom_panel, method)(*arguments)
        problem = None
        if from_c != from_rom:
            problem = "what was sent"
        else:
            ram_c, ram_rom = c_panel.ram(), rom_panel.ram()
            if ram_c != ram_rom:
                problem = "the variables"
            elif c_panel.rtc() != rom_panel.rtc():
                problem = "the clock chip"
        if problem:
            print(f"DIFFERENCE in {problem}, scenario {number}, seed {seed}, after {len(history)} steps")
            if problem == "what was sent":
                print("  C:  ", from_c)
                print("  ROM:", from_rom)
            elif problem == "the variables":
                for name in ram_rom:
                    if ram_c.get(name) != ram_rom[name]:
                        print(f"  {name}: C {ram_c.get(name)}  ROM {ram_rom[name]}")
            for step in history[-6:]:
                print("  step:", step)
            raise SystemExit(1)
        frames += sum(1 for event in from_c if event[0] == "frame")

    both("reset", random_rtc(rng, before_2000))
    both("status", rng.randrange(128))
    for _ in range(actions):
        choice = rng.random()
        if choice < 0.20:
            both("status", rng.randrange(128))
        elif choice < 0.50:
            both("tick", rng.choice([1, 1, 2, 5, 16, 17, 40, 128, 130, 200, 400, 800, 801]))
        else:
            values = []
            for _ in range(rng.choice([1, 1, 1, 2, 3])):
                values += random_command(rng, before_2000)
            if year_78(c_panel):                                # keep clock reads away from the ROM's endless loop
                values = [0x0A, rng.randrange(256), rng.randrange(256)]
            if rng.random() < 0.03 and len(values) > 1 and not before_2000:
                values = values[:-1]                            # a command cut short: the firmware reads FF
            both("send", values)
    return frames


# ---- the pictures -------------------------------------------------------------------------------------
# What the ND-120 microprogram sends (Code/Microcode/ND-120-DELILAH-L.LISTING.txt, subroutine DSPLY and
# the ones after it; every LDPANC puts one byte into the FIFO):
#   EXAM1  memory examine     10 (octal) = 0x08, address bits 23-16, 7-0, 15-8, data bits 7-0, 15-8
#   DYTP1  register examine   11 = 0x09, value bits 7-0, 15-8, P bits 7-0, 15-8
#   DYTP2  active levels      12 = 0x0A, levels bits 7-0, 15-8
#   EXM02  examine mode       15 = 0x0D, one byte
#   LABEL  four characters    16 = 0x0E, 2nd, 1st, 4th, 3rd character
#   "F TYPED" (OPCOM F)       17 = 0x0F, the number typed: bits 7-0, 15-8
# Commands 0x0B and 0x0C are in the ROM but this microprogram never sends them.
PICTURE_DATE = (87, 10, 21, 12, 18, 45, 3)
PICTURE_STATUS = 0x1E               # ring 2, paging on, interrupt on, cache hit, not idle
STATISTICS = [0x0A, 0x02, 0x80]     # levels 15 and 1 active


def label(text):
    return [0x0E, ord(text[1]), ord(text[0]), ord(text[3]), ord(text[2])]


def scroll(text):
    """A text moved through the four characters one place per command, as a program does it."""
    padded = "    " + text + "    "
    values = []
    for index in range(len(padded) - 3):
        values += label(padded[index:index + 4])
    return values


PICTURES = [
    ("statistics: active levels (0x0A), day and time", []),
    ("statistics after OPCOM 010000F (0x0F 00 10): year and month", [0x0F, 0x00, 0x10] + STATISTICS),
    ("memory examine (0x08): address 01234567, contents 123456",
     [0x0F, 0x00, 0x00, 0x0D, 0x00, 0x08, 0x05, 0x77, 0x39, 0x2E, 0xA7]),
    ("memory examine through page table 2 (0x0D 06 first)",
     [0x0F, 0x00, 0x00, 0x0D, 0x06, 0x08, 0x00, 0x77, 0x39, 0x2E, 0xA7]),
    ("register examine (0x0E label, 0x09): register A = 177777, P = 001234",
     [0x0F, 0x00, 0x00] + label("  A ") + [0x09, 0xFF, 0xFF, 0x9C, 0x02]),
    ("memory examine in binary, after OPCOM 2F (0x0F 02 00)",
     [0x0F, 0x02, 0x00, 0x0D, 0x00, 0x08, 0x00, 0x77, 0x39, 0x2E, 0xA7]),
    ("memory examine with the low four bits of the contents shown as one of 16, after OPCOM 1F",
     [0x0F, 0x01, 0x00, 0x0D, 0x00, 0x08, 0x00, 0x77, 0x39, 0x2A, 0x00]),
    ("a message moved through the four characters (0x0E, once per place)",
     [0x0F, 0x00, 0x00] + label("    ") + scroll("ND-120 PANEL")),
    ("command 0x0B (never sent by the ND-120 microprogram): one 24-bit number",
     [0x0F, 0x00, 0x00] + label("TEST") + [0x0B, 0xAB, 0xEF, 0xCD]),
    ("command 0x0C (never sent by the ND-120 microprogram): fixed label, select 0x1B, with 0x0B",
     [0x0F, 0x00, 0x00, 0x0C, 0x1B, 0x0B, 0xAB, 0xEF, 0xCD]),
]


def lcd_lines(frames):
    """The LCD after these frames; the last one is given three times, as a panel that keeps being refreshed."""
    commands = ["reset"] + [f"frame {frame}" for frame in frames + frames[-1:] * 2] + ["lcd", "quit"]
    answer = subprocess.run([str(P3_PANEL)], input="\n".join(commands) + "\n", capture_output=True, text=True).stdout
    return [line[6:46] for line in answer.splitlines() if line.startswith("lcd")]


def pictures(c_panel):
    rom_panel = RomPanel()
    for title, values in PICTURES:
        results = []
        for panel in (c_panel, rom_panel):
            frames = []
            panel.reset(rtc_for(*PICTURE_DATE))
            panel.status(PICTURE_STATUS)
            for step in (STATISTICS, 400, STATISTICS, values):
                if isinstance(step, int):
                    panel.tick(step)
                elif step:
                    frames += [event[1] for event in panel.send(step) if event[0] == "frame"]
            results.append(frames)
        if results[0] != results[1]:
            raise SystemExit(f"FAILED: picture '{title}' differs between C and ROM")
        print(f"\n{title}")
        if values:
            print(f"  bytes: {bytes(values).hex(' ') if len(values) <= 16 else bytes(values[:16]).hex(' ') + ' ...'}")
        print(f"  frame: {results[0][-1]}")
        if P3_PANEL.exists():
            for line in lcd_lines(results[0]):
                print(f"  |{line}|")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--scenarios", type=int, default=40)
    parser.add_argument("--actions", type=int, default=40)
    parser.add_argument("--seed", type=int, default=1)
    arguments = parser.parse_args()

    c_panel = CPanel()
    frames = 0
    for number in range(arguments.scenarios):
        frames += scenario(number, arguments.seed, c_panel, arguments.actions)
    pictures(c_panel)
    c_panel.close()
    print(f"\n{arguments.scenarios} scenarios, {arguments.scenarios * arguments.actions} steps, {frames} frames: "
          "C and ROM equal in every frame, answer byte, clock chip write and variable")


if __name__ == "__main__":
    main()
