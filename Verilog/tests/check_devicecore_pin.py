#!/usr/bin/env python3
"""NDDeviceCore pin gate - a heavy (make test-full) gate.

The portable C device cores live in ONE shared repository, NDDeviceCore.
Two repositories carry it as a git submodule:
  - nd-120 at Verilog/ND-BUS-DEVICES/portable (the cores the Verilog
    devices are proven against), and
  - LOKI at lib/NDDeviceCore (the cores the RP2350 card firmware runs).

Ronny's decision for the LOKI real-CPU test plan
(Verilog/docs/loki-pio-real-cpu-test-plan.md, section 8, item 3): both
repositories are pinned to the SAME NDDeviceCore commit, and nd-120 has a
check that fails when the two pins differ. This is that check. Without it
the two sides can each pass their own tests against different cores and
nobody notices until a LOKI card meets a real CPU.

What is compared: the COMMITTED pin (the gitlink in HEAD) of both
repositories - not what happens to be checked out in either submodule
folder, which another session may have moved without committing.

Where LOKI is: the setting ND120_LOKI_DIR (local.mk, written by
python3 configure.py --set ND120_LOKI_DIR=<LOKI checkout>), or the
environment variable of the same name. Not set, or not a LOKI checkout:
the gate FAILS and says so - a heavy run that cannot compare must not
look like a run that compared.

Usage:    python3 check_devicecore_pin.py
Verdict:  TB_RESULT: PASS (both pins named), or TB_RESULT: FAIL <reason>
Exit:     0 on pass, 1 otherwise.
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ND120_ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, ND120_ROOT)
import configure  # noqa: E402  (the repository's own settings reader)

ND120_SUBMODULE = "Verilog/ND-BUS-DEVICES/portable"
LOKI_SUBMODULE = "lib/NDDeviceCore"


def fail(reason):
    print("TB_RESULT: FAIL %s" % reason)
    sys.exit(1)


def committed_pin(repo, path):
    """The commit the repository's HEAD pins the submodule at `path` to."""
    try:
        out = subprocess.run(["git", "-C", repo, "ls-tree", "HEAD", path],
                             capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as e:
        fail("cannot read the pin of %s in %s: %s" % (path, repo, e))
    # "160000 commit <sha>\t<path>" - mode 160000 is a submodule (gitlink)
    parts = out.split()
    if len(parts) < 3 or parts[0] != "160000" or parts[1] != "commit":
        fail("%s in %s is not a submodule (git ls-tree said: %r)" % (path, repo, out.strip()))
    return parts[2]


def main():
    loki = configure.setting_path("ND120_LOKI_DIR")
    if not loki:
        fail("ND120_LOKI_DIR is not set - run: python3 configure.py --set "
             "ND120_LOKI_DIR=<the LOKI checkout>")
    if not os.path.isdir(os.path.join(loki, LOKI_SUBMODULE)):
        fail("ND120_LOKI_DIR=%s has no %s - not a LOKI checkout" % (loki, LOKI_SUBMODULE))

    ours = committed_pin(ND120_ROOT, ND120_SUBMODULE)
    theirs = committed_pin(loki, LOKI_SUBMODULE)
    print("nd-120 %s -> %s" % (ND120_SUBMODULE, ours))
    print("LOKI   %s -> %s" % (LOKI_SUBMODULE, theirs))
    if ours != theirs:
        fail("NDDeviceCore pins differ: move both to the same commit "
             "(the newest, per the test plan) before running the tests")
    print("TB_RESULT: PASS (both pinned to %s)" % ours[:7])
    return 0


if __name__ == "__main__":
    sys.exit(main())
