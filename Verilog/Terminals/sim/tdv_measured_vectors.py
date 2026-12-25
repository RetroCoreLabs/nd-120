#!/usr/bin/env python3
"""Turn the cases measured on the TDV 2200/9 S firmware into test vectors.

    python3 tdv_measured_vectors.py tdv_measured

reads tdv_measured/measured.json (the raw output of the measurement run kept
in that folder, same case layout as the shared spec's host-sequences.json)
and writes tdv_measured/tdv_measured_host.vec, which tdv_spec_host_tb.v runs
with +VEC=tdv_measured/tdv_measured_host.vec (make test-tdv-measured-host).

One line per case, as tdv_spec_vectors.py writes them:
    H <id> <ext_ctrl> <n bytes> <byte>... <n cells> (<row> <col> <char> <attr>)...
      <cursor row> <cursor col> <cursor shown> <n sent> <byte>...
A case with a key in it (Ctrl + CLEAR, keyboard code FB) is
    P <id> <ext_ctrl> <n bytes> <byte>... <n bytes after> <byte>... <n cells> ...
the bytes before the key, then the bytes after it.

No value is typed in here: every number comes from measured.json.
"""

import json
import os
import sys


def hex_bytes(s):
    return [b.lower() for b in s.split()]


def vectors(doc):
    lines = []
    for case in doc["cases"]:
        exp = case["expected"]
        tx = hex_bytes(case["hostBytes"])
        if len(tx) > 256:
            sys.exit("case %s: more than 256 bytes" % case["id"])
        head = ["H", case["id"], "1" if case["state"] == "B" else "0", str(len(tx))] + tx
        if "keyboardBytes" in case:
            if hex_bytes(case["keyboardBytes"]) != ["fb"]:
                sys.exit("case %s: only keyboard code FB is known here" % case["id"])
            after = hex_bytes(case.get("hostBytesAfter", ""))
            head[0] = "P"
            head += [str(len(after))] + after
        cells = []
        for c in exp["cells"]:
            cells += [str(c["row"]), str(c["col"]), c["char"].lower(), c["attr"].lower()]
        sent = hex_bytes(exp["terminalSent"])
        cur = exp["cursor"]
        lines.append(" ".join(
            head + [str(len(exp["cells"]))] + cells
            + [str(cur["row"]), str(cur["col"]), "1" if cur.get("shown", True) else "0"]
            + [str(len(sent))] + sent))
    return lines


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    folder = sys.argv[1]
    with open(os.path.join(folder, "measured.json"), encoding="utf-8") as f:
        doc = json.load(f)
    lines = vectors(doc)
    with open(os.path.join(folder, "tdv_measured_host.vec"), "w", newline="\n") as f:
        f.write("# Written by tdv_measured_vectors.py from measured.json - do not edit.\n")
        f.write("\n".join(lines) + "\n")
    print(f"tdv_measured_vectors: {len(lines)} cases")


if __name__ == "__main__":
    main()
