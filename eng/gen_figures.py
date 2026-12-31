#!/usr/bin/env python3
"""Draws the hand-made pictures of this repository (not the generated module schematics).

Run from anywhere:   python3 eng/gen_figures.py          (writes the files)
                     python3 eng/gen_figures.py --check  (fails when a file is behind this script)

svg_figure.py beside this script is an exact copy of the shared drawing code; do not change it here.
"""
import os

from svg_figure import COLOURS, Figure, run

HERE = os.path.dirname(os.path.abspath(__file__))
NEXYS = os.path.join(HERE, "..", "Verilog", "fpga", "nexys4ddr", "figures")

PCB = "#1F5D3A"        # the board
PCB_EDGE = "#123D25"
WHITE = "#FFFFFF"

# What each slide switch is for, by colour: the same colour on the board and in the list.
#   magenta = screen, keyboard and console line     green = memory      blue = the ND operator panel
#   teal    = what the 7-segment display shows      grey  = free
SWITCHES = [
    # (label, colour, what it sets, down, up)
    ("0", "teal", "7-segment, right four digits", "microcode address", "address bus (reads zero)"),
    ("1", "magenta", "Keyboard and font", "US", "Norwegian"),
    ("2", "magenta", "Screen", "800 x 600", "1920 x 1080"),
    ("3", "magenta", "Operator panel on the screen", "hidden", "shown"),
    ("4", "green", "CPU cache", "on", "off"),
    ("5", "teal", "7-segment, keyboard check", "off", "the last raw key code"),
    ("6", "teal", "7-segment, keyboard check", "off", "the last decoded key byte"),
    ("7", "magenta", "Console speed", "115200 baud", "9600 baud"),
    ("8", "magenta", "Terminal Extended Control Mode", "on", "off"),
    ("9", "blue", "Which operator panel *", "the designed panel", "the ND panel with the LCD"),
    ("10", "blue", "LOCAL / REM. key *", "every move of the switch, up or down, is one press of the key", None),
    ("11-13", "grey", "Free", "", ""),
    ("14-15", "teal", "7-segment, right four digits", "both down: as switch 0 says", "disc counters and error codes"),
]
COLOUR_OF = {}
for label, colour, *_ in SWITCHES:
    if "-" in label:
        first, last = label.split("-")
        for n in range(int(first), int(last) + 1):
            COLOUR_OF[n] = colour
    else:
        COLOUR_OF[int(label)] = colour

BUTTONS = [
    # (label, colour, normally, with switch 9 up)
    ("CPU RESET", "red", "resets the ND-120", "resets the ND-120"),
    ("C  centre", "blue", "resets the ND-120", "STOP / LOAD key (no reset)"),
    ("L  left", "blue", "not used", "STOP key"),
    ("U  up", "blue", "not used", "START / MCL key"),
    ("D  down", "blue", "not used", "TERMINATE / OPCOM key"),
    ("R  right", "blue", "not used", "LISTEN ON / LISTEN OFF key"),
]


def chip(f, x, y, w, text, colour, size=14):
    """A small coloured label with white text; y is the top."""
    f.parts.append(f'<rect x="{x}" y="{y}" width="{w}" height="22" rx="5" fill="{COLOURS[colour][1]}"/>')
    f.text(x + w / 2, y + 16, text, size, WHITE, 700, "middle")


def band(f, y, h, colour):
    f.parts.append(f'<rect x="28" y="{y}" width="904" height="{h}" rx="4" fill="{COLOURS[colour][0]}"/>')


def nexys_controls():
    f = Figure("nexys-controls", 960, 1172, "Nexys 4 DDR: the switches and buttons of the ND-120",
               "The board seen from above, with its 16 slide switches along the lower edge and the five push buttons "
               "and the red CPU RESET button on the right, and a list of what each one does.")

    # ---- the board ----
    top, bottom = 66, 388
    f.parts.append(f'<rect x="28" y="{top}" width="904" height="{bottom - top}" rx="10" fill="{PCB}" '
                   f'stroke="{PCB_EDGE}" stroke-width="2" filter="url(#sh)"/>')
    # plugs on the upper and left edge
    for x, w, name in ((250, 150, "USB: keyboard"), (560, 130, "VGA: screen")):
        f.parts.append(f'<rect x="{x}" y="{top - 6}" width="{w}" height="34" rx="4" fill="#CFD8DC" stroke="#37474F" stroke-width="1.5"/>')
        f.text(x + w / 2, top + 16, name, 13.5, "#1B2631", 600, "middle")
    for y, name in ((132, "USB: console and programming"), (184, "microSD: the boot disc")):
        f.parts.append(f'<rect x="22" y="{y}" width="30" height="30" rx="4" fill="#CFD8DC" stroke="#37474F" stroke-width="1.5"/>')
        f.text(62, y + 20, name, 13.5, WHITE, 600)

    # 7-segment display, 8 digits
    f.parts.append('<rect x="236" y="236" width="340" height="62" rx="5" fill="#101418" stroke="#37474F" stroke-width="1.5"/>')
    for i in range(8):
        x = 250 + i * 40 + (10 if i >= 4 else 0)
        f.parts.append(f'<path d="M{x} 248h18v19h-18zM{x} 267h18v19h-18z" fill="none" stroke="#FF5252" stroke-width="3.2" stroke-linejoin="round"/>')
    f.text(406, 226, "7-segment display", 13.5, WHITE, 600, "middle")

    # CPU RESET
    f.parts.append('<rect x="610" y="122" width="38" height="38" rx="5" fill="#ECEFF1" stroke="#37474F" stroke-width="1.5"/>'
                   '<circle cx="629" cy="141" r="12" fill="#D32F2F" stroke="#7F0000" stroke-width="1.5"/>')
    f.text(629, 180, "CPU RESET", 13.5, WHITE, 700, "middle")

    # the five push buttons, in a cross
    cx, cy, pitch = 780, 190, 50
    for letter, dx, dy in (("U", 0, -1), ("L", -1, 0), ("C", 0, 0), ("R", 1, 0), ("D", 0, 1)):
        x, y = cx + dx * pitch, cy + dy * pitch
        f.parts.append(f'<rect x="{x - 19}" y="{y - 19}" width="38" height="38" rx="5" fill="#ECEFF1" stroke="#37474F" stroke-width="1.5"/>'
                       f'<circle cx="{x}" cy="{y}" r="13" fill="{COLOURS["blue"][1]}"/>')
        f.text(x, y + 5, letter, 14, WHITE, 700, "middle")
    f.text(cx, cy + pitch + 42, "push buttons", 13.5, WHITE, 600, "middle")

    # LEDs and slide switches, switch 15 on the left
    f.text(40, 318, "LEDs", 13, WHITE, 600)
    for n in range(15, -1, -1):
        x = 96 + (15 - n) * 52
        f.parts.append(f'<rect x="{x - 5}" y="306" width="10" height="14" rx="2" fill="#FFF59D" stroke="#37474F" stroke-width="1"/>')
        f.parts.append(f'<rect x="{x - 15}" y="332" width="30" height="46" rx="4" fill="#263238" stroke="#101418" stroke-width="1.5"/>'
                       f'<rect x="{x - 9}" y="356" width="18" height="17" rx="2" fill="#ECEFF1"/>')
        chip(f, x - 17, 396, 34, str(n), COLOUR_OF[n])
    f.text(40, 362, "down", 13, WHITE, 600)
    f.text(28, 412, "switch", 13, "#455A64", 600)

    # ---- the slide switches ----
    y = 452
    f.text(28, y, "Slide switches", 18, weight=700)
    y += 14
    band(f, y, 28, "grey")
    for x, head in ((40, "Switch"), (120, "What it sets"), (360, "Down"), (640, "Up")):
        f.text(x, y + 19, head, 14, weight=700)
    y += 32
    for i, (label, colour, what, down, up) in enumerate(SWITCHES):
        if i % 2:
            f.parts.append(f'<rect x="28" y="{y - 2}" width="904" height="28" rx="4" fill="#F4F6F8"/>')
        chip(f, 40, y + 1, 66, label, colour)
        f.text(120, y + 17, what, 14, weight=600)
        f.text(360, y + 17, down, 14)
        if up is not None:
            f.text(640, y + 17, up, 14)
        y += 28

    # ---- the push buttons ----
    y += 30
    f.text(28, y, "Push buttons", 18, weight=700)
    y += 14
    band(f, y, 28, "grey")
    for x, head in ((40, "Button"), (200, "With switch 9 down"), (480, "With switch 9 up: a key of the ND panel *")):
        f.text(x, y + 19, head, 14, weight=700)
    y += 32
    for i, (label, colour, normal, panel) in enumerate(BUTTONS):
        if i % 2:
            f.parts.append(f'<rect x="28" y="{y - 2}" width="904" height="28" rx="4" fill="#F4F6F8"/>')
        chip(f, 40, y + 1, 110, label, colour)
        f.text(200, y + 17, normal, 14)
        f.text(480, y + 17, panel, 14, weight=600 if colour == "blue" else 400)
        y += 28

    y += 26
    f.text(28, y, "* Only in a build made with the option panel1834. Without it switches 9 and 10 and the four", 14, "#455A64")
    f.text(28, y + 20, "outer buttons do nothing, and the centre button always resets.", 14, "#455A64")
    return f


if __name__ == "__main__":
    run([nexys_controls], NEXYS, "eng/gen_figures.py")
