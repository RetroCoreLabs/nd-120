"""The serial link of the replica panel, CPU side, in Python (see ../src/panel_link.h, ../README.md).

Used by test_cyd_sim.py and by link_demo.py; it is also the reference for whoever writes the
sender in Verilog.
"""

import datetime

HELLO = 0xE0
RESTART = 0xE1

EPOCH = datetime.datetime(1979, 1, 1)


def status(lev0=False, lhit=False, ioni=False, poni=False, ring=0):
    """One status byte; 400 of them a second. It is also the panel processor's timer tick."""
    return 0x80 | (0x20 if lev0 else 0) | (0x10 if lhit else 0) | (0x08 if ioni else 0) | (0x04 if poni else 0) | (ring & 3)


def run_lamp(running):
    """The RUN lamp; sent when it changes and at least ten times a second."""
    return 0xF1 if running else 0xF0


def panc(values):
    """Bytes written to the panel processor (COMM,LDPANC), two link bytes each."""
    link = []
    for value in values:
        link += [0xC0 | (value >> 4), 0xD0 | (value & 0x0F)]
    return link


def clock_write(moment):
    """The four clock commands that set the panel's clock, as the CPU writes them (PFUNC 4 to 7)."""
    days = (moment.date() - EPOCH.date()).days
    half_days = 2 * days + (1 if moment.hour >= 12 else 0)
    seconds = (moment.hour % 12) * 3600 + moment.minute * 60 + moment.second
    return panc([0x04, seconds & 0xFF, 0x05, seconds >> 8, 0x06, half_days & 0xFF, 0x07, half_days >> 8])


def outputs(link_bytes):
    """The output bytes of the operator panel in a stream from the panel: only whole, checked triples."""
    found = []
    high = low = None
    for value in link_bytes:
        tag = value & 0xF0
        if tag == 0xC0:
            high, low = value & 0x0F, None
        elif tag == 0xD0 and high is not None and low is None:
            low = value & 0x0F
        elif tag == 0xE0 and high is not None and low is not None:
            if value & 0x0F == (high ^ low ^ 0x0F):
                found.append((high << 4) | low)
            high = low = None
        else:
            high = low = None
    return found
