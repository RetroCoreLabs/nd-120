#!/usr/bin/env python3
"""Turn the shared TDV 2200/9 S spec (JSON) into the vector files that
tdv_spec_tb.v reads.

The spec is the one every TDV 2200 emulator tests itself against (RetroTerm,
ndterm, RetroCore, this FPGA terminal). It lives in the RetroTermWeb
repository under spec/tdv2200/ - read its README.md first. Its values are
MEASURED by running the real 9 S firmware, not typed in.

    python3 tdv_spec_vectors.py <spec folder> <output folder>

Writes two files to the output folder:

  tdv_spec_keys.vec   one line per key case:
      K <id> <ext_ctrl> <n events> <event>... <n bytes> <byte>...
    an event is a 10-bit hex number: bit 9 = release, bit 8 = E0 prefix,
    bits 7:0 = the PS/2 set-2 scancode. The events are exactly what
    ps2_keyboard_tdv.v hands the decoder (prefixes already stripped).

  tdv_spec_host.vec   one line per host-sequence case:
      H <id> <ext_ctrl> <n bytes> <byte>... <n cells> (<row> <col> <char> <attr>)...
        <cursor row> <cursor col> <cursor shown> <n sent> <byte>...

Every value is copied from the JSON by this script; nothing is typed in by
hand except the PC key name -> PS/2 scancode table below, which is a
property of the PC keyboard, not of the TDV.

State A = Extended Control Off (factory), state B = Extended Control On (the
default on every board). The core has one bit for both set-up switches the
spec changes between A and B (Graphic Rendition and Extended Control), so
ext_ctrl = 1 for B and 0 for A.
"""

import json
import os
import sys

# ---------------------------------------------------------------------------
# PC key name (RetroCore HostKey name, as pc-keymap.json uses them) -> the
# PS/2 scan code set 2 events the key makes, as (scancode, extended).
#
# Set 2 is a fixed standard. The Nordic and OEM names are taken on a
# NORWEGIAN PC keyboard, because the core is tested with layout_no = 1 and
# RetroCore's front end turns a key into a HostKey by the character it types
# (HackerCorpLabs.Cli.Hosts.Sdl2/src/Sdl2KeyTranslation.cs maps the keycode
# for "ae" to NordicAE, "o-slash" to NordicOE, "a-ring" to NordicAA). So
# NordicOE is the key right of L (4C) and NordicAE the key right of that (52)
# on a Norwegian keyboard. NordicPipeSection, NordicAposAsterisk,
# NordicDiaeresis and NordicLessGreater follow RetroCore's EvdevKeyMap.cs
# positions (left of 1, right of the Ae key, right of Aa, left of Z).
# OemPlus/OemMinus/OemComma/OemPeriod are the keys that type + - , . on the
# Norwegian Windows layout (4E 4A 41 49).
# ---------------------------------------------------------------------------
SET2 = {
    "Back": [(0x66, 0)], "Tab": [(0x0D, 0)], "Return": [(0x5A, 0)],
    "Escape": [(0x76, 0)], "Space": [(0x29, 0)],
    "PageUp": [(0x7D, 1)], "PageDown": [(0x7A, 1)],
    "Home": [(0x6C, 1)], "End": [(0x69, 1)], "Insert": [(0x70, 1)],
    "Delete": [(0x71, 1)],
    "Left": [(0x6B, 1)], "Up": [(0x75, 1)], "Right": [(0x74, 1)],
    "Down": [(0x72, 1)],
    "D0": [(0x45, 0)], "D1": [(0x16, 0)], "D2": [(0x1E, 0)], "D3": [(0x26, 0)],
    "D4": [(0x25, 0)], "D5": [(0x2E, 0)], "D6": [(0x36, 0)], "D7": [(0x3D, 0)],
    "D8": [(0x3E, 0)], "D9": [(0x46, 0)],
    "A": [(0x1C, 0)], "B": [(0x32, 0)], "C": [(0x21, 0)], "D": [(0x23, 0)],
    "E": [(0x24, 0)], "F": [(0x2B, 0)], "G": [(0x34, 0)], "H": [(0x33, 0)],
    "I": [(0x43, 0)], "J": [(0x3B, 0)], "K": [(0x42, 0)], "L": [(0x4B, 0)],
    "M": [(0x3A, 0)], "N": [(0x31, 0)], "O": [(0x44, 0)], "P": [(0x4D, 0)],
    "Q": [(0x15, 0)], "R": [(0x2D, 0)], "S": [(0x1B, 0)], "T": [(0x2C, 0)],
    "U": [(0x3C, 0)], "V": [(0x2A, 0)], "W": [(0x1D, 0)], "X": [(0x22, 0)],
    "Y": [(0x35, 0)], "Z": [(0x1A, 0)],
    # The keypad, no E0: these run with Num Lock ON, the state the core's
    # ps2_decoder_tdv.v starts in, so they send the 4580 keypad digits the
    # spec expects. With Num Lock off the same codes are arrows (2026-12-07).
    "NumPad0": [(0x70, 0)], "NumPad1": [(0x69, 0)], "NumPad2": [(0x72, 0)],
    "NumPad3": [(0x7A, 0)], "NumPad4": [(0x6B, 0)], "NumPad5": [(0x73, 0)],
    "NumPad6": [(0x74, 0)], "NumPad7": [(0x6C, 0)], "NumPad8": [(0x75, 0)],
    "NumPad9": [(0x7D, 0)], "Subtract": [(0x7B, 0)], "Decimal": [(0x71, 0)],
    "NumPadEnter": [(0x5A, 1)],
    "F1": [(0x05, 0)], "F2": [(0x06, 0)], "F3": [(0x04, 0)], "F4": [(0x0C, 0)],
    "F5": [(0x03, 0)], "F6": [(0x0B, 0)], "F7": [(0x83, 0)], "F8": [(0x0A, 0)],
    "F9": [(0x01, 0)], "F10": [(0x09, 0)], "F11": [(0x78, 0)], "F12": [(0x07, 0)],
    "OemPlus": [(0x4E, 0)], "OemComma": [(0x41, 0)], "OemMinus": [(0x4A, 0)],
    "OemPeriod": [(0x49, 0)],
    "NordicAA": [(0x54, 0)], "NordicAE": [(0x52, 0)], "NordicOE": [(0x4C, 0)],
    "NordicDiaeresis": [(0x5B, 0)], "NordicAposAsterisk": [(0x5D, 0)],
    "NordicPipeSection": [(0x0E, 0)], "NordicLessGreater": [(0x61, 0)],
    "CapsLock": [(0x58, 0)], "Scroll": [(0x7E, 0)], "LWin": [(0x1F, 1)],
}

SC_LSHIFT = (0x12, 0)
SC_CTRL = (0x14, 0)
SC_ALT = (0x11, 0)


def pc_events(name):
    """Make and break events for one PC key, as the framer delivers them."""
    if name == "Pause":
        # Pause sends E1 14 77 E1 F0 14 F0 77 and has no break code of its
        # own. ps2_keyboard_tdv.v knows only the E0 and F0 prefixes, so it
        # hands the decoder E1 as a plain code: E1, 14, 77, E1, 14 up, 77 up.
        return [(0xE1, 0, 0), (0x14, 0, 0), (0x77, 0, 0),
                (0xE1, 0, 0), (0x14, 0, 1), (0x77, 0, 1)]
    if name not in SET2:
        raise SystemExit(f"tdv_spec_vectors: no PS/2 scancode for PC key {name!r}")
    ev = []
    for code, ext in SET2[name]:
        ev.append((code, ext, 0))
    for code, ext in SET2[name]:
        ev.append((code, ext, 1))
    return ev


def tap(key):
    return [(key[0], key[1], 0), (key[0], key[1], 1)]


def ev_hex(e):
    code, ext, rel = e
    return "%03x" % ((rel << 9) | (ext << 8) | code)


def hex_bytes(s):
    if s is None or s == "":
        return []
    return [b.lower() for b in s.split()]


def key_vectors(keys, keymap):
    by_pos = {k["position"]: k for k in keys["keys"]}
    lines = []
    # PC keys whose Ctrl form is a separate entry with no 4580 modifier
    # (Ctrl+Tab = F47): Ctrl there picks another key.
    ctrl_reached = set()
    for entry in keymap["keys"]:
        if (entry["pcModifiers"].strip().lower() == "ctrl"
                and not entry["positionModifiers"].strip()):
            ctrl_reached.add(entry["pcKey"].split("/")[0])
    for entry in keymap["keys"]:
        pc = entry["pcKey"].split("/")[0]
        pc_mods = [m for m in entry["pcModifiers"].replace("+", " ").split() if m]
        pos_mods = entry["positionModifiers"].strip().lower()
        pos = entry["position"]
        name = (("+".join(pc_mods) + "+") if pc_mods else "") + pc
        if pos not in by_pos:
            # CAPS (E0) and LOCK (C0) are not in the ROM key table; they are
            # the caps and lock modifiers of every other case below.
            continue
        for case in by_pos[pos]["cases"]:
            mods = case["modifiers"]
            if pos_mods and mods.split("+")[0] != pos_mods:
                # e.g. Ctrl+F11 = G53 with Ctrl: only the Ctrl cases apply.
                continue
            if (not pos_mods and "ctrl" in mods.split("+")
                    and any(m.lower() == "ctrl" for m in pc_mods)):
                # e.g. Ctrl+Tab = F47 (spec 1.1.0): Ctrl is the way to the
                # key, not the 4580 CTRL modifier, so the key's own Ctrl
                # cases cannot be reached from the PC keyboard.
                continue
            if (not pc_mods and "ctrl" in mods.split("+")
                    and pc in ctrl_reached):
                # PC Tab = A49, but PC Ctrl+Tab is its own entry (F47), so
                # A49's Ctrl cases are not what Ctrl+Tab does.
                continue
            held = []
            pre = []
            if mods in ("shift", "ctrl+shift"):
                held.append(SC_LSHIFT)
            if mods in ("ctrl", "ctrl+shift"):
                held.append(SC_CTRL)
            if mods == "lock":
                pre += tap(SET2["Scroll"][0])
            if mods == "caps":
                pre += tap(SET2["CapsLock"][0])
            for m in pc_mods:
                if m.lower() == "alt":
                    held.append(SC_ALT)
                elif m.lower() == "ctrl":
                    if SC_CTRL not in held:
                        held.append(SC_CTRL)
                else:
                    raise SystemExit(f"tdv_spec_vectors: PC modifier {m!r} not known")
            events = list(pre)
            for h in held:
                events.append((h[0], h[1], 0))
            events += pc_events(pc)
            for h in reversed(held):
                events.append((h[0], h[1], 1))
            want = hex_bytes(case["hostBytes"])
            if mods == "caps":
                want = hex_bytes(case.get("capsKeyHostBytes")) + want
            cid = f"{name}:{pos}:{case['state']}:{mods}"
            ext = 1 if case["state"] == "B" else 0
            lines.append(" ".join(
                ["K", cid, str(ext), str(len(events))] + [ev_hex(e) for e in events]
                + [str(len(want))] + want))
    return lines


def host_vectors(host):
    lines = []
    for case in host["cases"]:
        exp = case["expected"]
        tx = hex_bytes(case["hostBytes"])
        cells = []
        for c in exp["cells"]:
            cells += [str(c["row"]), str(c["col"]), c["char"].lower(), c["attr"].lower()]
        sent = hex_bytes(exp["terminalSent"])
        cur = exp["cursor"]
        ext = 1 if case["state"] == "B" else 0
        lines.append(" ".join(
            ["H", case["id"], str(ext), str(len(tx))] + tx
            + [str(len(exp["cells"]))] + cells
            + [str(cur["row"]), str(cur["col"]), "1" if cur.get("shown", True) else "0"]
            + [str(len(sent))] + sent))
    return lines


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    spec, out = sys.argv[1], sys.argv[2]
    with open(os.path.join(spec, "keys.json"), encoding="utf-8") as f:
        keys = json.load(f)
    with open(os.path.join(spec, "pc-keymap.json"), encoding="utf-8") as f:
        keymap = json.load(f)
    with open(os.path.join(spec, "host-sequences.json"), encoding="utf-8") as f:
        host = json.load(f)
    for doc in (keys, keymap, host):
        # 1.1.0 changed only pc-keymap.json (Tab = A49, Ctrl+Tab = F47,
        # Backspace = E14); its layout is the same as 1.0.0.
        if doc.get("specVersion") not in ("1.0.0", "1.1.0"):
            raise SystemExit(f"tdv_spec_vectors: {doc.get('file')} is spec version "
                             f"{doc.get('specVersion')}, this script reads 1.0.0 and 1.1.0")
    # The cleared screen the spec starts every host case from.
    for st, cl in host["clearedScreen"].items():
        if cl["otherCells"]:
            raise SystemExit("tdv_spec_vectors: cleared screen with other cells not handled")
    os.makedirs(out, exist_ok=True)
    head = (f"# generated by tdv_spec_vectors.py from the TDV 2200/9 S spec "
            f"version {keys['specVersion']} (RetroCore commit {keys['retroCoreCommit']}, "
            f"key map commit {keymap['retroCoreCommit']}) - do not edit\n")
    k = key_vectors(keys, keymap)
    h = host_vectors(host)
    with open(os.path.join(out, "tdv_spec_keys.vec"), "w", newline="\n") as f:
        f.write(head + "\n".join(k) + "\n")
    with open(os.path.join(out, "tdv_spec_host.vec"), "w", newline="\n") as f:
        f.write(head + "\n".join(h) + "\n")
    print(f"tdv_spec_vectors: {len(k)} key cases, {len(h)} host cases")


if __name__ == "__main__":
    main()
