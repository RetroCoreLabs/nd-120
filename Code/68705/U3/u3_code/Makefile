# The panel processor firmware of the ND-120 (MC68705U3) as C.
#
#   make          build u3_panel (the firmware u3.c with a command interface) and u3_frame
#   make test     compare both with the ROM

CC ?= gcc
CFLAGS ?= -std=c99 -Wall -Wextra -pedantic -O2
PYTHON ?= python

ifeq ($(OS),Windows_NT)
EXE = .exe
else
EXE =
endif

PANEL = u3_panel$(EXE)
FRAME = u3_frame$(EXE)

all: $(PANEL) $(FRAME)

$(PANEL): u3.c u3_host.c u3.h u3_tables.h
	$(CC) $(CFLAGS) -o $@ u3.c u3_host.c

$(FRAME): u3_display.c u3_frame.c u3_display.h
	$(CC) $(CFLAGS) -o $@ u3_display.c u3_frame.c

test: all
	$(PYTHON) test_u3_c.py
	$(PYTHON) test_u3_display.py

clean:
	rm -f $(PANEL) $(FRAME) *.o

.PHONY: all test clean
