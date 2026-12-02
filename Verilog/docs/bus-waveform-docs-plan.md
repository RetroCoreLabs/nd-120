# Plan: bus-cycle signal pictures made from test runs (WaveDrom)

Next: the named-rule checks (point 4 below), then the rig recorder.

Done: the converter `Verilog/tests/bus_wavedrom.py`, `make bus-cycles` /
`make test-bus-cycles` in `Verilog/sim`, the text gate in `make test-full`,
and the simulation-only bus test device
(`Verilog/ND-BUS-DEVICES/BUS-TESTDEV/`, IOX 1700, level 10, ident 77) with
its driver `Verilog/sim/examples/bus_testdev_probe.py`. The generated pages
are in [bus-cycles/index.md](bus-cycles/index.md).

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

## Open

- Cycle types still never produced: a CPU memory read or write answered by
  memory (only the time-out version is recorded, from the C-device run), and
  a semaphore (SEMRQ~) cycle. Each needs a test that makes it happen.
- The rig recorder needs room in the Tang, which is nearly full; measure it
  before building it.
