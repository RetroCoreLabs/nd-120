# ND-bus memory card with ECC - how it works

`circuit/ND_BUS_MEMCARD.v` is a memory card for the ND-100 bus. It answers its own
address range like ND's local memory cards (3042 / 3097 family), with ND's 6-bit error
correction, so SINTRAN and TPE CONFIGURATION find it as LOCAL memory. The analysis, the
sources and the open questions are in [../EXTERNAL-MEMORY-PLAN.md](../EXTERNAL-MEMORY-PLAN.md).

Every timing picture on this page is **recorded, not drawn**: the whole ND-120 runs in
Verilator, the real CPU (and, for DMA, the bus test device) is the bus master, and the
lines are recorded at the card's own ports. The pictures are cut and checked by
`Verilog/tests/memcard_wavedrom.py`; it fails if the card breaks any rule listed under
each picture. Recorder: `Verilog/sim/examples/memcard_wave_probe.py`.

```
make memcard-waves        (in Verilog/sim) record again and redraw waves/
make test-memcard-waves   record again and compare the text with waves/ (any change fails)
make test-memcard         (in MEMCARD/sim) the card's unit test, no CPU
make test-memcard-machine (in Verilog/sim) the card on the whole machine
```

How to read the pictures:
- One column = one clock tick. On the real 3202D board that is 25.43 ns (39.3216 MHz
  crystal); the RTL has no gate delays, so real edges come a few ns later.
- All bus lines are active low and drawn at their real level: low = asserted.
- "bus, other agents" is the bus as the card sees it, WITHOUT its own drive.
  "memory card" is only what the card itself drives, plus its ECCR register.
- BD values are the logic level (the inverse of the line), in octal.
- `|` = a long stretch where nothing changed, cut out.
- The timing numbers (ticks after the BAPR~ fall) are in [waves/cycles.txt](waves/cycles.txt).

## 1. What the card is

| Item | Value | Source |
|---|---|---|
| Address range | lower limit LL and size, both in units of 16K words (32 KB); the card answers LL..UL-1, UL = LL + size | ND-06.026 5.7.1 |
| Setting in the ND-120 build | LL 300, 4 units: physical words 14000000-14177777 (pages 6000-6077) | `Verilog/ND120_CORE.v`, `gen_memcard` |
| Storage | 2^AW words of 22 bits: 16 data + 6 check bits (AW = 16 in the build: 64K words) | `ND_BUS_MEMCARD.v` |
| Check bits | ND's ECC trees T16-T21; T16, T18, T20 stored inverted | ND-06.015 5.7.2.2, 5.7.3 |
| Control register | ECCR, 5 bits, written by IOX 100115 (TRR ECCR) | ND-06.015 5.8.1, ND-06.015 IOX address list |
| Lines it reads | BD0-23~, BMEM~, BAPR~, BINPUT~, BDAP~, BIOXE~ | port list |
| Lines it drives | BD0-21~ (data + error code), BDRY~, BPERR~ | port list |
| Lines it does not use | BREF~, BSEMA~, BERROR~ (the ND-120 has no input for it), interrupts, IDENT, DMA request/grant | port list; plan section 6.1 |
| Reset | bus master clear: ECCR := 0, error lamp off, all outputs released | `ND_BUS_MEMCARD.v`; ND-06.015 D.3.3 |

The card must be set ABOVE the CPU board's own memory (LL >= 200 for a 4 MB board,
300 for 6 MB); it cannot detect an overlap itself. See the plan, section 2.

## 2. What the bus needs from a memory card (requirements)

From the manuals and from how the ND-120 board takes the data (plan section 3.1):

1. **Address:** take the 24-bit address from BD~ at the BAPR~ leading edge, and BMEM~
   and BINPUT~ with it. BMEM~ is only valid there: in the recordings the CPU lets BMEM~
   go before the card has answered (see `mem_read` below).
2. **Read:** wait for BDAP~ low (the master has freed BD~), put the word on BD0-15~ and,
   when an error is reported, the error code on BD16-21~ and BPERR~ low - all
   **before** BDRY~ goes low - then pull BDRY~. Keep all of it unchanged until BDAP~
   goes high. The ND-120 stores the word one clock after it sees BDRY~ and drops BDAP~
   one clock after that, so data that comes with or after BDRY~ is stored wrong.
3. **Write:** take BD0-15~ while BDAP~ is low, then pull BDRY~.
4. **End:** when BDAP~ goes high, let go of BD~, BPERR~ and BDRY~. The BDRY~ trailing
   edge ends the cycle.
5. **Speed:** ND's own memory answers a read 320 ns after BAPR~ (+40 ns when it corrects
   an error) and a write in 200 ns (ND-06.015 5.6.5 and the ND-100 specification list).
   Those are ND's figures, not a requirement. **The only hard limit is the time-out**: a
   bus cycle over 8 µs is aborted (ND-06.016 II.4.2); a memory cycle then raises MOR,
   IIC 11 on level 14. In the ND-120 model the time-out comes later, about 19.5-32.5 µs.
6. **Not its cycle:** outside LL..UL-1, any IOX other than 100115, refresh, IDENT - drive
   nothing at all. Every line is wired: a card that drives in a cycle not its own
   corrupts somebody else's.
7. **Lines at rest:** every output is released (high). Inside an FPGA, "released" means
   driving 1, never z.

What this card does, measured (ticks after the BAPR~ fall, CPU as master):

| Cycle | Master BDAP~ low | Card data on BD~ | Card BDRY~ low | Master BDAP~ high | Card BDRY~ high |
|---|---|---|---|---|---|
| CPU read | +6 | +7 | +8 (about 203 ns) | +10 | +11 |
| CPU write | +6 | - | +7 (about 178 ns) | +9 | +10 |
| DMA read (bus test device) | +3 | +4 | +5 | +6 | +7 |
| DMA write (bus test device) | +3 | - | +4 | +5 | +6 |
| IOX 100115 (ECCR) | +6 (BIOXE~ too) | - | +7 | +8 | +9 |

The card's own reaction is the same in every cycle: data one clock after BDAP~, BDRY~
one clock after the data, release one clock after BDAP~ (or BIOXE~) goes high. The rest
of each time is the master's. The nanosecond figures assume the original 25.43 ns tick;
on the FPGA boards the tick is longer (6.75-33.3 MHz).

## 3. Memory cycles

### 3.1 Write

![mem_write](waves/mem_write.svg)

CPU writes 054321 to 14000000 ([json](waves/mem_write.json)). The card computes the check
bits from the data and stores 22 bits when it sees BDAP~ low, and answers BDRY~ in the
same clock. It never drives BD~ or BPERR~ in a write (checked).

### 3.2 Read

![mem_read](waves/mem_read.svg)

CPU reads 14000000 ([json](waves/mem_read.json)). Checked: the word is on BD~ one tick
before BDRY~, and the word and BDRY~ stay until BDAP~ goes high. BD16-21 are 0 here
(nothing to report), and BD22-23 are never driven.

How the CPU board takes the word, inside the board, is drawn in
[../mem_read_cpu_latch.svg](../mem_read_cpu_latch.svg) and explained in the plan,
section 3.1.

### 3.3 DMA write and read

![dma_write](waves/dma_write.svg)

![dma_read](waves/dma_read.svg)

The bus test device (`ND-BUS-DEVICES/BUS-TESTDEV`, IOX 3000) is the master: it writes
013570..013573 to 14000100..14000103 and reads them back ([json](waves/dma_write.json),
[json](waves/dma_read.json)). The card's side is the same handshake as for the CPU; the
DMA master is simply quicker to give BDAP~. All 4 writes and 4 reads are checked.

### 3.4 Address outside the card

![mem_write_out_of_range](waves/mem_write_out_of_range.svg)

![mem_read_out_of_range](waves/mem_read_out_of_range.svg)

A write and a read at 14200000, the card's upper limit UL ([json](waves/mem_write_out_of_range.json),
[json](waves/mem_read_out_of_range.json)). The card drives nothing. The CPU waits, ends
the cycle on its time-out (BDAP~ high after 973 and 1028 ticks, about 25-26 µs in the
model) and the program gets IIC 11, memory out of range. Below LL is the same (unit test).

### 3.5 Refresh

![refresh](waves/refresh.svg)

BMEM~ + BREF~ with no BAPR~ ([json](waves/refresh.json)). The card takes nothing and
drives nothing; the CPU board's memory PAL 44310D answers refresh. The card uses static
storage and needs no refresh. A card built from DRAM would have to refresh itself (plan
section 5). Who answers BDRY~ in a refresh when SEVERAL DRAM cards are fitted is NOT
VERIFIED.

## 4. Error correction (ECC)

### 4.1 The ECC control register ECCR

ECCR lives on the memory card, not in the CPU: "physically located on the memory
modules" (ND-06.015 IOX address list). `TRR ECCR` (TRR 15) is turned by the microprogram
into an IOX write to bus address 100115, with the A register as data; every memory card
on the bus takes it at once.

| Bit | Name | Meaning (ND-06.015 5.8.1) |
|---|---|---|
| 0 | 0TST | on WRITE, make the check bits as if data bit 0 were 1 |
| 1 | 15TST | the same for data bit 15 |
| 2 | ANY | report every error, also a corrected single error (else only fatal ones) |
| 3 | DIS | no correction and no reporting (check bits are still written) |
| 4 | 6TST | the same as 0TST for data bit 6 |

The test bits change only the check bits; the 16 data bits are stored as given. So a
test word must have bits 0, 6 and 15 = 0, and DIS should be set while it is written.

![eccr_write](waves/eccr_write.svg)

`TRR ECCR` with A = 11 ([json](waves/eccr_write.json)). The card takes BD0-4~ into ECCR
when BIOXE~ falls and holds BDRY~ low until BIOXE~ goes high. It drives no data.

### 4.2 How an error is reported

On a read the card recomputes the check bits and forms the 5-bit syndrome and the total
parity (ND-06.015 5.7.3):
- syndrome 0, parity even: good word;
- one bit wrong: the syndrome names the bit; a data bit is corrected; code = the syndrome;
- an error in check bit 21 alone: code 37, not fatal;
- the ten syndromes no single bit makes (6, 12, 17, 25, 27, 31, 33, 35, 36, 37), or a
  non-zero syndrome with even parity: FATAL, code = 40 + syndrome; not corrected.

When the error is to be reported (FATAL always; a single error only with ANY; nothing
with DIS), the card puts the 6-bit code on **BD16-21~** together with the data and pulls
**BPERR~**, both before BDRY~. The ND-120 board latches BD21-16 into PES bits 13-8 at
BDRY~ + BPERR~ (`BIF_DPATH_PESPEA_13.v`, PAL 45001B) and raises IIC 10, parity error.
BERROR~ is not driven: the ND-120 has no input for it.

The four cases below all read the same word, 000000 written at 14000020 with test bits
set (the sequence SINTRAN uses, `PH-P2-OPPSTART.NPL` 3850-3863). The expected values
come from the ND-06.015 5.8.1 test-bit table, and every one is checked.

| Picture | ECCR at write | ECCR at read | Data read | BPERR~ | Code (BD16-21) | CPU sees |
|---|---|---|---|---|---|---|
| single error, ANY | 11 (DIS + 0TST) | 4 (ANY) | 000001 (bit 0 "corrected") | low | 03 (E0) | IIC 10, PES 001460 |
| single error, quiet | 11 | 0 | 000001 | high | 0 | IIC 0 |
| fatal error | 13 (DIS + 15TST + 0TST) | 0 | 000000 (not corrected) | low | 77 (FATAL) | IIC 10, PES 037460 |
| ECC disabled | 11 | 10 (DIS) | 000000 (raw) | high | 0 | IIC 0 |

Before each read there is a `TRR 10` (cache clear), so the read really reaches the card.
The test write itself is an ordinary write on the bus:

![mem_write_test_bits](waves/mem_write_test_bits.svg)

**Single error, reported (ANY).** This is the answer SINTRAN's memory-type probe looks
for: a page that gives it is LOCAL memory.

![mem_read_single_error_any](waves/mem_read_single_error_any.svg)

BD~ from the card shows 600001: data 000001 plus code 03 in bits 16-21 (03 << 16 = 600000).
BPERR~ falls with the data, one tick before BDRY~.

**Single error, not reported (ECCR 0).** Corrected silently.

![mem_read_single_error_quiet](waves/mem_read_single_error_quiet.svg)

**Multiple error, FATAL.** Reported even without ANY.

![mem_read_fatal_error](waves/mem_read_fatal_error.svg)

**ECC disabled (DIS).** No correction and no report: the raw data, 000000. A word of all
zeros looks the same on the bus whether the card drives it or not (all BD~ lines high),
so the BD~ lane stays empty; BDRY~ shows the answer.

![mem_read_ecc_disabled](waves/mem_read_ecc_disabled.svg)

The error lamp (`err_lamp`) lights on any detected error unless DIS is set, and is
cleared by master clear (ND-06.015 D.3.3).

## 5. IOX operations

The card has exactly ONE IOX register. Everything else on IOX is ignored.

**ECCR is one address shared by every memory card.** "One register controls all the
memory cards on the ND-100 bus" (ND-06.026, line 4976 of the NDInsight text); "Each
memory module has its own ECC network" (ND-06.015 5.7). Every card holds its own copy
of the 5 ECCR bits, and every card takes the same IOX 100115 at the same time. The
device lists (ND-06.015 IOX address list, ND-830005 test programs, service manual
ND-NDSH02-03) give ECCR one address, 100115, and no address per card. With four cards
fitted, `TRR ECCR` loads all four at once, and all four always hold the same value.

**How the IOX goes on the bus** (ND-06.016 section III.2, figure III.2.4, "IOX/IOXT
Output Transfer"):
1. Address cycle: the CPU puts 100115 on BD~ with BAPR~. Every interface latches it.
2. Data cycle: the CPU puts the A register on BD~, and only when it is valid pulls
   BIOXE~. "Upon receiving BIOXE active, all I/O interfaces look at the device register
   address"; "the interface that finds equal address strobes the content of the BD lines
   ... into the specified device register. The interface then activates the signal
   BDRY".
3. "The handshake logic turns BIOXE off upon reception of BDRY. BIOXE off implies that
   the accessed I/O interface turns BDRY off."

With several cards, every card pulls BDRY~ (a wired line, low while any card pulls it).
The CPU takes BIOXE~ away on the FIRST BDRY~ it sees, so **each card must have taken the
data by the time it answers, and must take it at the BIOXE~ leading edge**, not later: a
slower card cannot count on BIOXE~ staying low for its own answer. This card takes the
data on the first clock with BIOXE~ low and answers BDRY~ in the same clock, and lets go
of BDRY~ when BIOXE~ goes high - the rule above. The ND-120 board's own memory answers
the same IOX the same way (`PAL/PAL_44310D.v`: BDRY on BIOXL & ECCR, held while BIOXE).

**Direction:** "The IOX/IOXT transfer direction is selected by the I/O interface that
finds equal after the reception of BIOXE"; an input register answers by pulling BINPUT~
(ND-06.016 III.2, Case 2). The CPU cannot ask for a read. ECCR is not an input register,
so a memory card never pulls BINPUT~, and every IOX to 100115 is a write. That is why the
card does not look at BINPUT~ on an IOX, and why ECCR can never be read back.

| IOX address | Direction | The card | Source |
|---|---|---|---|
| 100115 | write (`TRR ECCR`, or `IOXT` with T = 100115) | takes BD0-4~ into ECCR, answers BDRY~ | ND-06.015 5.8.1; recorded below |
| 100115 | read | does not exist: the interface chooses the direction, and a memory card never pulls BINPUT~, so every IOX to 100115 is a write | ND-06.016 III.2 |
| 100114, 100116 and every other address | either | no answer; the CPU times out (IOX error on level 14, ND-06.016 II.4.2) | recorded below |
| ECCR read-back | - | not possible: ECCR is write-only (see Direction above) | ND-06.016 III.2, ND-06.015 |
| IDENT (interrupt answer) | - | no answer: the card has no interrupt | port list |

![ioxt_100115](waves/ioxt_100115.svg)

`IOXT` with T = 100115 and A = 0 ([json](waves/ioxt_100115.json)): ECCR goes from 4 to 0.
The data 0 is the released level on BD~, so the master's data lane shows only the address.

![ioxt_100114](waves/ioxt_100114.svg)

![ioxt_100116](waves/ioxt_100116.svg)

`IOXT` 100114 and 100116 ([json](waves/ioxt_100114.json), [json](waves/ioxt_100116.json)):
the neighbours of ECCR. The card drives nothing; the CPU ends the IOX on its time-out.
BINPUT~ stays high in both: nobody answered, and only an answering interface pulls it.

## 5a. A slow card: how late may a card answer?

A card made from a microcontroller serving PSRAM (the LOKI route) answers far later than this
card's two ticks. The card has an answer delay for measuring that: `RDY_DELAY` (parameter) or
`+MEMCARD_DELAY=<ticks>` on the simulator command line waits that many extra ticks after BDAP~
goes low before a write is taken or read data is driven. 0, the default, is the timing in the
pictures above. A run with the card also prints `[memcard] <n> memory cycles answered, tick <t>`
at 1, 2, 4, 8, ... cycles, and Run120 stamps each console line with its cycle count when
`ND120_CONSOLE_CNT=1`.

Measured: SINTRAN III (WD0-SINTRAN-M, `20500&`) booted in runSim with the card at LL 300, one boot
per delay. A tick is 25.43 ns on the real 3202D; the conversion to us is not re-checked for this
build.

| Delay, ticks | about | Cycle count at SINTRAN III RUNNING | Slower | PAGES FOR SWAPPING |
|---|---|---|---|---|
| 0 | - | 426,727,987 | - | 3167B (card used) |
| 39 | 1 us | 435,539,480 | 2.1 % | 3167B |
| 79 | 2 us | 445,456,920 | 4.4 % | 3167B |
| 157 | 4 us | 463,527,910 | 8.6 % | not captured (the run was stopped at RUNNING) |
| 275 | 7 us | 492,695,245 | 15.5 % | 3167B |
| 1100 | 28 us | 420,282,543 | - | 3074B: the card was NOT found |

- Every boot up to 275 ticks used the card: more than 131,072 card cycles were answered during
  start-up (SINTRAN's memory walk), and the swap-page count is the one with the card.
- At 1100 ticks the CPU's time-out came first: the card answered no cycle and SINTRAN came up
  without it. That run is the proof that the measurement can fail.
- Not covered: disc DMA into the card and swapping onto card pages (a boot does not swap).
- Open: here the time-out falls between 275 and 1100 ticks (the out-of-range cycles above end
  after 973 / 1028 ticks); ND-06.016 gives 8 us. Which figure holds on a real ND-120 is NOT
  VERIFIED.

## 6. Not modelled / not verified

- Real silicon delays (setup and hold of the 3202D's 74AS646/648 and of BDRY~ against
  the clock): the RTL has none. Every time here is in whole clock ticks.
- The physical ECC DISABLE switch on real cards: only ECCR bit 3 (DIS) is modelled.
- Whether a real card drives BD16-21 as 0 on every read or leaves them free when there
  is nothing to report: the bus reads 0 either way.
- Whether the error lamp also lights while DIS is set.
- The semaphore read (BSEMA~): the card has no BSEMA~ input and treats it as an ordinary
  read. ND-06.026 says such a cycle locks the bus for two cycles; what a memory card must
  do in it is not read yet.
- What a REAL ND memory card does inside when several cards answer the same ECCR write
  (how long each holds BDRY~): no card schematic has been read. The bus rule above
  (take the data at the BIOXE~ leading edge, let go of BDRY~ when BIOXE~ goes high) is
  what the spec requires and what this card does.
