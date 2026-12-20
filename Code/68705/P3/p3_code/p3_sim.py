"""Run the ND operator-panel ROM (MC68705P3) and watch what it does.

A small MC6805 instruction-set emulator plus models of what the ROM talks to:
the HD44780 LCD, the latch clocked by PC0, the frame source clocked by PC1,
the keys, the key-switch lock line, PA6, PA7, the INT pin and the TIMER pin.

The ROM is executed unmodified. Three pure delay loops can be skipped
(fast_delays=True); their end state (A = 0, X = 0) is what the real loops leave.

Test-bench assumptions (hardware that the ROM does not describe):
  * PC1 high: PA0..PA2 carry the frame bits (pin high = 0), PA3 the lock line.
    PC1 low:  PA0..PA5 carry the six keys.
  * The INT pin is high while a frame is waiting and goes low at the PC0 pulse
    that the ROM gives at frame_start.
  * The frame source steps to its next bit on the rising edge of PC1.
"""

from pathlib import Path

ROM_NAME = "PANEL-PCB1834-MC68705P3.BIN"


class Lcd:
    """HD44780, 2 x 40, as far as this ROM uses it."""

    def __init__(self):
        self.commands = []
        self.reset()

    def reset(self):
        self.ddram = bytearray([0x20]) * 128
        self.address = 0
        self.shift = 0

    def command(self, value):
        self.commands.append(value)
        if value == 0x01:
            self.reset()
        elif value == 0x18:
            self.shift = (self.shift + 1) % 40
        elif value & 0x80:
            self.address = value & 0x7F
        elif value in (0x38, 0x0C, 0x06):
            pass
        else:
            raise ValueError(f"LCD command {value:#04x} is not modelled")

    def data(self, value):
        self.ddram[self.address & 0x7F] = value
        if self.address == 0x27:
            self.address = 0x40
        elif self.address == 0x67:
            self.address = 0x00
        else:
            self.address = (self.address + 1) & 0x7F

    @staticmethod
    def _glyph(value):
        if value == 0xDB:
            return "#"
        if 0x20 <= value < 0x7F:
            return chr(value)
        return "?"

    def visible(self):
        """The two lines as seen on the glass (display shift applied), as bytes."""
        return [bytes(self.ddram[base + (column + self.shift) % 40] for column in range(40)) for base in (0x00, 0x40)]

    def lines(self):
        """The two lines as text; 0xDB is shown as #."""
        return ["".join(self._glyph(value) for value in line) for line in self.visible()]


class Panel:
    """The ROM, the CPU and everything around it."""

    # Highest address of the chip: 2 KB for the MC68705P3. The MC68705U3 model
    # (U3/u3_code/u3_sim.py) runs the same core with 4 KB.
    ADDRESS_MASK = 0x7FF

    def __init__(self, rom_bytes, fast_delays=True):
        self.mem = bytearray(rom_bytes)
        for address in range(0x10, 0x80):
            self.mem[address] = 0xFF
        self.fast_delays = fast_delays
        self.lcd = Lcd()
        self.host_bytes = []          # every byte latched by a rising edge of PC0
        self.keys = 0                 # PA5..PA0 with PC1 low
        self.key_queue = []           # [mask, port A reads] steps; see press_steps
        self.lock = False             # PA3 with PC1 high
        self.pa6 = False
        self.pa7 = False
        self.timer_pulses = False     # True: TDR reads non-zero (pulses on the TIMER pin)
        self.frame_bits = []          # list of (ch1, ch2, ch3) data bits still to be clocked out
        self.frame_waiting = False
        self.int_pin = False
        self.frames_taken = 0
        self.instructions = 0
        self.a = 0
        self.x = 0
        self.sp = 0x7F
        self.c = self.z = self.n = self.h = 0
        self.i = 1
        self.pc = (self.mem[self.ADDRESS_MASK - 1] << 8) | self.mem[self.ADDRESS_MASK]

    # ---- the world outside the chip -------------------------------------
    def offer_frame(self, channel1, channel2, channel3):
        """Queue one frame. Each channel: 8 bytes as they must end up in RAM,
        index 0 first (the ROM receives index 7 first, bit 0 first)."""
        bits = []
        for index in range(7, -1, -1):
            for bit in range(8):
                bits.append(((channel1[index] >> bit) & 1, (channel2[index] >> bit) & 1, (channel3[index] >> bit) & 1))
        self.frame_bits = bits
        self.frame_waiting = True
        self.int_pin = True

    def _port_a(self):
        value = 0
        if self.mem[0x02] & 0x02:                       # PC1 high: frame data and lock line
            if self.frame_bits:
                ch1, ch2, ch3 = self.frame_bits[0]
            else:
                ch1 = ch2 = ch3 = 0
            value |= (0 if ch1 else 1) | (0 if ch2 else 2) | (0 if ch3 else 4)
            if self.lock:
                value |= 0x08
        else:                                           # PC1 low: keys
            value |= self.keys & 0x3F
        if self.pa6:
            value |= 0x40
        if self.pa7:
            value |= 0x80
        return value

    def read(self, address):
        address &= self.ADDRESS_MASK
        if address == 0x00:
            if self.key_queue:
                self.keys = self.key_queue[0][0]
            value = self._port_a()
            if self.key_queue:
                self.key_queue[0][1] -= 1
                if self.key_queue[0][1] == 0:
                    self.key_queue.pop(0)
                    self.keys = self.key_queue[0][0] if self.key_queue else 0
            return value
        if address == 0x08:
            return 0xF0 if self.timer_pulses else self.mem[0x08]
        return self.mem[address]

    def write(self, address, value):
        address &= self.ADDRESS_MASK
        value &= 0xFF
        if address >= 0x80:
            raise ValueError(f"write to ROM address {address:#06x} at pc {self.pc:#06x}")
        if address == 0x02:
            old = self.mem[0x02]
            self.mem[0x02] = value
            rising = ~old & value
            falling = old & ~value
            if rising & 0x01:                           # PC0: latch port B for the host
                self.host_bytes.append(self.mem[0x01])
                if self.frame_waiting:
                    self.int_pin = False
                    self.frame_waiting = False
                    self.frames_taken += 1
            if rising & 0x02 and self.frame_bits and not self.frame_waiting:
                self.frame_bits.pop(0)                  # PC1: next frame bit
            if falling & 0x08:                          # E: the LCD takes port B
                if value & 0x04:
                    self.lcd.data(self.mem[0x01])
                else:
                    self.lcd.command(self.mem[0x01])
            return
        self.mem[address] = value

    # ---- CPU ---------------------------------------------------------------
    def _fetch(self):
        value = self.mem[self.pc]
        self.pc = (self.pc + 1) & self.ADDRESS_MASK
        return value

    def _push(self, value):
        self.mem[self.sp] = value & 0xFF
        self.sp -= 1

    def _pull(self):
        self.sp += 1
        return self.mem[self.sp]

    def _nz(self, value):
        self.n = (value >> 7) & 1
        self.z = 1 if (value & 0xFF) == 0 else 0

    def _branch(self, condition):
        offset = self._fetch()
        if offset & 0x80:
            offset -= 0x100
        if condition:
            self.pc = (self.pc + offset) & self.ADDRESS_MASK

    def step(self):
        if self.fast_delays:
            if self.pc == 0x0244:                       # HostSendByte delay
                self.a = 0
                self.x = 0
                self.pc = 0x024A
            elif self.pc == 0x0253 and self.mem[0x1E] == 6:   # DelayLong
                self.a = 0
                self.x = 0
                self.mem[0x1E] = 0
                self.pc = 0x025D
        self.instructions += 1
        opcode = self._fetch()
        high = opcode >> 4
        low = opcode & 0x0F

        if high == 0x0:                                 # BRSET / BRCLR
            address = self._fetch()
            bit = (self.read(address) >> (low >> 1)) & 1
            self.c = bit
            self._branch(bit == (0 if low & 1 else 1))
            return
        if high == 0x1:                                 # BSET / BCLR
            address = self._fetch()
            value = self.read(address)
            mask = 1 << (low >> 1)
            self.write(address, value & ~mask if low & 1 else value | mask)
            return
        if high == 0x2:
            conditions = {
                0x0: True, 0x1: False,
                0x2: not (self.c or self.z), 0x3: bool(self.c or self.z),
                0x4: not self.c, 0x5: bool(self.c),
                0x6: not self.z, 0x7: bool(self.z),
                0x8: not self.h, 0x9: bool(self.h),
                0xA: not self.n, 0xB: bool(self.n),
                0xC: not self.i, 0xD: bool(self.i),
                0xE: not self.int_pin, 0xF: bool(self.int_pin),
            }
            self._branch(conditions[low])
            return
        if high in (0x3, 0x4, 0x5, 0x6, 0x7):           # read-modify-write
            if high == 0x3:
                address = self._fetch()
                value = self.read(address)
            elif high == 0x4:
                address = None
                value = self.a
            elif high == 0x5:
                address = None
                value = self.x
            elif high == 0x6:
                address = (self._fetch() + self.x) & self.ADDRESS_MASK
                value = self.read(address)
            else:
                address = self.x
                value = self.read(address)
            store = True
            if low == 0x0:
                result = (-value) & 0xFF
                self.c = 1 if result else 0
            elif low == 0x3:
                result = (~value) & 0xFF
                self.c = 1
            elif low == 0x4:
                self.c = value & 1
                result = value >> 1
            elif low == 0x6:
                carry_in = self.c
                self.c = value & 1
                result = (value >> 1) | (carry_in << 7)
            elif low == 0x7:
                self.c = value & 1
                result = (value >> 1) | (value & 0x80)
            elif low == 0x8:
                self.c = (value >> 7) & 1
                result = (value << 1) & 0xFF
            elif low == 0x9:
                carry_in = self.c
                self.c = (value >> 7) & 1
                result = ((value << 1) | carry_in) & 0xFF
            elif low == 0xA:
                result = (value - 1) & 0xFF
            elif low == 0xC:
                result = (value + 1) & 0xFF
            elif low == 0xD:
                result = value
                store = False
            elif low == 0xF:
                result = 0
            else:
                raise ValueError(f"opcode {opcode:#04x} at {self.pc - 1:#06x} not implemented")
            self._nz(result)
            if store:
                if high == 0x4:
                    self.a = result
                elif high == 0x5:
                    self.x = result
                else:
                    self.write(address, result)
            return
        if high == 0x8:
            if opcode == 0x81:                          # RTS
                self.pc = ((self._pull() << 8) | self._pull()) & self.ADDRESS_MASK
                return
            if opcode == 0x80:                          # RTI: CC, A, X, PCH, PCL
                cc = self._pull()
                self.h = (cc >> 4) & 1
                self.i = (cc >> 3) & 1
                self.n = (cc >> 2) & 1
                self.z = (cc >> 1) & 1
                self.c = cc & 1
                self.a = self._pull()
                self.x = self._pull()
                self.pc = ((self._pull() << 8) | self._pull()) & self.ADDRESS_MASK
                return
            raise ValueError(f"opcode {opcode:#04x} at {self.pc - 1:#06x} not implemented")
        if high == 0x9:
            if opcode == 0x97:
                self.x = self.a
            elif opcode == 0x9F:
                self.a = self.x
            elif opcode == 0x98:
                self.c = 0
            elif opcode == 0x99:
                self.c = 1
            elif opcode == 0x9A:
                self.i = 0
            elif opcode == 0x9B:
                self.i = 1
            elif opcode == 0x9C:
                self.sp = 0x7F
            elif opcode == 0x9D:
                pass
            else:
                raise ValueError(f"opcode {opcode:#04x} at {self.pc - 1:#06x} not implemented")
            return

        # 0xA0..0xFF: register/memory group
        if high == 0xA:
            address = None
            operand = self._fetch() if low not in (0xD,) else None
        elif high == 0xB:
            address = self._fetch()
            operand = None
        elif high == 0xC:
            address = ((self._fetch() << 8) | self._fetch()) & self.ADDRESS_MASK
            operand = None
        elif high == 0xD:
            address = (((self._fetch() << 8) | self._fetch()) + self.x) & self.ADDRESS_MASK
            operand = None
        elif high == 0xE:
            address = (self._fetch() + self.x) & self.ADDRESS_MASK
            operand = None
        else:
            address = self.x
            operand = None

        if low == 0xC:                                  # JMP
            self.pc = address
            return
        if low == 0xD:                                  # JSR / BSR
            if high == 0xA:
                offset = self._fetch()
                if offset & 0x80:
                    offset -= 0x100
                address = (self.pc + offset) & self.ADDRESS_MASK
            self._push(self.pc & 0xFF)
            self._push(self.pc >> 8)
            self.pc = address
            return
        if low == 0x7:                                  # STA
            self.write(address, self.a)
            self._nz(self.a)
            return
        if low == 0xF:                                  # STX
            self.write(address, self.x)
            self._nz(self.x)
            return
        if operand is None:
            operand = self.read(address)
        if low in (0x0, 0x1, 0x2, 0x3):                 # SUB CMP SBC CPX
            left = self.x if low == 0x3 else self.a
            borrow = self.c if low == 0x2 else 0
            result = left - operand - borrow
            self.c = 1 if result < 0 else 0
            result &= 0xFF
            self._nz(result)
            if low in (0x0, 0x2):
                self.a = result
        elif low == 0x4:
            self.a &= operand
            self._nz(self.a)
        elif low == 0x5:
            self._nz(self.a & operand)
        elif low == 0x6:
            self.a = operand
            self._nz(self.a)
        elif low == 0x8:
            self.a ^= operand
            self._nz(self.a)
        elif low in (0x9, 0xB):                         # ADC ADD
            carry_in = self.c if low == 0x9 else 0
            result = self.a + operand + carry_in
            self.h = 1 if ((self.a & 0x0F) + (operand & 0x0F) + carry_in) > 0x0F else 0
            self.c = 1 if result > 0xFF else 0
            self.a = result & 0xFF
            self._nz(self.a)
        elif low == 0xA:
            self.a |= operand
            self._nz(self.a)
        elif low == 0xE:
            self.x = operand
            self._nz(self.x)
        else:
            raise ValueError(f"opcode {opcode:#04x} at {self.pc - 1:#06x} not implemented")

    def interrupt(self, vector):
        """Take an interrupt through the vector at address `vector`: push PCL, PCH,
        X, A, CC (MC6805 order), set I, jump."""
        self._push(self.pc & 0xFF)
        self._push(self.pc >> 8)
        self._push(self.x)
        self._push(self.a)
        self._push(0xE0 | (self.h << 4) | (self.i << 3) | (self.n << 2) | (self.z << 1) | self.c)
        self.i = 1
        self.pc = ((self.mem[vector] << 8) | self.mem[vector + 1]) & self.ADDRESS_MASK

    # ---- running -------------------------------------------------------------
    def run_until(self, condition, limit=20_000_000):
        count = 0
        while not condition():
            self.step()
            count += 1
            if count > limit:
                raise RuntimeError(f"not reached after {limit} instructions, pc {self.pc:#06x}")
        return count

    def run_to_poll(self, limit=20_000_000):
        """Run until the ROM sits in its wait loop (wait_poll, 0x0266) with nothing to do."""
        self.step()
        return self.run_until(
            lambda: self.pc == 0x0266 and not self.int_pin and not self.key_queue and (self._port_a() & 0x3F) == 0,
            limit,
        )

    def send_frame(self, channel1, channel2, channel3):
        self.offer_frame(channel1, channel2, channel3)
        return self.run_to_poll()

    def press(self, keys, hold_instructions=4000, limit=20_000_000):
        """Press the keys, let the ROM act, release, run back to the wait loop."""
        self.keys = keys
        for _ in range(hold_instructions):
            self.step()
        self.keys = 0
        return self.run_to_poll(limit)

    def press_steps(self, steps, limit=20_000_000):
        """Key steps counted in reads of port A by the firmware: [(mask, reads), ...].
        After the last step all keys are released. The C host program p3_panel has the
        same command (keys MASK READS ...), so both can be driven alike."""
        self.key_queue = [[mask, reads] for mask, reads in steps]
        return self.run_to_poll(limit)


def load_rom(folder=None):
    folder = Path(folder) if folder else Path(__file__).resolve().parent.parent
    return (folder / ROM_NAME).read_bytes()
