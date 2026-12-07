# Plan: bus-cycle signal pictures made from test runs (WaveDrom)

Next: commit the regenerated module doc pages for the bus terminator, the
bus test device, ND120_CORE, ND120_TOP and the BIF / ND3202D modules.

The converter, `make bus-cycles` / `make test-bus-cycles`, the bus test
device at IOX 1700 and the pages in [bus-cycles/index.md](bus-cycles/index.md)
are in place. What is left, in order:

## Phase 1 - finish what is open now

1. Commit the regenerated module doc pages (my modules only; the pages of
   other sessions' uncommitted work stay out).
2. The two runSim gates that never end (console golden, democore): find the
   cycle budget the golden was recorded with, give each gate an explicit
   `ND120_SCRIPT_BUDGET`, decide whether the DEBUG.BPUN pre-deposit notice
   belongs in the golden. Written up in `TODO.md`. Needs Ronny's call on the
   golden.
3. The sim/ latch-vs-FF golden traces that no longer match (`TODO.md`):
   bisect the RTL commits since cd9b94f7.

## Phase 2 - the cycles still missing from the diagrams

4. A CPU memory read and write answered by memory (only the time-out
   versions are drawn).
5. A semaphore (SEMRQ~) read-modify-write cycle.
6. The named-rule checks (point 4 of "How it works"): rules read from the
   cycle text, such as "BAPR~ low for 2 ticks", so a failure says what broke.

## Phase 3 - the real rig (Tang Nano 20K + LOKI)

7. Connect the ND-120 core to the rig top (`docs/design/nd120_tang20k_rig.v`
   in the LOKI repository is still a shell: every line tied idle).
8. Pull-ups on the Pico-to-Tang bus inputs, so a line the Pico is not yet
   driving reads idle instead of "asserted". (The BERROR~ wire on ball 85 is
   already in `fpga/tang-nano-20k/rig/wiredef.json`.)
9. The rig recorder: sample the bus pins in the Tang, dump the same tick CSV
   over the console, draw it with the same converter. Measure the Tang's free
   room first - it is nearly full.

## Goal

Document the ND-100 bus signals that pass between the ND-120 Verilog (on the
Tang Nano 20K) and LOKI (on the RP2350) **from what the tests actually record**,
never written by hand. One picture for each kind of bus cycle. Each picture is
checked by a unit test, so a wrong cycle fails instead of passing silently.

## Decisions (Ronny)

- Signals come from the **simulation first**. Later the real rig records the
  same pins, and the same converter draws them.
- The tests check the **text description** of each cycle, never the image.
- The generator, tests and pages live **in nd-120**. LOKI's docs link to them
  and name the firmware code that handles each cycle.

- The cycles come from a **simulation-only Verilog bus test device** (Ronny's
  choice), not from the C device models. The C models set the board's input
  pins directly and have no DMA (`Verilog/simDevices/NDBus.cpp:316`), so the
  device half of their cycles is not real.
  - The test device is built from `ND_BUS_SLAVE` (IOX) and
    `ND-BUS-DEVICES/DMA/circuit/ND_DMA_MASTER.v` (DMA), the same blocks the
    real floppy, SMD and Winchester devices use. It sits behind a define, so
    FPGA builds do not get it.
  - Its IOX registers are an address, a data word and a command.
  - An IOX write of the command makes it DMA-write 4 words, DMA-read them
    back and raise an interrupt, which also gives an IDENT cycle.
  - A short deposited test program drives it: IOX write, IOX read, start,
    wait for the interrupt, IDENT, read the status.
  - Its recorded cycles are the reference for LOKI on the rig.
  - Built: IOX 1700-1707 (no other device in `docs/device-address-map.md`
    uses it), interrupt level 10, ident code 77. Last in both the IDENT chain
    and the DMA grant chain. Enabled by `-DND120_BUS_TESTDEV`
    (`make probe-testdev` in `Verilog/sim`); unit test `make test-busdev`.
- A recording of a Verilog floppy/SMD boot is a later second check on real
  traffic.

## How it works

```mermaid
flowchart LR
    T["Simulation test<br/>(Verilator / iverilog)"] -->|"wave file (VCD / FST)<br/>or tick CSV"| C["Converter<br/>bus_wavedrom.py"]
    R["Later: Tang recorder<br/>on the real rig, over serial"] -->|"same tick CSV"| C
    C -->|"one WaveJSON text file<br/>per bus cycle"| J["cycle .json<br/>(text)"]
    J --> U["Unit test:<br/>compare with the<br/>expected .json"]
    J --> P["Docs site:<br/>WaveDrom draws it"]
```

1. **One signal list** for the C-plug lines (BD~ shown as a value bus, plus
   BAPR~ BDAP~ BINPUT~ BIOXE~ BINACK~ BDRY~ BERROR~ BMEM~ BREF~ BREQ~
   OUTGRANT~ OUTIDENT~ SEMRQ~), the same for the simulation and the rig.
2. **Converter** `Verilog/tests/bus_wavedrom.py`:
   - reads a wave file or a tick CSV;
   - cuts it into cycles at BAPR~ (or BREF~ or OUTGRANT~);
   - names each cycle: memory read/write, IOX read/write, IDENT, DMA read/write,
     refresh, timeout, semaphore;
   - writes WaveJSON, one character per clock tick.
3. **Hooks in the tests:** the tests that already run bus cycles write their
   wave file (first the LOKI probe, then the DMA and device tests, then the rig
   top once it exists). The converter runs after them in the same make target.
4. **Text checks:** for every cycle type, an expected `.json` is committed.
   - The test fails if a cycle type never happened, or if any line's edge
     pattern differs.
   - Changing an expected file is a deliberate change with a named reason in
     `TODO.md` or `BUGS.md`, never a quiet re-baseline.
   - A second check reads named rules from the same text (for example "BAPR~
     low for 2 ticks", "data 2 ticks before BIOXE~") so a failure says what
     broke.
5. **Pages:** the docs site draws the `.json` files with WaveDrom. Each page
   lists the signals and links to [nd-bus-interface-3202d.md](nd-bus-interface-3202d.md).
   The pictures are never edited by hand.
6. **The rig (later):** a small recorder in the Tang top samples the bus pins
   into block RAM on a trigger and dumps them over the console UART as the
   same tick CSV. Same converter, same expected files: board and simulation
   must agree, and where they do not, that is a finding.
