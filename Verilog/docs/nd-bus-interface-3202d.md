# The ND-100 bus interface of the 3202D CPU board (C plug)

This document describes every ND-100 bus signal on the C plug of the ND-120 CPU
board (3202D): which way it goes, how it is driven, what the board does with it,
and the bus cycles it takes part in. It is built from the Verilog
reconstruction in this repository. Related documents:
[nd-bus-termination.md](nd-bus-termination.md) (pull-ups and the backplane
terminators) and [nd100-bus-dma.md](nd100-bus-dma.md).

## How to read this document

Every fact carries one of these tags:

| Tag | Meaning |
| --- | --- |
| **READ** | Read from the Verilog or PAL source; the file and line are given. |
| **PROBE** | Measured in the Verilator simulation, flip-flop mode, with the probe script `Verilog/sim/examples/loki_bus_timing_probe.py`. |
| **DOC** | Read from the 3202D drawing, recorded in [nd-bus-termination.md](nd-bus-termination.md). Not in the RTL. |
| **NOT FOUND** | Nothing in the RTL, the PAL sources or the drawing notes says it. |

**About the times.** The RTL has no gate delays. In the simulation the bus clock
(OSC), the CPU clock and the crystal are the same clock, so one tick stands for
one period of the 39.3216 MHz crystal: **1 tick = 25.43 ns**. A time of "0"
means "the same clock edge", not "no delay on a real board". All PROBE times
are model behaviour, not measurements of real silicon.
On the FPGA boards the bus clock is the CPU clock (6.75 to 33.333 MHz), so the
short times scale with it; the refresh clock and the time-out below do not:
they come from `BOARD_CLK_FREQ` and are the same real time on every board
(see [bus-timing-vs-clock-analysis.md](bus-timing-vs-clock-analysis.md)).

**About the signal names.** All bus lines are active low: a `~` (or `_n` in the
Verilog) means 0 V = asserted. Pin names are C-plug row and pin (for example
A20 = row A, pin 20).

## The board's bus interface at a glance

```mermaid
flowchart LR
    subgraph BUS["Backplane C plug"]
        BD["BD~23-0"]
        CTL["BAPR~ BDAP~ BINPUT~ BIOXE~<br/>BINACK~ BDRY~ BERROR~ SEMRQ~"]
        ARB["BREQ~ BREF~ BMEM~<br/>OUTGRANT~ OUTIDENT~"]
        PAN["LOAD~ STOP~ CONTINUE~<br/>RUN~ BMCL~"]
        INT["BINT~10-13, 15"]
    end
    subgraph CPU["3202D CPU board"]
        XCV["74AS648 4A/5A/6A<br/>BD transceivers"]
        RX5C["Receiver 5C"]
        RX33C["Receiver 74244 33C"]
        SYNC["Am29C821 3D + 4D<br/>sync registers 25/50/75"]
        DRV["74F241 3A (3-state)<br/>7407 / 7438 / 7406 (open collector)"]
        PAL["PALs: 44401B state machine<br/>44801A bus arbiter<br/>44303B / 44304E / 45001B<br/>44310D memory BDRY"]
        DGA["Decode gate array<br/>stop/load latches, watchdog"]
        CGA["CPU interrupt controller"]
    end
    BD <--> XCV
    CTL --> RX5C --> SYNC --> PAL
    ARB --> RX33C --> SYNC
    PAL --> DRV --> CTL
    PAL --> DRV --> ARB
    PAN --> RX33C --> DGA
    DGA --> DRV --> PAN
    INT --> RX33C --> CGA
```

The rule for every two-way line: the board's own internal copy of a line is
**its own output ANDed with the bus line** (`CPU-BOARD-3202/circuit/ND3202D.v:980-987`,
READ). So the board always "hears" itself.

The sync register is two Am29C821 chips, 3D then 4D, clocked by OSC
(`BIF_BCTL_SYNC_8.v:129-200`, READ). Each stage is one tick. They make the
delayed copies named `...25`, `...50` and `...75`: one, two and three stages.
**These are register stages, not delay lines.**

## Signal table

Columns:

- **Dir:** In = the CPU only reads it. Out = the CPU only drives it. Both = it does both.
- **Output stage:**
  - OC = open collector: it pulls low or lets go, and never drives high.
  - 3-state = drives 0 or 1, or switches off.
  - Push-pull = always drives.

### Bus cycle control

| Signal | Pin | Dir | Output stage | Driven by (condition) | Received by, used for | Source |
| --- | --- | --- | --- | --- | --- | --- |
| BAPR~ (address present) | A20 | Both | OC, 7407 (DOC) | PAL 44401B: APR = /Q2·Q1·CACT (states u, v) | 5C → PAL 44304E: DBAPR, EBADR (latch address on a DMA grant), CLKBD | `PAL_44401B.v:99`, `BIF_BCTL_BDRV_7.v:134`, `PAL_44304E.v:87-128` (READ) |
| BDAP~ (data present) | C18 | Both | OC, 7438 (DOC) | NAND(DAP, BDRY50~); DAP set in state s by CACT·CACT25 | 5C → BDAP50 → 44304E (BACT, CLKBD), memory PAL 44310D (BDRY) | `BIF_BCTL_BDRV_7.v:217-223`, `PAL_44401B.v:125-133`, `PAL_44310D.v:79-88` (READ) |
| BINPUT~ (direction) | A18 | Both | OC, 7407 (DOC) | = CBWRITE~; CBWRITE = WRITE·CACT, held for the whole cycle | 5C → BINPUT50 (data direction), BINPUT75 (→ BINACK~); raw copy to the memory | `BIF_BCTL_BDRV_7.v:139`, `PAL_44303B.v:77-93`, `ND3202D.v:1210` (READ) |
| BIOXE~ (IOX strobe) | C19 | Both | 3-state, 74F241 3A 1Y2, no pull-up | = NOT MIS0 while EIOD~ is low | terminated line → BIOXE_n_IN → memory PAL 44310D (BDRY hold, ECCR IOX decode) | `BIF_BCTL_BDRV_7.v:254,270`, `PAL_44401B.v:139`, `PAL_44310D.v:82-112` (READ) |
| BINACK~ (input acknowledge) | B19 | Out | 3-state, 74F241 3A 1Y3 | = BINPUT75~ while EIOD~ is low | not received | `BIF_BCTL_BDRV_7.v` pin map (READ) |
| BDRY~ (data ready) | A19 | Both | OC 7407 7A (memory) **and** 3-state 74F241 3A 2Y4 (time-out) | memory: PAL 44310D 3F pin 18 → 7407 7A 13→12; time-out: = BERROR~ net while TOUT is high | 5C → 3D/4D → BDRY25/50/75: ends the CPU cycle, arbiter, watchdog reset | sheet 48 (DOC), `PAL_44310D.v`, `BIF_BCTL_BDRV_7.v:255-276` (READ) |
| BERROR~ (bus error) | B21 | Out | 3-state, 74F241 3A 2Y3 (input tied to GND) | low while TOUT (watchdog) is high | not received | `BIF_BCTL_BDRV_7.v:255,272-276` (READ) |
| SEMRQ~ (semaphore request) | A17 | Both | OC, 7438 2A (DOC) | NAND(CBWRITE~, SSEMA·CACT): CPU read cycle with the semaphore flag set | 5C → SEMRQ50 → arbiter PAL 44801A SEM; memory PAL 44803A CSEM/BSEM | `BIF_BCTL_BDRV_7.v:177-214`, `PAL_44801A.v:140`, `PAL_44803A.v:100-117` (READ) |
| BPERR~ (bus parity error) | B18 | In (disabled) | - | not driven | **switched off in the RTL**: `s_ibperr_n = 1`, "DISABLE BUS PARITY ERROR". The path would be BPERR50 → PAL 45001B PARERR → interrupt bit 11 | `ND3202D.v:978`, `BIF_BCTL_6.v:241-262` (READ) |

### Arbitration and daisy chains

| Signal | Pin | Dir | Output stage | Driven by (condition) | Received by, used for | Source |
| --- | --- | --- | --- | --- | --- | --- |
| BREQ~ (DMA request) | C12 | In | - | not driven | 74244 33C → 3D/4D → BREQ50 → arbiter GNT terms; the raw copy also feeds the BMEM~ gate | `ND3202D.v:35,1114`, `PAL_44801A.v:109-112` (READ) |
| BREF~ (refresh) | A12 | Out | OC, 7407 (DOC) | arbiter Q4 REF~: REFRQ50·/CACT·/GNT·/SEM·/BDRY25, held until BDRY25; **always granted during master reset** | not received from the bus | `BIF_BCTL_BDRV_7.v:146`, `PAL_44801A.v:104-106` (READ) |
| BMEM~ (memory cycle) | C28 | Out | OC, 7438 (DOC) | NAND(IBDRY~, MEM + IBREQ·/IOD); MEM = arbiter Q3 (refresh, CPU memory, DMA) | internal only (MEM_43) | `BIF_BCTL_BDRV_7.v:193-231`, `PAL_44801A.v:130-137` (READ) |
| OUTGRANT~ | C23 | Out | gate 2B pin 8; chip type NOT FOUND in the RTL | NAND(GNT50, NOT(BDRY25 or BDRY50) OR SEM): low from a DMA grant to the first BDRY, unless a semaphore cycle runs | - | `BIF_BCTL_BDRV_7.v:169-239` (READ) |
| OUTIDENT~ | C22 | Out | 3-state 74F241 3A 1Y1, RN3 pin 10 pull-up on the board | = MIS0 while EIOD~ is low: low = IDENT cycle | - | `BIF_BCTL_BDRV_7.v:261`, `ND3202D.v:723-740` (READ) |
| INIDENT, INGRANT, INCONTR, OUTCONTR | - | - | - | **the CPU has none of these pins**: it is the head of every chain | - | `ND3202D.v:33-85` (READ) |
| BCRQ~ | B22 | - | - | NOT FOUND | NOT FOUND | - |

### Panel, power and reset

| Signal | Pin | Dir | Output stage | Driven by (condition) | Received by, used for | Source |
| --- | --- | --- | --- | --- | --- | --- |
| LOAD~ | B12 | In | - | not driven; RN3 pull-up | 33C → IO_DCD_38 → DGA: sets latch A576 (LOD~) | `DECODE_DGA_POW.v:233-265,732-761` (READ) |
| RESTART~ | B13 | In | - | not driven; RN3 pull-up | **not connected to any logic** | `ND3202D.v:36` (READ) |
| RUN~ | B14 | Out | OC, 7407 | stop latch A571 → STP: low while the CPU runs | not received | `DECODE_DGA_POW.v:556-564`, `ND3202D.v:650` (READ) |
| CONTINUE~ | B15 | In | - | not driven; RN3 pull-up | 33C → DGA: sets latch A575 (CONN~) | `DECODE_DGA_POW.v` (READ) |
| STOP~ | B16 | In | - | not driven; **no pull-up** | 33C → DGA A580 → sets stop latch A571 | `DECODE_DGA_POW.v:230,556-564` (READ) |
| BMCL~ (master clear) | B20 | Out | OC, 7406 (DOC); the RTL models it as a plain output | MCL = NOT(EMCL~ AND CLEAR~); EMCL~ = IOC bit 5; CLEAR~ is the gate array's clear latch A569 (power-on and the master clear line SWMCL~, until the power-fail divider's carry) | not received | `DECODE_DGA_POW.v:256,275,523-533`, `ND3202D.v:790` (READ) |
| POWSENSE~ | A29, B29, C29 | In | - | not driven | received: sets POWFAIL (interrupt source, and CLEAR once the CPU has stopped) and holds the power-fail divider at 0; POWFAIL ends 64 periods of the 20 ms clock after it is gone. The board wrappers tie it inactive | `DECODE_DGA_POW.v:40,271,446-533` (READ) |
| BLANK~ | B17 | - | - | NOT FOUND | NOT FOUND | - |
| BMINH~ | - | - | OC 7406/7407 on sheet 4 (DOC) | NOT in the RTL | - | DOC |
| PA0-PA3 (crate position) | - | - | - | NOT FOUND: nothing reads the crate position | - | - |
| +5 V standby | - | - | - | NOT FOUND in the RTL; the sheet 48 drawing puts 7407 7A on 5VSTBY | - | DOC |

### Interrupts

| Signal | Pin | Dir | Receiver | Interrupt request bit | Source |
| --- | --- | --- | --- | --- | --- |
| BINT~10 | A15 | In | 5C | 0 | `ND3202D.v:40,982` (READ) |
| BINT~11 | C15 | In | 33C | 1 | `ND3202D.v:41,1117` (READ) |
| BINT~12 | A16 | In | 33C | 2 | (READ) |
| BINT~13 | C16 | In | 33C | 3 | (READ) |
| BINT~15 | C17 | In | 33C | 15 | (READ) |
| BINT~14 | - | - | **does not exist** | 14 is set only by microcode: NAND(FIDBO14, EMPID) | `CGA_INTR_IRSRC.v:109-114` (READ) |

- No sync stage: the interrupt inputs are combinational.
- On-board I/O ANDs into the CPU's internal copy of BINT10, 12 and 13 (`ND3202D.v:561-565`), but the board does not drive those lines onto the plug.
- All have RN3 pull-ups on the board (DOC).

### Address and data, BD~23-0

| Item | What happens | Source |
| --- | --- | --- |
| Chips | 74AS648 4A (bits 23-16), 5A (15-8), 6A (7-0). All three share DIR = WBD~ and OE~ = EBD~ | `BIF_DPATH_BDLBD_10.v:96-153` (READ) |
| CPU drives BD when | EBD and WBD are both true | (READ) |
| WBD (CPU → bus) | EADR (address phase) + CBWRITE (write data) + IOD·MIS0·/BINPUT50 (IOX output) + BACT (DMA reading board memory) | `PAL_44303B.v:91-95` (READ) |
| EBD (transceiver on) | EBUS·/CGNT·/GNT + EBUS·BGNT + EBUS·BACT | `PAL_44304E.v:107-112` (READ) |
| Address phase content | {PPN 23:10, CA 9:0} | `BIF_DPATH_PPNLBD_14.v:28-40` (READ) |
| BD16-23 on IOX | driven, because all three chips share the enables; in the data phase they carry logic 0 | worked out from the code, not measured |
| Capture | CLKBD latches the address (delayed BAPR) and DMA write data (BDAP50) | `BIF_DPATH_BDLBD_10.v:106-109` (READ) |
| At reset | OE~ low but direction bus → board, so BD is not driven | PROBE |
| A line nobody drives | reads 1 = data 0 (terminated on the backplane) | [nd-bus-termination.md](nd-bus-termination.md) |

## The bus arbiter

The arbiter is PAL 44801A (`PAL/PAL_44801A.v`). It is clocked by OSC and gives
the bus to one of three users. The priorities are refresh, then the CPU or a
DMA master, then a semaphore hold.

```mermaid
flowchart TD
    IDLE["Bus idle"] --> Q{"Who asks?"}
    Q -->|"REFRQ50, CPU not active<br/>(highest priority)"| REF["REF: BREF~ + BMEM~ low<br/>refresh cycle"]
    Q -->|"CRQ (CPU request)"| CPU["CPU cycle<br/>MEM (memory) or IOD (IOX)"]
    Q -->|"BREQ50 (DMA request),<br/>no CPU, no refresh"| GNT["GNT: OUTGRANT~ low<br/>one DMA cycle"]
    REF -->|"BDRY25"| IDLE
    CPU -->|"BDRY25"| SEMQ{"SEMRQ50 seen<br/>with BDRY25?"}
    GNT -->|"BDRY25"| SEMQ
    SEMQ -->|"no"| IDLE
    SEMQ -->|"yes: SEM set"| HOLD["SEM: the same master keeps the bus<br/>for its next cycle; refresh and others wait"]
    HOLD -->|"master activity ends"| IDLE
    MR["Master reset"] -.->|"refresh always granted"| REF
```

- A grant lasts until BDRY25: one bus cycle. Then arbitration runs again on the
  next OSC edge (`PAL_44801A.v:100,105,111`, READ).
- **There is no DMA time limit in the arbiter.** The only limit is the refresh
  watchdog (next section).
- Minimum gap between two bus cycles: **3 ticks = 76 ns** (PROBE).

## The bus watchdog: BERROR~

The watchdog is a **refresh-starvation detector, not a cycle timer**
(`DECODE_DGA_POW.v:258,580-604`, READ):

- refresh is only granted while no master holds the bus (`PAL_44801A.v:104`);
- a stuck cycle therefore blocks refresh;
- the watchdog flip-flop A631 samples the refresh request on each RFCLK rise;
- if the request is still pending, TOUT = NOR(A631, RFCLK) goes high.

```mermaid
flowchart LR
    STUCK["Bus cycle with no BDRY~"] --> NOREF["Refresh request<br/>cannot be granted"]
    NOREF --> A631["A631 samples it<br/>on RFCLK rise"]
    A631 --> TOUT["TOUT high<br/>in RFCLK low half"]
    TOUT --> DRV["74F241 3A 2G on"]
    DRV --> BERR["BERROR~ low"]
    DRV --> BDRY["BDRY~ low"]
    BDRY --> END["CPU cycle ends<br/>BDRY50 sets A631, TOUT off"]
    TOUT --> IRQ["Memory: MOR, IIC 11<br/>IOX: IOX error, IIC 7<br/>both level 14"]
```

| Item | Value | Source |
| --- | --- | --- |
| Refresh period | 512 ticks = 13.02 µs; 13020.83 ns on average at every board clock | PROBE; `IO_DCD_38_refresh_tb.v` |
| Time-out window | about 766-1280 ticks = 19.53-32.55 µs, the same in ns at every board clock | worked out from the logic; `IO_DCD_38_refresh_tb.v` |
| Memory read nobody answers, BAPR~ to TOUT | 1163 ticks = 29.6 µs | PROBE |
| IOX read / write nobody answers, BIOXE~ to TOUT | 761 / 1244 ticks = 19.4 / 31.6 µs | PROBE |
| TOUT, BERROR~ and BDRY~ low | 3 ticks = 76 ns; BERROR~ and BDRY~ on the same tick | PROBE |
| After the time-out | the cycle is not retried; the refresh it blocked is granted 3 ticks later | PROBE |

A DMA master that holds the bus starves refresh the same way, so it gets the
same time-out. MEM~ is active then, so the CPU raises MOR (READ, not measured).

## The CPU bus cycles

PAL 44401B (5D) is the CPU's bus state machine. It makes APR (address present),
DAP (data present), EADR (drive address) and EIOD (enable the IOX drivers).

### Memory read (off-board)

```mermaid
sequenceDiagram
    participant CPU as CPU board
    participant BUS as Backplane
    participant MEM as Memory card
    Note over CPU: CPU active (tick 0)
    CPU->>BUS: BD~ = address (from tick 0)
    CPU->>BUS: BMEM~ low
    CPU->>BUS: BAPR~ low, ticks +2 to +4
    Note over CPU,BUS: address setup 2 ticks, hold 1 tick after BAPR~
    CPU-->>BUS: address released (+5)
    CPU->>BUS: BDAP~ low (DAP)
    MEM->>BUS: BD~ = data
    MEM->>BUS: BDRY~ low
    BUS->>CPU: BDRY~ via 5C, BDRY25/50/75
    Note over CPU: CPU latches data, cycle ends
    CPU-->>BUS: BDAP~, BMEM~ released
```

CPU reads of the **on-board** memory do not appear on the bus (PROBE).

### IOX write (output)

```mermaid
sequenceDiagram
    participant CPU as CPU board
    participant BUS as Backplane
    participant DEV as I/O card
    CPU->>BUS: BD~ = IOX address, BAPR~ low (2 ticks)
    CPU->>BUS: BINPUT~ low (write: data into target)
    CPU->>BUS: BD~ = A register (from +6)
    CPU->>BUS: BIOXE~ low (+8), EIOD~ window
    Note over CPU,BUS: data setup 2 ticks before BIOXE~
    DEV->>BUS: BDRY~ low
    BUS->>CPU: BDRY50
    CPU-->>BUS: BIOXE~ high 2 ticks after BDRY~
    Note over CPU,BUS: data hold after BIOXE~ = 0 ticks (same edge)
    CPU-->>BUS: BDAP~ low again for 2 ticks (glitch)
```

### IOX read (input)

```mermaid
sequenceDiagram
    participant CPU as CPU board
    participant BUS as Backplane
    participant DEV as I/O card
    CPU->>BUS: BD~ = IOX address, BAPR~ low
    CPU->>BUS: BIOXE~ low (EIOD~ window)
    Note over CPU: CPU still drives A on BD~
    CPU->>BUS: BINPUT~ low (from the CPU or the card)
    BUS->>CPU: BINPUT75 (3 sync stages)
    CPU->>BUS: BINACK~ low (2 ticks after BINPUT75)
    CPU-->>BUS: CPU releases BD~ (2 ticks after BIOXE~)
    DEV->>BUS: BD~ = data
    DEV->>BUS: BDRY~ low
    CPU-->>BUS: BIOXE~, BINACK~ high 2 ticks after BDRY~
```

When the CPU samples BD in an IOX read, relative to BDRY~, was **not measured**.

### IDENT cycle

The same EIOD window as an IOX. MIS0 = 0 makes OUTIDENT~ low and leaves BIOXE~
high (READ). How the interrupt level and the card's identity number are put on
BD is **NOT FOUND**.

### DMA cycle (another master)

```mermaid
sequenceDiagram
    participant DMA as DMA card
    participant BUS as Backplane
    participant CPU as CPU board (arbiter + memory)
    DMA->>BUS: BREQ~ low
    BUS->>CPU: 33C, BREQ50 (2 stages)
    CPU->>BUS: BMEM~ low (BREQ pending, not IOD)
    CPU->>BUS: OUTGRANT~ low (GNT50)
    DMA->>BUS: BD~ = address, BAPR~ low
    BUS->>CPU: CPU board memory latches the address (EBADR)
    alt DMA write
        DMA->>BUS: BD~ = data, BDAP~ low, BINPUT~ low
        CPU->>BUS: board memory: BDRY~ low (7407 7A)
    else DMA read
        CPU->>BUS: board memory drives BD~ (BACT)
        CPU->>BUS: BDRY~ low (7407 7A)
    end
    CPU-->>BUS: OUTGRANT~ high at the first BDRY
    Note over CPU: one cycle per grant, unless a semaphore hold
```

Read from the code; **no DMA ran in the probe**. The order of OUTGRANT~
against BAPR~ and BMEM~ is not measured.

### Semaphore (locked read-then-write)

```mermaid
sequenceDiagram
    participant CPU as CPU board
    participant BUS as Backplane
    Note over CPU: SSEMA flag set (decode gate array A181)
    CPU->>BUS: read cycle, SEMRQ~ low (CBWRITE~ high, CACT, SSEMA)
    BUS->>CPU: SEMRQ50 + BDRY25: arbiter sets SEM
    Note over CPU,BUS: refresh and DMA are held off
    CPU->>BUS: write cycle to the same word
    Note over CPU: SEM ends when the CPU's activity ends
```

SSEMA is a flag in the decode gate array (`DECODE_DGA_COMM.v`, output SSEMAN),
set by IDB command 21 with M=01 (`DECODE-GateArray/DGA/sim/DECODE_DGA_COMM_tb.v`)
and held while the memory request lasts. The instruction **TSETP** (140516,
locked read of a physical word, then write -1 to it) makes this cycle (PROBE:
`sim/examples/bus_testdev_probe.py` part 4, against the test memory card). On
the bus SEMRQ~ falls with BMEM~ on the read and rises after BDRY~ ends; the
write follows as its own cycle 25 ticks later. Picture:
[bus-cycles/index.md](bus-cycles/index.md#mem-read-semaphore). Which microword
issues command 21/M=01 is not traced here.

### Refresh

The arbiter's REF output drives BREF~ and BMEM~ low for **7 ticks (178 ns)**,
every **512 ticks (13.02 µs)** (PROBE).

The request comes from the refresh clock RTOSC (153.6 kHz), halved in the DGA
to RFCLK. On the 3202D RTOSC is the crystal divided by 256. In the RTL it is a
counter that adds 153600 every board clock and wraps at `BOARD_CLK_FREQ`
(`IO_DCD_38.v`), so the request comes every 13020.83 ns on average at any
board clock; one period is uneven by at most one board clock. At
`BOARD_CLK_FREQ` = 39321600 (every simulation) this is exactly the old /256.
The refresh cycle itself (7 ticks) still counts board clocks.

### Power-up and reset

| Line | State during reset | Source |
| --- | --- | --- |
| 74F241 3A | both halves off (EIOD~ high, TOUT low) | PROBE |
| BD~ | not driven (transceiver points bus → board) | PROBE |
| OUTGRANT~, OUTIDENT~, SEMRQ~, BAPR~, BDAP~, BIOXE~ | high | PROBE |
| **BREF~, BMEM~** | **low**: refresh is always granted during master reset | `PAL_44801A.v:106` (READ), PROBE |
| BMCL~ | not measurable in the simulation (port read 0 throughout) | - |

## Timing summary

| Item | Ticks | Time | Source |
| --- | --- | --- | --- |
| One sync stage (25/50/75) | 1 | 25.4 ns | READ |
| BAPR~ low | 2 | 51 ns | PROBE |
| Address setup / hold around BAPR~ | 2 / 1 | 51 / 25 ns (the manual says ~50 ns hold) | PROBE |
| IOX data setup before BIOXE~ | 2 | 51 ns | PROBE |
| IOX data hold after BIOXE~ | 0 | same edge | PROBE |
| BINPUT75 to BINACK~ | 2 | 51 ns | PROBE |
| BIOXE~ / BINACK~ high after BDRY~ | 2 | 51 ns | PROBE |
| BDAP~ glitch after BDRY~ (IOX) | 2 | 51 ns | PROBE |
| Minimum gap between cycles | 3 | 76 ns | PROBE |
| Refresh period / BREF~ width | 512 / 7 | 13.02 µs / 178 ns | PROBE |
| Watchdog time-out | 766-1280 | 19.5-32.5 µs | worked out from the logic, PROBE inside it |
| BERROR~ / BDRY~ time-out pulse | 3 | 76 ns | PROBE |

## Still open

- BLANK~, BCRQ~, BMINH~ (BMINH~ is only on the drawing), PA0-PA3 and +5 V
  standby use: nothing in the RTL.
- Logic families and supplies of the drivers and receivers. Only the 74F241
  3A is named in the RTL; the 7407/7438/7406 types come from the drawing.
- The chip type of the OUTGRANT~ gate at 2B.
- How the IDENT level and number get onto BD.
- Which microcode raises level 14 for the internal errors, and which sets SSEMA.
- The register stages inside GNT50 (MEM_43).
- The order of OUTGRANT~ against BAPR~ and BMEM~, and when the CPU samples BD
  in an IOX read: not measured.
- BPERR~ is switched off in the RTL; the real board's parity behaviour is not
  modelled.
- POWSENSE~ / power-fail is modelled in the decoder gate array from its schematic, but no board wrapper
  drives POWSENSE~, so a failing supply has never been run. One point is deduced from the drawing, not
  measured on a chip: in the power-fail flip-flop A600 the set input wins over its own feedback to the
  reset input.
