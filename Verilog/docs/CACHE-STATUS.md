# The ND-120 cache: how it works and how to test it

All 8 tests of the machine's own cache diagnostic (`CACHE-1X0-A00` under
TPE) pass on the Nexys 4 DDR, and the cache is compiled in by default there
(`fpga/nexys4ddr/build.tcl`, runtime on/off on slide switch `sw[4]`).

## Where the cache runs

| Board | Cache |
|---|---|
| Nexys 4 DDR | compiled in by default; runs at 33.333 MHz (7.52 MIPS). `-tclargs nocache` compiles the RAMs out (`ND120_NO_CACHE`). |
| Tang Nano 20K | out (`ND120_NO_CACHE`): a live cache needs 28330 logic cells against the GW2AR-18's 20736 (`build-defines.md`). |

Build facts, measured on the Nexys: the cache builds, fits and boots
(WNS +0.166 ns, about 0.1 ns less margin than the same
build without it). The four cache tag/data RAMs read asynchronously
(`TMM2018D_25 #(.ASYNC_READ(1))` in `CPU_MMU_CACHE_25.v`), so on Xilinx they
are distributed RAM: +1014 LUTs (+961 LUT-as-memory), -2 BRAM tiles. With the
cache in, the routed worst path is about 28.0 ns, a ceiling near 35.6 MHz;
45 MHz with the cache is not reachable (`fpga/nexys4ddr/timing.md`).

## How a cache hit works (the chain, read from the RTL and the sheets)

`HIT` requires the used bit (`CPU_MMU_CACHE_25.v`):

```verilog
assign s_hit = !s_used_n & !s_hit_1_0_n[0] & !s_hit_1_0_n[1] & !s_cwr;
```

On sheet 25 HIT is a 74S260 5-input NOR (21H): pin 1 `USED~`, pins 2/3
`HIT~1`/`HIT~0`, pin 12 the net `CWR`, pin 13 ground. HIT is high only when
all five are LOW. So if the used bit never sets, the hit rate is a true 0%.

A cache write is `PAL_44402D` asserting WCA
(`DesignDocuments/PAL-Code/SRC/44402D.txt`):

```
WCA = /RT * DT * EWC * CYD * /FMISS * /LSHADOW    ; WRITE OUTSIDE SHADOW
    + RT * /IHIT * EWC * CYD * /FMISS * /LSHADOW  ; FETCH/READ WITHOUT HIT
```

and the rest of the write chain is:

```
inhibit-bit RAM CHIP_20G  ->  WCINH_n   (CPU_MMU_PT_29.v)
  -> s_ewc_n = ~(s_brk_n & s_con & s_wcinh_n)   (CPU_MMU_CACHE_25.v)
  -> PAL_44402D: WCA
  -> PAL_44511A: CWR = MREQ * WCA + CWR * /CLK
  -> /CUP := /CWR * MREQ                         -> Cache Status bit 0
```

In `PAL_44402D` only `IHIT`, `NUBI`, `NUBD` are registered (`:=`, pins
14-17); `WCA` and `USED` are combinational (pins 18/19). The used-bit RAM is
`Am9150 CHIP_21F`; bit 1 is the data half (NUBD), bit 0 the instruction half
(NUBI). CA10 selects the instruction/data half.

### The cache-inhibit map

Measured in Verilator (`ND120_WCLIM_TRACE=1`). Three microwords
carry the WCHIM command: **01071, 02046 and 03713**.

- Power-up: microwords 02045/02046 sweep all 16384 pages with data 0, so
  after reset **every page is cache-inhibited** until the limits are set.
- `TRR LCIL` / `TRR UCIL` each re-sweep the whole map through microword
  01071. Limits `0:037777` leave 0 pages enabled; limits `000100:000200`
  leave exactly the 65 pages 100..200 inhibited.

The PPN OR at `CPU_MMU_PT_29.v` (`s_ppn_25_10_in | s_ppn_25_10_out`) is a
correct wired-OR model of the one bidirectional `PPN(25:10)` bus on sheet 29:
the CPU side drives all zeroes whenever `LAPA_n` is high (`CPU_15.v`), and
`CPU_MMU_PPNX_28` drives PPN25-PPN18 (the inhibit bit is PPN25) from the IDB.

### DMA and stale lines - the HIT gate

The schematic drives the cache data SRAMs (23F/24F, `CS~ = ECD~`,
`W~ = WCA~`, `OE = GND`) onto the wired-OR `CD` bus for the whole first part
of every read, with no HIT gate - by design (PAL 44306A: "ENABLE IN THE FIRST
PART OF READ/FETCH CYCLES"). On a miss the refill (`WCA`) forces the SRAM
output to 0 while it writes, so memory data survives the OR. On a
**cache-inhibit page** there is no refill, and DMA writes bypass the cache, so
a line still holding old non-zero data (cached during an earlier init-clear,
then overwritten in memory by floppy DMA) jams the OR over the correct word
(the TPE banner then prints `INST\x7f\x7fCTION`). The RTL therefore gates the
drive, which the hardware does not:
`CD_15_0_OUT = s_hit ? s_cd_15_0_out : 0` in `CPU_MMU_CACHE_25.v`; the raw
schematic behaviour is `-DND120_CACHE_DRIVE_UNGATED`. The hardware-faithful
alternative - never hold stale data for a page that becomes inhibited (clear
the data SRAM on CCLR, which resets only the Am9150 used bits, or
invalidate on DMA writes) - is not built.

## Four places where the model must match the parts

| # | Where | How it works | What goes wrong otherwise |
|---|---|---|---|
| 1 | `PAL/PAL_44511A(_EN).v` CWR | The listing's `CWR = MREQ*WCA + CWR*/CLK` is a level latch (PALASM `=` is combinational; a PAL16R4 has flip-flops only on Q0-Q3). The RTL models it as that latch: set on MREQ*WCA, held while CLK is low. | A clocked CWR is held only at the CLK rise, four cycle states after WCA (state d) has gone, so `/CUP := /CWR * MREQ` never sees it: the diagnostic reports "CUP does not work". |
| 2 | `PAL/PAL_44511A(_EN).v` pin 19 | Sheet 34 wires pin 19 straight to net `CWR` with no inverter, and the sheet-25 NOR needs it LOW on a read. The listing declares the pin `/CWR`, the schematic draws `CWR`; the RTL follows the schematic: `assign CWR_n = OE_n ? 1'b0 : CWR;` | With pin 19 driven as `~CWR`, HIT can only fire while the cache is being written - never on a read ("DATA is taken FROM MEMORY when present in DATA CACHE"). |
| 3 | `Shared/support/Am9150.v` | The real Am9150 clears "in two cycle times". The model has one valid flip-flop per location; /R clears all in one clock; a write sets its valid bit; nothing is dropped. | The diagnostic clears and then writes a few hundred clocks later. A model that clears its array with a 1024-step sweep and drops writes during it leaves the line tag-valid, data-valid, used = 0. |
| 4 | `DECODE-GateArray/DGA/circuit/DECODE_DGA_IDBS.v` EPANSN | EPANSN is a combinational decode of the live CSIDBS field for o20 (MIPANS). OPCOM input needs the combinational window with the 1-sysclk control-store read, so it stays, but it is shut for the whole RWCS microinstruction by `RWCSN` from the 44408B on sheet 34 - an input the real gate array does not have. `-DND120_EPANS_REGISTERED` gives the pin-exact registered EPANSN (the OPCOM console is then dead, measured on the board and in Verilator). | During an RWCS read the control store outputs the DATA word, and a word whose bits 41:37 = o20 turns on the panel status driver (74LS244 33B, `{PRES, FUL~, READ, VAL}` on IDB 15:12, 68705 status on 11:8), which is OR-ed into the read-back: test 1 fails with found = expected OR a panel word (`163400` on the board, `100000` = PRES alone in Verilator, whose panel is a stub). |

Two more:

- **Async cache RAM read.** The real TMM2018 is a 25 ns async SRAM, so the
  four cache chips (and only those) have `.ASYNC_READ(1)`. With a synchronous
  read the tag arrives a state late: HIT is too late to end the cycle at
  states b/c (PAL 44601) but early enough to stop the memory request at
  state d, and test 2 ends in `UNEXPECTED INTERNAL INTERRUPT level 2, code 4`
  at 177006B.
- **The HIT gate** (above).

The `PAL/sim` provenance gate ("22 PALs agree with their listing on every
output") does not compare combinational-vs-registered intent, so it does not
catch a fault like number 1.

## Other inputs to the write chain

| Input | Where it comes from |
|---|---|
| `CON` (SW1 cache switch) | `SW1_CONSOLE` comes from the board top's `CACHE_SW` (`ND120_CORE.v`): Nexys slide switch `sw[4]`, down = on; tied high in Verilator (`ND120_TOP.v`) and on the Tang |
| `PD1`, `PD2` | tied 0 in `ND3202D.v` |
| the cache RAMs | the block without them is inside `ifdef ND120_NO_CACHE`; a cache build takes the `else` branch |
| CA10 on a data write | a DGA flop with an async clear on WRITE & UCLK (A237), by design; the DGA clears it in time (Verilator) |

## CACHE-1X0-A00 results

The diagnostic is on the TPE floppy (`FLOPPY1.IMG`): `1560&` -> TPE ->
`LOAD-PROGRAM CACHE-1X0-A00`, then `RUN 1-8`.

| Test | Result |
|---|---|
| 1 Control store (upper 1K, the microinstruction cache store) | PASS - 0 error lines |
| 2 Basic functions | PASS on the Nexys board and in Verilator |
| 3 Inhibit limits | PASS on the Nexys board and in Verilator |
| 4-8 | PASS on the Nexys board |

The load-time line `Cache updated bit: Working` is not evidence that the
used bit works: it also prints `Working` on a bitstream where test 2 reports
CUP dead.

## Running the diagnostic in Verilator

```
cd Verilog/runSim
make compile VERILOG_TAPE=0 SD_STORAGE=0 DEVICECORE=1 DEVICECORE_FLOPPY=1 \
     USE_LATCHES=0 EXTRA_VDEFINES="-DND120_SIM_RAM_64K" \
     SDFAT_SUPPRESS="-Wno-PINMISSING -Wno-IMPLICIT -Wno-DECLFILENAME -Wno-BLKSEQ -Wno-TIMESCALEMOD"
mkfifo /tmp/nd_in; sleep 100000 > /tmp/nd_in &
ND120_FLOPPYCORE_IMG=FLOPPY1.IMG ./obj_dir/VND120_TOP < /tmp/nd_in > out.log &
printf '1560&' > /tmp/nd_in                                  # wait for TPE>
printf 'LOAD-PROGRAM CACHE-1X0-A00\r' > /tmp/nd_in           # wait for the 2nd TPE>
printf 'RUN 2\r' > /tmp/nd_in
```

- `Initialize memory : >` is NOT a prompt: TPE clears all memory before the
  run, one `>` per bank, about 600M sim cycles (~35 min) whatever the sim RAM
  size. Anything typed there reaches TPE afterwards as a command. The program
  never echoes.
- `--public-flat-rw` is not needed and makes the sim about 4x slower.
- Probes in `runSim/Run120.cpp`, all environment variables:
  `ND120_CACHE_TRACE` (every WCA/CWR/CUP transition), `ND120_CACHE_WIN=n:count`
  (from the n-th WCA on: CA, PPN, tag/data read back, used bits, both HIT
  comparators, CD into MMU and CPU), `ND120_CACHE_PPN=<page>` and
  `ND120_CACHE_PPN_DT=1` (one line per cycle / per clock on one page),
  `ND120_CWIN_PPN` / `ND120_CWIN_WRITE`, `ND120_WCLIM_TRACE`,
  `ND120_WCS_RD` and `ND120_WCS_TRACE` (control-store reads),
  `ND120_CYC_WINDOW` (cycle states).
- **Probe trap:** the probe block runs once per sysclk period with
  `top->sysclk == 1`. A probe gated on `top->sysclk == 0` never fires and reads
  as "this never happens".
- **Verilator folds plain alias wires** (`assign s_x = X`) even under
  `--public-flat-rw`; wires the probes need carry a
  `/* verilator public_flat_rd */` mark (six in `CPU_MMU_CACHE_25.v`).
- On the board the matching ILA probe set is `-tclargs ilacache`
  (`DBG_CACHE`: `[0] LSHADOW [1] FMISS [2] CYD [3] BRK_n [4] WCINH_n [5] WCA_n
  [6] WCLIM_n [7] PPN25`). In `IMS1403_25.v` the RAM output is forced low for
  the whole of a write, so a `WCINH_n = 0` seen during a write is the model,
  not the stored bit.
