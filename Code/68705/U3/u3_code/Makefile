# The display source of the ND-120 panel as C (u3_display.c), with a small program around it.
#
#   make          build u3_frame
#   make test     compare its frames with the ones recorded from the ROM

CC ?= gcc
CFLAGS ?= -std=c99 -Wall -Wextra -pedantic -O2
PYTHON ?= python

ifeq ($(OS),Windows_NT)
EXE = .exe
else
EXE =
endif

TARGET = u3_frame$(EXE)

all: $(TARGET)

$(TARGET): u3_display.c u3_frame.c u3_display.h
	$(CC) $(CFLAGS) -o $@ u3_display.c u3_frame.c

test: $(TARGET)
	$(PYTHON) test_u3_display.py

clean:
	rm -f $(TARGET) *.o

.PHONY: all test clean
