# ND-120 Verilog build options - the one reference

**Full path:** `Verilog/docs/build-defines.md`

Every knob that changes what gets built or how the built machine behaves,
grouped by the LAYER where you meet it:

1. [Verilog `define` symbols](#1-verilog-define-symbols) - the ground truth the other layers set
2. [Verilator sim make variables](#2-verilator-sim-make-variables) (`sim/`, `runSim/`)
3. [Nexys 4 DDR build.tcl arguments](#3-nexys-4-ddr-buildtcl-arguments) (incl. the clock table)
4. [Tang Nano 20K switches](#4-tang-nano-20k-switches) (gowin_build.ps1, OSS Makefile, tang20k_defines.v)
5. [Basys3 vivado_build.tcl arguments](#5-basys3-vivado_buildtcl-arguments)
6. [MiSTer](#6-mister)
7. [MEGA65](#7-mega65)
8. [QMTECH A35T](#8-qmtech-a35t)
9. [Cmod A7-35T](#9-cmod-a7-35t)
10. [Debug and trace build defines](#10-debug-and-trace-build-defines) (pointers, not copies)
11. [Runtime environment variables](#11-runtime-environment-variables-runsim-harness) - runSim probes; runtime, NOT build options

Every `define` here is normally set by a build flow (layer 2-9), never by
editing RTL. The one exception is `fpga/tang-nano-20k/src/tang20k_defines.v`,
which IS a build file - the Tang's per-board configuration lives there as
hand-edited defines.

---

## 1. Verilog `define` symbols

### Target and mode selection

| Define | What it does | Who sets it | Default per target |
|---|---|---|---|
| `VERILATOR_SIM` | Master sim switch: exposes the external memory-bus ports for the C++ harness, fast UART, large sim RAM (`MEM_RAM_49.v`) | `sim/Makefile:11`, `runSim/Makefile:16` (always) | Sim: ON. Every FPGA: OFF (must never be set there) |
| `FPGA_FF_MODE` | Edge-triggered flip-flops instead of the original transparent latches. Required on every FPGA | Makefiles when `USE_LATCHES=0`; `fpga/nexys4ddr/build.tcl:299`; `fpga/tang-nano-20k/src/tang20k_defines.v:20`; `fpga/basys3/vivado_build.tcl:214`; `fpga/mister/nd120.qsf:102` | `sim/`: OFF (latch mode). `runSim/`: ON. Every FPGA: ON |
| `USE_TRANSPARENT_LATCHES` | Derived, never set directly: `VERILATOR_SIM && !FPGA_FF_MODE` (`ND120_TOP.v:23-27`). Guards the latch branches in the PALs, `AM29841.v`, `CPU_CS_ACAL_17.v` | derived | follows the two above |
| `TARGET_NEXYS4DDR` / `TARGET_TANG20K` / `TARGET_BASYS3` / `TARGET_CMOD_A7` / `TARGET_XILINX7` | Board/vendor markers for the few places RTL must know the board (clock wiring in `ND120_TOP.v`, board tops) | each board's build flow | one per board build; none in sim |
| `GOWIN` | Gowin BRAM/PROM primitives instead of Xilinx inference (`CPU_CS_PROM_19.v`) | `fpga/tang-nano-20k/src/tang20k_defines.v:14` | Tang: ON. Everything else: OFF |
| `TANG_RIG` | Tang bring-up rig top: rig wires instead of LEDs and SD DAT1, the LOKI card glue (`fpga/tang-nano-20k/rig/nd120_rig_card.v`) on the core's C-plug ports, SD 1-bit | Tang OSS `make RIG=1`; Gowin `gowin_build.ps1 -Rig` | OFF everywhere |

### Memory backend (exactly one per FPGA build - `MEM_43.v` errors if none is selected)

| Define | What it does | Who sets it |
|---|---|---|
| `MAIN_RAM_DDR2` | DDR2 main memory with a BRAM cache in front (`fpga/nexys4ddr/ddr2/MEM_RAM_49_DDR2.v`). Full 4 MB per bank | Nexys default (`build.tcl:296`) |
| `MAIN_RAM_BLOCKRAM` | Block-RAM backend (`MEM_RAM_49_BLOCKRAM.v`). With `ND120_BLOCKRAM_ADDR_BITS=16` it holds 64K words per bank and everything above word 0o200000 in a bank ALIASES onto low memory - SINTRAN cannot run on that | Basys3 (`vivado_build.tcl:239`); Nexys `-tclargs bramram` (`build.tcl:294`) |
| `ND120_BLOCKRAM_BANK_SLOTS` | Bank slots the BLOCKRAM array is declared with: 4 (default; slot 3 is unreachable, bidx is 0-2) or 3. The MiSTer needs 3 to fit 64K-word banks (3 x 64K x 16 = 308 M10K); a 32K-word bank (`ADDR_BITS=15`) wraps and is the LIST-FILE-NAMES runaway | `fpga/mister/nd120.qsf` = 3; everyone else default 4 |
| `ND120_ONBOARD_2MB` | Builds the 3202D as its 2 MB variant: the address decode (`PAL/PAL_44445B.v`, `PAL/PAL_44446B.v` and their `_D` copies) answers only for the lower 2 MB (address bit 20 = 0, BANK0); above that the board does not answer and the CPU raises memory out of range. The equations are DERIVED, not from a PAL dump - see those files. Pair it with `MAIN_RAM_BLOCKRAM`, `ND120_BLOCKRAM_ADDR_BITS=20`, `ND120_BLOCKRAM_BANK_SLOTS=1` (one 1M-word bank, nothing wraps). Checked by `PAL/sim test-44445b-d-2mb` / `test-44446b-d-2mb` | Azure card (`fpga/azure-x930613/sim/vtest.sh`; its top refuses to build without it) |
| `ND120_AZURE_SIM_PCIE` | Azure card: the simulation version of the PCIe wrapper (`fpga/azure-x930613/rtl/pcie_hip_wrap.v`) - the register bus comes out on `sim_*` ports for a testbench to play the PC. Without it the real-card version needs the Quartus PCIe block, which does not exist yet | Azure tests (`fpga/azure-x930613/sim/Makefile`, `vtest.sh`) |
| `MAIN_RAM_SDRAM` | The Tang's embedded 8 MB SDRAM through `MEM_RAM_49_SDRAM` (2 banks, 4 MB; upper half reserved for the disk-image cache) | `tang20k_defines.v:27` |
| `ND_SDRAM_PACK16` | Packed memory: 16 data bits only, two ND words per 32-bit SDRAM location, parity recomputed on read. See `docs/nd120-parity-analysis.md` | `tang20k_defines.v:35`; `runSim/Makefile` `PACK16=1` (default); `fpga/mister/nd120.qsf` |
| `ND_SDRAM_DQ16` | (needs `ND_SDRAM_PACK16`) The SDRAM module is 16 bits wide: one ND word per 16-bit location, both DQM lanes always on, `addr[20:0]` is the location. The MiSTer's DE10-Nano module. 2M words = 4 MB | `fpga/mister/nd120.qsf` |
| `ND_SDRAM_REFRESH_US` | Auto-refresh cadence of `MEM_RAM_49_SDRAM` in microseconds (default 15, the Tang's 2K-row die). An 8192-row module needs 7 | `fpga/mister/nd120.qsf` = 7 |
| `ND_STORAGE_PORT` | nd_storage device port on the SDRAM backend (own `stor_clk` domain, upper-half storage region only) | `tang20k_defines.v` |
| `ND120_DDR2_CACHE_BITS` | Index width of the BRAM cache in front of the DDR2 (`MEM_43.v:560`, passed to `MEM_RAM_49_DDR2` as `CACHE_IDX_BITS`) | fallback 14 in `MEM_43.v`; no build sets it |
| `QUARTUS_RAM_INFER` | Quartus-only: take the RAM-inference arm of `Shared/support/IDT6168A_20.v` (WCS) and `MEM_RAM_49_BLOCKRAM.v` that Quartus maps to M10K. Its altsyncram predecessor was deleted. Gate: `test-quartus-ram-equiv` | `fpga/mister/nd120.qsf` |
| `QUARTUS_LATCH_RENAME` | Quartus-only: renames `Shared/ndlib/LATCH.v`'s module, whose name collides with a Quartus built-in primitive (header comment there) | `fpga/mister/nd120.qsf` |
| `ND120_SIM_RAM_64K` | Sim-only: shrink the sim RAM to 64K words per bank (`MEM_RAM_49.v:22`) to reproduce the BRAM-aliasing class of bug in Verilator | `EXTRA_VDEFINES="-DND120_SIM_RAM_64K"` (runSim) |

### Microcode load

| Define | What it does | Who sets it | Default per target |
|---|---|---|---|
| `SKIP_WCS_LOAD` | Preload the WCS from the 33 `wcs_*.hex` nibble images and skip the original machine's runtime PROM->WCS load. The microcode PROM (`CPU_CS_PROM_19`) is then never read and its ROM arrays are compiled out (~7850 LUTs). Details: `docs/skip-wcs-load.md` | `SKIP_WCS=1` (both sim Makefiles); `build.tcl:313` (Nexys, unless `-promload`); `tang20k_defines.v:24`; `vivado_build.tcl:225` (Basys3) | Sims: OFF (the runtime load is part of what they verify). Nexys/Tang/Basys3: ON |

### CPU cache

The RTL knob is `ND120_NO_CACHE` (`CPU-BOARD-3202/circuit/CPU_MMU_CACHE_25.v`):
it compiles out the five cache memories and the used-bit PAL, forces the
cache-off switch position, and makes the machine report the cache as disabled.
`ND120_FORCE_CACHE` is Tang-only plumbing that suppresses the Tang's default
`ND120_NO_CACHE`. One switch per flow:

| Flow | Switch | Default | Mechanism |
|---|---|---|---|
| Verilator `sim/` | `make ... CACHE=0` | cache IN (`sim/Makefile:21`) | adds `-DND120_NO_CACHE` |
| Verilator `runSim/` | `make ... CACHE=0` | cache IN (`runSim/Makefile:25`) | adds `-DND120_NO_CACHE` |
| Nexys `build.tcl` | `-tclargs nocache` (`cache` = the default) | cache IN (`build.tcl:334`); runtime: slide switch sw[4] is the console's cache switch | adds `ND120_NO_CACHE` |
| Tang Gowin `gowin_build.ps1` | `-Cache` | cache OUT | emits `` `define ND120_FORCE_CACHE `` into `build\tang20k_variant.v` |
| Tang OSS `make` | `CACHE=1` | cache OUT (`fpga/tang-nano-20k/Makefile:64`) | `-DND120_FORCE_CACHE` to yosys |

The Tang default-off authority is `tang20k_defines.v`: `` `ifndef
ND120_FORCE_CACHE `` -> `` `define ND120_NO_CACHE ``. The Tang switch exists for
symmetry, but a live cache needs 28330 logic cells against the GW2AR-18's
20736 - expect overflow until that gap is closed.
Status and open faults: `docs/CACHE-STATUS.md`.

### Panel clock

| Define | What it does | Who sets it | Default per target |
|---|---|---|---|
| `ND120_PANEL_U3` | The whole MC68705U3 panel firmware on sheet 40 (`IO_PANCAL_40.v` -> `PANCAL_68705_U3.v` + `MM58274.v`): clock commands through a model of the clock chip, the operator panel frame on DP~1..5 (A plug), the load statistics. Wins over `ND120_PANEL_CLOCK` when both are set. `ND120_PANEL_U3_FIX` also switches off the ROM's year-2000 and December faults. `ND120_PANEL_U3_STAT3` adds the ROM's STAT3 idle pulse: a panel request (PRQ, microcode MOPC) about every 5.1 ms while the panel processor is idle; off by default. Run on the whole machine in the simulator: about 18 500 pulses in 50 M cycles, each panel request answered by the microcode, and the console output the same as with the pulse off. Details: `Code/68705/A-PLUG-PANEL-INTERFACE.md` section 3.1 | `PANEL_U3=1` / `PANEL_U3_FIX=1` / `PANEL_U3_STAT3=1` (both sim Makefiles); Nexys `build.tcl` tclargs `panelu3` / `panelu3fix` / `panelu3stat3` (`make PANELU3=1`) | OFF everywhere; `ND120_PANEL_CLOCK` stays the default. Not on the Tang (no room) |
| `ND120_PANEL_1834` | The ND operator panel with the LCD: the panel control board PCB 1834 (`OPERATOR-PANEL/circuit/PANEL_BOARD_1834.v`: the MC68705P3 with its ROM, the LCD controller, the frame store) on the A plug in `ND120_CORE.v`, with ports for its keys, its LCD and its output latch. The latch drives the A plug's STOP, master clear, LOAD, console and lock lines. Needs `ND120_PANEL_U3`, which sends the frames the panel shows. In a simulator it also needs the machine's 20 ms tick in real time, or the frames come faster than the panel chip reads them: `BOARD_CLK_FREQ=4000000 EXTRA_VDEFINES=-DRTC_REAL_PERIOD`. In the terminal core the same define adds the picture of that panel (`Terminals/rtl/term_panel_1834.v`) | `PANEL_1834=1` (`runSim/Makefile`, together with `PANEL_U3=1`); Nexys `build.tcl` tclarg `panel1834` (sets `ND120_PANEL_U3` too); MiSTer `nd120.qsf` (with `ND120_PANEL_U3`) | ON in the MiSTer project, OFF everywhere else |
| `ND120_PANEL_CLOCK` | Emulate the MC68705/MM58274 hardware clock (`IO_PANCAL_40.v` -> `PANCAL_68705_CLOCK.v`) so SINTRAN can set/read the time via `TRR PANC` / `TRA PANS`. Without it the panel is a stub and SINTRAN prints "ND-100 PANEL CLOCK INCORRECT" at every boot. Details: `docs/panel-clock-68705.md` | `PANEL_CLOCK=1` (both sim Makefiles); Nexys `build.tcl:351`; Tang `gowin_build.ps1:228` | Sims: OFF (keeps the golden traces unchanged). Nexys/Tang: ON; disable with `nopanelclock` (Nexys tclarg) / `-NoPanelClock` (Tang) |

### Clock and console

| Define | What it does | Who sets it | Default |
|---|---|---|---|
| `BOARD_CLK_FREQ` | The CPU/bus clock in Hz. Every derived count (UART baud divisor, RTC tick, watchdogs, the refresh clock RTOSC and through it the bus time-out) comes from it - it MUST match the real clock or the console garbles and refresh runs at the wrong rate. **Required**: `IO_DCD_38.v` and `DECODE_DGA_POW.v` stop the build (an unknown module named `BOARD_CLK_FREQ_IS_NOT_DEFINED__...`) when it is missing. Simulations set 39321600 (the 3202D crystal; one sim tick = 25.43 ns), where the refresh divider is exactly the old /256 | Nexys clk table; Basys3 `=16666667`; Tang `tang20k_defines.v`; MiSTer/Azure `.qsf`; MEGA65/Cmod/QMTECH `build.tcl`; sim/, runSim/, dmaSim/ make variable `BOARD_CLK_FREQ` (default 39321600) | none (the old 100000000 fallback in `DECODE_DGA_POW.v` is gone; `SC2661_UART.v`, `IO_PANCAL_40.v` and `ND120_CORE.v` still carry their own 100 MHz fallback, never reached now that the DGA requires it) |
| `UART_BAUD_RATE` | Console wire speed. The emulated SC2661 times bits off `DELAY_FRAMES = BOARD_CLK_FREQ / UART_BAUD_RATE` (`SC2661_UART.v:157`), regardless of the 9600-max thumbwheel the microcode believes - so the machine can THINK 9600 while the wire runs 115200 | `SC2661_UART.v:143` fallback; Nexys `baud` arg; Basys3 `=9600` | 115200 (Basys3: 9600) |
| `ND120_UART_DELAY_FRAMES` | Console UART clocks per bit, stated outright instead of `BOARD_CLK_FREQ / UART_BAUD_RATE` (so a missing `BOARD_CLK_FREQ` cannot silently fall back to 100 MHz) | `fpga/mister/nd120.qsf` = 173 (20 MHz / 115200) | derived |
| `ND120_CONSOLE_DATA_BITS` / `ND120_CONSOLE_PARITY` | Data bits and parity of the Nexys console receivers (serial and VGA terminal). SINTRAN sends 7E1 (software parity in bit 7) | fallback in `nd120_nexys4ddr_top.v:490-495` | 7 / 1 (even parity on) |
| `ND120_N4DDR_MMCM_DIV` | Nexys MMCM divider off the 1000 MHz VCO; the CPU period in ns equals the divider. Set together with `BOARD_CLK_FREQ` by the clk table, never alone | `build.tcl` clk table; fallback `nd120_nexys4ddr_top.v:128` | 60.0 (16.667 MHz) |
| `ND120_CMOD_MMCM_DIV` | Cmod A7 MMCM divider off the 756 MHz VCO (`ND120_TOP.v:370`). 28.0 = 27 MHz, 56.0 = 13.5 MHz, 42.0 = 18 MHz. Change `BOARD_CLK_FREQ` with it | `fpga/cmod-a7-35t/build.tcl` | 28.0 (27 MHz) |
| `RTC_REAL_PERIOD` | Force the real board-clock RTC period (20 ms / 5 ms from `BOARD_CLK_FREQ`) in a Verilator build, to reproduce real-time behavior such as OPCOM output pacing (`DECODE_DGA_POW.v:369`, also `IO_PANCAL_40.v:191`) | `EXTRA_VDEFINES` (runSim) | off: sims use 8192 sysclk |
| `RTC_SIM_20MS` | Sim-only: override the sim RTC period in sysclk cycles (the 5 ms tick follows at 1/4). Leave it undefined for the historical 8192 baseline - every golden trace assumes it. OPCOM input is serviced once per RTC tick, so scale `ND120_SEND_GAP` with it (`DECODE_DGA_POW.v:356-371`) | `EXTRA_VDEFINES` (runSim) | undefined = 8192 |
| `ND120_CONSOLE_VGA` / `ND120_CONSOLE_BAUD` | The Nexys VGA console + USB keyboard next to the serial console (serial keeps working in parallel) | `build.tcl:359-360` | Nexys: ON (`novgaconsole` to drop) |
| `ND120_MIPS_TAP` | Builds the CGA-side tap that feeds the panel MIPS counter (`CGA_ALU.v` `XGPRLOAD_DBG` = `ALUCLK_EN & GPRC[0] & ~GPRC[1]`, the instruction-register load). Set automatically with the VGA console, since that panel is the only thing that displays it; without it the net is tied to 0, keeping the extra fanout off `ALUCLK_EN` and `GPRC` on boards with no panel (Tang, Basys3, sims). Validation recipe below the table | Nexys `build.tcl` with `vgaconsole`; `fpga/mister/nd120.qsf`; MEGA65 `build.tcl` | ON with the VGA console |
| `ND120_TERMINAL_VT100` | Selects which of the two SEPARATE, compile-time-only terminal modules the VGA console builds: VT100 (SINTRAN type 6) if defined, TDV2200/type 93 if not. `terminal_ctrl.v`/`ps2_ascii_table.v`/`key_vt100.v` vs `terminal_ctrl_tdv.v`/`ps2_ascii_table_tdv.v`/`key_tdv2200.v` - never both elaborated in the same build (`ifdef` in `terminal_top.v` and `nd120_nexys4ddr_top.v`). PED/LED are built for the Tandberg keyboard's own key set, not VT100 CSI input (`Terminals/docs/SPEC-tdv2200.md`) | Nexys `-VT100Terminal` (only matters with the VGA console on) | TDV2200 (undefined) |
| `TANG_VARIANT_CRAWL` / `_MID` / `_FULL` / `_FAST20` | Tang clock variants, consumed by `tang20k_defines.v`. No variant define = slow (6.75 MHz) | generated `build\tang20k_variant.v` (ps1) or `-DTANG_VARIANT_*` (OSS Makefile) | slow |

**Validating a MIPS tap before it goes to a board.** Three
earlier taps were picked from a signal's name and all read 00.00 on the
panel. `CFETCH` counted 0 pulses in 460 executed instructions: `CGA_DCD.v`
`CFETCH_FF` ties `.D` to its own `.Q` and only reloads through the BRK scan
path. That is correct as transcribed (DELILAH.pdf page 69, `/CGA/DCD` sheet 5
of 10) - do not "fix" it; a rewrite broke the SINTRAN boot and was
reverted. The recipe: run `tests/instruction-verify/run_area_test.sh <AREA>`
with the environment variable `ND120_COUNT_CFETCH=1` (read by `Run120.cpp`)
on TWO areas with different instruction mixes. `REGISTER-OPERATIONS` and
`MEMORY-REFERENCE` both gave 469 pulses against 460 reference instructions.
The offset is constant, not proportional, which proves the tap is not
counting operand fetches (the reference trace cannot see a load whose opcode
equals the previous one).

### Sim device stack

| Define | What it does | Who sets it |
|---|---|---|
| `ND120_INCLUDE_WD` | Opt the Winchester controller (IOX 500-507) into the sim device stack. Off by default because 500 is also the CDC cartridge disc's block. `ND120_SD_WD` needs it | `EXTRA_VDEFINES`; `dmaSim/Makefile` `WD_SD_DEFINES` |
| `ND120_BUS_TESTDEV` | Simulation-only bus test device at IOX 3000-3007 (`ND-BUS-DEVICES/BUS-TESTDEV`): DMA, the grant chain, IDENT and answered memory cycles for the bus-cycle diagrams. Also fits the 8-word test memory card at 20000000 and the memory card with ECC (below). service manual ND-NDSH02-03 lists no device in 2640-3777, and TPE CONFIGURATION reports no device there | `sim/Makefile` `probe-testdev`; `EXTRA_VDEFINES` |
| `ND120_BUS_MEMCARD` | Simulation-only bus memory card with ND 6-bit ECC (`ND-BUS-DEVICES/MEMCARD`), lower limit 0o300 x 16K words (word 14000000), 4 x 16K words, ECCR at IOX 100115; SINTRAN and TPE CONFIGURATION find it as Local memory. Without the test device. | `EXTRA_VDEFINES` (runSim) |
| `ND120_SMD_ECC_CARD` | Strap the SMD controller as the ECC / big-disc single-write card instead of the default 15 MHz card (cards 3043/3044: one flip-flop for the 24-bit memory address and word count, the first write of a pair loads all 24 bits, the second bits 0-15; `ND_SMD.v`, `s_ma_wc_ff`). Selects `SMD_HAS_FLIPFLOP = 0` in `ND120_CORE.v`. On both types the `21540&` mass load moves 1024 words. The ECC card has an 18-bit core address (ND-11.013.01 N.3.1: control word bits 5-6 are address bits 16-17), and SINTRAN L on the BIGDISK image needs more than 18 address bits, so this setting cannot run it (ERRFATAL) | `EXTRA_VDEFINES`; commented out in `tang20k_defines.v` |
| `ND120_SMD_REAL_TIMING` | Give the SMD controller and its drives nd100x's real timing (`ND_SMD.v` `FAST = 0`): the seek curve of the CDC 976x drives (6 ms one track, 30 ms average, 55 ms full stroke) and the 3600 r/min rotation, counted in the board's own clock. Without it every drive movement and every completion takes the flat `SMD_DELAY_TICKS` | `EXTRA_VDEFINES`; not set by any build |
| `ND120_VERILOG_DEVICES` | The real Verilog device stack in the sim: `ND_BUS_SLAVE` + `ND_TAPE_400` inside `ND120_TOP`, fed by the SD-FAT RTL - the same RTL that runs on Tang. Also passed to the C++ harness | `runSim/Makefile` `VERILOG_TAPE=1` (default) |
| `ND120_SD_STORAGE` / `ND120_SD_CARD_IMG` | Feed the tape device from the real SD-FAT stack reading a simulated card image (implies Verilator `--timing`) | `runSim/Makefile` `SD_STORAGE=1` (default) |

Two C++ switches of the older C device models in `simDevices/` (used when the Verilog device stack is off):

| Define | What it does | Who sets it |
|---|---|---|
| `NDBUS_ASSERT_C_INTERRUPTS` | 1 (default, `simDevices/NDBus.h`): a C device model drives its bus interrupt line, one interrupt per byte, cleared by IDENT. 0: the lines are never driven and the CPU must poll the device | edit `NDBus.h` |
| `DEBUG_INTERRUPT` | Print a line for every interrupt and IDENT of the C device models. Off by default (a tape load prints hundreds of thousands of lines with it) | `-DDEBUG_INTERRUPT`; the `test-full` console gate sets it, because its recorded console log holds those lines |

### SD-FAT and storage feature strips

Every SD-FAT feature is ON unless stripped. The list and the dependency
rules are in the header of `SD-FAT/circuit/sd_fat_features.vh`.

| Define | What it does | Who sets it |
|---|---|---|
| `SDFAT_NO_WRITE` / `_NO_REWRITE` / `_NO_CHECK` / `_NO_SPEED` / `_NO_FREESCAN` / `_NO_STORAGE` | Strip the card write engine, the FAT rewriter, the chain checker, the speed tests, the free-space scan, the nd_storage facade. Stripping a prerequisite strips its dependents | sd-fat-test builds (`SDFAT_FEATURES=`) |
| `SDFAT_NO_LFN` | Remove the VFAT long-filename parser from `sd_file_reader.v` (about 1800 LUTs); files match by 8.3 name only. Consumed directly by the reader, not by the header | `tang20k_defines.v`; QMTECH `build.tcl` |
| `SDFAT_FORCE_STORAGE_CHECK` | Build the old mount-time contiguity checker. Retired as a default: the storage engine walks the FAT chain at run time, so fragmented files work. Its testbenches still build it | SD-FAT testbenches only |
| `ND_STORAGE_NO_CACHE` / `ND_STORAGE_DISCS_UNCACHED` | Leave the storage block-cache directory out of the netlist / make every disc client uncached. Use them together (`nd_storage.v:495`) | Tang `-NoStorageCache` / `-DiscsUncached`; QMTECH `build.tcl` |

### Behavior escape hatches (default OFF - defined by no build; set via `EXTRA_VDEFINES` only to reproduce old behavior)

| Define | What it restores | Where |
|---|---|---|
| `ND120_INTR_STATUS_FENCE_OFF` | The historical dead Am2914 status fence (pre-fix READ VECTOR behavior). The fence being ON is the validated RTL default | `DELILAH-CPU/CGA_INTR/circuit/CGA_INTR_CNTLR_VECGEN_STAT.v:176`, `..._SBIT.v:118` |
| `ND120_CONKICK_CONSOLE_SPEEDUP` | Fast OPCOM output: a panel interrupt after every console character. OFF in board builds, always on in simulator builds. Do not use on a board: the extra interrupts hung the Tang (`fpga/tang-nano-20k/ANALYSIS-cga-intr-masked-grant-root-cause.md` 3g) | `CPU-BOARD-3202/circuit/IO_37.v` |
| `ND120_MOR_TIED_OFF` | The old tied-off Memory Out of Range input (no level-12 MOR interrupts). `MORN` wired is the default | `DELILAH-CPU/CGA_INTR/circuit/CGA_INTR.v:122` |
| `ND120_EPANS_REGISTERED` | The registered variant of the EPANS compensation in the DGA | `DECODE-GateArray/DGA/circuit/DECODE_DGA_IDBS.v:613` |

---

## 2. Verilator sim make variables

Both harnesses build from WSL (`cd Verilog/sim` or `Verilog/runSim`). A
variable on the `make` command line, e.g. `make compile CACHE=0 PANEL_CLOCK=1`.

### `sim/Makefile` (waveform harness, `test_nd120.cpp`)

| Variable | Default | What it does |
|---|---|---|
| `USE_LATCHES` | **1** (latch mode) | 0 adds `FPGA_FF_MODE`. This harness defaults to the original-hardware latch behavior; `make compare` diffs the two modes |
| `CACHE` | 1 | 0 compiles the CPU cache out (`ND120_NO_CACHE`) |
| `PANEL_CLOCK` | 0 | 1 adds `ND120_PANEL_CLOCK` |
| `SKIP_WCS` | 0 | 1 adds `SKIP_WCS_LOAD` (needs the `wcs_*.hex` files here) |
| `ND120_LOG_CAP` | 1G | Hard ceiling on any `make run-log` output file |

### `runSim/Makefile` (full boot + self-test + OPCOM, `Run120.cpp`)

| Variable | Default | What it does |
|---|---|---|
| `USE_LATCHES` | **0** (FF mode) | 1 is a one-off debug escape hatch only. NOTE: the opposite default from `sim/` |
| `CACHE` | 1 | 0 compiles the CPU cache out |
| `PANEL_CLOCK` | 0 | 1 adds `ND120_PANEL_CLOCK` |
| `PACK16` | 1 | Packed-memory contract (`ND_SDRAM_PACK16`, matches the Tang). 0 = classic stored-parity DRAM model |
| `SKIP_WCS` | 0 | 1 adds `SKIP_WCS_LOAD` |
| `VERILOG_TAPE` | 1 | The real Verilog device stack (`ND120_VERILOG_DEVICES`). 0 = legacy C papertape model, only via `make run-c`, screams a banner |
| `SD_STORAGE` | 1 | Tape fed from the real SD-FAT RTL + card image (implies `TIMING=1`). 0 = C tape file server |
| `SD_CARD_IMG` | `../SD-FAT/sim/nd_boot_card.img` | The card image (build artefact; `make card` builds it) |
| `TIMING` | 0 (forced 1 by SD_STORAGE) | Verilator `--timing` - changes the scheduler for the whole build |
| `DEVICECORE` (+ `DEVICECORE_FLOPPY` / `_DEMODMA` / `_BUSMASTER` / `_TAPE`, `NDDEVICECORE_DIR`) | 0 | Compile in the portable-C NDDeviceCore device models (the NDModulE seam) |
| `EXTRA_VDEFINES` | empty | Extra Verilog defines, e.g. `-DRTC_REAL_PERIOD`, `-DND120_SIM_RAM_64K`, the escape hatches above. Never `-DBOARD_CLK_FREQ` here: that is the make variable below |
| `BOARD_CLK_FREQ` | 39321600 | The board clock the simulated tick stands for (Hz). 39321600 keeps the refresh divider exactly /256 and the golden traces unchanged; e.g. `BOARD_CLK_FREQ=16666667 EXTRA_VDEFINES=-DRTC_REAL_PERIOD` reproduces the Basys3 real-time pacing |
| `EXTRA_CFLAGS` | empty | Extra C++ defines for the harness, e.g. `-DND120_COUNT_STERR` (execution-phase STERR counter, `Run120.cpp:693`), `-DND120_TRACE_VERIFY` (golden-trace emitter, `Run120.cpp:2100`) |
| `FLOPPY_IMG`, `RTC_BPUN` | see Makefile | Test images for specific targets |

---

## 3. Nexys 4 DDR build.tcl arguments

`vivado -mode batch -source build.tcl -tclargs <args...>` from
`fpga/nexys4ddr/`. Flags match with or without a leading dash, case-blind
(`build.tcl:103` `has_flag`), because cmd.exe splits `clk=10` into two words -
both `clk=10` and `clk 10` are accepted.

| Argument | Default | What it does |
|---|---|---|
| `clk=<MHz>` | 16 | CPU clock. Sets `ND120_N4DDR_MMCM_DIV` AND `BOARD_CLK_FREQ` together from the table below |
| `baud=<9600\|115200>` | 115200 | Console speed (`UART_BAUD_RATE`, and `ND120_CONSOLE_BAUD` for the VGA console) |
| `-noburn` | burn | Build only, no JTAG program |
| `-promload` | WCS preload | Runtime PROM->WCS load instead of `SKIP_WCS_LOAD` |
| `bramram` | DDR2 | Old BRAM-only backend (`MAIN_RAM_BLOCKRAM` + `ND120_BLOCKRAM_ADDR_BITS=16`) - ALIASING, forbids SINTRAN; A/B experiments only |
| `nocache` / `cache` | cache IN | `nocache` compiles the cache out (`ND120_NO_CACHE`). Runtime: sw[4] on the board |
| `nopanelclock` | panel clock ON | Falls back to the panel stub |
| `panel1834` | off | The ND operator panel with the LCD (`ND120_PANEL_1834` + `ND120_PANEL_U3`): the panel board in the machine, its picture on the screen. Runtime: sw[9] chooses the panel, the five push buttons and sw[10] are its keys. Refused together with `novgaconsole` |
| `novgaconsole` / `vgaconsole` | VGA console ON | Drops the VGA console + keyboard (serial stays either way) |
| `-VT100Terminal` | TDV2200 | Builds the VT100 (type 6) terminal module instead of the default TDV2200 (type 93) - see `ND120_TERMINAL_VT100` above |
| `ila` / `ilaslim` / `ilacache` | off | JTAG ILA probe sets; all three add `ND120_ILA_MARK_DEBUG` so the probed nets survive synthesis |
| `errfaprobe` | off | `ND120_ERRFA_PROBE`: latch the SINTRAN ERRFATAL register saves (0o4347-0o4353) and repeat them on the console TX after the halt. Zero BRAM |
| `physopt` | off | Post-place physical optimization (clock-up work) |
| `timingexplore` | off | `opt_design -directive ExploreWithRemap`, `place_design -directive ExtraTimingOpt`, `route_design -directive AggressiveExplore`. Measured on clk=45 with cache: WNS -6.780 -> -6.440, i.e. 0.34 ns of the 6.4 ns needed. Routing effort is not the lever |

Clock table (`build.tcl:66`): `clk=` 8, 10, 12, 16, 20, 25, 27, 33, 35, 38,
40, 42, 45, 50, 100. The build gate refuses to write a bitstream with
negative slack. The deployed configuration is `clk 33` + `physopt` with the
cache ON (33.333 MHz, 7.52 MIPS); 45.45 MHz also boots. See
`fpga/nexys4ddr/README.md` and `fpga/nexys4ddr/timing.md`.

---

## 4. Tang Nano 20K switches

Two flows, one source of truth: both put their pre-defines ahead of
`src/tang20k_defines.v` in the one ordered compilation unit. Gowin EDA
(`gowin_build.ps1`) builds every variant, including the deployed `fast20`;
the OSS suite (`make` in `fpga/tang-nano-20k/`) builds slow, crawl and full
only, and CI builds its bitstream. Install and flow notes:
`fpga/tang-nano-20k/README.md`.

### `gowin_build.ps1` (Windows PowerShell, Gowin EDA)

| Switch | Default | What it does |
|---|---|---|
| `-Variant slow\|crawl\|mid\|full\|fast20` | slow (6.75 MHz) | Clocking: crawl 3.375, mid 13.5, fast20 20.25 (**timing-clean, TNS 0 all clocks, Fmax 22.932 MHz = 13.2% margin after the sdc fixes** - the fastest signed-off clock), full 27 MHz (**13 failing endpoints, worst -0.839 ns** - the old "1667 violations" figure predates the sdc work and was mostly an unconstrained crossing; still NOT clean, do not trust unattended). Intermediate clocks are NOT usable - only simple ratios of the 27 MHz crystal can be signed off, see `fpga/tang-nano-20k/README.md` |
| `-Cache` | cache OUT | `ND120_FORCE_CACHE` - see the cache section above; does not currently fit this part |
| `-NoPanelClock` | panel clock ON | Falls back to the panel stub |
| `-Rig` | off | Bring-up rig build, the Gowin twin of `make RIG=1`: `TANG_RIG` define, `rig/nd120_rig_card.v`, and a pin file made in the build folder (`gowin-rig.cst`: the board pins without the LEDs and SD DAT1/DAT2, plus `rig/nd120_tang20k_rig_pins.cst`) |
| `-DiscsUncached` | cached | `ND_STORAGE_DISCS_UNCACHED`: every disc client direct, no storage-cache reuse |
| `-NoStorageCache` | cache synthesized | `ND_STORAGE_NO_CACHE`: storage-cache directory not built at all (forces `-DiscsUncached` behavior) |
| `-Gao` | off | Gowin Analyzer Oscilloscope core |
| `-PfCapture` / `-PcHistory` / `-JplCapture` / `-PtwrCapture` / `-PfPath` / `-PtOrder` / `-PfLog` / `-PgWrite` / `-StageTimer` | off | Capture-ring diagnostics (`TANG_*` defines). MUTUALLY EXCLUSIVE - one 16-bit debug port, one ring; the script refuses combinations. Each prints its decode script; see also `DEBUG-OPTIONS.md` in that dir |

### OSS `Makefile` (yosys/nextpnr, WSL)

| Variable / target | Default | What it does |
|---|---|---|
| `VARIANT=slow\|crawl\|mid\|fast20\|full` | slow | Clock variant via `-DTANG_VARIANT_*` |
| `CACHE=1` | 0 (cache OUT) | `-DND120_FORCE_CACHE` |
| `RIG=1` | 0 | Bring-up rig build: `-DTANG_RIG` and `rig/nd120_rig_card.v` (the LOKI card's latches, modelled). The 33 rig wires replace the six LEDs, SD DAT1 (ball 85 = BERROR) and SD DAT2 (ball 80 = /OE_INT), the SD card runs 1-bit. Pins: `src/nd120_tang20k.cst` without those lines + `rig/nd120_tang20k_rig_pins.cst`; output files get `-rig` in their name. Gowin flow: `gowin_build.ps1 -Rig` (same define, card model and pin file, made in the build folder as `gowin-rig.cst`) |
| `make check` | - | Netlist gates: `IO_sdram_dq` tristate + latch census |
| `make load` / `flash` | - | Program SRAM / config flash |
| `make gowin` | - | Delegates to `gowin_build.ps1` |

### Hand-edited defines in `src/tang20k_defines.v`

Board configuration that has no command-line switch yet - the file is the
authority and every define carries its own long comment:

- Device set: `TANG_FLOPPY` (ON), `TANG_WD` (ON), `TANG_SMD` (OFF - mutually
  exclusive with `TANG_WD` by BSRAM budget, guarded at elaboration).
- Always-on board facts: `GOWIN`, `TARGET_TANG20K`, `FPGA_FF_MODE`,
  `SKIP_WCS_LOAD`, `MAIN_RAM_SDRAM`, `ND_SDRAM_PACK16`, `ND_STORAGE_PORT`,
  and the `ifndef ND120_FORCE_CACHE -> ND120_NO_CACHE` cache default.
- A long tail of commented-out capture defines (`TANG_WD_TRACE_DUMP`,
  `ND_WD_TRACE_*`) - read the comments there before enabling any; several
  take over the console permanently once they fire.

---

## 5. Basys3 vivado_build.tcl arguments

`fpga/basys3/` drives a Vivado project that lives outside the repository
(its location is set in `vivado_build.tcl`). This board synthesizes but does not meet timing
and does not boot.

| Argument | What it does |
|---|---|
| `full_synth` | REQUIRED for a real ~1h re-synthesis; without it the existing `synth_1` checkpoint is reused |
| `skip_program` | No Hardware Manager / JTAG / SPI flash |
| `no_reset_synth` | With `full_synth`: keep the previous run instead of `reset_run synth_1` |
| `backup_bit` | With `full_synth`: save the previous bitstream as `ND120_TOP.before_synth.bit` |

Fixed defines the script enforces (`vivado_build.tcl:213-256`):
`FPGA_FF_MODE`, `SKIP_WCS_LOAD`, `MAIN_RAM_BLOCKRAM`,
`BOARD_CLK_FREQ=16666667`, `UART_BAUD_RATE=9600` (console COM3 9600 7E1 -
this board stays at the thumbwheel-true 9600).

---

## 6. MiSTer

`fpga/mister/` (Quartus 17.0.2, `nd120.qpf`/`nd120.qsf`). SINTRAN boots on
the DE10-Nano (`fpga/mister/README.md`). There are no
command-line switches: the ND-side defines are `VERILOG_MACRO` lines in
`nd120.qsf` - `FPGA_FF_MODE`, `BOARD_CLK_FREQ=20000000`,
`UART_BAUD_RATE=115200`, `ND120_UART_DELAY_FRAMES=173`, `MAIN_RAM_SDRAM`,
`ND_SDRAM_PACK16`, `ND_SDRAM_DQ16`, `ND_SDRAM_REFRESH_US=7`,
`QUARTUS_RAM_INFER`, `ND120_PANEL_CLOCK`, `ND120_MIPS_TAP`,
`ND120_NO_CACHE` (the cache plus the three disc devices do not fit the
Cyclone V), `SKIP_WCS_LOAD` and `QUARTUS_LATCH_RENAME`. Each line carries
its reason in a comment there. `VERILATOR_SIM` must never be set. The
commented `MISTER_*` macros are the standard MiSTer framework options, not
ND-120 options. `ND120_STORAGE_PROBE` (commented out, default OFF) prints
the mount flags and WDISK request/done/error counters on the console
(`rtl/nd120_storage_probe.v`) - debug only.

**Storage:** no `SD_STORAGE`, no SD card, no FAT. The images are files
mounted from the OSD; `nd120.sv` instantiates `hps_io` with
`VDNUM=5, BLKSZ=2, WIDE=1` and `rtl/nd_storage_mister_devices.v` serves the
core's FDISK/WDISK/TAPE seams from them through `rtl/nd_storage_hps.v`
(hps_io's block interface, one 2048-byte storage block = one 4-block HPS
transaction). Slot map = OSD `S<n>` line = hps_io index: 0 floppy drive 0,
1 floppy drive 1, 2 Winchester unit 0, 3 Winchester unit 1, 4 paper tape
(`.BPU`/`.TAP`, the HPS matches 3-character extension groups). One
parameter matters: `BYTE_SWAP` on `nd_storage_hps` (default 1: HPS words
little-endian, ND image words big-endian). Gates: `fpga/mister/sim`
`test-storage-hps`, `test-storage-devices`. The `INCLUDE_*` parameters of
`ND120_CORE` in `nd120.sv` are TAPE/FLOPPY/WD = 1, SMD = 0.

---

## 7. MEGA65

`fpga/mega65/build.tcl` (Vivado, MiSTer2MEGA65 framework). Arguments:

| Argument | Default | What it does |
|---|---|---|
| `board=r3\|r4\|r5\|r6` | r6 | Board revision. R3 uses the HyperRAM (through the Nexys `MEM_RAM_49_DDR2` seam, `MAIN_RAM_DDR2`) and a 13.333 MHz CPU; R4-R6 use the SDRAM (`MAIN_RAM_SDRAM`, `ND_SDRAM_PACK16`, `ND_SDRAM_DQ16`, `ND_SDRAM_REFRESH_US=7`) at 20 MHz |
| `nocache` | cache IN | Adds `ND120_NO_CACHE` |
| `nopanelclock` | panel clock ON | Drops `ND120_PANEL_CLOCK` |

Always set: `FPGA_FF_MODE`, `BOARD_CLK_FREQ` (13333333 or 20000000),
`UART_BAUD_RATE=115200`, `SKIP_WCS_LOAD`, `ND120_MIPS_TAP`. Build notes and
toolchain traps: `fpga/mega65/docs/00-plan.md`.

---

## 8. QMTECH A35T

`fpga/qmtech-a35t/build.tcl` (Vivado, in-memory flow). Arguments:
`-promload` (runtime PROM->WCS load instead of `SKIP_WCS_LOAD`),
`-nopanelclock`, `-noburn`. Fixed defines: `FPGA_FF_MODE`,
`MAIN_RAM_SDRAM`, `ND_SDRAM_PACK16`, `ND_SDRAM_DQ16`,
`ND_SDRAM_REFRESH_US=7`, `ND_STORAGE_NO_CACHE` together with
`ND_STORAGE_DISCS_UNCACHED` (neither is optional without the other),
`SDFAT_NO_LFN`, `ND120_PANEL_CLOCK`, `BOARD_CLK_FREQ=20000000`,
`UART_BAUD_RATE=115200`. The reason for each is commented in the script.

---

## 9. Cmod A7-35T

`fpga/cmod-a7-35t/build.tcl` (Vivado, in-memory flow). Arguments:
`-promload` (runtime PROM->WCS load; WCS preload is the default)
and `-noburn`. Fixed defines: `TARGET_CMOD_A7`,
`FPGA_FF_MODE`, `MAIN_RAM_BLOCKRAM`, `BOARD_CLK_FREQ` (27 MHz),
`UART_BAUD_RATE=115200`. The CPU clock divider is `ND120_CMOD_MMCM_DIV`
(section 1); a slower clock needs it and `BOARD_CLK_FREQ` changed together.

---

## 10. Debug and trace build defines

These change observability, not the machine. They are documented where they
live - this section only says where that is:

- **Tang capture rings and probes** (`TANG_PF_CAPTURE`, `TANG_PC_HISTORY`,
  `TANG_JPL_CAPTURE`, `TANG_WD_TRACE_DUMP`, `ND_WD_TRACE_*`, ...):
  `fpga/tang-nano-20k/DEBUG-OPTIONS.md`, `fpga/tang-nano-20k/TRACE-CAPTURE-GUIDE.md`,
  and the comments in `src/tang20k_defines.v` / `gowin_build.ps1`.
- **Nexys ILA / probes** (`ND120_ILA_MARK_DEBUG`, `ND120_ERRFA_PROBE`):
  `fpga/nexys4ddr/build.tcl` comments and `docs/ILA-PROBE-SEMANTICS.md`.
- **RTL trace defines** sprinkled through the sources (`ND120_SMD_TRACE`,
  `ND120_WD_TRACE`, `ND120_PARFLAG_TRACE`, `ND120_PANEL_CLOCK_TRACE`,
  `ND120_MEMTRACE`, `ND120_DMA_STALL_DBG`, ...): grep for the symbol; each is
  commented at its `ifdef`. Enable via `EXTRA_VDEFINES` in `runSim/`.
- **C++ harness probes** (`ND120_COUNT_STERR`, `ND120_TRACE_VERIFY`): compile
  into `Run120.cpp` via `EXTRA_CFLAGS` (section 2).

---

## 11. Runtime environment variables (runSim harness)

These are NOT build options: `Run120.cpp` reads them with `getenv()` when the
already-built sim starts, so no recompile is needed. Grep `runSim/Run120.cpp`
for the name to see each one's exact behavior. Grouped:

- **Golden-trace verify:** `ND120_TVERIFY_OUT`, `ND120_TVERIFY_SYMS`,
  `ND120_TVERIFY_MAX`, `ND120_TVERIFY_NOEXIT`, `ND120_TVERIFY_ARM_ADDR`
  (with the `ND120_TRACE_VERIFY` compile-time probe).
- **Cache probes:** `ND120_CACHE_TRACE`, `ND120_CACHE_PPN`,
  `ND120_CACHE_PPN_DT`, `ND120_CACHE_WIN`, `ND120_CWIN_AT`,
  `ND120_CWIN_PPN`, `ND120_CWIN_WRITE`, `ND120_INHIBIT_TRACE`.
- **Traces:** `ND120_LIVE_TRACE`, `ND120_START_TRACE`, `ND120_INSTR_TRACE`
  (env-gated), `ND120_DMA_TRACE`, `ND120_WCS_TRACE`, `ND120_WCS_RD`,
  `ND120_WCLIM_TRACE`, `ND120_CSA_WATCH`, `ND120_STSCHG_MIN`,
  `ND120_CYC_WINDOW`.
- **Input / load pacing:** `ND120_SEND_GAP`, `ND120_STDIN_GAP`,
  `ND120_STDIN_DEBUG`, `ND120_SCRIPT_GAP`, `ND120_SCRIPT_BUDGET`,
  `ND120_SCRIPT_DEBUG`, `ND120_AMP_SETTLE`, `ND120_BINLOAD_FILE`,
  `ND120_BINLOAD_GAP`, `ND120_BINLOAD_SETTLE`, `ND120_BINLOAD_CHECK`.
- **Operator panel keys** (only in a build with `PANEL_1834=1`):
  `ND120_PANEL_KEYS="start:mask:hold,..."` presses keys of the ND operator
  panel: `start` = clocks after the first console prompt, `mask` = the keys in
  hex (bit 0 = key 1 STOP ... bit 5 = key 6 LISTEN), `hold` = clocks held. The
  harness then prints every change of the panel's output byte, of the RUN
  lamp, of the machine's master clear line and of the LCD text.
  `ND120_PANEL_TRACE=1` also prints every frame the panel takes in (64 words)
  and every byte its chip writes to the LCD, in order. The compile-time console script
  `-DSCRIPT_INPUT -DSCRIPT_CMD_PANELLOOP` starts a one-instruction loop first,
  so that there is a running program to stop.
- **Images / preload:** `ND120_FLOPPY_IMG`, `ND120_FLOPPYCORE_IMG`,
  `ND120_PRELOAD_BPUN`.
- **Run limits:** `ND120_MAX_TICKS`, `ND120_MAX_CNT`.
- **DMA test rig:** `ND120_DMA_TEST`, `ND120_DMA_GAP`, `ND120_DMA_XCHECK`.

