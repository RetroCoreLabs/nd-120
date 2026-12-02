# Unit testbench for the simulation-only ND-bus test device (IOX 1700)
# (repo convention: sim/ next to the module it tests)
#
# test-busdev - the device's IOX registers, the 4-write / 4-read DMA
#   sequence against a memory model, the match count, the level-10
#   interrupt, IDENT and the error bit. The real bus cycles it makes are
#   recorded by the whole-machine run in Verilog/sim (make bus-cycles).

IVERILOG = iverilog
VVP      = vvp

all: test

test: test-busdev

ND_BUS_TESTDEV_tb.vvp: ../circuit/ND_BUS_TESTDEV.v ND_BUS_TESTDEV_tb.v
	$(IVERILOG) -g2005 -o $@ ../circuit/ND_BUS_TESTDEV.v ND_BUS_TESTDEV_tb.v

test-busdev: ND_BUS_TESTDEV_tb.vvp
	$(VVP) ND_BUS_TESTDEV_tb.vvp | tee busdev_out.log
	@grep -q "TB_RESULT: PASS" busdev_out.log

clean:
	rm -f *.vvp *.log

.PHONY: all test test-busdev clean
