# Tang Nano 20K ↔ Olimex RP2350 rig: wiring reference

The wire list for the ND-120 bring-up rig. The rig
joins the **Tang Nano 20K** (runs the ND-120 CPU + rig HAL) to the **Olimex
RP2350-PICO2-BB48R** (runs the LOKI device firmware) with dupont wires - 3.3 V,
point-to-point, no PCB. Seam: `nd_bus_if.h`.

> **Source of the pin map:** `LOKI/docs/design/nd120_tang20k_rig.cst`
> (Tang balls, from the Sipeed pin-label sheet) and `LOKI/src/hal/rp2350-card/nd_bus_pins.h`
> (Pico GPIO), both in the LOKI repository. In this folder the same map is in
> `nd120_tang20k_rig_pins.cst` and `wiredef.json`. If a diagram and the `.cst`
> disagree, **the `.cst` wins**.

## The wire list in short

**33 wires, latched interrupts.** Interrupts are not dedicated pins: the Pico writes a 4-bit
mask on DBUS and pulses `LE_INT`. Ball 31 carries /BAPR_OUT (ball 79 is the onboard
WS2812 LED and is not used); ball 85 carries BERROR; ball 80 (SD DAT2) carries /OE_INT.
Daisy OE is not wired (a single-card rig cannot exercise it).

## Voltage: every wire is 3.3 V on both ends

From the two boards' schematics:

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
| `i_le_int` | rising edge loads, idle 1: the Pico pulses it low |
| `i_oe_int` | 1 = all BINT released and CAP_STROBE blocked, idle 1 |
| `io_dbus` | the bus level of BD, not inverted |

A leading `/` in a signal name below names the bus line. It does not mean the wire is
active low.

## The wiring - 33 signals + clk/rst

Direction is from the **FPGA's** point of view: `o_*` = Tang drives → Pico samples;
`i_*` = Pico drives → Tang samples; `io_dbus[*]` = bidirectional. All signal balls
LVCMOS33; the pull setting of each ball is in `nd120_tang20k_rig_pins.cst`. The
Pico GPIO numbers below are the reference; the physical header pin positions are
not listed here.

### Clock / reset (dedicated Tang balls, not among the 33)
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
| i_le_int (LE_INT, 4th latch — interrupt/config mask off DBUS) | 30 | **3** (the module pulls GPIO3 up with 2.2 kΩ) |

### Slow sniffs — Tang drives → Pico samples (6 + BERROR)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| o_bmem (BMEM)      | 17 | 33 |
| o_binack (BINACK)  | 18 | 34 |
| o_bmcl (BMCL)      | 26 | 35 |
| o_binput (BINPUT)  | 29 | 36 |
| o_ingrant (INGRANT)| 19 | 37 |
| o_inident (INIDENT)| 20 | 38 |
| o_berror (BERROR, cable 32) | 85 | 39 |

### Control drives — Pico drives → Tang samples (5)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| i_bapr_out (/BAPR_OUT)     | 31 | 41 | (moved off ball 79 = onboard WS2812 LED) |
| i_bdry_out (/BDRY_OUT)     | 72 | 42 |
| i_binput_out (/BINPUT_OUT) | 71 | 43 |
| i_bdap_out (/BDAP_OUT)     | 53 | 44 |
| i_breq_out (/BREQ_OUT)     | 52 | 45 |

### Interrupt latch enable - Pico drives → Tang samples (1)
| Signal | Tang ball | Pico GPIO |
|---|---|---|
| i_oe_int (/OE_INT, cable 33) | 80 | 40 |

**Count:** 8 + 4 + 8 + 7 + 5 + 1 = **33 signal wires** (+ clk + rst_n). Matches
`nd120_tang20k_rig_pins.cst` and `wiredef.json` (`wire_count` 33).

Ball 85 is the microSD slot's DAT1 (10 kΩ pull-up on the Tang board) and is also on the
header. The normal CPU top places `sd_dat1` there (`src/nd120_tang20k.cst`) and DOES
drive it: its SD card runs the 4-bit bus (`USE_4BIT(1)` in `src/ND120_TANG20K_TOP.v`).
The rig build (`make RIG=1`, define `TANG_RIG`) therefore drops `sd_dat1` and runs the SD
card 1-bit. An SD memory card keeps DAT1 as an input unless the host switches it to the
4-bit bus (SD Physical Layer spec: DAT1-DAT3 are inputs after power-up), so with the
1-bit host a card in the slot does not fight the BERROR wire.

## The rig build

- The rig gateware is the CPU top with the rig wires: `make RIG=1` in
  `fpga/tang-nano-20k/` (define `TANG_RIG`). The card's chips are modelled by
  `rig/nd120_rig_card.v` (unit test `make -C rig/sim test-rig-card`); pins in
  `rig/nd120_tang20k_rig_pins.cst`, with pull-ups on the Pico-driven active-low wires.
  It passes the netlist gates (`make check RIG=1`). **It is not placed and routed, not built
  into a bitstream and not run on the board.** The core's own Verilog devices (floppy, SMD,
  WD, tape DMA) are joined to the bus inside the core, so the rig card does not see their
  cycles.
- The Olimex 2.2 k pull-up on GPIO3 holds `LE_INT` high while the Pico is in reset. The
  firmware rests it high too and loads the latch with a low pulse, so a
  Pico reset makes no edge; the first power-up can still load DBUS into the interrupt latch
  as the wire rises with the supply. Handled as on the card: wire 33
  `/OE_INT` (ball 80, pull-up, idle 1) keeps BINT released and CAP_STROBE blocked until
  the firmware drives it low after writing a clean mask (the unit test checks both).
- The Tang's own control UART is the onboard FT2232 UART on dedicated balls **69/70**
  (not among the 33).

In the LOKI repository: `docs/design/nd120_tang20k_rig.cst` and `.v`.
