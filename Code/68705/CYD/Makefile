# The replica panel for a CYD (ESP32-2432S028R), built for the PC to check it without the board.
#
#   make          build cyd_sim: panel_core.c and panel_ui.c with a picture in memory for a screen
#   make test     run the checks (test_cyd_sim.py) and write the screen pictures
#
# The firmware for the board itself is built with PlatformIO (platformio.ini): pio run

CC ?= gcc
CFLAGS ?= -std=c99 -Wall -Wextra -pedantic -O2
FIXES = -DU3_FIX_YEAR_2000 -DU3_FIX_DECEMBER
PYTHON ?= python

ifeq ($(OS),Windows_NT)
EXE = .exe
else
EXE =
endif

SIM = cyd_sim$(EXE)
SOURCES = src/panel_core.c src/panel_ui.c src/firmware_u3.c src/firmware_p3.c sim/sim_main.c
HEADERS = src/panel_core.h src/panel_ui.h src/panel_link.h src/font8x16.h \
          ../U3/u3_code/u3.c ../U3/u3_code/u3.h ../U3/u3_code/u3_tables.h ../P3/p3_code/p3.c ../P3/p3_code/p3.h

all: $(SIM)

$(SIM): $(SOURCES) $(HEADERS)
	$(CC) $(CFLAGS) $(FIXES) -o $@ $(SOURCES)

src/font8x16.h: tools/make_font.py ../../../Verilog/Terminals/font/font8x16.hex
	$(PYTHON) tools/make_font.py

test: $(SIM)
	$(PYTHON) test_cyd_sim.py

clean:
	rm -f $(SIM) *.o

.PHONY: all test clean
