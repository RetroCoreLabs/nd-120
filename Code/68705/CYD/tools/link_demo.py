"""Play the CPU side of the panel link from a PC, to try a CYD over its USB cable.

    python tools/link_demo.py COM7

Needs pyserial (pip install pyserial). NOT RUN AGAINST A BOARD YET (2026-12-21).

It is a stand-in for the machine, not a model of it: it sends the status byte 400 times a
second, sets the panel's clock from the PC clock, sends the active levels (panel command 0x0A)
every 20 ms, and reacts to the panel's keys: STOP stops, START (master clear, then load)
runs, OPCOM shows a memory examine picture.
"""

import datetime
import random
import sys
import time

import panel_link as link

STOP, MCL, LOAD, OPCOM = 1, 2, 4, 8


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    import serial                                   # pyserial

    port = serial.Serial(sys.argv[1], 115200, timeout=0)
    running = True
    examine = False
    received = []
    port.write(bytes([link.RESTART, link.HELLO] + link.clock_write(datetime.datetime.now())))
    next_time = time.monotonic()
    ticks = 0
    while True:
        # 20 ms worth: eight status bytes, the RUN lamp, one display command
        batch = []
        for _ in range(8):
            busy = running and random.random() < 0.6
            batch.append(link.status(lev0=not busy, lhit=busy and random.random() < 0.8,
                                     ioni=running, poni=running, ring=random.choice([0, 0, 1, 2]) if running else 0))
        batch.append(link.run_lamp(running))
        if examine:
            batch += link.panc([0x0F, 0x00, 0x00, 0x0D, 0x00, 0x08, 0x00, 0x34, 0x12, ticks & 0xFF, (ticks >> 8) & 0xFF])
        else:
            levels = (1 << random.choice([0, 0, 1, 3, 10, 13])) | 1 if running else 0
            batch += link.panc([0x0A, levels & 0xFF, levels >> 8])
        port.write(bytes(batch))
        ticks += 1
        if ticks % 3000 == 0:                       # once a minute: the clock again
            port.write(bytes(link.clock_write(datetime.datetime.now())))

        received += list(port.read(256))
        for output in link.outputs(received):
            if output & STOP:
                running, examine = False, False
            if output & LOAD:
                running, examine = True, False
            if output & OPCOM:
                examine = True
            if output & 0x0F:
                print(f"panel: {output:02x}  STOP={output & 1} MCL={output >> 1 & 1} LOAD={output >> 2 & 1} OPCOM={output >> 3 & 1}")
        received = received[-2:] if received else []

        next_time += 0.020
        time.sleep(max(0.0, next_time - time.monotonic()))


if __name__ == "__main__":
    main()
