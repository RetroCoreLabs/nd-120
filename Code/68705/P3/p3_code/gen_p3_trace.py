"""Run the operator panel ROM in the emulator and write what the Verilog model must do.

For Verilog/OPERATOR-PANEL/circuit/sim/PANEL_68705_P3_tb.v. Two files:

  trace   one line per instruction, before it runs: PC A X CC SP (hex; CC = H I N Z C)
  events  what changes outside the chip, and before which instruction:
            N I v        INT pin = v (the two edges the RESET routine waits for)
            N K mm       keys PA5..PA0 = mm
            N L v        lock line = v
            N F hex48    a frame is offered: channel 1, 2, 3, eight bytes each
          and, in the order they happen:
            N H bb       the byte the output latch must have taken by instruction N
            N D r bb     the byte the LCD must have taken by instruction N (r = RS)
            N W aa bb    the byte bb the chip must have written to address aa (a port, a
                         register or RAM, stack pushes too) by instruction N

The delay loops of the ROM run in full (fast_delays off), so the trace is about 1.6 million
lines; it is made when the test runs and is not kept in git.

    python gen_p3_trace.py TRACE EVENTS
"""

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import p3_sim  # noqa: E402

STATISTICS = "010fffefb188914d6b1111eb117f11be5450515050505055"


class Recorder:
    def __init__(self, trace, events):
        self.panel = p3_sim.Panel(p3_sim.load_rom(), fast_delays=False)
        self.trace = trace
        self.events = events
        self.host_seen = 0
        self.lcd_seen = 0
        lcd = self.panel.lcd
        self.lcd_log = []
        data, command = lcd.data, lcd.command

        def log_data(value):
            self.lcd_log.append((1, value))
            data(value)

        def log_command(value):
            self.lcd_log.append((0, value))
            command(value)

        lcd.data, lcd.command = log_data, log_command

        # every write of the processor: ports, registers, RAM, and the stack pushes
        self.write_log = []
        self.write_seen = 0
        panel = self.panel
        write, push = panel.write, panel._push

        def log_write(address, value):
            self.write_log.append((address & panel.ADDRESS_MASK, value & 0xFF))
            write(address, value)

        def log_push(value):
            self.write_log.append((panel.sp, value & 0xFF))
            push(value)

        panel.write, panel._push = log_write, log_push

    def event(self, text):
        self.events.write(f"{self.panel.instructions} {text}\n")

    def step(self):
        p = self.panel
        cc = (p.h << 4) | (p.i << 3) | (p.n << 2) | (p.z << 1) | p.c
        self.trace.write(f"{p.pc:03x} {p.a:02x} {p.x:02x} {cc:02x} {p.sp:02x}\n")
        p.step()
        while self.write_seen < len(self.write_log):
            address, value = self.write_log[self.write_seen]
            self.event(f"W {address:02x} {value:02x}")
            self.write_seen += 1
        while self.host_seen < len(p.host_bytes):
            self.event(f"H {p.host_bytes[self.host_seen]:02x}")
            self.host_seen += 1
        while self.lcd_seen < len(self.lcd_log):
            rs, value = self.lcd_log[self.lcd_seen]
            self.event(f"D {rs} {value:02x}")
            self.lcd_seen += 1

    def run_to(self, pc, limit=5_000_000):
        count = 0
        while self.panel.pc != pc:
            self.step()
            count += 1
            if count > limit:
                raise SystemExit(f"pc {pc:#x} not reached")

    def run_to_poll(self, limit=5_000_000):
        p = self.panel
        self.step()
        count = 0
        while not (p.pc == 0x0266 and not p.int_pin and (p._port_a() & 0x3F) == 0):
            self.step()
            count += 1
            if count > limit:
                raise SystemExit("the wait loop was not reached")

    def set_int(self, value):
        self.event(f"I {value}")
        self.panel.int_pin = bool(value)

    def keys(self, mask):
        self.event(f"K {mask:02x}")
        self.panel.keys = mask

    def lock(self, value):
        self.event(f"L {value}")
        self.panel.lock = bool(value)

    def frame(self, text):
        data = bytes.fromhex(text)
        self.event(f"F {text}")
        self.panel.offer_frame(data[0:8], data[8:16], data[16:24])
        self.run_to_poll()

    def press(self, steps):
        for mask, instructions in steps:
            self.keys(mask)
            for _ in range(instructions):
                self.step()
        self.keys(0)
        self.run_to_poll()


def main():
    with open(sys.argv[1], "w", newline="\n") as trace, open(sys.argv[2], "w", newline="\n") as events:
        r = Recorder(trace, events)
        r.run_to(0x0117)                       # RESET waits for INT high, then low
        r.set_int(1)
        r.run_to(0x011B)
        r.set_int(0)
        r.run_to_poll()
        r.frame(STATISTICS)
        r.press([(0x01, 4000)])                # STOP
        r.press([(0x02, 4000)])                # START: MCL, the long pause, LOAD
        r.lock(1)
        r.frame(STATISTICS)                    # the lock line is sampled in a frame
        r.press([(0x01, 4000)])                # STOP while locked: nothing
        r.press([(0x05, 4000)])                # keys 1 + 3: STOP even when locked
        r.lock(0)
        r.frame(STATISTICS)
        r.press([(0x10, 4000)])                # LOCAL / REM. (no Telefix: only reported)
        r.press([(0x20, 4000)])                # LISTEN
        r.press([(0x20, 3000), (0x21, 3000)])  # key 6 held, then key 1: service mode
        r.press([(0x02, 6000)])                # MCL while held
        r.press([(0x04, 4000)])                # LOAD
        r.press([(0x08, 4000)])                # OPCOM
        r.press([(0x01, 4000)])                # STOP
        r.frame("83d53b1da8543a1d" + "7711116b3b1d3e7e" + "137f3f0000000000")   # a text and digits
        r.event("E")
        print(f"{r.panel.instructions} instructions, {r.host_seen} latch bytes, {r.lcd_seen} LCD bytes")


if __name__ == "__main__":
    main()
