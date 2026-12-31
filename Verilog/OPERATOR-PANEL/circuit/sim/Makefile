# Tests for the ND operator panel board (panel control board ND-324494, PCB 1834).
IVERILOG = iverilog
VVP      = vvp
PYTHON   = python3
CIRCUIT  = ..
P3_CODE  = ../../../../Code/68705/P3/p3_code
BUILD    = build

$(BUILD):
	mkdir -p $(BUILD)

# The chip's ROM table in PANEL_68705_P3.v is the ROM file.
test-p3-rom:
	$(PYTHON) $(P3_CODE)/gen_p3_rom.py --check | tee $(BUILD)-rom.log
	@grep -q "up to date" $(BUILD)-rom.log && echo "TB_RESULT: PASS"
	@rm -f $(BUILD)-rom.log

# The Verilog chip against the ROM in the emulator: registers before every
# instruction, every latch and LCD byte (about 2.5 million instructions).
test-p3-chip: | $(BUILD)
	$(PYTHON) $(P3_CODE)/gen_p3_trace.py $(BUILD)/p3_trace.txt $(BUILD)/p3_events.txt
	$(IVERILOG) -g2012 -o $(BUILD)/PANEL_68705_P3_tb PANEL_68705_P3_tb.v $(CIRCUIT)/PANEL_68705_P3.v $(CIRCUIT)/MC6805_CORE.v
	$(VVP) $(BUILD)/PANEL_68705_P3_tb +TRACE=$(BUILD)/p3_trace.txt +EVENTS=$(BUILD)/p3_events.txt | tee $(BUILD)/p3_chip.log
	@grep -q "TB_RESULT: PASS" $(BUILD)/p3_chip.log
	@rm -f $(BUILD)/p3_trace.txt $(BUILD)/p3_events.txt

# The LCD controller model against the HD44780U data sheet.
test-lcd: | $(BUILD)
	$(IVERILOG) -g2012 -o $(BUILD)/HD44780_2X40_tb HD44780_2X40_tb.v $(CIRCUIT)/HD44780_2X40.v
	$(VVP) $(BUILD)/HD44780_2X40_tb | tee $(BUILD)/lcd.log
	@grep -q "TB_RESULT: PASS" $(BUILD)/lcd.log

# The two panel ROMs together: frames from the CPU-board chip's ROM (emulator)
# into the Verilog panel board; the LCD picture and the key bytes must be the
# panel ROM's own (emulator). Built with Verilator: the run is 13 million
# clocks, half a minute this way and twenty minutes in iverilog.
VFLAGS = --binary --timing -j 4 -Wno-fatal -Wno-WIDTH -CFLAGS "-std=gnu++20 -fcoroutines"
test-board: | $(BUILD)
	$(PYTHON) $(P3_CODE)/gen_board_frames.py $(BUILD)/board_portc.txt $(BUILD)/board_lcd.txt
	verilator $(VFLAGS) --top-module PANEL_BOARD_1834_tb --Mdir $(BUILD)/obj_board \
	  PANEL_BOARD_1834_tb.v $(CIRCUIT)/PANEL_BOARD_1834.v $(CIRCUIT)/PANEL_68705_P3.v $(CIRCUIT)/MC6805_CORE.v $(CIRCUIT)/HD44780_2X40.v
	$(BUILD)/obj_board/VPANEL_BOARD_1834_tb +PORTC=$(BUILD)/board_portc.txt +LCD=$(BUILD)/board_lcd.txt | tee $(BUILD)/board.log
	@grep -q "TB_RESULT: PASS" $(BUILD)/board.log
	@rm -f $(BUILD)/board_portc.txt $(BUILD)/board_lcd.txt

clean:
	rm -rf $(BUILD)

.PHONY: test-p3-rom test-p3-chip test-lcd test-board clean
