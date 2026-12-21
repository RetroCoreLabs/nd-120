"""Check the replica panel (cyd_sim: panel_core.c and panel_ui.c built for the PC).

    python test_cyd_sim.py                 the checks
    python test_cyd_sim.py --screens DIR   also write the screen pictures (BMP) into DIR

1. Pictures: the same commands, status lines and ticks go over the link into cyd_sim and, as text
   commands, into ../U3/u3_code/u3_panel_fixed and ../P3/p3_code/p3_panel in a row (the two panel
   programs, each compared with its ROM by its own test). The LCD lines must be equal.
2. Keys: a finger on each key, and what the panel then sends to the CPU side.
3. The link: hello, restart, noise, a command cut short, the link going quiet.
"""

import argparse
import datetime
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "tools"))

import panel_link as link  # noqa: E402

SUFFIX = ".exe" if sys.platform.startswith("win") else ""
SIM = HERE / f"cyd_sim{SUFFIX}"
U3_PANEL = HERE.parent / "U3" / "u3_code" / f"u3_panel_fixed{SUFFIX}"
P3_PANEL = HERE.parent / "P3" / "p3_code" / f"p3_panel{SUFFIX}"

STOP, MCL, LOAD, OPCOM, SERVICE, LOCAL, LISTEN_OFF, LOCKED = 1, 2, 4, 8, 16, 32, 64, 128
KEY_Y = 180

checks = 0


def check(condition, message):
    global checks
    checks += 1
    if not condition:
        raise SystemExit("FAILED: " + message)


def key_x(number):
    """Middle of key 1 to 6."""
    return 1 + 53 * (number - 1) + 25


class Program:
    """A program that takes text commands and answers each with lines and 'ok'."""

    def __init__(self, path):
        if not path.exists():
            raise SystemExit(f"{path.name} is not built - run make in {path.parent.name}")
        self.name = path.name
        self.process = subprocess.Popen([str(path)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def command(self, line):
        self.process.stdin.write(line + "\n")
        self.process.stdin.flush()
        answer = []
        while True:
            reply = self.process.stdout.readline()
            if not reply:
                raise SystemExit(f"{self.name} ended during: {line[:60]}")
            reply = reply.rstrip("\n")
            if reply == "ok":
                return answer
            if reply.startswith("error"):
                raise SystemExit(f"{self.name}: {reply[:80]} (command: {line[:60]})")
            answer.append(reply)

    def close(self):
        self.process.stdin.write("quit\n")
        self.process.stdin.close()
        self.process.wait(timeout=10)


class Sim(Program):
    def __init__(self):
        super().__init__(SIM)

    def link(self, values):
        if values:
            self.command("link " + bytes(values).hex())

    def touch(self, key, milliseconds=120):
        self.command(f"touch {key_x(key)} {KEY_Y} {milliseconds}")

    def wait(self, milliseconds):
        self.command(f"wait {milliseconds}")

    def lcd(self):
        return [line[6:46] for line in self.command("lcd")]

    def out(self):
        return link.outputs([int(value, 16) for value in self.command("out")[0].split()[1:]])

    def state(self):
        return dict(item.split("=") for item in self.command("state")[0].split()[1:])


def reference_lcd(steps):
    """The same steps through u3_panel_fixed and p3_panel."""
    u3 = Program(U3_PANEL)
    frames = []
    u3.command("reset")
    for kind, value in steps:
        if kind == "status":
            u3.command(f"status {value & 0x3F:02x}")
        elif kind == "ticks":
            u3.command(f"tick {value}")
        else:
            frames += [line.split()[1] for line in u3.command("send " + bytes(value).hex()) if line.startswith("frame")]
    u3.close()
    commands = ["set pa6 1", "reset"] + [f"frame {frame}" for frame in frames] + ["lcd", "quit"]
    answer = subprocess.run([str(P3_PANEL)], input="\n".join(commands) + "\n", capture_output=True, text=True).stdout
    return [line[6:46] for line in answer.splitlines() if line.startswith("lcd")]


def play(sim, steps):
    """The steps over the link: one status byte per tick."""
    status_byte = link.status()
    for kind, value in steps:
        if kind == "status":
            status_byte = 0x80 | (value & 0x3F)
            sim.link([link.run_lamp(value & RUN)])
        elif kind == "ticks":
            for start in range(0, value, 200):
                sim.link([status_byte] * min(200, value - start))
        else:
            sim.link(link.panc(value))


def label(text):
    return [0x0E, ord(text[1]), ord(text[0]), ord(text[3]), ord(text[2])]


def clock_bytes(moment):
    """The clock commands as plain bytes (not link bytes)."""
    pairs = link.clock_write(moment)
    return [((pairs[index] & 0x0F) << 4) | (pairs[index + 1] & 0x0F) for index in range(0, len(pairs), 2)]


RUN = 0x40                   # in a "status" step of this test only: the RUN lamp
RUNNING = RUN | 0x1E         # RUN lamp, ring 2, paging on, interrupt on, cache hit, not idle
STATISTICS = [0x0A, 0x02, 0x80]
MEMORY_EXAMINE = [0x08, 0x05, 0x77, 0x39, 0x2E, 0xA7]        # sent again every 20 ms on the machine
MOMENT = datetime.datetime(2026, 12, 21, 4, 9, 30)

PICTURES = [
    ("statistics", [("status", RUNNING), ("send", clock_bytes(MOMENT)), ("send", STATISTICS), ("ticks", 400),
                    ("send", STATISTICS)]),
    ("year and month", [("status", RUNNING), ("send", clock_bytes(MOMENT)), ("send", STATISTICS), ("ticks", 400),
                        ("send", [0x0F, 0x00, 0x10] + STATISTICS)]),
    ("memory examine", [("status", 0x00), ("send", clock_bytes(MOMENT)), ("send", STATISTICS), ("ticks", 400),
                        ("send", STATISTICS),
                        ("send", [0x0F, 0x00, 0x00, 0x0D, 0x00] + MEMORY_EXAMINE + MEMORY_EXAMINE)]),
    ("register examine", [("status", 0x00), ("send", STATISTICS), ("ticks", 400), ("send", STATISTICS),
                          ("send", [0x0F, 0x00, 0x00] + label("  A ") + [0x09, 0xFF, 0xFF, 0x9C, 0x02])]),
    ("message", [("status", RUNNING), ("send", clock_bytes(MOMENT)), ("send", STATISTICS), ("ticks", 20),
                 ("send", label("    "))]
                + [("send", label(("    ND-120 REPLICA PANEL    ")[index:index + 4])) for index in range(24)]),
]


def pictures(screens):
    for name, steps in PICTURES:
        sim = Sim()
        play(sim, steps)
        lines = sim.lcd()
        expected = reference_lcd(steps)
        check(lines == expected, f"picture '{name}':\n  cyd_sim   {lines}\n  reference {expected}")
        print(f"{name}\n  |{lines[0]}|\n  |{lines[1]}|")
        if screens:
            sim.command(f"screenshot {screens / (name.replace(' ', '-') + '.bmp')}")
        sim.close()
    print(f"pictures: {len(PICTURES)} equal to u3_panel_fixed into p3_panel")


def keys(screens):
    sim = Sim()
    # Eight frames first, as after a fifth of a second on the machine. The panel chip needs them: the
    # first frame still reports "locked" (a variable that no frame has set yet; the ROM does the same),
    # and it takes five frames to accept the Telefix line, before which a key takes 255 scans.
    play(sim, [("status", RUNNING), ("send", STATISTICS), ("ticks", 400)] + [("send", STATISTICS)] * 8)
    start = sim.out()
    check(start and start[-1] & 0xF0 == LOCAL | LISTEN_OFF, f"after power-on the panel reports LOCAL, LISTEN OFF: {start}")

    sim.touch(1)
    sent = sim.out()
    check(any(value & STOP for value in sent) and sent[-1] & 0x0F == 0, f"STOP key: {sent}")

    sim.touch(2)
    sent = sim.out()
    codes = [value & 0x0F for value in sent if value & 0x0F]
    check(codes[:1] == [MCL] and LOAD in codes and codes.index(LOAD) > 0, f"START key = master clear, then load: {sent}")

    for key, name in ((3, "LOAD"), (4, "OPCOM")):
        sim.touch(key)
        sent = sim.out()
        check(not any(value & 0x0F for value in sent), f"{name} key outside service mode does nothing: {sent}")

    sim.touch(5)
    sent = sim.out()
    check(sent and not sent[-1] & LOCAL, f"LOCAL/REM. key: now REMOTE: {sent}")
    sim.touch(5)
    check(sim.out()[-1] & LOCAL, "LOCAL/REM. key again: LOCAL")

    sim.touch(6)
    sent = sim.out()
    check(sent and not sent[-1] & LISTEN_OFF, f"LISTEN key: now ON: {sent}")
    check(not sent[-1] & SERVICE, "a short LISTEN is not service mode")

    sim.touch(6, 1800)                                   # held: service mode
    sent = sim.out()
    check(sent and sent[-1] & SERVICE, f"LISTEN held 1.8 s: service mode: {sent}")
    check(not sent[-1] & LISTEN_OFF, "the long press left LISTEN as it was")
    if screens:
        play(sim, [("send", [0x0F, 0x00, 0x00, 0x0D, 0x00] + MEMORY_EXAMINE + MEMORY_EXAMINE)])
        sim.command(f"screenshot {screens / 'service-mode.bmp'}")

    for key, code, name in ((2, MCL, "MCL"), (3, LOAD, "LOAD"), (4, OPCOM, "OPCOM"), (1, STOP, "STOP")):
        sim.touch(key)
        sent = sim.out()
        codes = {value & 0x0F for value in sent if value & 0x0F}
        check(codes == {code}, f"service mode, {name} key: {sent}")

    sim.touch(6, 1800)
    sent = sim.out()
    check(sent and not sent[-1] & SERVICE, f"LISTEN held again: service mode off: {sent}")
    sim.close()
    print("keys: STOP, START, LOCAL/REM., LISTEN, service mode with MCL, LOAD, OPCOM")


def link_checks():
    sim = Sim()
    sim.out()
    sim.link([link.HELLO])
    check(len(sim.out()) == 1, "hello is answered with one output byte")

    play(sim, [("status", RUNNING), ("ticks", 5)])
    state = sim.state()
    check(state["link"] == "1" and state["run"] == "1", f"status bytes: link alive, RUN: {state}")
    sim.wait(600)
    state = sim.state()
    check(state["link"] == "0" and state["run"] == "0", f"0.6 s without status bytes: link lost: {state}")

    # text on the line (the ESP32's own boot messages look like this) changes nothing
    before = sim.lcd()
    sim.link(list(b"ets Jul 29 2019 12:21:46\r\nrst:0x1 (POWERON_RESET),boot:0x13\r\n"))
    check(sim.lcd() == before and not sim.out(), "ASCII on the line is ignored")

    # a command cut short is dropped after 0.2 s; the next one is taken whole
    play(sim, [("send", STATISTICS), ("ticks", 400), ("send", STATISTICS)])
    sim.link(link.panc([0x08, 0x12]))                    # memory examine, 4 bytes missing
    sim.wait(300)
    play(sim, [("send", [0x0F, 0x00, 0x00] + label("TEST") + [0x09, 0x34, 0x12, 0x78, 0x56])])
    lines = sim.lcd()
    check(lines[1].startswith("TEST   :"), f"after a command cut short the next one is shown: {lines}")

    sim.link([link.RESTART])
    sim.wait(5)
    check(sim.lcd() == [" " * 40, " " * 40], "restart: the LCD is empty again")
    sim.close()
    print("link: hello, link lost, noise ignored, cut command dropped, restart")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--screens", type=Path, help="folder for the screen pictures (BMP)")
    arguments = parser.parse_args()
    if arguments.screens:
        arguments.screens.mkdir(parents=True, exist_ok=True)
    pictures(arguments.screens)
    keys(arguments.screens)
    link_checks()
    print(f"{checks} checks passed")


if __name__ == "__main__":
    main()
