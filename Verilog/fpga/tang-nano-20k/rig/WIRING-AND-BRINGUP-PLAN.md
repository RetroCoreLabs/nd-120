# Tang Nano 20K ↔ Olimex RP2350 rig — wiring reference + bring-up plan

**Purpose:** the canonical wire list for the ND-120 bring-up rig, and the plan to
**physically validate every dupont wire** before any ND-bus protocol runs. The rig
joins the **Tang Nano 20K** (runs the ND-120 CPU + rig HAL) to the **Olimex
RP2350-PICO2-BB48R** (runs the LOKI device firmware; the repo was called NDModulE) with dupont wires — 3.3 V,
point-to-point, no PCB (design phase). Seam: `nd_bus_if.h`.

> **Authoritative source of the pin map:** `LOKI/docs/design/nd120_tang20k_rig.cst`
> (Tang balls, from the Sipeed pin-label sheet) and `LOKI/src/hal/rp2350-card/nd_bus_pins.h`
> (Pico GPIO; LOKI is the repo that was called NDModulE). The wiring below is transcribed
> from that `.cst`, last on 2026-12-02.
> The visual diagram is the artifact "Pico ↔ Tang Nano 20K — ND-bus rig wiring";
> if the diagram and the `.cst` ever disagree, **the `.cst` wins** (Ronny's call).

## Decisions locked

1. **Wire list = 33-wire latched-interrupt map** (the newer `.cst`: 31 wires plus BERROR
   and /OE_INT), not the older 34-wire `TANG-RIG-PIN-BUDGET.STALE.md`
   individual-interrupt map. Interrupts are NOT dedicated pins: the Pico writes a 4-bit
   mask on DBUS and pulses `LE_INT`; that freed balls 79/80/85 (ball 31 now carries
   /BAPR_OUT, moved off ball 79 = onboard WS2812 LED; ball 85 now carries BERROR; ball 80
   (SD DAT2) carries /OE_INT). Daisy OE not wired (a single-card rig can't exercise it).
2. **Firmware form = compile-time stage in each project.** Pico: a `wiring-test`
   stage beside the existing `gpio-walk`/`sniff` stages. Tang: the wiring-test top
   is the **first commit of the rig gateware** here in nd-120, later grown into the
   latch-model top.
3. **Host tool = C# .NET console**, driving both control UARTs.

## Voltage: every wire is 3.3 V on both ends

Checked against the two boards' schematics, not assumed:

- **Tang Nano 20K** (`doc/tang_nano_20k_schematic_v1.3.pdf`, sheet 2 MAIN and
  sheet 6 POWER): every I/O bank runs at 3.3 V. VCCO_0 (pin 78), VCCO_1 (67),
  VCCO_3 (58) and VCCX/VCCO_2/6/7 (3, 12, 64) are on +3V3; VCCO_4 (44) and
  VCCO_5 (23) each have their own ME6211C33 regulator, a fixed 3.3 V part.
  So no rig ball is on a 1.8 V bank, and every rig pin is `IO_TYPE=LVCMOS33`.
- **Olimex RP2350-PICO2-BB48R** (LOKI `docs/olimex/PICO2-BB48_Rev_A.kicad_sch`):
  the only supplies are +3.3V, +1V1 (the chip's core) and the 5 V VBUS/VSYS.
  There is no 1.8 V rail, so the RP2350's I/O (IOVDD) runs at 3.3 V.
- **The danger is 5 V, not 1.8 V.** The Tang header J5 pin 1 is +5V and the
  Pico has VBUS/VSYS pins. No rig wire goes to any of them. Neither chip's
  pins take 5 V.

## Polarity on the wires

A wire carries what the Pico **pin** carries on the LOKI card, not the ND bus level
(`LOKI/src/hal/rp2350-card/nd_bus_pins.h`, "POLARITY AT THE GPIO PINS"). The card has one
inverter between the bus and each control pin.

| Wires | Level on the wire |
|---|---|
| `o_*`: the ten sniffs and BERROR (Tang drives) | **inverted: 1 = bus line asserted, idle 0** |
| `i_*_out`: /BAPR_OUT, /BDRY_OUT, /BINPUT_OUT, /BDAP_OUT, /BREQ_OUT (Pico drives) | not inverted: 0 = the Pico asserts the line, idle 1 |
| `i_oe_in0..2`, `i_bd_oe_bus` | 0 = enabled, idle 1 |
| `i_le_out0..2` | rising edge loads, idle 0 |
| `i_le_int` | rising edge loads, idle 1: the Pico pulses it low (since 2026-12-15) |
| `io_dbus` | the bus level of BD, not inverted |

A leading `/` in a signal name below names the bus line. It does not mean the wire is
active low. The firmware has read the sniffs this way since LOKI commit `040b748`; the
wiring test (walking ones) is not affected, the gateware is.

## The wiring — 32 signals + clk/rst

Direction is from the **FPGA's** point of view: `o_*` = Tang drives → Pico samples;
`i_*` = Pico drives → Tang samples; `io_dbus[*]` = bidirectional. All signal balls
LVCMOS33, `PULL_MODE=NONE`. Pico physical header pin (0.1″ position) is **TBD** —
read from `boards/olimex_rp2350_pico2_bb48r.h` before wiring; the GPIO numbers below
are authoritative.

### Clock / reset (dedicated Tang balls, not among the 32)
| Signal | Tang ball | Note |
|---|---|---|
| `clk`   | 4  | 27 MHz onboard osc, `PULL_MODE=UP` |
| `rst_n` | 88 | S1 button, active-low, `PULL_MODE=UP` |

### DBUS0..7 — bidirectional (8), `DRIVE=8`, 220 Ω series on the wire
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| io_dbus[0] | 42 | 12 |
| io_dbus[1] | 41 | 13 |
| io_dbus[2] | 56 | 14 |
| io_dbus[3] | 54 | 15 |
| io_dbus[4] | 51 | 16 |
| io_dbus[5] | 48 | 17 |
| io_dbus[6] | 55 | 18 |
| io_dbus[7] | 49 | 19 |

### Trigger sniffs — Tang drives → Pico samples (4)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| o_bapr (/BAPR_IN)   | 15 | 20 |
| o_bioxe (/BIOXE_IN) | 16 | 21 |
| o_bdap (/BDAP_IN)   | 76 | 22 |
| o_bdry_in (/BDRY_IN)| 86 | 23 |

### Latch control — Pico drives → Tang samples (8)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| i_oe_in0 (/OE_IN_0)   | 73 | 26 |
| i_oe_in1 (/OE_IN_1)   | 74 | 27 |
| i_oe_in2 (/OE_IN_2)   | 75 | 28 |
| i_le_out0 (LE_OUT_0)  | 77 | 29 |
| i_le_out1 (LE_OUT_1)  | 27 | 30 |
| i_le_out2 (LE_OUT_2)  | 28 | 31 |
| i_bd_oe_bus (/BD_OE_BUS) | 25 | 32 |
| i_le_int (LE_INT, 4th latch — interrupt/config mask off DBUS) | 30 | **3** (was 39 until the LOKI pin swap of 2026-12-01; the module pulls GPIO3 up with 2.2 kΩ) |

### Slow sniffs — Tang drives → Pico samples (6 + BERROR)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| o_bmem (BMEM)      | 17 | 33 |
| o_binack (BINACK)  | 18 | 34 |
| o_bmcl (BMCL)      | 26 | 35 |
| o_binput (BINPUT)  | 29 | 36 |
| o_ingrant (INGRANT)| 19 | 37 |
| o_inident (INIDENT)| 20 | 38 |
| o_berror (BERROR, cable 32, added 2026-12-02) | 85 | 39 |

### Control drives — Pico drives → Tang samples (5)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| i_bapr_out (/BAPR_OUT)     | 31 | 41 | (moved off ball 79 = onboard WS2812 LED) |
| i_bdry_out (/BDRY_OUT)     | 72 | 42 |
| i_binput_out (/BINPUT_OUT) | 71 | 43 |
| i_bdap_out (/BDAP_OUT)     | 53 | 44 |
| i_breq_out (/BREQ_OUT)     | 52 | 45 |

**Count:** 8 + 4 + 8 + 7 + 5 = **32 signal wires** (+ clk + rst_n). Matches the
`.cst` and `wiredef.json` (`wire_count` 32).

Ball 85 is the microSD slot's DAT1 (10 kΩ pull-up on the Tang board) and is also on the
header. The normal CPU top places `sd_dat1` there (`src/nd120_tang20k.cst`) and DOES
drive it: its SD card runs the 4-bit bus (`USE_4BIT(1)` in `src/ND120_TANG20K_TOP.v`).
The rig build (`make RIG=1`, define `TANG_RIG`) therefore drops `sd_dat1` and runs the SD
card 1-bit. An SD memory card keeps DAT1 as an input unless the host switches it to the
4-bit bus (SD Physical Layer spec: DAT1-DAT3 are inputs after power-up), so with the
1-bit host a card in the slot does not fight the BERROR wire.

**On an already wired rig, two changes:** move the Pico end of cable 12 (`LE_INT`) from
GPIO39 to GPIO3, then add cable 32 from Tang ball 85 to Pico GPIO39. In that order: GPIO39
must be free first.

## Why the walking test is clean here

- Every rig wire already has a **fixed direction** (except the 8 DBUS bits), so the
  walking-ones test needs no reconfigurable IO: each wire is driven by its natural
  driver and read by its natural receiver. DBUS is tested in **both** directions.
- Both sides have a **control UART independent of the wires under test**:
  Pico = USB-CDC (COM7); Tang = the onboard FT2232 UART on dedicated balls **69/70**
  (not among the 32). So the pulse-and-report loop never rides a wire it is checking.

## Bring-up phases

### Phase 0 — the golden map
Emit the table above as a machine-readable map (CSV/JSON) that BOTH the C# tool and
this doc share. It is simultaneously the file Ronny wires from (the visual reference)
and the tool's expected-connection oracle — one source, no drift. Include the Pico
physical header pin once read from the Olimex board header.

### Phase 1 — Tang→Pico wires (o_* and DBUS-as-Tang-drives)
- Tang wiring-test top: on UART command, drive exactly ONE of its output-capable
  balls high (walking-ones), rest low; or `read` to report all inputs.
- Pico wiring-test stage: `read` reports the state of all its input GPIOs over COM7.
- C# tool walks each Tang-driven wire: command Tang to drive it, command Pico to
  read, assert **exactly** the expected Pico GPIO is high and no others.
  - none high → **open** wire; wrong GPIO → **swap**; more than one → **short**.

### Phase 2 — Pico→Tang wires (i_* and DBUS-as-Pico-drives)
- Same walk, reversed: Pico drives one GPIO, Tang reports its inputs.

### Phase 3 — gross-short sweep
- Drive all-high then all-low on each side; the receiver must see all-high/all-low.
  Catches rail shorts and stuck pins the walk can miss.

### Phase 4 — report
- C# tool prints a PASS/FAIL line per wire with the human-readable signal name and
  both pin numbers, and a final tally. Only an all-PASS clears the rig for the actual
  ND-bus bring-up (the Pico `nd_bus_gpio.c` path, still scaffold/gated-off today).

## State today (verified 08-SEP-2026; wire list updated 02-DEC-2026)
- Wire list: 33 wires, `LE_INT` on GPIO3, BERROR on ball 85 / GPIO39, /OE_INT on
  ball 80 / GPIO40, sniffs inverted. The skeleton top, `.cst` and build notes in LOKI
  (`docs/design/nd120_tang20k_rig*`) say the same; the card schematic's net `OE_INT_n`
  joins GPIO40, U16 pin 1 and the 10 k pull-up R11.
- Tang rig gateware: the CPU top with the rig wires, `make RIG=1` in
  `fpga/tang-nano-20k/` (define `TANG_RIG`). The card's chips are modelled by
  `rig/nd120_rig_card.v` (unit test `make -C rig/sim test-rig-card`); pins in
  `rig/nd120_tang20k_rig_pins.cst`, with pull-ups on the Pico-driven active-low wires.
  Passes the netlist gates (`make check RIG=1`). **Not yet placed and routed, not built
  into a bitstream, not run on the board.** The core's own Verilog devices (floppy, SMD,
  WD, tape DMA) are joined to the bus inside the core, so the rig card does not see their
  cycles.
- The Olimex 2.2 k pull-up on GPIO3 holds `LE_INT` high while the Pico is in reset. The
  firmware rests it high too and loads the latch with a low pulse (since 2026-12-15), so a
  Pico reset makes no edge; the first power-up can still load DBUS into the interrupt latch
  as the wire rises with the supply. Handled as on the card: wire 33
  `/OE_INT` (ball 80, pull-up, idle 1) keeps BINT released and CAP_STROBE blocked until
  the firmware drives it low after writing a clean mask (unit test checks both).
- Pico `nd_bus_gpio.c`: **scaffold, unvalidated, CMake-gated OFF**.
- Nothing physically wired.

Cross-refs (LOKI repo): `LOKI/docs/design/nd120_tang20k_rig.cst` and `.v`,
`LOKI/docs/design/nd120_tang20k_rig-BUILD.md` (pull-ups, polarity, BERROR),
`LOKI/docs/design/TANG-RIG-PIN-BUDGET.STALE.md`,
`LOKI/docs/design/PIO-BUS-ARBITER.md` (§2a — DBUS/LE_INT latch payload),
`LOKI/docs/BENCH.md` (USB/serial map).
