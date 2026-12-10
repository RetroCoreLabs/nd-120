TOP_FILE =  IO_DCD_38

#SUPPRESS_FLAGS = -Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-PINCONNECTEMPTY -Wno-WIDTH -Wno-UNOPTFLAT
SUPPRESS_FLAGS = -Wno-PINCONNECTEMPTY -Wno-WIDTH

VERILOG_ROOT = ../../../..

DGA_ROOT = ${VERILOG_ROOT}/DECODE-GateArray/DGA/circuit
DGA_COMPONENTS = --I${DGA_ROOT}/

CPU_BOARD_ROOT = ${VERILOG_ROOT}/CPU-BOARD-3202
CPU_BOARD_COMPONENTS = --I${CPU_BOARD_ROOT}/circuit

SHARED_COMPONENTS = -y ${VERILOG_ROOT}/Shared/ndlib -y ${VERILOG_ROOT}/Shared/logisim  -y ${VERILOG_ROOT}/Shared/support
PAL_COMPONENTS = --I${VERILOG_ROOT}/PAL

TOP_3202D_COMPONENTS = --I${CGA_ROOT}/circuit  ${SHARED_COMPONENTS} ${PAL_COMPONENTS} $(DGA_COMPONENTS) ${CPU_BOARD_COMPONENTS}

VERILATOR_FLAGS = --trace -Wall --cc ../../${TOP_FILE}.v --exe test_code.cpp $(SUPPRESS_FLAGS) -DBOARD_CLK_FREQ=39321600 
VERILATOR = verilator

VERILATOR_FLAGS = --trace -Wall --cc ../../${TOP_FILE}.v --exe test_code.cpp $(SUPPRESS_FLAGS) -DBOARD_CLK_FREQ=39321600 
# Specify C++ source files here
CPP_SOURCES = test_code.cpp

# Default target
all: test_code run gtk

test_code: $(CPP_SOURCES)
	$(VERILATOR) $(VERILATOR_FLAGS) $(TOP_3202D_COMPONENTS)
	cd obj_dir && make -f V$(TOP_FILE).mk V$(TOP_FILE)

clean:
	rm -rf obj_dir

run: test_code
	./obj_dir/V$(TOP_FILE)
	
gtk: run
	gtkwave waveform.vcd pal.gtkw &

.PHONY: all clean

