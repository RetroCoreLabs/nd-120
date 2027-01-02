# Testbenches for the board-independent terminal core (Verilog/Terminals/)
#
#   make            build and run every testbench, fail loudly on the first
#                   one that does not print TB_RESULT: PASS
#   make test-vga-timing     just the VGA timing testbench
#   make test-terminal-ctrl  just the terminal control testbench
#   make test-ps2-keyboard   just the PS/2 keyboard testbench
#   make test-console-uart   just the console UART loopback testbench
#   make test-console-loop   the whole console end to end
#   make test-text-screen    every pixel of four frames vs an independent model
#   make test-text-screen-tdv  the same, drawn as the TDV 2200/9 S (U63 glyphs)
#   make test-banner         the power-on message sender
#   make test-panel          the ND-120 operator panel
#   make test-mips-counter   the panel's MIPS counter arithmetic
#   make test-panel-1834     the picture of the ND operator panel with the LCD (PCB 1834)
#   make test-key-vt100      every keyboard marker against its byte sequence
#   make test-key-tdv2200    every TDV2200 ESC[nn_ marker against its byte sequence
#   make test-tdv-keys       every TDV key: PC key to host bytes, Extended Control Off and On
#   make test-tdv-spec-keys  every key case of the shared TDV 2200/9 S spec (keys.json via
#                            pc-keymap.json) through the PS/2 decoder - see BUGS.md
#   make test-tdv-spec-host  every host-sequence case of the shared spec through the
#                            TDV controller: cells, cursor, replies - see BUGS.md
#   make test-tx-merge       the keyboard and the terminal's replies on one transmit line
#   make test-tdv-measured-host  the cases measured on the 9 S firmware for BUGS.md T1.13,
#                            through the same bench (tdv_measured/)
#   make test-terminal-half-rate  the whole terminal with its character side on every
#                            second clock against the same terminal at full rate (about 45 minutes)
#   make tdv-spec-vectors    write tdv_spec/*.vec again from the spec JSON
#                            (TDV_SPEC=<spec folder>, default ~/repos/RetroTermWeb/spec/tdv2200)
#   make lint       Verilator lint over the whole terminal core
#   make clean
#
# Run from WSL/Linux with iverilog on PATH (oss-cad-suite or the distro
# package). The repo convention is that every testbench prints a
# machine-checkable verdict - a test that can pass silently can fail silently.

SHELL := /bin/bash
.DELETE_ON_ERROR:

IVERILOG ?= iverilog
VVP      ?= vvp
RTL       = ../rtl

# -g2012 for the SystemVerilog-flavoured bits iverilog accepts by default
# elsewhere in this repo; -Wall to catch width mistakes early.
IVFLAGS = -g2012 -Wall -I$(RTL)

.PHONY: all test-vga-timing test-terminal-ctrl test-ps2-keyboard test-console-uart test-console-loop test-text-screen test-text-screen-tdv test-banner test-panel test-panel-1834 test-mips-counter test-key-vt100 test-key-tdv2200 test-ps2-keyboard-tdv test-terminal-ctrl-tdv test-tdv-keys test-tdv-spec-keys test-tdv-spec-host test-tdv-measured-host test-tx-merge tdv-spec-vectors tdv-measured-vectors lint clean

all: test-vga-timing test-terminal-ctrl test-ps2-keyboard test-console-uart test-console-loop test-text-screen test-text-screen-tdv test-banner test-panel test-panel-1834 test-mips-counter test-key-vt100 test-key-tdv2200 test-ps2-keyboard-tdv test-terminal-ctrl-tdv test-tdv-keys test-tdv-spec-keys test-tdv-spec-host test-tdv-measured-host test-tx-merge
	@echo "terminal core: all testbenches passed"

test-vga-timing: vga_timing_tb.vvp
	@$(VVP) $< | tee vga_timing_tb.log
	@grep -q "TB_RESULT: PASS" vga_timing_tb.log || { echo "vga_timing_tb FAILED"; exit 1; }

test-terminal-ctrl: terminal_ctrl_tb.vvp
	@$(VVP) $< | tee terminal_ctrl_tb.log
	@grep -q "TB_RESULT: PASS" terminal_ctrl_tb.log || { echo "terminal_ctrl_tb FAILED"; exit 1; }

test-ps2-keyboard: ps2_keyboard_tb.vvp
	@$(VVP) $< | tee ps2_keyboard_tb.log
	@grep -q "TB_RESULT: PASS" ps2_keyboard_tb.log || { echo "ps2_keyboard_tb FAILED"; exit 1; }

test-ps2-keyboard-tdv: ps2_keyboard_tdv_tb.vvp
	@$(VVP) $< | tee ps2_keyboard_tdv_tb.log
	@grep -q "TB_RESULT: PASS" ps2_keyboard_tdv_tb.log || { echo "ps2_keyboard_tdv_tb FAILED"; exit 1; }

ps2_keyboard_tdv_tb.vvp: ps2_keyboard_tdv_tb.v $(RTL)/ps2_keyboard_tdv.v $(RTL)/ps2_decoder_tdv.v $(RTL)/ps2_ascii_table_tdv.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

ps2_keyboard_tb.vvp: ps2_keyboard_tb.v $(RTL)/ps2_keyboard.v $(RTL)/ps2_decoder.v $(RTL)/ps2_ascii_table.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-console-uart: console_uart_tb.vvp
	@$(VVP) $< | tee console_uart_tb.log
	@grep -q "TB_RESULT: PASS" console_uart_tb.log || { echo "console_uart_tb FAILED"; exit 1; }

console_uart_tb.vvp: console_uart_tb.v $(RTL)/console_uart_tx.v $(RTL)/console_uart_rx.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-console-loop: terminal_console_tb.vvp
	@$(VVP) $< | tee terminal_console_tb.log
	@grep -q "TB_RESULT: PASS" terminal_console_tb.log || { echo "terminal_console_tb FAILED"; exit 1; }

terminal_console_tb.vvp: terminal_console_tb.v $(RTL)/console_uart_tx.v $(RTL)/console_uart_rx.v $(RTL)/key_vt100.v $(RTL)/terminal_top.v $(RTL)/terminal_ctrl.v $(RTL)/byte_fifo.v $(RTL)/char_ram.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/cdc_byte.v $(RTL)/ps2_keyboard.v $(RTL)/ps2_decoder.v $(RTL)/ps2_ascii_table.v $(RTL)/term_console_feed.v $(RTL)/term_banner.v $(RTL)/term_banner_rom.v $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/rate_meter.v $(RTL)/ratio_meter.v
	$(IVERILOG) $(IVFLAGS) -DND120_TERMINAL_VT100 -o $@ $^

test-text-screen: text_screen_tb.vvp
	@$(VVP) $< | tee text_screen_tb.log
	@grep -q "TB_RESULT: PASS" text_screen_tb.log || { echo "text_screen_tb FAILED"; exit 1; }

text_screen_tb.vvp: text_screen_tb.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/char_ram.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-text-screen-tdv: text_screen_tdv_tb.vvp
	@$(VVP) $< | tee text_screen_tdv_tb.log
	@grep -q "TB_RESULT: PASS" text_screen_tdv_tb.log || { echo "text_screen_tdv_tb FAILED"; exit 1; }

text_screen_tdv_tb.vvp: text_screen_tdv_tb.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/char_ram.v ../font/font_tdv_u63.hex
	$(IVERILOG) $(IVFLAGS) -o $@ $(filter %.v,$^)

test-key-vt100: key_vt100_tb.vvp
	@$(VVP) $< | tee key_vt100_tb.log
	@grep -q "TB_RESULT: PASS" key_vt100_tb.log || { echo "key_vt100_tb FAILED"; exit 1; }

key_vt100_tb.vvp: key_vt100_tb.v $(RTL)/key_vt100.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-key-tdv2200: key_tdv2200_tb.vvp
	@$(VVP) $< | tee key_tdv2200_tb.log
	@grep -q "TB_RESULT: PASS" key_tdv2200_tb.log || { echo "key_tdv2200_tb FAILED"; exit 1; }

key_tdv2200_tb.vvp: key_tdv2200_tb.v $(RTL)/key_tdv2200.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-tx-merge: term_tx_merge_tb.vvp
	@$(VVP) $< | tee term_tx_merge_tb.log
	@grep -q "TB_RESULT: PASS" term_tx_merge_tb.log || { echo "term_tx_merge_tb FAILED"; exit 1; }

term_tx_merge_tb.vvp: term_tx_merge_tb.v $(RTL)/term_tx_merge.v $(RTL)/key_tdv2200.v $(RTL)/console_uart_tx.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-mips-counter: mips_counter_tb.vvp
	@$(VVP) $< | tee mips_counter_tb.log
	@grep -q "TB_RESULT: PASS" mips_counter_tb.log || { echo "mips_counter_tb FAILED"; exit 1; }

mips_counter_tb.vvp: mips_counter_tb.v $(RTL)/mips_counter.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-panel: term_panel_tb.vvp
	@$(VVP) $< | tee term_panel_tb.log
	@grep -q "TB_RESULT: PASS" term_panel_tb.log || { echo "term_panel_tb FAILED"; exit 1; }

term_panel_tb.vvp: term_panel_tb.v $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/font_rom.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-panel-1834: term_panel_1834_tb.vvp
	@$(VVP) $< | tee term_panel_1834_tb.log
	@grep -q "TB_RESULT: PASS" term_panel_1834_tb.log || { echo "term_panel_1834_tb FAILED"; exit 1; }

term_panel_1834_tb.vvp: term_panel_1834_tb.v $(RTL)/term_panel_1834.v $(RTL)/font_rom.v ../../OPERATOR-PANEL/circuit/PANEL_LCD_SHADOW.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

# The picture in the pages (../docs/panel-1834.png): the test bench's first
# picture, in the colours of the Nexys 4 DDR top level. Needs python3 with Pillow.
.PHONY: picture-panel-1834
picture-panel-1834: term_panel_1834_tb.vvp
	@$(VVP) $< +PPM=panel_1834.ppm | grep "TB_RESULT: PASS"
	@python3 panel_1834_picture.py panel_1834.ppm ../../fpga/nexys4ddr/nd120_nexys4ddr_top.v ../docs/panel-1834.png
	@rm -f panel_1834.ppm

test-banner: term_banner_tb.vvp
	@$(VVP) $< | tee term_banner_tb.log
	@grep -q "TB_RESULT: PASS" term_banner_tb.log || { echo "term_banner_tb FAILED"; exit 1; }

term_banner_tb.vvp: term_banner_tb.v $(RTL)/term_banner.v $(RTL)/term_banner_rom.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

vga_timing_tb.vvp: vga_timing_tb.v $(RTL)/vga_timing.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-tdv-keys: tdv_keys_tb.vvp
	@$(VVP) $< | tee tdv_keys_tb.log
	@grep -q "TB_RESULT: PASS" tdv_keys_tb.log || { echo "tdv_keys_tb FAILED"; exit 1; }

tdv_keys_tb.vvp: tdv_keys_tb.v $(RTL)/ps2_decoder_tdv.v $(RTL)/ps2_ascii_table_tdv.v $(RTL)/key_tdv2200.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

# The shared TDV 2200/9 S spec (RetroTermWeb spec/tdv2200/, measured on the
# real firmware). tdv_spec_vectors.py turns its JSON into tdv_spec/*.vec; the
# .vec files are committed so the suite runs without the spec repository.
TDV_SPEC ?= $(HOME)/repos/RetroTermWeb/spec/tdv2200

tdv-spec-vectors:
	python3 tdv_spec_vectors.py $(TDV_SPEC) tdv_spec

test-tdv-spec-keys: tdv_spec_keys_tb.vvp tdv_spec/tdv_spec_keys.vec
	@$(VVP) $< | tee tdv_spec_keys_tb.log
	@grep -q "TB_RESULT: PASS" tdv_spec_keys_tb.log || { echo "tdv_spec_keys_tb FAILED"; exit 1; }

tdv_spec_keys_tb.vvp: tdv_spec_keys_tb.v $(RTL)/ps2_decoder_tdv.v $(RTL)/ps2_ascii_table_tdv.v $(RTL)/key_tdv2200.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-tdv-spec-host: tdv_spec_host_tb.vvp tdv_spec/tdv_spec_host.vec
	@$(VVP) $< | tee tdv_spec_host_tb.log
	@grep -q "TB_RESULT: PASS" tdv_spec_host_tb.log || { echo "tdv_spec_host_tb FAILED"; exit 1; }

tdv_spec_host_tb.vvp: tdv_spec_host_tb.v $(RTL)/terminal_ctrl_tdv.v $(RTL)/char_ram.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

# The cases measured on the 9 S firmware for BUGS.md T1.13 (set-up switches
# changed by CSI h / l, Underline mode, CSI n U, double-width lines, the
# privacy message). tdv_measured/measured.json is the raw output of that
# measurement; tdv_measured_vectors.py turns it into the .vec file, and the
# spec's own bench runs it.
tdv-measured-vectors:
	python3 tdv_measured_vectors.py tdv_measured

test-tdv-measured-host: tdv_spec_host_tb.vvp tdv_measured/tdv_measured_host.vec
	@$(VVP) $< +VEC=tdv_measured/tdv_measured_host.vec | tee tdv_measured_host_tb.log
	@grep -q "TB_RESULT: PASS" tdv_measured_host_tb.log || { echo "tdv_measured_host FAILED"; exit 1; }

# terminal_top's char_half_rate: two whole terminals, one stepping its character
# side on every clock and one on every second clock, get the bytes of every
# case of both vector files above and must end up the same (screen, cursor,
# bytes sent back, printer bytes, bell).
.PHONY: test-terminal-half-rate
test-terminal-half-rate: terminal_half_rate_tb.vvp tdv_spec/tdv_spec_host.vec tdv_measured/tdv_measured_host.vec
	@$(VVP) $< | tee terminal_half_rate_tb.log
	@grep -q "TB_RESULT: PASS" terminal_half_rate_tb.log || { echo "terminal_half_rate_tb (spec cases) FAILED"; exit 1; }
	@$(VVP) $< +VEC=tdv_measured/tdv_measured_host.vec | tee terminal_half_rate_measured_tb.log
	@grep -q "TB_RESULT: PASS" terminal_half_rate_measured_tb.log || { echo "terminal_half_rate_tb (measured cases) FAILED"; exit 1; }

terminal_half_rate_tb.vvp: terminal_half_rate_tb.v $(RTL)/terminal_top.v $(RTL)/terminal_ctrl_tdv.v $(RTL)/byte_fifo.v $(RTL)/char_ram.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/cdc_byte.v $(RTL)/term_banner.v $(RTL)/term_banner_rom.v $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/rate_meter.v $(RTL)/ratio_meter.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

test-terminal-ctrl-tdv: terminal_ctrl_tdv_tb.vvp
	@$(VVP) $< | tee terminal_ctrl_tdv_tb.log
	@grep -q "TB_RESULT: PASS" terminal_ctrl_tdv_tb.log || { echo "terminal_ctrl_tdv_tb FAILED"; exit 1; }

terminal_ctrl_tdv_tb.vvp: terminal_ctrl_tdv_tb.v $(RTL)/terminal_ctrl_tdv.v $(RTL)/char_ram.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

terminal_ctrl_tb.vvp: terminal_ctrl_tb.v $(RTL)/terminal_ctrl.v $(RTL)/char_ram.v
	$(IVERILOG) $(IVFLAGS) -o $@ $^

# Verilator lint. The suppression list is the SAME one the project uses in
# Verilog/sim and Verilog/runSim - deviating here would make "clean" mean
# something different in this folder than everywhere else. Verilator catches
# the classes iverilog does not and that matter on an FPGA: inferred latches,
# combinational loops, undriven nets.
VERILATOR ?= verilator
VVFLAGS = --lint-only -Wall   -Wno-BLKSEQ -Wno-DECLFILENAME -Wno-EOFNEWLINE -Wno-LATCH -Wno-PINCONNECTEMPTY   -Wno-PINMISSING -Wno-SYNCASYNCNET -Wno-TIMESCALEMOD -Wno-UNDRIVEN   -Wno-UNOPTFLAT -Wno-UNUSED -Wno-WIDTH

lint:
	$(VERILATOR) $(VVFLAGS) -DND120_TERMINAL_VT100 --top-module terminal_top $(RTL)/terminal_top.v $(RTL)/terminal_ctrl.v $(RTL)/byte_fifo.v $(RTL)/char_ram.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/cdc_byte.v $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/rate_meter.v $(RTL)/ratio_meter.v
	$(VERILATOR) $(VVFLAGS) --top-module terminal_top $(RTL)/terminal_top.v $(RTL)/terminal_ctrl_tdv.v $(RTL)/byte_fifo.v $(RTL)/char_ram.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/cdc_byte.v $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/rate_meter.v $(RTL)/ratio_meter.v
	$(VERILATOR) $(VVFLAGS) -DND120_PANEL_1834 --top-module terminal_top $(RTL)/terminal_top.v $(RTL)/terminal_ctrl_tdv.v $(RTL)/byte_fifo.v $(RTL)/char_ram.v $(RTL)/text_screen.v $(RTL)/tdv_attr_prom.v $(RTL)/vga_timing.v $(RTL)/font_rom.v $(RTL)/cdc_byte.v $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/rate_meter.v $(RTL)/ratio_meter.v $(RTL)/term_panel_1834.v
	$(VERILATOR) $(VVFLAGS) --top-module ps2_keyboard 	  $(RTL)/ps2_keyboard.v $(RTL)/ps2_decoder.v $(RTL)/ps2_ascii_table.v
	$(VERILATOR) $(VVFLAGS) --top-module ps2_decoder 	  $(RTL)/ps2_decoder.v $(RTL)/ps2_ascii_table.v
	$(VERILATOR) $(VVFLAGS) --top-module ps2_keyboard_tdv $(RTL)/ps2_keyboard_tdv.v $(RTL)/ps2_decoder_tdv.v $(RTL)/ps2_ascii_table_tdv.v
	$(VERILATOR) $(VVFLAGS) --top-module ps2_decoder_tdv  $(RTL)/ps2_decoder_tdv.v $(RTL)/ps2_ascii_table_tdv.v
	$(VERILATOR) $(VVFLAGS) --top-module term_panel 	  $(RTL)/term_panel.v $(RTL)/term_panel_rom.v $(RTL)/rate_meter.v $(RTL)/ratio_meter.v $(RTL)/font_rom.v
	$(VERILATOR) $(VVFLAGS) --top-module term_panel_1834 $(RTL)/term_panel_1834.v $(RTL)/font_rom.v
	$(VERILATOR) $(VVFLAGS) ../../OPERATOR-PANEL/circuit/PANEL_LCD_SHADOW.v
	$(VERILATOR) $(VVFLAGS) --top-module term_banner 	  $(RTL)/term_banner.v $(RTL)/term_banner_rom.v
	$(VERILATOR) $(VVFLAGS) --top-module key_vt100 	  $(RTL)/key_vt100.v
	$(VERILATOR) $(VVFLAGS) --top-module key_tdv2200 	  $(RTL)/key_tdv2200.v
	$(VERILATOR) $(VVFLAGS) --top-module terminal_ctrl_tdv $(RTL)/terminal_ctrl_tdv.v $(RTL)/char_ram.v
	$(VERILATOR) $(VVFLAGS) --top-module console_uart_rx $(RTL)/console_uart_rx.v
	$(VERILATOR) $(VVFLAGS) --top-module console_uart_tx $(RTL)/console_uart_tx.v
	@echo "terminal core: verilator lint clean"

clean:
	rm -f *.vvp *.vcd *.log
