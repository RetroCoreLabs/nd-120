"""What the scripts that draw the pictures of the site share: the colours, the parts of a picture, and
writing or checking the files. Only the standard library is used.

Every picture has its own light background, so it reads the same on the light and the dark page. Text is
at least 13 units high and at least 4.5:1 against what is behind it.

The master copy of this file is tools/figures/svg_figure.py in the repo-standards repository of
RetroCore Labs. A repository that draws pictures has an exact copy beside its own drawing script:
change the master first, then copy it.
"""
import math
import os
import sys
from html import escape

# name: (light fill, strong colour for borders, title bars and arrows)
COLOURS = {
    "blue": ("#E3F2FD", "#0D47A1"),
    "teal": ("#E0F7FA", "#006978"),
    "green": ("#E8F5E9", "#1B5E20"),
    "purple": ("#F3E5F5", "#6A1B9A"),
    "orange": ("#FFF3E0", "#B53D00"),
    "magenta": ("#FCE4EC", "#AD1457"),
    "red": ("#FFEBEE", "#B71C1C"),
    "grey": ("#ECEFF1", "#37474F"),
}
INK = "#1B2631"
SOFT = "#455A64"
SANS = "'Segoe UI',Roboto,'Helvetica Neue',Arial,sans-serif"
MONO = "'DejaVu Sans Mono',Consolas,Menlo,monospace"


class Figure:
    """One picture. Coordinates are in units of the view box; y grows downwards."""

    def __init__(self, name, width, height, title, description):
        self.name = name
        self.parts = [
            f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" '
            f'height="{height}" role="img" aria-labelledby="t d" font-family="{SANS}">',
            f'<title id="t">{escape(title)}</title>',
            f'<desc id="d">{escape(description)}</desc>',
            '<defs><linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/>'
            '<stop offset="1" stop-color="#F1F5F9"/></linearGradient>'
            '<filter id="sh" x="-5%" y="-10%" width="110%" height="130%"><feDropShadow dx="0" dy="2" '
            'stdDeviation="2.5" flood-color="#1B2631" flood-opacity="0.18"/></filter>']
        for key in COLOURS:
            self.parts.append(
                f'<marker id="a-{key}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" '
                f'orient="auto-start-reverse"><path d="M0 0L10 5L0 10z" fill="{COLOURS[key][1]}"/></marker>')
        self.parts.append("</defs>")
        self.parts.append(f'<rect x="1" y="1" width="{width - 2}" height="{height - 2}" rx="16" fill="url(#bg)" '
                          'stroke="#CFD8DC" stroke-width="1.5"/>')
        self.text(28, 40, title, 22, weight=700)

    def text(self, x, y, value, size=15, colour=INK, weight=400, anchor="start", mono=False):
        family = f' font-family="{MONO}"' if mono else ""
        self.parts.append(f'<text x="{x}" y="{y}" font-size="{size}" fill="{colour}" font-weight="{weight}" '
                          f'text-anchor="{anchor}"{family}>{escape(value)}</text>')

    def rect(self, x, y, w, h, colour, dashed=False, radius=8, shadow=False, fill=None):
        light, strong = COLOURS[colour]
        self.parts.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{radius}" fill="{fill or light}" '
                          f'stroke="{strong}" stroke-width="1.8"' + (' stroke-dasharray="7 5"' if dashed else "")
                          + (' filter="url(#sh)"' if shadow else "") + "/>")

    def card(self, x, y, w, h, colour, title, lines=(), size=14, mono=False, centre=False):
        """A box with a coloured title bar and lines of text under it."""
        strong = COLOURS[colour][1]
        need = 55 + (len(lines) - 1) * (size + 7) + 14
        if h < need:
            sys.exit(f"{self.name}: the box \"{title}\" is {h} high and needs {need}")
        self.rect(x, y, w, h, colour, shadow=True)
        self.parts.append(f'<path d="M{x} {y + 32}V{y + 8}a8 8 0 0 1 8 -8H{x + w - 8}a8 8 0 0 1 8 8V{y + 32}z" fill="{strong}"/>')
        self.text(x + w / 2, y + 22, title, 15, "#FFFFFF", 700, "middle")
        for i, line in enumerate(lines):
            place = x + w / 2 if centre else x + 13
            self.text(place, y + 55 + i * (size + 7), line, size, anchor="middle" if centre else "start", mono=mono)

    def arrow(self, points, colour, label=None, at=None, dashed=False, anchor="middle", both=False, size=13.5):
        """A line through the points with an arrow head at the end; the label stands at `at`."""
        strong = COLOURS[colour][1]
        path = "M" + "L".join(f"{x} {y}" for x, y in points)
        self.parts.append(f'<path d="{path}" fill="none" stroke="{strong}" stroke-width="2.6" stroke-linejoin="round" '
                          f'marker-end="url(#a-{colour})"' + (f' marker-start="url(#a-{colour})"' if both else "")
                          + (' stroke-dasharray="7 5"' if dashed else "") + "/>")
        if label:
            self.text(at[0], at[1], label, size, strong, 600, anchor)

    def number(self, x, y, value, colour):
        self.parts.append(f'<circle cx="{x}" cy="{y}" r="14" fill="{COLOURS[colour][1]}"/>')
        self.text(x, y + 5, str(value), 15, "#FFFFFF", 700, "middle")

    def cells(self, x, y, w, h, items, size=14):
        """Bytes in a row: items are (text, colour, width in cells)."""
        for value, colour, count in items:
            self.rect(x, y, w * count, h, colour, radius=3)
            self.text(x + w * count / 2, y + h / 2 + size * 0.36, value, size, anchor="middle", mono=True, weight=600)
            x += w * count

    def svg(self):
        return "\n".join(self.parts) + "\n</svg>\n"


def tall(lines, size=14):
    """The lowest height a card with this many lines may have."""
    return 55 + (max(lines, 1) - 1) * (size + 7) + 14


def step(f, x, y, w, h, colour, lines, n=None, size=14.5):
    """A plain box with lines of text in its middle, for a step or a state; n is its number."""
    f.rect(x, y, w, h, colour, shadow=True)
    first = y + h / 2 - (len(lines) - 1) * (size + 5) / 2 + size * 0.36
    for i, line in enumerate(lines):
        f.text(x + w / 2, round(first + i * (size + 5), 1), line, size, anchor="middle", weight=600 if i == 0 else 400)
    if n is not None:
        f.number(x, y, n, colour)


def ask(f, x, y, w, h, lines, size=14.5):
    """A question: an orange box with pointed ends."""
    light, strong = COLOURS["orange"]
    f.parts.append(f'<path d="M{x} {y + h / 2}L{x + 22} {y}H{x + w - 22}L{x + w} {y + h / 2}L{x + w - 22} {y + h}H{x + 22}z" '
                   f'fill="{light}" stroke="{strong}" stroke-width="1.8" stroke-linejoin="round" filter="url(#sh)"/>')
    first = y + h / 2 - (len(lines) - 1) * (size + 5) / 2 + size * 0.36
    for i, line in enumerate(lines):
        f.text(x + w / 2, round(first + i * (size + 5), 1), line, size, anchor="middle", weight=600)


def pins(f, x, y, w, h, colour):
    """The pins of a chip, on the left and right side of a box."""
    strong = COLOURS[colour][1]
    count = int(h // 26)
    gap = h / count
    for i in range(count):
        for px in (x - 9, x + w):
            f.parts.append(f'<rect x="{px}" y="{y + gap * (i + 0.5) - 4:.1f}" width="9" height="8" rx="1.5" fill="{strong}" opacity="0.55"/>')


def square(f, x, y, h, unit, levels, colour):
    """A digital signal: one level, 0 or 1, for each unit of time."""
    path = f"M{x} {y + (0 if levels[0] else h)}"
    for i, level in enumerate(levels):
        path += f"V{y + (0 if level else h)}H{x + unit * (i + 1):g}"
    f.parts.append(f'<path d="{path}" fill="none" stroke="{COLOURS[colour][1]}" stroke-width="2.4" stroke-linejoin="round"/>')


def board(name, title, description, hub, left, right, gap=46, side=258):
    """The parts of a board round the chip that joins them.

    hub is (colour, title, lines). A part is (colour, title, lines, links, down): links are (way, label, colour)
    to the hub, where the way is seen from the part ("both", "in" to the hub, "out" of the hub); down is
    (way, label) for a line to the next part under it, or None.
    """
    top = 72
    heights = [sum(tall(len(p[2])) for p in part) + gap * (len(part) - 1) for part in (left, right)]
    inner = max(heights)
    f = Figure(name, 960, top + inner + 28, title, description)
    hub_x, hub_w = 356, 248
    pins(f, hub_x, top, hub_w, inner, hub[0])
    f.card(hub_x, top, hub_w, inner, hub[0], hub[1])
    first = top + 32 + (inner - 32) / 2 - (len(hub[2]) - 1) * 12 + 5
    for i, line in enumerate(hub[2]):
        f.text(hub_x + hub_w / 2, first + i * 24, line, 15.5, anchor="middle")
    for part, x, high in ((left, 28, heights[0]), (right, 960 - 28 - side, heights[1])):
        room = gap + (inner - high) / max(len(part) - 1, 1) if len(part) > 1 else 0
        y = top
        for colour, name_, lines, links, down in part:
            h = tall(len(lines))
            f.card(x, round(y, 1), side, h, colour, name_, lines, centre=True)
            for i, (way, label, line_colour) in enumerate(links):
                ly = round(y + h * (i + 1) / (len(links) + 1), 1)
                near, far = (x + side, hub_x - 9) if x < hub_x else (x, hub_x + hub_w + 9)
                sign = 1 if far > near else -1
                start, end = (near, far - 4 * sign) if way == "in" else (far, near + 4 * sign)
                if way == "both":
                    start, end = near + 4 * sign, far - 4 * sign
                f.arrow([(start, ly), (end, ly)], line_colour or colour, both=way == "both")
                if label:
                    f.text((near + far) / 2, ly + (17 if len(links) > 1 else -9), label, 13, COLOURS[line_colour or colour][1], 600, "middle")
            if down:
                way, label = down
                a, b = round(y + h, 1), round(y + h + room, 1)
                line = [(x + side / 2, a + (4 if way == "both" else 0)), (x + side / 2, b - 4)]
                if way == "up":
                    line = [(x + side / 2, b), (x + side / 2, a + 4)]
                f.arrow(line, colour, both=way == "both")
                if label:
                    f.text(x + side / 2 + 12, (a + b) / 2 + 5, label, 13, COLOURS[colour][1], 600)
            y += h + room
    return f


def wave(f, x, y, w, h, colour, turns, steps=0, width=2.4):
    """A sound wave in the box x, y, w, h; with steps it is drawn as that many flat samples."""
    points = []
    count = steps or 80
    for i in range(count + (0 if steps else 1)):
        a = 2 * math.pi * turns * i / count
        level = y + h / 2 - h / 2 * (0.75 * math.sin(a) + 0.25 * math.sin(3 * a))
        points.append((x + w * i / count, level))
        if steps:
            points.append((x + w * (i + 1) / count, level))
    path = "M" + "L".join(f"{px:.1f} {py:.1f}" for px, py in points)
    f.parts.append(f'<path d="{path}" fill="none" stroke="{COLOURS[colour][1]}" stroke-width="{width}" stroke-linejoin="round"/>')


def plug(f, x, y, colour, label, note):
    """A round audio plug seen from the front."""
    strong = COLOURS[colour][1]
    f.parts.append(f'<circle cx="{x}" cy="{y}" r="30" fill="{COLOURS[colour][0]}" stroke="{strong}" stroke-width="2" filter="url(#sh)"/>'
                   f'<circle cx="{x}" cy="{y}" r="19" fill="#FFFFFF" stroke="{strong}" stroke-width="5"/>'
                   f'<circle cx="{x}" cy="{y}" r="6" fill="{strong}"/>')
    f.text(x, y + 52, label, 15, strong, 700, "middle")
    f.text(x, y + 71, note, 13.5, SOFT, 400, "middle")


def run(figures, folder, script):
    """Writes the pictures into the folder; with --check it only fails when a file is behind the script."""
    check = "--check" in sys.argv[1:]
    os.makedirs(folder, exist_ok=True)
    behind = []
    for draw in figures:
        figure = draw()
        path = os.path.join(folder, figure.name + ".svg")
        new = figure.svg()
        old = open(path, encoding="utf-8").read() if os.path.exists(path) else None
        if old == new:
            continue
        behind.append(figure.name)
        if not check:
            with open(path, "w", encoding="utf-8") as out:
                out.write(new)
    if check and behind:
        sys.exit("behind " + script + ": " + ", ".join(behind))
    print("pictures: %d, %s: %d" % (len(figures), "behind" if check else "written", len(behind)))
