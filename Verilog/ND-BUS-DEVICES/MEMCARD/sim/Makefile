# Unit testbench for the ND-100 bus memory card with ECC
# (repo convention: sim/ next to the module it tests)
#
# test-memcard - address range from the LL/size switches, read/write
#   handshake, data held until BDAP~ drops, the ECCR register at IOX 100115,
#   the ND-06.015 5.8.1 test-bit table, the SINTRAN memory-type probe,
#   ANY / DIS, refresh and foreign IOX cycles not answered.

IVERILOG = iverilog
VVP      = vvp

all: test

test: test-memcard

ND_BUS_MEMCARD_tb.vvp: ../circuit/ND_BUS_MEMCARD.v ND_BUS_MEMCARD_tb.v
	$(IVERILOG) -g2005 -Wall -o $@ ../circuit/ND_BUS_MEMCARD.v ND_BUS_MEMCARD_tb.v

test-memcard: ND_BUS_MEMCARD_tb.vvp
	$(VVP) ND_BUS_MEMCARD_tb.vvp | tee memcard_out.log
	@grep -q "TB_RESULT: PASS" memcard_out.log

clean:
	rm -f *.vvp *.log

.PHONY: all test test-memcard clean
