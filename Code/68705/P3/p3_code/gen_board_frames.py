"""Frames for the panel board test bench (Verilog/OPERATOR-PANEL/circuit/sim/PANEL_BOARD_1834_tb.v).

Runs the CPU-board panel ROM (MC68705U3) in the emulator and writes down every
value it puts on Port C, with the number of instructions since the write before.
Port C bits 7..3 are the display lines DISP5..DISP1; the bench plays them, through
the 7406 inverters, into the panel board.

Then gives the last frame to the operator-panel ROM (MC68705P3) in the emulator
and writes down the two LCD lines it draws, and the bytes it latches for the
STOP key and the START key. The bench wants the same on the Verilog board.

Usage: gen_board_frames.py <port C file> <LCD file>
  port C file: one line per write, "gap value": gap in U3 instructions (decimal),
               value in hex. The first line is the level before the first frame.
  LCD file:    two lines of 40 character codes in hex, then the bytes the P3 ROM
               latches when key 1 (STOP) is pressed and let go, then the same for
               key 2 (START), one line each: how many, then the bytes in hex.
"""

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parents[1] / "U3" / "u3_code"))

import p3_sim  # noqa: E402
from u3_sim import U3, clocked_words, load_rom  # noqa: E402

FRAMES = 6            # frames played to the board
# The U3 sends a frame for every command it gets. The command here is the one the
# ND-120 microcode sends every 20 ms: 0x0A with the two bytes of the active-level
# word (levels 15..8, levels 7..0). It gives the statistics picture.
COMMAND = (0x0A, 0x80, 0x01)          # levels 15 and 0 active
COMMAND_GAP = 40_000                  # U3 instructions from one command to the next


def channel(words, bit):
    """The 8 bytes of one Port C line, in the P3's RAM order (first word = index 7, bit 0)."""
    bits = [(word >> bit) & 1 for word in words]
    return [sum(bits[8 * (7 - index) + b] << b for b in range(8)) for index in range(8)]


def main():
    portc_file, lcd_file = sys.argv[1], sys.argv[2]
    u3 = U3(load_rom())
    starts, ends = [], []
    while len(ends) < FRAMES:
        if u3.instructions % COMMAND_GAP == 0 and u3.instructions and not u3.fifo:
            u3.send(*COMMAND)
        if u3.pc == 0x04A7:
            starts.append(len(u3.portc_writes))
        if u3.pc == 0x04D7:
            ends.append(len(u3.portc_writes))
        u3.step()
        if u3.instructions > 20_000_000:
            raise SystemExit("the U3 ROM sent fewer than %d frames" % FRAMES)
    if any(address < 0x80 or address > 0x8F for _, address, _ in u3.rom_writes):
        raise SystemExit("the U3 ROM wrote into ROM outside its reset clear")

    first = starts[0]
    writes = u3.portc_writes[first - 1:ends[-1]]
    lines = ["0 %02x" % writes[0][1]]
    for (before, _), (now, value) in zip(writes, writes[1:]):
        lines.append("%d %02x" % (now - before, value))
    Path(portc_file).write_text("\n".join(lines) + "\n")

    frames = []
    for start, end in zip(starts, ends):
        before = u3.portc_writes[start - 1][1]
        words = clocked_words([(0, before)] + u3.portc_writes[start:end])
        if len(words) != 64:
            raise SystemExit("a frame of %d words" % len(words))
        frames.append((channel(words, 6), channel(words, 5), channel(words, 4)))
    # The frames may differ (the clock in the picture runs on). The panel ROM draws
    # every frame it gets, so the glass must end as the LAST frame; the one before it
    # is given to the emulator first, as the board gets it.

    panel = p3_sim.Panel(p3_sim.load_rom())
    panel.run_until(lambda: panel.pc == 0x0117)      # reset: wait for INT high ...
    panel.int_pin = True
    panel.run_until(lambda: panel.pc == 0x011B)      # ... then for INT low
    panel.int_pin = False
    panel.run_to_poll()
    panel.send_frame(*frames[-2])
    panel.send_frame(*frames[-1])
    visible = panel.lcd.visible()
    rows = [" ".join("%02x" % value for value in line) for line in visible]
    for key in (0x01, 0x02):
        before = len(panel.host_bytes)
        panel.press(key)
        latched = panel.host_bytes[before:]
        rows.append(" ".join(["%d" % len(latched)] + ["%02x" % value for value in latched]))
    Path(lcd_file).write_text("\n".join(rows) + "\n")
    gaps = [u3.portc_writes[s][0] - u3.portc_writes[e - 1][0] for s, e in zip(starts[1:], ends)]
    print("%d frames, %d port C writes, %d to %d instructions between frames" % (len(frames), len(writes), min(gaps), max(gaps)))
    for line in panel.lcd.lines():
        print("|" + line + "|")
    print("key 1: " + rows[2] + "   key 2: " + rows[3])


if __name__ == "__main__":
    main()
