# Plan: LOKI's PIO bus engine as a card on the simulated ND-120 bus

STATUS: plan only. Nothing here is built yet.

## Goal

Run LOKI's real bus code - the eight PIO programs in `src/bus/nd_bus_engine.pio`
(as `pioasm` assembles them) and the real C driver `src/bus/nd_bus_pio.c` -
as a card on the ND-120's bus inside the Verilator simulation. The IOX,
IDENT and DMA cycles the card has to answer then come from the real CPU RTL,
not from the hand-written CPU / bus control / memory model in LOKI's
`test/host/test_pio_bus.c`.

LOKI is the sibling repository `LOKI` (RetroCoreLabs/LOKI). It is NOT a
submodule of nd-120; it is found through a local setting (section 5).

What this test can prove: the PIO programs and the driver work against the
ND-120 CPU board's bus logic as modelled in this repository. What it cannot
prove: anything about analogue timing on a real backplane. The card's chips
are modelled with no delay at first (section 2).

Notation: ND values (addresses, IOX numbers, ident codes, RAM words) are
octal. Paths are repository-relative. A claim marked UNVERIFIED has not been
read in code or measured; it is the first thing to check at that milestone.

## 1. Which simulation top, and where the card attaches

**Top: `Verilog/runSim` (`Run120.cpp` driving `ND120_TOP`), as a new build
option `LOKI_PIO=1`.** Not `Verilog/sim/` (that one is for waveforms of the
boot) and not the seam gate `ND-BUS-DEVICES/BUS-IF/gate/` (that one has no
CPU: its top is `ND_BUS_SLAVE.v` alone, `gate/Makefile` line `--top-module
ND_BUS_SLAVE`).

runSim already hosts C code that acts as a bus card, both as slave and as
DMA master, against the real CPU RTL:

- the C device model bus, `simDevices/NDBus.cpp:82` `proccess_bif_signal()`,
  called once per half clock from the main loop (`runSim/Run120.cpp:716`);
- the C bus master `simDevices/NDCoreShim.cpp` used by `make test-demodma`
  (`Verilog/Makefile:342`). Its header (`simDevices/NDCoreShim.h`) records the
  direction map, checked against `ND120_TOP.v`.

**The bus as `ND120_TOP` shows it** (`ND120_TOP.v:74-106`, only under
`VERILATOR_SIM`; the FPGA build ties them off at `ND120_TOP.v:193-217`):

| Card drives (top INPUTS) | Card reads (top OUTPUTS) |
|---|---|
| `BD_23_0_n_IN[23:0]` | `BD_23_0_n_OUT[23:0]` (the CPU board's drive only) |
| `BAPR_n_IN`, `BDAP_n_IN`, `BDRY_n_IN`, `BINPUT_n_IN` | `BAPR_n_OUT`, `BDAP_n_OUT`, `BDRY_n_OUT`, `BINPUT_n_OUT` |
| `BREQ_n` | `BMEM_n`, `BIOXE_n`, `BINACK_n`, `BERROR_n`, `BREF_n`, `MCL` |
| `BINT10_n`..`BINT13_n` | `OUTGRANT_n` (= the card's INGRANT~), `OUTIDENT_n` (= the card's INIDENT~) |

All levels are bus levels: active low, 1 = released.

**Who drives what, and how "tri-state" works here.** There is no `z` on
these ports. Every driver produces a level where 1 = not driving, and the
bus is the AND of all of them (wired-AND of open-collector lines):

- Inside the RTL the merge is already done for the internal devices:
  `ND120_CORE.v:1234` ANDs `BD_23_0_n_IN` with every internal device's BD,
  `ND120_CORE.v:1293` does the same for BDRY.
- `BD_23_0_n_OUT` is the CPU board's drive alone (`ND3202D.v:748`), not the
  merged bus. The card must therefore see `bus_BD = BD_23_0_n_OUT AND
  card_BD`, computed in the harness - the same for BAPR, BDAP, BDRY, BINPUT.
- **Conflict found:** `NDBus.cpp` writes `top->BD_23_0_n_IN`, `BDRY_n_IN`,
  `BINPUT_n_IN` (lines 180-298) and `BINT10_n..BINT13_n` (lines 361-370)
  directly, every half clock. A second driver that also assigns these ports
  would be overwritten. The LOKI build must give every driver its own
  variable and assign the AND to the top input once per half clock. Milestone
  M1 makes that change and proves the existing gates still pass with it.
- No other DMA master and no Verilog device may be in the build: build with
  `VERILOG_TAPE=0` (so no Verilog device or Verilog DMA master is
  elaborated) and check it with the existing `make verify-devicecore-c-only`
  (`Verilog/Makefile:293`). `LOKI_PIO=1` together with `DEVICECORE=1`
  (the NDCoreShim master on the same `BREQ_n`) stops the build with
  `$(error)`, the same way `DEVICECORE_FLOPPY` refuses `VERILOG_TAPE=1`
  (`runSim/Makefile`, the `DEVICECORE_FLOPPY` block).

The daisy chains: the CPU is first. Its `OUTGRANT_n` / `OUTIDENT_n` go to the
card's INGRANT~ / INIDENT~. Nothing sits behind the card, so the card's own
OUTGRANT~ / OUTIDENT~ go nowhere, but the harness records them (a search the
card passes on must not be answered by it too).

## 2. LOKI's board between the PIO pins and the bus

The chips: input latches U1-U3 (74LVC574, clocked by BAPR~ XOR CAP_STROBE
through U19), output latches U7-U9, BD drivers U4/U5 (74LVT16245, master
enable `/BD_OE_BUS`), the interrupt / config latch U16 (BINT10-13, CAP_STROBE),
the daisy-chain gates (74AHCT125, `OE_DAISY_GRANT` / `OE_DAISY_IDENT`), the
74LVC14 receivers in front of the sniff pins, and the inverter + MOSFET
strobe drivers. Pin numbers: `src/hal/rp2350-card/nd_bus_pins.h:78-298`.

Two existing models:

**A. `Verilog/fpga/tang-nano-20k/rig/nd120_rig_card.v`.** Models U1-U3,
U7-U9, U16 and the receivers. But it is the glue for the bring-up RIG, where
a real Pico talks to the Tang over wires:
- it re-samples every Pico wire into the CPU clock with two flops (header,
  "Into the CPU clock"; `s_bapr`, `s_bdry`, ... at lines ~129-150). The real
  card has no such flops; this adds two CPU clocks to every card answer;
- it turns CAP_STROBE into a toggle seen by the CPU clock (header) - again a
  rig measure, not the card;
- it has NO daisy-chain gates: `OE_DAISY_GRANT` / `OE_DAISY_IDENT` are not
  ports; INGRANT~ / INIDENT~ are only sniffed (lines 202-203). The card's
  blocking of the IDENT chain (`NDB_SM_ICHAIN`) could not be tested with it.

**B. The chip models inside `test_pio_bus.c`.** Timed in picoseconds with
min/max datasheet delays (`test_pio_bus.c:63-76`) and set-up / hold checks,
including the daisy gates (U14, U14I). But they are woven into one static
world `W` and one event queue together with LOKI's own CPU, bus control unit
and memory models (`test_pio_bus.c:153-263`) - the very models this test is
meant to replace. They cannot be linked on their own today.

**Recommendation: a third, small board model in C++ in the runSim harness
(`simDevices/LokiBoard.cpp`), with zero delay, built from the chip list
above, checked line by line against LOKI's `docs/BUS-INTERFACE-HW.md`, and
evaluated once per PIO clock.** (The rig model's header cites LOKI's
`docs/design/BUS-GLUE-LOGIC.md`; that file is not in LOKI's tracked files
today, so it cannot be the reference.) Reasons:
- it must run at the PIO clock (150 MHz), not the CPU clock, because the PIO
  makes pulses a few ns wide on LE_OUT / LE_INT; Verilog in this harness is
  only evaluated per CPU half clock;
- it must have the daisy gates, which model A lacks, and must not have the
  rig's resynchronising flops, which model A has;
- model B cannot be reused without changing LOKI.

The timed model B stays the place where set-up and hold are proven. This
test proves the protocol against the real CPU. A later step (M7) can bring
model B's delays in - only if LOKI splits its board model into its own file
(an open question for Ronny, section 7).

The zero-delay board still checks, at every PIO clock: BD never driven by
the card while the CPU drives a different value at a time the protocol says
the CPU owns BD; DBUS never driven by the PIO and a latch, or by two latches
(the same rules as `test_pio_bus.c:774` and `:842`). A violation prints a
`LOKI_VIOLATION:` line and fails the run.

## 3. Clocking

- **PIO clock: 150 MHz**, one cycle = 6667 ps (`test_pio_bus.c:54`
  `T_CLK`). LOKI requires exactly this: "The system clock must be 150 MHz.
  Every delay is counted in cycles" (`docs/PIO-BUS-ENGINE.md:268`).
  `pio_sim` models no clock dividers (`pio_sim.h:23`).
- **CPU clock in the sim has no real time.** Each pass of the runSim loop
  flips `top->sysclk` once (`Run120.cpp:713`), so one CPU clock = two passes.
  The harness must give it a time: a setting `LOKI_CPU_PS` (picoseconds per
  CPU clock). Default proposal: 49383 ps (20.25 MHz, the Tang `fast20`
  variant that boots SINTRAN, `Verilog/docs/nd120-facts.md:122`), the board
  LOKI will meet on the rig. Second run: 148148 ps (6.75 MHz, the Tang
  default). Which clock is "right" is an open question (section 7).
- **Stepping:** a picosecond counter. After each `top->eval()` and sysclk
  flip, the harness runs `pio_sim_clock()` (`pio_sim.h:140`) for every PIO
  edge that falls before the next CPU half-clock edge (about 3.7 PIO cycles
  per half clock at 20.25 MHz; the remainder carries over, so the ratio
  stays exact over time). Before each PIO cycle: board model evaluated from
  the current pin levels and the current bus levels, then `pads` built from
  the receiver outputs and DBUS. After the PIO cycles: the card's bus drives
  are ANDed into the top inputs for the next eval.
- **The driver** (`nd_bus_pio_poll`, `nd_bus_pio.h:95`) is called every N
  PIO cycles, as `test_pio_bus.c:1382-1395` does (default 30; LOKI's own
  test also uses 8 and a seeded choice, `test_pio_bus.c:1736`, `:2070`). The
  gate runs at least two values of N.
- **The input synchroniser:** `pio_sim` has it built in. `sync_stages = 2`
  is the default (`pio_sim.c:23`) and means an instruction in cycle n sees a
  pin as it was at the edge that began cycle n-1 (`pio_sim.h:30-33`). The
  harness only has to keep feeding the pads every PIO cycle; it adds no
  synchroniser of its own. The gate also runs `sync_stages = 3` once, as
  LOKI does, to show nothing depends on one cycle.
- **Quantisation, stated:** the CPU RTL only sees the card's lines at its
  half-clock edges (about 24.7 ns apart at 20.25 MHz). The CPU board's own
  receivers synchronise the bus inputs anyway (`BIF_BCTL_SYNC_8`), so this
  matches what the RTL does with an asynchronous input, but it is coarser
  than the real board.

## 4. The test program and pass criteria

**The device behind the driver: NDDeviceCore's `nd_demo_dma`** (IOX 0500-0507,
ident 077, level 11, `ND-BUS-DEVICES/portable/include/nd_demo_dma.h:50`).
It is the one existing core that has IOX read and write, DMA master read and
write, an interrupt and an IDENT answer in one device - exactly the three
cycle kinds this test is for - and `make test-demodma` already knows its
register map and its expected results (`Verilog/Makefile:326-365`).

Its DMA engine gets LOKI's DMA HAL, `nd_bus_pio_dma_hal()`
(`nd_bus_pio.h:101`), in place of NDCoreShim's. The `nd_device` to
`nd_bus_slave_dev` adapter is LOKI's `src/bus/nd_devices.c:569`
(`nd_devices_bus_slave_dev()`). UNVERIFIED: that `nd_devices.c` compiles on
the host without firmware headers; if not, the harness carries a small
adapter of its own (decided at M3).

The two NDDeviceCore copies differ: LOKI's `lib/NDDeviceCore` and nd-120's
`ND-BUS-DEVICES/portable` are at different commits (measured: e25f64a and
dd41941). Their `nd_bus_hal.h` is byte-identical today. Which copy the gate
compiles is an open question (section 7).

**The CPU side, in three parts:**

1. **IOX (milestone M3):** the OPCOM script of `make test-demodma`
   (`Verilog/Makefile:351`) unchanged: OPCOM `IO/` commands make the
   microcode run real IOX cycles. Write 4 words to 010000, read back.
2. **DMA (M4):** the same script - the core's GO command starts 8 DMA words
   through LOKI's PIO engine.
3. **IDENT (M5):** OPCOM cannot run IDENT. A short program, hand-assembled
   by a new `Verilog/tests/gen_loki_prog.py` in the style of
   `tests/gen_democore_img.py`, deposited with OPCOM and started with `!`:
   set up the device with IOX, start a DMA block with interrupt enabled, poll
   status until done, run `IDENT PL11`, store A in a marker word, `WAIT`.
   UNVERIFIED: (a) the opcode of `IDENT PL11`; (b) that IDENT works with the
   interrupt system off. Both are read from the ND-100 reference manual
   before writing the generator. A second variant (M6) takes the real
   interrupt path: level-11 handler, PIE bit 11, ION.

**Pass criteria (all must hold; a missing line is a FAIL):**

- `[binload] RAM check @010000: 042525 042724 042127 042326` (the pattern
  test-demodma already proves for the shim master);
- `0502IO/000126` (the read-back checksum);
- the IDENT marker word = 000077;
- LOKI driver counters from `nd_bus_pio_get_stats()` (`nd_bus_pio.h:103`),
  printed at the end and compared exactly: `iox_answered` = the number of
  IOX commands in the script, `ident_answered` = 1, `dma_words` = 8, and
  `dma_berror`, `dma_stuck`, `stale_cycles`, `cmd_timeouts`,
  `script_aborts` all 0;
- `pio_sim.error` NULL (an unmodelled PIO instruction stops the run, it
  never silently does nothing - `pio_sim.h:24-26`);
- zero `LOKI_VIOLATION:` lines; no CPU bus timeout (`BERROR_n` never low,
  no `IIC` on the console);
- the harness prints `TB_RESULT: PASS` only when all of the above held,
  `TB_RESULT: FAIL <reason>` otherwise, and ends itself on either; a cycle
  budget (`ND120_MAX_CNT`) ends a run that never finishes with a FAIL.

**Negative control (must FAIL):** the same run with the driver never
polled, and the same run with the IDENT chain gate forced open. A gate that
cannot fail proves nothing.

## 5. Build

**Where:** `Verilog/runSim/Makefile`, new block `LOKI_PIO=1` next to the
`DEVICECORE` block (`runSim/Makefile:169-230`), and a target
`test-loki-pio` in `Verilog/Makefile` next to `test-demodma`.

**Finding LOKI.** Measured on the development machine: `ND_REPOS` in
`local.mk` names the folder with ND110Compile and friends, and LOKI is NOT
in it (no `LOKI` and no `NDModulE` folder there). So `ND_REPOS/LOKI` cannot
be assumed. What `configure.py` supports today:
- settings are a fixed list `SETTINGS` (`configure.py:100-158`); names must
  match `ND120_*` or `ND_REPOS` (`configure.py:162`); `--set NAME=value`
  works for any listed name;
- auto-detection exists only for some settings (`DETECT`,
  `configure.py:460-467`); `detect_nd_repos` looks for sibling folders
  (`configure.py:449`);
- `paths.mk` exports only the names in `ND120_VARS` (`paths.mk:49-52`).

Change: a new setting **`ND120_LOKI_DIR`** ("the LOKI checkout"), kind
`dir`, asked only when missing, required for `test-loki-pio` only. Detection:
`$ND_REPOS/LOKI` if it exists, else ask. Added to `SETTINGS`, to
`ND120_VARS` in `paths.mk`, to `local.mk.example`, and to
`Verilog/docs/build-defines.md`. The target's first recipe line is
`$(call nd120_require,ND120_LOKI_DIR ND120_PIOASM,make test-loki-pio)`,
which stops with a message naming the setting.

**pioasm.** LOKI's CMake looks in `~/.pico-sdk/tools/*/pioasm`, newest
first, or `-DNDM_PIOASM=` (`test/host/CMakeLists.txt:211-218`) - and
without it LEAVES THE TEST OUT WITH A WARNING (`CMakeLists.txt:239-241`).
nd-120 must not copy that: a missing `pioasm` stops `test-loki-pio` with an
error. Measured: the pico-sdk tools exist on the Windows side
(`%USERPROFILE%/.pico-sdk/tools/2.3.0/pioasm/pioasm.exe`, also 1.5.1, 2.0.0);
WSL `Ubuntu` has no `~/.pico-sdk` and no `pioasm` on PATH. So a second new
setting **`ND120_PIOASM`** (kind `tool`), auto-detected like LOKI's hints. A
Windows `pioasm.exe` from WSL runs through interop, with Windows paths for
its file arguments (`nd120_winpath`). UNVERIFIED: that interop run works for
pioasm; checked at M2.

**Sources compiled into the Verilated binary:** from LOKI -
`test/host/pio_sim.c`, `src/bus/nd_bus_pio.c`, `nd_bus_slave.c`,
`nd_bus_ident_gate.c`, `nd_intmap.c` (the same list as LOKI's
`CMakeLists.txt:229-234`), include dirs `src/bus`, `src/hal/rp2350-card`,
`test/host`, and the generated `nd_bus_engine.pio.h` (written to the
runSim `obj_dir`, never into either checkout). From nd-120 - the new
`simDevices/LokiBoard.cpp` and `simDevices/LokiCard.cpp` (PIO set-up,
stepping, `nd_bus_pio_ll` callbacks, checks).

**PIO set-up drift (risk).** The state-machine configuration (pins,
side-set, wrap, which block) is written out twice in LOKI already: in
`test_pio_bus.c:1134` `pio_setup()` and in
`src/hal/rp2350-card/nd_bus_pio_hw.c`. A third copy in nd-120 would drift.
Preferred: LOKI moves `pio_setup()` into a file of its own that both its
test and this harness compile (needs Ronny's yes, section 7). Until then
the harness copies it, with a check at start-up that compares its pin
numbers to `nd_bus_pins.h` and the block size (`pio_sim_block_instructions`
<= 32).

**Registration.** This is a CPU-level system gate (compile + boot +
script), like `test-demodma` and `test-democore`, not a unit testbench. It
goes into `make test-full` (`Verilog/Makefile:120-135`), not into the fast
`tests/run_all_tests.sh` registry. If `tests/tb_catalog.py` sees the new
harness file as a testbench, it gets an entry there with its reason.

**Runtime.** Not measured. `make test-demodma` and `make test-democore` are
documented as about 12 min for one compile and run (`Verilog/Makefile:55`,
`:65`). This adds 3-4 `pio_sim` cycles per CPU half clock, cost per cycle
UNVERIFIED. Measured at M2 and written here then.

## 6. Milestones

Each milestone starts with a check that FAILS, then the work, then the same
check PASSES. Nothing is moved on while one is red.

| # | Work | Fails first because | Passes when |
|---|---|---|---|
| M0 | Settings `ND120_LOKI_DIR`, `ND120_PIOASM` in `configure.py`, `paths.mk`, `local.mk.example`, `build-defines.md` | `make test-loki-pio` with nothing set must stop with the setting's name (target missing at first) | the stop message names both settings; with them set it goes on |
| M1 | Bus merge in the harness: every driver (NDBus C models, the card) has its own variable, top inputs = AND | a new check in Run120 that `BD_23_0_n_IN` etc. are only assigned in one place fails on today's code | the check passes and `make test-demodma`, `test-democore`, console golden are unchanged |
| M2 | `LOKI_PIO=1` build: pioasm run, pio_sim + driver linked, PIO set-up, stepping at the ps ratio, idle bus | build fails (no block); then an idle-bus run must print `pio_sim` cycle count = CPU time / 6667 ps exactly, no error | idle run: CPU self-test still clean (0 STERR, `ND120_COUNT_STERR`), card never drives, `TB_RESULT: PASS (idle)`; runtime measured |
| M3 | Board model + `nd_demo_dma` behind the driver; IOX only | OPCOM `0500IO/` gives a bus timeout (no card answers) | the IOX part of the test-demodma script gives the expected words; `iox_answered` exact |
| M4 | DMA through the PIO engine | GO starts no cycle (`dma_words` 0) | RAM check pattern, checksum 000126, `dma_words` 8, all error counters 0 |
| M5 | `gen_loki_prog.py`: IDENT PL11 program | marker word stays at its start value | marker = 000077, `ident_answered` 1 |
| M6 | Real interrupt path: level-11 handler, ION | handler marker never set | handler ran once, IDENT from inside it = 000077; then negative controls (no poll, chain forced open) FAIL as expected |
| M7 | Sweeps: poll period N in {8, 30}, `sync_stages` 2 and 3, CPU clock 20.25 and 6.75 MHz; add to `make test-full` | - | all combinations PASS; total runtime written here |
| M8 (only if Ronny says yes) | LOKI's timed board model (model B) as a file of its own, used here instead of the zero-delay one | - | the same gate with set-up / hold checks at min / typ / max |

## 7. Risks

- **Two masters, two slaves on one window.** A Verilog device or the
  NDCoreShim master in the same build races the card. Guarded by
  `VERILOG_TAPE=0`, `verify-devicecore-c-only`, and the `$(error)` on
  `LOKI_PIO=1 DEVICECORE=1`.
- **BD 16-23 not read by the card:** LOKI reads BD0-15 only and drives
  BD16-23 released (`docs/PIO-BUS-ENGINE.md:266-267`). DMA addresses above
  0177777 are out of scope; the test uses 010000.
- **Master clear is not handled by the PIO backend**
  (`PIO-BUS-ENGINE.md:265`). The gate must start after the CPU's master
  clear; the card is reset with the sim, not by BMCL~.
- **LOKI moves on.** The gate builds whatever commit the LOKI checkout is
  at. The harness prints LOKI's `git rev-parse --short HEAD` in the log, so a
  red run can be tied to a LOKI change.
- **The zero-delay board hides timing faults.** Stated in section 2; M8 is
  the cure.
- **Runtime** may push `make test-full` past what is comfortable; measured
  at M2 before deciding where the sweeps run.

## 8. Ronny's decisions

1. **CPU clock:** the bus must behave like the original hardware at any CPU
   speed (5, 20, 30 or 40 MHz). That comes first: the long bus times (memory
   refresh and the bus time-out it drives) are now real-time on every board
   (the change in `IO_DCD_38.v`, test `test-iodcd38-refresh`,
   see [bus-timing-vs-clock-analysis.md](bus-timing-vs-clock-analysis.md));
   short edges stay in clock ticks and are never shorter than the original up
   to 39.3216 MHz. This gate then runs at several CPU clocks, not one.
2. **LOKI file splits:** yes - the PIO set-up and the timed board model go into
   files of their own in LOKI, so this gate uses LOKI's real code.
3. **NDDeviceCore copy:** there is one shared repository; LOKI and nd-120 must
   be pinned to the SAME commit, moved to the newest before tests run, with a
   check in nd-120 that fails when the two pins differ.
4. **Where the gate runs:** in `make test-full` only.

Also decided: LOKI's IDENT chain block now changes only at a BAPR~ falling
edge (ND-06.016.01 p IV-2-9/IV-2-10, the 3207 card), not after a 320 ns quiet
time, so it no longer depends on how soon the search follows BAPR~.

## 9. Unverified items (checked at the milestone named)

- `nd_devices.c` compiles on the host without firmware headers (M3).
- A Windows `pioasm.exe` started from WSL works for this build (M2).
- The `IDENT PL11` opcode, and that IDENT works with interrupts off (M5).
- Runtime per run and of the full sweep (M2, M7).
- Whether `tests/tb_catalog.py` treats the new harness as a testbench (M7).
