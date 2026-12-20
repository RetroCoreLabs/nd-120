# Operator panel firmware (MC68705P3, PCB 1834) as C, with a scriptable host program.
#
#   make          build p3_panel
#   make test     build, then compare the C code with the ROM in the emulator
#   make clean
#
# p3_panel reads commands on standard input; see the top of p3_host.c.

CC ?= gcc
CFLAGS ?= -std=c99 -Wall -Wextra -pedantic -O2
PYTHON ?= python

ifeq ($(OS),Windows_NT)
EXE = .exe
else
EXE =
endif

TARGET = p3_panel$(EXE)

all: $(TARGET)

$(TARGET): p3.c p3_host.c p3.h
	$(CC) $(CFLAGS) -o $@ p3.c p3_host.c

test: $(TARGET)
	$(PYTHON) test_p3_sim.py
	$(PYTHON) test_p3_c.py

clean:
	rm -f $(TARGET) *.o

.PHONY: all test clean
