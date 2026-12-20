"""Check u3_display.c against frames recorded from the panel processor ROM.

Each case below is: the machine state, the 24-byte frame that the ROM
MC68705U3_35C.BIN sent for it (recorded by running the ROM in an emulator and
sampling port C at the rising edges of PC7: PC6, PC5, PC4 = channel 1, 2, 3),
and the two LCD lines the panel chip ROM made of that frame.

    python test_u3_display.py

u3_frame must be built (make). If ../../P3/p3_code/p3_panel is built too, each
frame from the C code is also sent through it and the LCD lines are compared.
"""

import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SUFFIX = ".exe" if sys.platform.startswith("win") else ""
U3_FRAME = HERE / f"u3_frame{SUFFIX}"
P3_PANEL = HERE.parent.parent / "P3" / "p3_code" / f"p3_panel{SUFFIX}"

# state = UTIL HIT RING IONI PONI DAY HOUR MINUTE SECOND UTC LEVELS
CASES = [
    ([8, 8, 2, 1, 1, 21, 12, 18, 45, 0, '8002'], "ffffffffb188914d6b1111eb11ff1dbe5450505050505054",
     ['########    ########    __2_   ON   ON  ', 'DAY:21  TIME:12:18:45   |.............|.']),
    ([0, 0, -1, 0, 0, 21, 12, 18, 45, 0, '0000'], "00080008118800006b1111eb11ff1dbe5050505050505050",
     ['________    ________    ____   OFF  OFF ', 'DAY:21  TIME:12:18:45   ................']),
    ([0, 0, 0, 0, 1, 21, 12, 18, 45, 0, '0001'], "00080008118d110d6b1111eb11ff1dbe5050505050505051",
     ['________    ________    0___   OFF  ON  ', 'DAY:21  TIME:12:18:45   ...............|']),
    ([0, 8, 1, 1, 1, 21, 12, 18, 45, 0, '4010'], "0008ffff1b88914d6b1111eb11ff1dbe5150505050515050",
     ['________    ########    _1__   ON   ON  ', 'DAY:21  TIME:12:18:45   .|.........|....']),
    ([8, 0, 3, 0, 1, 21, 12, 18, 45, 0, 'ffff'], "ffff000811d8110d6b1111eb11ff1dbe5555555555555555",
     ['########    ________    ___3   OFF  ON  ', 'DAY:21  TIME:12:18:45   ||||||||||||||||']),
    ([8, 0, -1, 1, 0, 21, 12, 18, 45, 0, '1234'], "ffff0008118880406b1111eb11ff1dbe5051505450555150",
     ['########    ________    ____   ON   OFF ', 'DAY:21  TIME:12:18:45   ...|..|...||.|..']),
]


def lcd_of(frame_hex):
    answer = subprocess.run([str(P3_PANEL)], input=f"reset\nframe {frame_hex}\nframe {frame_hex}\nlcd\nquit\n", capture_output=True, text=True).stdout
    return [line[6:46] for line in answer.splitlines() if line.startswith("lcd")]


def main():
    if not U3_FRAME.exists():
        raise SystemExit("u3_frame is not built - run make")
    with_panel = P3_PANEL.exists()
    for state, rom_frame, rom_lcd in CASES:
        c_frame = subprocess.run([str(U3_FRAME), *map(str, state)], capture_output=True, text=True).stdout.strip()
        if c_frame != rom_frame:
            raise SystemExit(f"FAILED for {state}:\n  ROM {rom_frame}\n  C   {c_frame}")
        if with_panel:
            lines = lcd_of(c_frame)
            if lines != rom_lcd:
                raise SystemExit(f"FAILED on the LCD for {state}:\n  {lines}\n  {rom_lcd}")
            print(f"|{lines[0]}|\n|{lines[1]}|")
    print(f"{len(CASES)} frames equal to the ROM's" + (", and the same LCD lines through p3_panel" if with_panel else " (p3_panel not built: LCD not compared)"))


if __name__ == "__main__":
    main()
