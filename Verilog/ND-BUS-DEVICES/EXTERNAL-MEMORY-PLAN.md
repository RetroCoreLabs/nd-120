# External ND-bus memory card - analysis and plan

**Next:** memory-card firmware for the LOKI rev1 board, tested against the Verilator ND-120 first (step 5 and section 9).

Goal: a memory card on the ND-100 bus, OUTSIDE the ND-120 board's own memory, that
- answers only its own address range, set by a start (lower limit) and a size;
- is read and written by a DMA master (LOKI C test) first;
- is then found by the CPU and reported by TPE CONFIGURATION;
- follows the ND specification for memory cards.

Every fact below names its source. Items marked **NOT VERIFIED** are open and must be
checked before anything is built on them.

## 1. What the ND specification says a memory card is

Source: ND-06.026 (ND-110 Functional Description) section 5.7.1-5.7.2, and the ND
service manual ND-NDSH02-03 section 5.4.3 (memory layout example), both in NDInsight
under `Reference-Manuals/`.

- **Lower Limit (LL) switch**: two or three OCTAL digits, the card's first address.
- **Upper Limit (UL) display**: the card works UL out itself from LL and its own size,
  and shows it. The card answers addresses LL to UL-1.
- **Unit of LL/UL: 16K words (32 KB).** Checked three ways: a 64K-word card gives UL
  04; two 512K cards give UL 040 then 100; the service-manual table has LL 04 =
  128 KB, LL 10 = 256 KB, LL 30 = 768 KB.
- "All memory cards connected to the ND-100 bus listen to the address on the bus...
  Only the card containing the given address will answer" (5.7.2).
- Memory runs asynchronously, each card with its own timing (5.7.2).
- Real cards carry ECC and an ECC DISABLE switch (ND-06.026 5.7.1). Every card below
  stores 22-bit words = 16 data + 6 ECC bits:

| Card | PCB | Part no. | DRAM | Size in 16K-word units (UL - LL) |
|---|---|---|---|---|
| ND-370, 1 MB | 3042 | - | - | 0o40 |
| ND-380, 2 MB | 3042 | 322672 | 88 x 256K x 1 | 0o100 |
| 4 MB | 3097 | 324146 | 44 x 1M x 1 | 0o200 |
| 8 MB | 3097 | 324537 | 88 x 1M x 1 | 0o400 |

  Sources: ND-06.026 Table 8 (ND-370/ND-380 and print 3042); part numbers and chip
  counts for 322672, 324146, 324537 from the card descriptions Ronny supplied. The
  size-in-units column is worked out (size / 32 KB), not read from a manual.
- The 8 MB card fills 0o400 units. With LL 0o400 it would end at 0o1000 (8M words).
  It must not start below 0o200 on our 4 MB board.
- Optional slot-position addressing (LL switches both set to 8) exists only for 64K
  cards; not planned here.

Plan: the card gets an LL setting (octal, in 16K-word units) and a size in 16K-word
units, and computes UL. **Decided by Ronny:** start and size are set by SWITCHES (valid at
power-on, as on ND cards), with LEDs on the card that show the selection in an easy
readable way for the user. On the rig these are settings in the C firmware; on a real
PCB, switches and a display.

## 2. Where the card may sit

- The ND-120 board keeps a CPU access on the board only when physical address bits
  23-21 are 0: word addresses 0 to 0o7777777 (2M words, 4 MB). Everything higher goes
  to the bus. Source: `Verilog/PAL/PAL_44445B.v` (4 MB programming); the bus-side
  decode for incoming DMA is `PAL_44446B`.
- The address space is 24 bits = 16M words.
- Real 3202D boards had 2, 4 or 6 MB (`CPU-BOARD-3202/circuit/MEM_ADEC_45.v`), and this
  repository has a 2 MB build (`ND120_ONBOARD_2MB`). So the start must be settable
  and must not overlap the board's own size. LL >= 0o200 (2M words) for our 4 MB
  board; LL >= 0o300 for a 6 MB board.
- The ND-125 CX (part 350178, the SAME PCB 3202, print D, ECO Q) came with **16 MB on
  board**: 4 x 4M x 9-bit DRAM modules = 8M words of 16 data + 2 parity bits (source:
  card description Ronny supplied; the word count is worked out from it). That board
  keeps word addresses 0 to 8M-1 for itself, so an external card there must have
  LL >= 0o1000, which leaves only 8M words (LL 0o1000 to UL 0o2000) in the 24-bit space -
  room for exactly one 8 MB card.
- **NOT VERIFIED:** how the 16 MB board decodes on board vs bus. Our
  `PAL_44445B`/`PAL_44446B` are the 4 MB programming ("CPU ADDRESS DECODER FOR 4MB
  MEMORY"); the 16 MB board needs a different decode (address bit 22 at least), and we
  do not have that PAL's equations. The chip list Ronny supplied was cut off, so it
  does not show which decode PALs the 16 MB board used.
- Rule for the card: LL must be set at or above the CPU board's own memory top - 0o200
  (4 MB board), 0o300 (6 MB), 0o1000 (16 MB). The card cannot detect this itself; if
  set wrong, two memories answer one address.
- The simulation test card `ND-BUS-DEVICES/BUS-TESTDEV/circuit/ND_BUS_TESTMEM.v` uses
  word address 0o20000000 (LL 0o400) - clear of the 2, 4 and 6 MB boards, but INSIDE
  the 16 MB board's own memory.
- Verified from `Verilog/PAL/PAL_44446B.v` (bus side, chip 6G): the board's own memory
  answers a bus memory cycle only when AOK = BMEM~ low AND BD23..BD21 = 0 AND memory
  not switched off (MOFF). Above 2M words the board stays silent, so a card there does
  not collide with it. The CPU side (PAL_44445B, chip 9G) uses the same bits to choose
  on board (CLRQ) or bus (CRQ). The memory size is fixed by WHICH address bits the two
  PALs test; the PAL notes show earlier versions also tested BD18/BD19 ("BD18 AND BD19
  REMOVED"), i.e. the size was changed by reprogramming these PALs.

## 3. The bus cycle the card answers

Source: ND-06.016 V.4/V.5, summarised in `Verilog/docs/nd100-bus-dma.md` section 4;
implemented already in `ND_BUS_TESTMEM.v`.

- Start on BMEM~ low; take the 24-bit address from BD~ at the BAPR~ leading edge.
- BINPUT~ high = read, low = write.
- Read: after BDAP~ (master has freed BD~) drive the data, then BDRY~.
- Write: data is on BD~ with BDAP~; take it, answer BDRY~.
- Master drops BDAP~; card removes data and releases BDRY~ (trailing edge ends the
  cycle). BDRY~ is the only control line memory drives.
- Error lines a full card may drive: BERROR~, BPERR~ (ND-06.016 F.2) - see section 6.

### 3.1 How the ND-120 CPU takes the read data (traced in the RTL)

![CPU memory read from a card on the ND bus](mem_read_cpu_latch.svg)

Recorded in simulation, not drawn by hand: one CPU read of physical word 20000000,
answered by the test memory card (`ND_BUS_TESTMEM.v`). Text: `mem_read_cpu_latch.json`.
Made by `Verilog/sim/examples/mem_read_latch_probe.py` (records, needs
`make probe-testdev`) and `Verilog/tests/mem_read_latch_wavedrom.py` (draws; it fails if
the word is not stored before BDAP~ drops, or if the stored word differs from what the
card drove). Times counted from the BAPR~ fall, in OSC ticks: card pulls BDRY~ at +8,
BDRY25~ on and DSTB~ rises (word stored) at +9, BDAP~ high at +10, card drops BDRY~ at
+11. In this run the card's data is on BD from tick 10 of the window, and CD follows it
live until DSTB~ rises; CD still shows the stored word after the card has let go.
CD goes back to 0 when the CD/LBD path is switched off (EMD); where the word goes
from there (DBR) is not traced.

The RTL is the transcription of the 3202D drawings; OSC is the board clock.
1. **BD -> LBD, live** (sheet 10, `BIF_DPATH_BDLBD_10.v`, 74AS648 chips 4A/5A/6A):
   bus side A = BD, local side B = LBD. DIR = WBD~ (high on a read: BD to LBD), and
   SAB = EBADR, which selects the stored copy only for the DMA-address case. On a CPU
   read the data passes straight through.
2. **BDRY~ is registered on OSC** (sheet 8, `BIF_BCTL_SYNC_8.v`, chip 3D AM29C821, then
   4D): BDRY25 = BDRY~ after one OSC edge, BDRY50 after two.
3. **The data strobe DSTB** (`PAL/PAL_44302B.v`):
   DSTB = CGNT + CACT·/BDRY50·/BDRY25·/IORQ + CACT·IORQ·CC2. For a CPU memory read,
   DSTB is on from the start of the CPU cycle until **BDRY25** becomes active, which
   turns it off. The PAL's own note: "NEW SIGNAL DSTB TO SAMPLE DATA AT LBD/CD BUFFERS
   ON CPU FROM BUS READ, AT BDRY."
4. **LBD -> CD, latched** (sheet 11, `BIF_DPATH_CDLBD_11.v`, 74AS646 chips 7B/6B):
   CLKAB = DSTB~ and SAB = DSTB~. While DSTB~ is low the CPU data bus CD shows LBD
   live; **the rise of DSTB~ (the OSC edge where BDRY25 comes on) stores the word**, and
   from then on CD shows the stored word. The FPGA build captures the same way
   (`DSTB_CAPTURE = 3`: follow while low, hold from the rise).
5. **The CPU releases the memory one OSC edge later:** BDAP~ = NAND(DAP, BDRY50~)
   (sheet 7, `BIF_BCTL_BDRV_7.v`, gate 7) goes high at BDRY50. Only then may the card
   remove the data.

**So, counted in OSC edges after BDRY~ is set up at the register:** edge 1 stores the
data (BDRY25 -> DSTB~ rises), edge 2 drops BDAP~ (BDRY50). The data is stored one clock
BEFORE the card is allowed to let go of it, at any clock speed.

**What this asks of the card:** the read data must be valid on BD0-15 (and the error
code on BD16-21) no later than when it pulls BDRY~, and stay valid until it sees BDAP~
go away. ND-06.016 says the same: memory puts the data on BD and asserts BDRY~ "when
the data is valid".

**NOT VERIFIED:**
- the step from CD into the CPU's data register DBR inside the CPU gate array - only
  the board comment "regA -> CD -> DBR" (`BIF_DPATH_9.v`) was read; the stored word
  stays on CD after the DSTB~ rise, so the gate array has time, but the exact load
  point was not traced;
- real-silicon setup/hold times of the 74AS646/648 and of BDRY~ against OSC - the RTL
  has no gate delays.

## 4. Performance requirements

| Item | Value | Source |
|---|---|---|
| BDRY~ must arrive before the time-out | spec 8 µs; ND-120 model: about 19.5-32.5 µs window, memory read with no answer times out at 29.6 µs | ND-06.016 II.4.2; `Verilog/docs/nd-bus-interface-3202d.md` |
| Typical cycle lengths | CPU 200-320 ns, DMA 550-650 ns, refresh 320 ns | `nd100-bus-dma.md` section 3.2 |
| Minimum gap between bus cycles | 3 ticks = 76 ns (model) | `nd-bus-interface-3202d.md` |
| Read bursts | memory buffers writes, not reads: a DMA read burst that re-requests too fast loses every second word | LOKI `docs/BUS-SCENARIOS.md` section 8 |

- **Real ND-100 bus memory speed** (ND-06.015 5.6.5, "Memory Read" / "Memory Write"):
  read BAPR -> BDRY = **320 ns** ("defined as memory access time"), **+40 ns** when an
  error is corrected; write BAPR -> BDRY = **200 ns**. A CPU memory reference holds the
  bus typically **450 ns**, a DMA transfer typically **550 ns** (ND-06.015 bus section).
  These figures DESCRIBE ND's own memory module. They are not a requirement and not a
  limit: nothing happens at 320 ns, a slower card only makes the CPU wait longer.
- **The only hard limit is the time-out:** ND-06.016 II.4.2 - a cycle over 8 µs is
  aborted and MOR raised. Our board model has no fixed 8 µs timer: a stuck cycle ends
  when refresh has waited too long, about 19.5-32.5 µs; a memory read nobody answers
  ends after 29.6 µs (model, not silicon).
- On-board memory is different in kind: its RAS/CAS sequence has a fixed length and
  cannot be stalled (`docs/nd120-dram-memory.md` section 3); bus memory is an
  asynchronous handshake and may take as long as it needs, up to the time-out.
- On the FPGA boards the CPU/bus clock is 6.75-33.333 MHz, not the original
  39.3216 MHz, so bus cycles there are slower than the original in real time.
- Correctness needs only "well inside 8 µs".

### 4.1 Speed in detail

**What the manual gives** (ND-06.015, the ND-100 Functional Description, quoted):
- Read: "The time from BADR to BDRY is 320 ns and is defined as memory access time.
  If an error is detected, 40 ns are added to allow correction." (5.6.5)
- Write: "The time from BAPR to BDRY, the memory access time, is 200 ns for a write
  operation." (5.6.5)
- "A CPU memory reference will occupy the bus for typically 450 ns, and a DMA transfer
  for typically 550 ns." (bus section)

These describe ND's own ND-100 memory modules. They are not a requirement on other
cards; nothing happens at 320 ns. **NOT VERIFIED:** whether the ND-110/ND-120-era
cards (3042, 3097) have the same times - no figure found for them.

**What that is in MB/s** (worked out here, not given by ND): one bus cycle moves one
16-bit word = 2 bytes (ND-06.016: one word per bus allocation); MB = 1,000,000 bytes.

| Case | Time per word | Speed |
|---|---|---|
| Read, access time only | 320 ns | 6.25 MB/s |
| Read with a corrected error | 360 ns | 5.56 MB/s |
| Write, access time only | 200 ns | 10 MB/s |
| CPU memory access, whole bus cycle (typical) | 450 ns | 4.44 MB/s |
| DMA transfer, whole bus cycle (typical) | 550 ns | 3.64 MB/s |
| Slowest card that still works, spec time-out | 8 µs | 0.25 MB/s |
| Slowest card that still works, our board model | 29.6 µs | about 0.068 MB/s |

The whole-bus-cycle rows are the realistic ones; the access-time rows leave out the
handshake around each word. All rows assume one user has the bus without a break. In
a running machine CPU, DMA and refresh share it: refresh has the highest priority, and
CPU and DMA alternate when both are waiting (ND-06.016 II.4.1.2).

**The original clock:**
- The 3202D board has a **39.3216 MHz crystal** (XTAL1; `CPU-BOARD-3202/circuit/ND3202D.v`,
  port `CLOCK_1`), period 25.43 ns.
- Refresh clock = crystal / 256 = 153.6 kHz; one refresh request every
  256 x 2 / 39.3216 MHz = 13.02 µs (`CPU-BOARD-3202/sim/IO_DCD_38_refresh_tb.v`).
- In our simulation the bus clock (OSC), the CPU clock and the crystal are one clock,
  so one tick = 25.43 ns (`Verilog/docs/nd-bus-interface-3202d.md`).
- **NOT VERIFIED:** that the real board's CPU and bus clock (OSC) run at the full
  crystal frequency rather than a divided one - the drawings must be read for this.

**Our FPGA boards run the CPU/bus clock slower than that crystal:**
- Tang Nano 20K: 6.75 MHz (long-validated), 13.5 MHz (`mid`), 20.25 MHz (`fast20`,
  timing-clean), 27 MHz (`full`, not timing-clean).
- Nexys 4 DDR: 33.333 MHz deployed, with the cache on.
- MiSTer and MEGA65 R6: 20 MHz. MEGA65 R3: 13.33 MHz.
- Source: the project status notes. The short bus times (handshake steps counted in
  ticks) scale with this clock; the refresh period and the time-out do not - they are
  derived from `BOARD_CLK_FREQ` and are the same real time on every board
  (`Verilog/docs/nd-bus-interface-3202d.md`). Speed is a separate target: every CPU
  access to this card holds the CPU until BDRY~.
- **NOT VERIFIED:** whether the ND-120 cache also caches bus memory.
- **NOT MEASURED:** the Pico's BDRY~ response time. Decides whether the C card is a
  correctness model only or also a speed model.

## 5. Refresh

Source: `Verilog/docs/nd-bus-interface-3202d.md`, `PAL_44801A.v`, ND-06.026 5.7.2.

- The CPU board's refresh controller drives BREF~ onto the backplane (pin A12) about
  every 13 µs; refresh has the highest bus priority (arbiter order: refresh, CPU after
  refresh, DMA, CPU).
- C model / FPGA with SRAM or block RAM: refresh can be ignored, but the card must not
  treat a refresh cycle as a read or write.
- Real PCB with DRAM: the card must refresh its rows, on BREF~ (the ND way) or on its
  own; its access time must then allow for a refresh in progress.
- The bus watchdog is a refresh-starvation detector: a card that holds a cycle too
  long blocks refresh and causes the time-out.
- **NOT VERIFIED:** who answers BDRY~ in a refresh cycle when several memory cards are
  present (the CPU board, or every card). Read ND-06.016 II.4.1.1.3 before a PCB.

## 6. How the CPU and TPE CONFIGURATION find the card

- Absent memory: no BDRY~ -> time-out -> MOR (memory out of range), level 14, IIC 11
  (`nd-bus-interface-3202d.md`). Answering BDRY~ is what makes the memory exist.
- TPE CONFIGURATION classifies each 16K-word block as Local or "Mpm 5" with a forced
  parity-error probe (`TRR ECCR`); a block that does not report the forced error stays
  "Mpm 5". Source: NDInsight `SINTRAN/OS/20-MPM-VS-LOCAL-MEMORY-DETECTION.md`
  section 9.4 (NPL `PH-P2-OPPSTART.NPL:3830-3869`).
- Measured on the Tang (comment in `CPU-BOARD-3202/circuit/MEM_RAM_49_SIM.v`): when
  the board's own memory was recorded as Mpm 5, SINTRAN M treated a page fault there
  as ND-500 shared memory and halted in ERRFATAL.
### 6.1 How a real ND memory card answers the ECC probe (researched)

**The ECCR register lives on every memory card, not in the CPU.**
- "One register controls all the memory cards on the ND-100 bus" (ND-06.026, ECCR
  section); "physically located on the memory modules" (ND-06.015 and ND-06.026,
  IOX address list).
- `TRR ECCR` (TRR 15) is turned by the microprogram into an IOX write to bus address
  **100115** (octal), the A register as data. All cards take it at once.
- Our board does the same: its memory PAL 44310D answers BDRY~ to "BIOXL & ECCR"
  (`PAL/PAL_44310D.v`), and BIOXL is BIOXE~ as received FROM THE BUS - so the write
  really crosses the backplane and an external card sees it. Several cards answering
  BDRY~ at once is allowed: BDRY~ is wired-OR.

**ECCR bits** (ND-06.015 5.8.1, ND-06.026 Figure 43):

| Bit | Name | Meaning |
|---|---|---|
| 0 | 0TST | simulate an error in data bit 0 |
| 1 | 15TST | simulate an error in data bit 15 |
| 2 | ANY | 1 = every error (also corrected single-bit) gives a parity interrupt; 0 = only multiple errors |
| 3 | DIS | disable correction and the parity interrupt; check bits are still generated on write |
| 4 | 6TST | simulate an error in data bit 6 |

**What the card does with them** (ND-06.015 5.8.1):
- A test bit forces that data bit to 1 in the CHECK-BIT generator during a write; the
  16 data bits themselves are stored unchanged. So the test word must have bits 0, 6
  and 15 = 0, and correction must be off (DIS = 1) while it is written.
- When the word is read back the card's ECC finds the error and reports a code:

| 15TST | 6TST | 0TST | Code (PES bits 13-8) | Meaning |
|---|---|---|---|---|
| 0 | 0 | 0 | 000000 | good |
| 0 | 0 | 1 | 000011 | single error, bit 0 (corrected) |
| 0 | 1 | 0 | 001101 | single error, bit 6 |
| 0 | 1 | 1 | 101110 | multiple error (FATAL) |
| 1 | 0 | 0 | 011100 | single error, bit 15 |
| 1 | 0 | 1 | 111111 | multiple error |
| 1 | 1 | 0 | 110001 | multiple error |
| 1 | 1 | 1 | 010010 | reports bit 9 - an undetected triple error |

- The ECC is 6 check bits on 16 data bits: single-bit errors corrected and reported,
  double and most multiple errors detected (ND-06.015 5.7, with the syndrome tables).

**How the error gets back to the CPU** (bus signals: ND-06.016 F.2; CPU side: our
RTL, a transcription of the 3202D drawings):
- The card asserts **BPERR~** ("fatal or correctable error from memory, according
  to the ECC register") and, for a fatal error, **BERROR~**.
- PAL 45001B makes the strobe SPES when BDRY and BPERR are both active
  (`PAL/PAL_45001B.v`).
- SPES latches PES bits 13-8 = FATAL + error code **from bus lines BD21-BD16**, and
  PES bits 7-0 from BD23-BD16 of the address (`BIF_DPATH_PESPEA_13.v`, chips 12A and
  10A). So the card returns its error code on the upper bus lines BD16-BD21 in the
  read data phase, while the 16 data bits are on BD0-BD15.
- ND-06.026: PES bits 8-12 hold "the error code ... sent from the interrupting memory
  card".

**What the SINTRAN / CONFIGURATION probe therefore needs from the card**
(NPL `PH-P2-OPPSTART.NPL:3830-3869`, quoted in NDInsight
`SINTRAN/OS/20-MPM-VS-LOCAL-MEMORY-DETECTION.md` 9.4):
- `A:=11; TRR ECCR` = DIS + 0TST: write with a forced wrong check bit for data bit 0.
- `A:=4; TRR ECCR` = ANY: read back; a real card reports single error E0, code
  000011, raises BPERR~, and because ANY = 1 the CPU takes a parity interrupt.
- A page that gives that answer is marked Local (KMECCR); a page that stays silent
  keeps "Mpm 5".

**Conclusion for our card:** to be found as Local memory it must
1. answer the IOX write to 100115 (BDRY~) and keep the 5 ECCR bits;
2. store 6 check bits per word (22-bit words) using ND's code, honouring the test bits
   on write and DIS;
3. on read, compute the syndrome, correct single errors, and on an error drive
   BPERR~ (plus BERROR~ if fatal) and the error code on BD16-BD21.
A C model can store the check bits beside the data; nothing about this needs DRAM.

**The probe, read from the source** (`SINTRAN/NPL-SOURCE/NPL/PH-P2-OPPSTART.NPL`
lines 3850-3863 in NDInsight), per page: `A:=400; TRR IIE` once (enable memory parity
error), then `A:=11; TRR ECCR` (DIS + 0TST) -> `0=:X.S0` (write 0) -> `A:=4; TRR ECCR`
(ANY) -> `TRR 10` -> `X.S0` (read) -> `TRA IIC` -> **`IF A=10`** the page is Local
(KMECCR); then the original word is written back and PES/PEA/IIC/PGS are cleared.
- `TRR 10` is **CCL, cache clear** (ND-06.014 TRR register table), so the read really
  reaches the memory card.
- IIC code 10 = parity error, 11 = memory out of range (ND-06.014: "an internal
  interrupt with code 10 or 11 (parity error and memory out of range)").
- So the card must, on that read, report the single-bit error E0 with BPERR~ while ANY
  is set; the CPU then holds IIC = 10.

**The ECC equations - verified** (ND-06.015 5.7.2.2; T = written check bit, data bits
0-15):
- T16 = 0^1^2^3^4^6^8^10
- T17 = 0^2^4^7^9^10^12^14
- T18 = 1^2^5^6^7^11^12^15
- T19 = 3^4^5^6^7^13^14^15
- T20 = 8^9^10^11^12^13^14^15
- T21 = 0^1^3^5^8^9^11^13 - the OCR text reads "0 1 3 5 8 8 9 11 13"; the duplicate 8 is
  OCR damage. Reconstructed from the manual's own rule EQ7.5 (PTOT = parity of all 22
  bits, so every data bit must occur an odd number of times in T16-T21; exactly bits
  0,1,3,5,8,9,11,13 occur an even number of times in T16-T20).
- On read: S0..S4 = the same trees XOR the stored P16..P20; PTOT = S0^..^S5 = parity of
  all 22 bits.
- Checked against the manual two independent ways: (1) the 5-bit syndromes no single bit
  can produce are exactly octal 6,12,17,25,27,31,33,35,36,37 = the manual's list of
  multiple-error codes; (2) all 8 rows of the 5.8.1 test-bit table come out, including
  the FATAL rows (PTOT even with a non-zero syndrome), which also confirms T21.
- Reported code (ND-06.015 5.7.3): single error -> its syndrome, not fatal; the ten
  unused syndromes -> FATAL (codes 46..77 = FATAL bit + syndrome); PTOT even with a
  non-zero syndrome -> FATAL; error in bit 21 alone (syndrome 0, PTOT odd) -> code 37,
  not fatal.
- Some check bits are stored inverted so that all-zero / all-one memory is detected
  (all 22 bits 0 -> syndrome 10101, all 1 -> 01010; ND-06.015 5.7.3). That fixes the
  inversion of T16, T18, T20. Whether T21 is also inverted is **NOT VERIFIED** (only the
  damaged table 5.7.2 hints at it). Inside our card this is invisible except for words
  never written.
- Tables 5.7.1 and 5.7.2 in the OCR text are damaged (shifted rows, bit 7 listed twice) -
  do not use them.

**What the CPU needs from BPERR~ (read in the RTL):** BPERR~ and BDRY~ pass through the
same two OSC-clocked register stages (`BIF_BCTL_SYNC_8.v`, chips 3D and 4D: BPERR25,
BPERR50 beside BDRY25, BDRY50). PAL 45001B (`PAL/PAL_45001B.v`) raises the parity error
on `BDRY50 & /BDRY75 & BPERR50`, i.e. on the one OSC tick where BDRY~ is first seen.
So BPERR~ must be low no later than BDRY~ and stay low until BDRY~ is taken; PES takes
BD21-16 at SPES in the same window. The card sets BPERR~ and the code together with
the data, one card tick before BDRY~, and keeps them until BDAP~ goes away - that meets it.

**BERROR~:** ND-06.016 defines it as "Bus Error signals that an error was detected during
a bus cycle, e.g., fatal memory error. Wired OR line." The ND-120 board only DRIVES
BERROR~ (74F241 3A, `BIF_BCTL_BDRV_7.v`); no CPU-board input reads it. So a card's
BERROR~ has no effect on the ND-120 and the card does not drive it.

**Error lamp:** "When the ECC network detects a parity error, the red error indicator
is activated. The disable switch or a master clear will reset this indicator"
(ND-06.015 D.3.3; ND-06.026 says the same). The card clears it at reset (= master clear).
The physical disable switch is not modelled; ECCR bit 3 is the program's disable.

**T21 inversion:** cannot be decided from 5.7.3 and does not matter: the inversion is
undone on read for every written word, and for unwritten all-zero / all-one words both
choices give syndrome 10101 / 01010, both fatal. The unit test checks both words.

**Still NOT VERIFIED:**
- whether a real card drives BD16-21 on every read (code 0) or only on an error - our
  card drives 0 there when it reports nothing (a free bus reads 0 as well, so the CPU
  sees the same);
- whether the error lamp also lights while ECCR DIS is set (the manual does not say;
  the card does not light it);
- the ND-120 board's OWN memory uses byte parity, not this 6-bit ECC (MEM_DATA_46,
  AM29833A parity chips), and reports locally (LERR), not over BD16-21. So our board
  is not a reference for a bus card's error answer - the manuals are.

## 7. Order of work

1. **Done: Verilog card + unit test.** `MEMCARD/circuit/ND_BUS_MEMCARD.v`, test
   `MEMCARD/sim` (`make test-memcard`, registered in `tests/run_all_tests.sh`). It checks:
   range from the LL/size switches (no answer below LL or at UL, invalid settings switch
   the card off); read/write handshake with the word held until BDAP~ goes away; ECCR at
   IOX 100115 and no answer on other IOX addresses; all 8 rows of the ND-06.015 5.8.1
   test-bit table; each of the 22 stored bits failing alone gives the manual's code and
   is corrected; each pair of neighbouring bits gives FATAL; the SINTRAN probe sequence;
   ANY and DIS; refresh not answered. The test was proven able to fail: with the OCR's
   duplicated "8" put back into T21 it fails on bit 8.
   BERROR~ is not driven (the ND-120 has no input for it), the error lamp clears on master
   clear, BPERR~ comes with the data before BDRY~ - see section 6.1.
2. **Done: whole-machine Verilator run.** `ND120_CORE.v` fits the card with
   INCLUDE_TESTDEV (simulation only) at LL 0o300 (word 0o14000000), size 4 units, below
   the 8-word test card at LL 0o400. `sim/examples/memcard_probe.py`, run by
   `make -C sim test-memcard-machine` and by `make test-full`, passes 30 checks:
   - CPU write/read at LL, LL+1, LL+177 and UL-1, each counted by the card itself
     (so not served by the cache); just below LL and at UL: IIC 11 and no answer;
   - the SINTRAN probe as PH-P2-OPPSTART.NPL does it: IIC 10, PES bits 13-8 = 000011
     (E0), PEA 000020, word read as 000001;
   - DMA by the bus test device: 4 writes + 4 reads counted by the card, all matched,
     then read back by the CPU with internal interrupts on.
   Proven able to fail: with the card moved to LL 0o301, 17 checks fail.
   `make -C sim test-bus-cycles` still matches the committed diagrams (49 rules, 0 failed).
   Recorded CPU read from the card (`MEMCARD/memcard_cpu_read.svg`, made from the run by
   `tests/mem_read_latch_wavedrom.py`, `MEMREAD_BANK=60`): from BAPR~ fall, BDRY~ low at
   tick 8, word stored at 9, BDAP~ off at 10, BDRY~ off at 11 - the same as the test card.

   Changes this needed outside the card (each kept identical for builds without it):
   - `ND3202D.v`: BPERR~ was tied to 1 (`DISABLE BUS PARITY ERROR`); it is now an
     input from the bus, tied to 1 in ND120_CORE when no card is fitted;
   - `ND120_CORE.v`: the DMA masters read BD~/BDRY~ from every memory on the bus, not
     only the CPU board's, so a DMA cycle to a bus card is answered;
   - `ND_BUS_TESTDEV.v`: register +7 (was ignored) now holds DMA address bits 23-16.
3. **Done: TPE CONFIGURATION finds the card** (runSim, `make run-tpe-auto` build with
   `-DND120_BUS_TESTDEV` and the BUS-TESTDEV + MEMCARD folders added to
   BUSDEV_COMPONENTS; CONFIGURATION version D05). Measured against a run without them:
   - without: 32 banks, all "Mpm 5", total 4.000 Mbytes;
   - with: the same 32 banks "Mpm 5", then bank 060B units 0-3 **"Local"** (this card,
     found through the ECC probe), and bank 100B unit 0 "Mpm 5" (the 8-word test card,
     which has no ECCR; TPE counts one 16K-word unit for it). TPE prints
     "Local memory size: 0.128 Mbytes, Mpm 5 memory size: 4.032 Mbytes, Total memory
     size: 4.160 Mbytes" and "MEMORY MAP resolution is 16kw".
   - That run also reported 2 errors, both for the bus TEST DEVICE, then at IOX 1700:
     TPE expects an HDLC / MEGALINK card there (ident 152B on levels 12/13) and the test
     device is not one. Not caused by the memory card.
   - IOX 2000 was tried next (ND-06.014 figure 2.27 calls 2000-3777 customer
     interfaces): TPE reported the same 2 errors there, for "HDLC / MEGALINK 7" at
     2000-2017, ident 200B. The newer device table in service manual ND-NDSH02-03
     lists that card; it lists no device in 2640-3777.
   - The test device now sits at IOX 3000 with ident code 177. TPE CONFIGURATION
     with the test device and the card: "Total memory size: 4.160 Mbytes" and
     "NO ERRORS DETECTED".
4. **Done: SINTRAN III boots with the card.** runSim, the `make test-wd-sintran` steps
   (WD0-SINTRAN-M image, `20500&`), once with `-DND120_BUS_MEMCARD` (card only, no test
   device) and once without. Both print SINTRAN III RUNNING (VSX/500 M, CPU NUMBER 120).
   - without the card: PAGES FOR SWAPPING 3074B;
   - with the card: PAGES FOR SWAPPING 3167B - 73B (59) pages more.
   The card holds 100B (64) pages of 1K words. The other 5 pages go to SINTRAN's
   memory map, which grows with the HIGHEST page number, not with the amount of
   memory (SINTRAN NPL source `PH-P2-OPPSTART.NPL`, in the NDInsight repository):
   - start-up walks memory in 32K-word steps and keeps the last page found as
     LPHYSPAGE (lines 043063-043135);
   - the memory map has 4 words for every page number 0..LPHYSPAGE, gaps included,
     rounded up to whole pages: `LPHYSPAGE SH 2; CALL FPGNO; A+D` (045660), where
     FPGNO divides by 1K words and adds 1 for a remainder (060642);
   - the swap count NOPGS is what is left in the free-page list after that
     (052056-052073).
   Without the card LPHYSPAGE is 3777B: 3777B x 4 = 17774B words = 8 pages. With the
   card (pages 6000B-6077B) it is 6077B: 30374B words = 13 pages. 13 - 8 = 5, and
   100B - 5 = 73B, the measured difference. The two LPHYSPAGE values come from the
   memory layout (local memory 4 MB, card at LL 300); they were not read out of the
   running machine.
5. **LOKI memory-card firmware on the rev1 board, firmware first (decided by Ronny).**
   Tested first against the Verilator ND-120 (the real CPU RTL), sharing this card's
   unit test vectors and the recorded cycles in `MEMCARD/waves/`, then on the
   Tang<->Pico rig. Why a separate firmware and its limits: section 9.
   How the card works, with every cycle recorded as a WaveDrom picture:
   [MEMCARD/README.md](MEMCARD/README.md).
6. Hardware card (section 8).

**NOT VERIFIED:** that the rig's 31 wires carry all 24 BD lines plus BMEM~, BAPR~,
BDAP~, BINPUT~, BDRY~ and BPERR~ in both directions for a slave memory card. Check
`docs/TANG-RIG.md` in LOKI and the rig's wire map before step 4 on hardware.

## 8. Hardware card - memory part options (prices NOT VERIFIED unless stated)

Settings: LL and size on switches, with LEDs on the card showing the setting (decided).

| Option | Verified | Not verified |
|---|---|---|
| Pseudo-static RAM ISSI IS66WVE4M16EBLL-70BLI, 4M x 16 (8 MB), 3.3 V | datasheet: refresh done inside the chip; 70 ns read; chip select low at most 8 us; over 150 us start-up; 48-ball BGA only | price, about 4.5-5 USD each |
| SDRAM AS4C16M16SA, 16M x 16 | DigiKey about 16 USD; needs a refresh controller (FPGA) | - |
| Fast static RAM IS61WV20488, 2M x 8, 10 ns, 3.3 V | JLCPCB part data | price, about 9-33 USD each; 16 MB = 16 chips, with ECC 32 |
| Static RAM AS6C6416-55TIN, 4M x 16, 3.3 V | DigiKey about 49-53 USD, 30-week lead | - |

- The pseudo-static part's 8 us chip-select limit means the card must end each chip
  access itself (latch the word, release the chip), not hold the chip for the whole bus
  cycle.
- An FPGA card needs its configuration loaded before the CPU sizes memory. iCE40
  UltraPlus: at most 140 ms from power-on (datasheet table 4.23). Holding the card off
  the bus until configured is a suggestion, NOT VERIFIED against ND bus power-up timing.
- Not researched yet: other static RAM makers, lead times, SPI flash parts, and how the
  bitstream is written to the flash (JTAG, USB, or the onboard MCU).

## 9. A memory card on LOKI

Question: can LOKI (the RP2350 ND-bus card, LOKI repository) also be the memory card,
or does it need its own variant? Read in the LOKI repository; each point names its file.

**Today's LOKI firmware cannot also be a memory card:**
- It ignores memory cycles on purpose: a cycle is LOKI's only if BMEM~ is high at BAPR~
  (`src/bus/nd_bus_slave.c` 54-61, which cites ND's 3207 doing the same).
- The PIO bus engine fills the chip's program space: 32, 32 and 30 of 32 instructions
  (`docs/PIO-BUS-ENGINE.md` line 49). There is no room for a memory-slave program beside
  the DMA, IOX and IDENT programs. That engine is simulated and "not run on hardware"
  (same file, line 3).
- All 24 BD lines pass through one shared 8-bit path and three latches in and three
  out (`docs/BUS-INTERFACE-HW.md` 58-62): every address in and every word out is 2-3
  byte moves.
- Its fastest simulated slave answer, IOX read BAPR~ to BDRY~, is 897 ns with a 0.05 µs
  loop (`docs/PIO-BUS-ENGINE.md` 141-146). ND's own memory: 320 ns read, 200 ns write.
- rev1 does not connect BPERR~ or BREF~ (`docs/HARDWARE.md` 1226, 1233). Without BPERR~
  the card cannot report an ECC error, so SINTRAN's memory-type probe and TPE
  CONFIGURATION would type it "Mpm 5", not Local (section 6). BREF~ is not needed:
  refresh has no BAPR~.
- RAM on the module: 8 MB PSRAM (`docs/HARDWARE.md` 216), already used as a disc
  cache; the module BOM line reads "NA(APS6404L...)", so whether it is fitted on every
  module is NOT VERIFIED. On-chip SRAM is 520 KB; how much is free in the running
  firmware is NOT VERIFIED.
- LOKI as DMA master talking to its own memory in the same cycle: no LOKI document covers
  it, NOT VERIFIED.

**Decided by Ronny: firmware first, on the rev1 board**, validated against the Verilator
ND-120 (real CPU RTL) and then on the real machine. Only after that: can one common LOKI
firmware hold both the devices and the RAM; if not, a LOKI rev2 with RAM, or a RAM-only
LOKI variant. Every idea is validated before it is used.

Speed options (all latencies are ESTIMATES except where a source is given):

| Option | BAPR~ -> BDRY~ | Size | Hardware | Cost |
|---|---|---|---|---|
| A. rev1, memory-only firmware, C loop as today | about 0.9-2.6 µs (from the IOX figures) | 64K-128K words in SRAM | none | slow but inside the 8 µs time-out; no BPERR~ |
| B. rev1, PIO does the whole cycle, DMA from SRAM | 0.4-0.8 µs | SRAM | none | new PIO programs; memory card only |
| C. rev1, PSRAM behind it | 1-2 µs; PSRAM delay NOT MEASURED | up to 4M words | none | every CPU access waits |
| D. new board: wide BD paths to GPIO + PIO | 300-500 ns | SRAM | new PCB | moderate |
| E. new board: FPGA/CPLD + fast SRAM answers the bus, RP2350 sets it up and holds ECCR | 200-320 ns | 2M-4M words | new PCB | most work; ND speed |

**ECCR on LOKI:** IOX 100115 is shared by every memory card, and the CPU takes BIOXE~ away
on the FIRST BDRY~ it sees (ND-06.016 III.2). With the ND-120 board's own memory answering
the same IOX (PAL 44310D), the LOKI firmware must take BD0-4~ at the BIOXE~ leading edge
(in the PIO, not in a C loop that may come late) and must never pull BINPUT~ for it.
Details: [MEMCARD/README.md](MEMCARD/README.md) section 5.

A slow card is legal: the CPU just waits. A cycle held near the time-out also delays
refresh (section 5).
