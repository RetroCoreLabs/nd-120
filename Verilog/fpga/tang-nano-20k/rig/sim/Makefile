# Tests for the bring-up rig gateware (Tang Nano 20K + LOKI on the Pico).
# Plan: Verilog/docs/bus-waveform-docs-plan.md, Phase 3.

IVERILOG ?= iverilog
VVP      ?= vvp

.PHONY: test-rig-card clean

# The card-glue model (74LVC574 latches, U16, sniff inverters) against the
# Pico pulses LOKI's nd_bus_gpio.c makes.
test-rig-card:
	$(IVERILOG) -g2012 -Wall -o rig_card.vvp nd120_rig_card_tb.v ../nd120_rig_card.v
	$(VVP) -n rig_card.vvp

clean:
	rm -f *.vvp
