"""Compare the C version of the panel firmware with the ROM.

The same inputs go to p3_panel (p3.c + p3_host.c, compiled) and to the ROM in
the emulator (p3_sim.py). After every step the LCD, the bytes latched by PC0
and all firmware variables must be equal.

    python test_p3_c.py                  150 random scenarios
    python test_p3_c.py --scenarios 20   fewer
    python test_p3_c.py --seed 7         another series

Build p3_panel first (make). The class CPanel below is also the example of how
to drive p3_panel from a script: it writes commands to its standard input and
reads the answer lines up to "ok".
"""

import argparse
import random
import subprocess
import sys
from pathlib import Path

import p3_sim

HERE = Path(__file__).resolve().parent
ROM = (HERE.parent / p3_sim.ROM_NAME).read_bytes()
U3_ROM = (HERE.parent.parent / "MC68705U3_35C.BIN").read_bytes()

RAM_FIELDS = [                      # name, address, length - the variables of the listing
    ("idle_timer_lo", 0x10, 1), ("idle_timer_hi", 0x11, 1), ("pa_snapshot", 0x12, 1), ("debounce_count", 0x13, 1),
    ("status_flags", 0x14, 1), ("pa_previous", 0x15, 1), ("key_code", 0x16, 1), ("pa_changed", 0x17, 1),
    ("display_mode_prev", 0x18, 1), ("display_mode", 0x19, 1), ("rx_bit_count", 0x1A, 1), ("seg_lo", 0x1B, 1),
    ("seg_hi", 0x1C, 1), ("decoded_char", 0x1D, 1), ("loop_count", 0x1E, 1), ("saved_x", 0x1F, 1),
    ("pa_sample", 0x20, 1), ("rx_shift", 0x21, 3), ("bit_group_count", 0x24, 1), ("label_char", 0x25, 4),
    ("label_prev", 0x29, 4), ("frame", 0x2D, 24), ("digits_lcd_pos", 0x45, 1), ("lcd_ddram_addr", 0x46, 1),
    ("lcd_scroll_offset", 0x47, 1), ("lcd_column", 0x48, 1), ("lcd_char_temp", 0x49, 1), ("frame_timeout", 0x4C, 1),
]


class CPanel:
    """p3_panel as a child process."""

    def __init__(self):
        program = HERE / ("p3_panel.exe" if sys.platform.startswith("win") else "p3_panel")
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
                raise SystemExit(f"p3_panel ended during: {line}")
            reply = reply.rstrip("\n")
            if reply == "ok":
                return answer
            if reply.startswith("error"):
                raise SystemExit(f"p3_panel: {reply} (command: {line})")
            answer.append(reply)

    def set(self, name, value):
        self.command(f"set {name} {int(value)}")

    def reset(self):
        self.command("reset")

    def frame(self, channel1, channel2, channel3):
        self.command("frame " + bytes(channel1 + channel2 + channel3).hex())

    def keys(self, steps):
        self.command("keys " + " ".join(f"{mask:02x} {reads}" for mask, reads in steps))

    def lcd(self):
        return [bytes.fromhex(line.split()[1]) for line in self.command("lcdhex")]

    def host(self):
        return [int(value, 16) for value in self.command("host")[0].split()[1:]]

    def ram(self):
        return dict(item.split("=") for item in self.command("ram")[0].split()[1:])

    def close(self):
        self.process.stdin.write("quit\n")
        self.process.stdin.close()
        self.process.wait(timeout=10)


class RomPanel:
    """The ROM in the emulator, with the same methods."""

    def __init__(self):
        self.settings = {"lock": False, "pa6": False, "pa7": False, "timer": False}
        self.panel = None

    def _apply(self):
        self.panel.lock = self.settings["lock"]
        self.panel.pa6 = self.settings["pa6"]
        self.panel.pa7 = self.settings["pa7"]
        self.panel.timer_pulses = self.settings["timer"]

    def set(self, name, value):
        self.settings[name] = bool(value)
        if self.panel:
            self._apply()

    def reset(self):
        self.panel = p3_sim.Panel(ROM)
        self._apply()
        self.panel.run_until(lambda: self.panel.pc == 0x0117)
        self.panel.int_pin = True
        self.panel.run_until(lambda: self.panel.pc == 0x011B)
        self.panel.int_pin = False
        self.panel.run_to_poll()

    def frame(self, channel1, channel2, channel3):
        self.panel.send_frame(channel1, channel2, channel3)

    def keys(self, steps):
        self.panel.press_steps(steps)

    def lcd(self):
        return self.panel.lcd.visible()

    def host(self):
        return list(self.panel.host_bytes)

    def ram(self):
        return {name: self.panel.mem[address:address + length].hex() for name, address, length in RAM_FIELDS}


def u3_character(code):
    return [U3_ROM[0x0D22 + 2 * code + 1], U3_ROM[0x0D22 + 2 * code]]


def random_frame(rng):
    """A frame of one of several kinds, from well-formed to pure noise."""
    seven = [0x77, 0x11, 0x6B, 0x3B, 0x1D, 0x3E, 0x7E, 0x13, 0x7F, 0x3F, 0x00, 0x50, 0x51, 0x54, 0x55, 0x4F, 0x66]
    kind = rng.randrange(6)
    if kind == 5:
        noise = [rng.randrange(256) for _ in range(24)]
        return noise[0:8], noise[8:16], noise[16:24]
    if kind == 0:                                   # statistics
        codes = [rng.randrange(0x21, 0x2A), rng.randrange(0x21, 0x2A), rng.choice([0x10, 0x11, 0x12, 0x14, 0x18]), rng.randrange(0x3A, 0x3E)]
    elif kind == 1:                                 # blank label
        codes = [0x20] * 4
    else:                                           # a label
        codes = [rng.choice([0x20] + list(range(0x2A, 0x5B))) for _ in range(4)]
    channel1 = []
    for code in codes:
        channel1 += u3_character(code)
    channel2 = [rng.choice(seven) | (0x80 if rng.random() < 0.3 else 0) for _ in range(8)]
    channel3 = [rng.choice(seven) | (0x80 if rng.random() < 0.1 else 0) for _ in range(8)]
    return channel1, channel2, channel3


def scenario(number, seed, c_panel, actions=40):
    rng = random.Random(seed * 100003 + number)
    rom_panel = RomPanel()
    history = []

    def both(method, *arguments):
        history.append((method, arguments))
        getattr(c_panel, method)(*arguments)
        getattr(rom_panel, method)(*arguments)

    def compare():
        for what in ("lcd", "host", "ram"):
            from_c = getattr(c_panel, what)()
            from_rom = getattr(rom_panel, what)()
            if from_c != from_rom:
                print(f"DIFFERENCE in {what}, scenario {number}, seed {seed}, after {len(history)} steps")
                if what == "ram":
                    for name in from_rom:
                        if from_c.get(name) != from_rom[name]:
                            print(f"  {name}: C {from_c.get(name)}  ROM {from_rom[name]}")
                else:
                    print("  C:  ", from_c)
                    print("  ROM:", from_rom)
                for step in history[-6:]:
                    print("  step:", step)
                raise SystemExit(1)

    for name in ("lock", "pa6", "pa7", "timer"):
        both("set", name, rng.random() < 0.3)
    both("reset")
    compare()
    scroll_text = None
    for _ in range(actions):
        choice = rng.random()
        if choice < 0.50:
            both("frame", *random_frame(rng))
        elif choice < 0.62:                         # a text moving one place per frame
            if scroll_text is None or len(scroll_text) < 5:
                scroll_text = "    " + "".join(rng.choice("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ") for _ in range(12)) + "    "
            label = scroll_text[:4]
            scroll_text = scroll_text[1:]
            channel1 = []
            for character in label:
                channel1 += u3_character(ord(character))
            both("frame", channel1, [0x00] * 8, [0x00] * 8)
        elif choice < 0.88:
            masks = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x05, 0x21, 0x03, 0x30, 0x3F]
            steps = [(rng.choice(masks), rng.choice([1, 2, 3, 5, 6, 7, 20, 90, 300, 700])) for _ in range(rng.randrange(1, 4))]
            if rng.random() < 0.3:                  # the way into and out of service mode
                steps = [(0x20, rng.choice([8, 40, 300])), (0x21, rng.choice([1, 8, 40]))]
            both("keys", steps)
        else:
            both("set", rng.choice(["lock", "pa6", "pa7", "timer"]), rng.random() < 0.5)
            both("frame", *random_frame(rng))
        compare()
    return len(history)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--scenarios", type=int, default=150)
    parser.add_argument("--seed", type=int, default=1)
    options = parser.parse_args()
    c_panel = CPanel()
    steps = 0
    for number in range(options.scenarios):
        steps += scenario(number, options.seed, c_panel)
    c_panel.close()
    print(f"{options.scenarios} scenarios, {steps} steps: the C code and the ROM agree on the LCD, the latched bytes and all variables")


if __name__ == "__main__":
    main()
