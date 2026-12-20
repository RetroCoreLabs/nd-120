"""Run the ND-120 CPU-board panel ROM (MC68705U3, chip 35C on sheet 40) and record
what it sends out on Port C.

The CPU core is the MC6805 core of the operator-panel emulator
(P3/p3_code/p3_sim.py), run with a 4 KB address space. The ROM is executed
unmodified.

What is modelled around the chip (sheet 40 of the 3202D schematic):
  * Port A: with RMM~ (PB3) low the FIFO in the DGA drives its head byte; the
    byte is taken off the FIFO when RMM~ goes high again. With ROCLK~ (PB2) low
    the MM58274 drives the register addressed by PA7..PA4 on PA3..PA0.
  * Port D: PD7 = EMP~ (1 while the FIFO holds a byte), PD5 = LEV0, PD4 = LHIT,
    PD3 = IONI, PD2 = PONI, PD1..PD0 = PCR ring.
  * Port C: every write is recorded. PC3..PC7 go out through 7406 inverters as
    DP~1..DP~5 (sheet 40).
  * TIMER pin: PANOSC. Test-bench setting, NOT a measured rate: TDR counts down
    once every `timer_instructions` instructions; at 0 it sets TCR bit 7 and the
    timer interrupt is taken when TCR bit 6 and the I bit are clear.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "P3" / "p3_code"))
from p3_sim import Panel  # noqa: E402

ROM_NAME = "MC68705U3_35C.BIN"


class U3(Panel):
    ADDRESS_MASK = 0xFFF

    def __init__(self, rom_bytes, timer_instructions=200):
        super().__init__(rom_bytes, fast_delays=False)
        self.fifo = []                # bytes from the CPU (TRR PANC), oldest first
        self.rtc = [0] * 16           # MM58274 registers, 4 bits each
        self.port_d = 0x00            # PD6..PD0 as the CPU drives them; PD7 comes from the FIFO
        self.portc_writes = []        # (instruction count, value) for every write to PORTC
        self.timer_instructions = timer_instructions
        self._timer_count = 0
        self.rom_writes = []          # (pc, address, value) of every store into ROM space

    def read(self, address):
        address &= self.ADDRESS_MASK
        if address == 0x00:
            portb = self.mem[0x01]
            if not portb & 0x08:                        # RMM~ low: FIFO head
                return self.fifo[0] if self.fifo else 0xFF
            if not portb & 0x04:                        # ROCLK~ low: MM58274 read
                register = (self.mem[0x00] >> 4) & 0x0F
                return (self.mem[0x00] & 0xF0) | (self.rtc[register] & 0x0F)
            return self.mem[0x00]
        if address == 0x03:
            return (self.port_d & 0x7F) | (0x80 if self.fifo else 0)
        return self.mem[address]

    def write(self, address, value):
        address &= self.ADDRESS_MASK
        value &= 0xFF
        if address >= 0x80:
            # The reset code clears 0x10..0x8F (0x0111: LDX #$7F; CLR $10,X; DECX;
            # BPL), so its last 16 stores land in ROM, where a write changes nothing.
            # Any other write to ROM is recorded so a test can fail on it.
            self.rom_writes.append((self.pc, address, value))
            return
        if address == 0x01:
            old = self.mem[0x01]
            self.mem[0x01] = value
            if (value & ~old) & 0x08 and self.fifo:    # RMM~ rising: pop the FIFO
                self.fifo.pop(0)
            return
        if address == 0x02:
            self.mem[0x02] = value
            self.portc_writes.append((self.instructions, value))
            return
        self.mem[address] = value

    def step(self):
        super().step()
        self._timer_count += 1
        if self._timer_count >= self.timer_instructions:
            self._timer_count = 0
            tdr = (self.mem[0x08] - 1) & 0xFF
            self.mem[0x08] = tdr
            if tdr == 0:
                self.mem[0x09] |= 0x80
        if self.mem[0x09] & 0x80 and not self.mem[0x09] & 0x40 and not self.i:
            self.interrupt(0xFF8)

    def send(self, *values):
        """Put bytes into the FIFO as TRR PANC does: high byte first, then low."""
        self.fifo.extend(v & 0xFF for v in values)


def load_rom(folder=None):
    folder = Path(folder) if folder else Path(__file__).resolve().parents[2]
    return (folder / ROM_NAME).read_bytes()


def clocked_words(writes):
    """The value on Port C at every rising edge of PC7 (DISP5)."""
    words = []
    previous = None
    for _, value in writes:
        if previous is not None and not previous & 0x80 and value & 0x80:
            words.append(value)
        previous = value
    return words
