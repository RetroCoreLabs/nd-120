# ND-120 memory-parity semantics: what the self-test and runtime actually require

This page is the basis for the 18-bit -> 16-bit SDRAM packing
(`ND_SDRAM_PACK16`). Every claim below carries a microcode reference; the
semantics are pinned by testbench (see section 6), not by this prose.

---

## 1. Verdict

**The ND-120/ND-110 CPU self-test does NOT test memory parity.** It is a
pure CPU-core test (ALU, shifts, register file, STS, loop counter, SWAP,
PIC/PID). It never writes bad parity, never reads stored parity bits back,
and never waits for a parity-error flag or trap. Of the three ways a
self-test could touch parity - (a) stored-parity readback,
(b) error-flag-on-readback, (c) datapath-only exercise - **none applies: the
self-test does not exercise memory parity at all.**

Runtime software (SINTRAN) consumes parity only through the **error
machinery**: internal interrupt level 14 with an IIC code, plus the
**PES** (Parity Error Status) and **PEA** (Parity Error Address) internal
registers read via `TRA`. **No code path reads stored parity bits as data.**

Consequence: **COMPUTED PARITY** is sufficient. Store 16 data bits, two ND words per 32-bit SDRAM
location; generate parity on the read path so the AM29833A checkers always
see consistent parity. No stored-bad-parity shim, no side-band BRAM window,
no side-band SDRAM region is required.

## 2. Ground truth used

- **Clean ROM-validated ND-110 source** (same labels as ND-120; the
  authoritative semantic decode):
  `$ND_REPOS/ND110Compile/ND110Compile/uCode/ND-110-RASK.uc`,
  self-test at lines 4859-5199.
- **L-EPROM decode** (bit-exact):
  the nd120uc repository, `source/nd-120-delilah.uc`, self-test at
  octal o2053-o2156. (Labels/comments in this range are OCR-polluted -
  trust the bits, not the labels.)
- **Address-annotated listing**:
  `Code/Microcode/ND-120-DELILAH-L.LISTING.txt`
  lines 5290 (self-test start), 5518 (o2123), 5676 (o2156 STERR).
- Token semantics: `nd120uc/scripts/nd120_tokens.json` (`IDBS,PEA` =
  "PEA-REGISTER -> IDB", `IDBS,PES` = "PES-REGISTER -> IDB"; no token
  forces bad parity or inhibits the parity generators).

## 3. The self-test, subtest by subtest

Entry `SELFT:` at octal **o2053** (RASK.uc:4862; listing line 5290). Eight
subtests; each preloads R2 with a fixed error code before running:

| # | RASK.uc line | Tests | Error code (R2, octal) |
|---|--------------|-------|------------------------|
| 1 | 4867 | ALU: 0-1+1=0 | 400 |
| 2 | 4887 | ALU add-loop: 0+1*5=5 | 1000 |
| 3 | 4917 | shift double left | 1400/2000 |
| 4 | 4966 | -1 -> R5, 0 -> Q | 2400/3000 |
| 5 | 4998 | 170(AARG) -> SWAP = 74000 | 3400 |
| 6 | 5023 | loop counter LC, shift-right-double via GPR | 4000/4400 |
| 7 | 5072 | STS + register file (COMM,EWRF) | 5000/5400/6000 |
| 8 | 5123 | PIC/PID register | 6400 |

No PARITY subtest. No `MOR`/`PEA`/`PES`/`ECC` **write** anywhere in the
program. The only parity mentions in the microcode are
UART even-parity comments (o1724-o1761, o4090-o4096) - serial-line parity,
unrelated to memory.

**TEST 6 is the loop the Verilog boots into** (o2116-o2123; the
"Phase 4" self-test loop of `Verilog/docs/boot-golden-spec.md`). It is a
shift/loop-counter test, not a parity test.

## 4. The `IDBS,PEA` word, the parity chip and STERR

**The `IDBS,PEA` word at o2123** looks like a parity read but is not one.
Decoded L-EPROM word:
`ALUD,NONE ALUF,A+Q LCOUNT IDBS,PEA T,HOLD T,NEXT` (delilah.uc o2123;
RASK.uc:5064-5066, whose comment literally reads `% LOOP BACK`).
`ALUD,NONE` discards the ALU result; the word's real job is `LCOUNT`
(decrement the loop counter) and fall-through for TEST 6. The IDB-source
select is a **don't-care** - the PEA read is never consumed, never
compared, never checked. This is loop plumbing, not a parity test.

**The parity chip.** `Verilog/Shared/support/AM29833A.v` implements real
parity (PAR_OUT = ~(^R) on transmit, 9-bit receive-side check register
driving ERR_n).

**`STERR:` is at o2156** in the L EPROM
(delilah.uc o2156; RASK.uc:5193; listing line 5676) and it is not a
counter: it is the error *display/halt* routine - a failing subtest jumps
to STERR/STER1/STER2, which display error number R2/R2+1/R2+2 and then
`% LOOP ON ERROR` (RASK.uc:5197). A failing CPU parks displaying the
failing subtest's code. (o1134 is unrelated firmware-loop code: `FWLO3`,
`IDBS,SWAP`.)

## 5. Runtime (SINTRAN) parity surfacing

- **`TRA PES`** - handler `TAPES` reads `IDBS,PES` (RASK.uc:8864; L-EPROM
  o3673, delilah.uc line 10944). A second path `APES1` at o0514
  (delilah.uc line 2235) does `COMM,SIOC`, commented "TRA PES ... NEED TO
  CLEAR DOWN PARERR INTERRUPT FROM THE ON-BOARD MEMORY".
- **`TRA PEA`** - handler `TAPEA` reads `IDBS,PEA` (RASK.uc:8868; L-EPROM
  o3675, delilah.uc line 10954).
- **`TRA IIC`** - `AIIC1` (RASK.uc:2059; delilah.uc o0500) returns the
  internal interrupt code used on the level-14 dispatch to distinguish
  memory/parity errors from other internal faults.

All of these read **purpose-built error registers**, not parity bits as
data. Note also that in the RTL the parity-error path is
switch-disabled: `MEM_DATA_46.v` ties the PAL_45008B `SWDIS_n` input to
GND ("SW4 - Parity disable ... HERE: Disabled!").

## 6. The pinned contract (what the testbench encodes)

For the packed 16-bit storage mode (`ND_SDRAM_PACK16`):

1. **Data round-trip:** all 16 data bits (DD[16:9], DD[7:0]) of every ND
   word are stored and read back exactly; two adjacent ND words (even/odd)
   sharing one 32-bit SDRAM location are fully independent - writing one
   never disturbs the other (DQM lane-masked single-access writes, no
   read-modify-write).
2. **Computed parity on read:** DD[8] and DD[17] are regenerated as odd
   parity (DD[8] = ~^DD[7:0], DD[17] = ~^DD[16:9]), so `CORR_n` = 1 and
   the AM29833A receive-side check always passes for stored data.
3. **Bad-parity writes are absorbed:** a write with deliberately wrong
   DD[8]/DD[17] stores the 16 data bits; readback returns the data with
   CORRECT (computed) parity. This is a deliberate, documented semantic
   change from stored-parity 18-bit mode, licensed by sections 3-5: no
   self-test or runtime path observes it.
4. **18-bit mode of the SDRAM backend:** without `ND_SDRAM_PACK16` the
   SDRAM backend keeps the 18-bit one-word-per-location behavior, including
   the stored-bad-parity round-trip.

Testbench: `Verilog/fpga/tang-nano-20k/sdram-bridge/sim/` - the 18-bit tb
(`test`) plus the packed-mode tb (`test-pack16`), both registered in
`Verilog/tests/run_all_tests.sh` and emitting `TB_RESULT: PASS`.

## 6b. No FPGA target stores parity

**FPGA block RAM is never spent on parity bits.** One bit per word costs
a whole RAMB18 per chip (the smallest block the tools allocate) to hold data
nothing reads back.

The backends below therefore drop DD[8] / DD[17] on write and regenerate them
on read as odd parity of the byte returned - `PAR = ~^data`, the Am29833A
convention:

| Backend | Target | Parity on read |
|---|---|---|
| `MEM_RAM_49_SDRAM` (`ND_SDRAM_PACK16`) | Tang | regenerated |
| `SIP1M9` `ramSize=3` | Basys3 | regenerated |
| `SIP1M9` `ramSize=2` | Verilator | regenerated |
| `MEM_RAM_49_BLOCKRAM` | FPGA variant | regenerated, 16-bit array |
| `MEM_RAM_49_SIM` | Verilator | regenerated always |

The sim backends regenerate too, on purpose: a backend that
stores parity in Verilator while the FPGA regenerates it would be a
sim-vs-board split. There is no switch that turns parity storage on.

Tests:

- `Shared/support/sim :: test-am29833a-parity` - drives the chip that actually
  checks parity over all 256 byte values: regenerated parity must never fault,
  the inverted bit must always fault, and constant 0 faults exactly 128/256.
- `CPU-BOARD-3202/circuit/sim :: test-memchain{,-blockram,-sim}` - the same
  chain testbench against three backends. Its parity sweep writes 16 patterns
  **with deliberately wrong parity** and requires correct regenerated parity
  back, so storing, zeroing or inverting all fail. A
  build with Q9 forced to 0 fails 35 checks.

Whether parity is CHECKED on the board:

1. `MEM_43.v` passes the local parity error through:
   `assign LPERR_n = s_lperr_n;`.
2. `AM29833A.v` evaluates its parity check only when
   `!ReceiveMode` while `MEM_DATA_46` wires the memory bus to T and LBD to
   R - so a memory READ is receive mode and the board's check does not
   evaluate there at all.

## 6c. The forced-parity-error probe path (TRR ECCR)

- Links 1-3 of the probe path exist: TRR ECCR (IOX 100115)
  is decoded in `CGA_MAC_APOS_CALCA.v` and reaches the memory sheets;
  PAL_45008B latches TST/DISB and drives both AM29833A output enables on a
  test write; `AM29833A.v` forced-error mode inverts the parity bit.
- Link 4 is the break: the backends regenerate parity on read, so the
  injected error is healed.
- Verilator only: `MEM_RAM_49_SIM.v` stores a per-byte-lane "deliberately
  corrupted" flag (b0_lo_bad .. b2_hi_bad), set only by a forced-error
  write and used to invert the computed parity on read; it does not
  self-clear.
- Limits: the FPGA path regenerates parity, so a board reports
  Mpm 5; PGS has no lock (reference: errors lock PGS, TRA PGS unlocks;
  CGA_IDBCTL_PGSREG has none and EPGSN never reaches it).

## 7. References

- Bridge design: `Verilog/docs/nd120-dram-memory.md` section 6
- Storage consumer of the freed half: `Verilog/docs/nd-storage-design.md`
- Parity transceiver RTL: `Verilog/Shared/support/AM29833A.v`;
  instantiation `Verilog/CPU-BOARD-3202/circuit/MEM_DATA_46.v`
