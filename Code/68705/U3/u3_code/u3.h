/*
 * Panel processor firmware (MC68705U3, chip 35C on sheet 40 of the ND-120 CPU
 * board 3202D) as C.
 *
 * u3.c is a structured translation of the ROM MC68705U3_35C.BIN: the same
 * routines, variables and tables. It takes the panel commands that the CPU
 * writes with TRR PANC, keeps the panel's clock and the load statistics, and
 * builds the 24-byte frame that goes to the operator panel (MC68705P3,
 * ../../P3/p3_code/p3.c) after every command.
 *
 * It is checked against the ROM itself: test_u3_c.py gives this code and the
 * ROM (in the emulator u3_sim.py) the same commands, status lines, clock chip
 * contents and timer ticks, and compares every frame, every answer byte, every
 * write to the clock chip and the variables.
 *
 * The firmware talks to the outside through the u3_hal_* functions, which the
 * program that uses it must supply (u3_host.c does, for the scriptable model).
 */
#ifndef U3_H
#define U3_H

#include <stdint.h>

#define U3_FRAME_BYTES 24

/* The command byte (first byte of TRR PANC, PANC bits 15..8) */
#define U3_COMMAND_DISPLAY  0x08   /* bit 3: 1 = display command 0-7, 0 = clock command */
#define U3_COMMAND_CLOCK    0x04   /* clock command: 1 = one of the four clock bytes, 0 = nothing */
#define U3_COMMAND_READ     0x20   /* clock command: 1 = read, 0 = write */

/* mode bits (0x1B) */
#define U3_MODE_STATISTICS  0x02   /* command 2: bars, ring, clock, active levels */
#define U3_MODE_DATE        0x04   /* with statistics: year and month instead of day and time */
#define U3_MODE_WIDE        0x08   /* command 3: one 24-bit number on the lower digits */
#define U3_MODE_LABELLED    0x10   /* command 1: two 16-bit numbers, upper one marked */

/* format bits (0x1D), set by command 7 */
#define U3_FORMAT_DECODED   0x01   /* show a 4-bit field as one of 16 */
#define U3_FORMAT_BINARY    0x02   /* two bits per digit place instead of octal */
#define U3_FORMAT_HOLD      0x08   /* keep a bit only while it is still set or was seen lately */
#define U3_FORMAT_AFTERGLOW 0x10   /* keep a bit lit for a while after it went away */

/* status lines on port D */
#define U3_STATUS_RING      0x03   /* PD1..PD0: protect ring */
#define U3_STATUS_PONI      0x04   /* PD2: paging on */
#define U3_STATUS_IONI      0x08   /* PD3: interrupt system on */
#define U3_STATUS_LHIT      0x10   /* PD4: cache hit */
#define U3_STATUS_LEV0      0x20   /* PD5: CPU on level 0 (idle) */

/* The RAM variables of the firmware that live from one call to the next. */
typedef struct {
    uint8_t character[4];      /* 0x10-0x13: character codes, left to right */
    uint8_t data[5];           /* 0x14-0x18: the number(s) to show; [3],[4] = the lower 16 bits */
    uint8_t status;            /* 0x19: bits 5,4 = IONI, PONI; bits 3..0 = ring, one bit each */
    uint8_t config;            /* 0x1A: byte of command 5 */
    uint8_t mode;              /* 0x1B: U3_MODE_* */
    uint8_t command;           /* 0x1C: command byte; clock commands leave the clock byte index here */
    uint8_t format;            /* 0x1D: U3_FORMAT_* */
    uint8_t shift;             /* 0x1E: places to shift before decoding */
    uint8_t year;              /* 0x20: years since 1900 */
    uint8_t month;             /* 0x21: 1-12 */
    uint8_t day;               /* 0x22: 1-31 */
    uint8_t hour;              /* 0x23: 0-23 */
    uint8_t minute;            /* 0x24 */
    uint8_t second;            /* 0x25 */
    uint8_t leap;              /* 0x26: 0 = leap year, 1-3 = years after it */
    uint8_t clock_bytes[4];    /* 0x47-0x4A: half-days since 1 January 1979 (high, low), seconds in the half-day (high, low) */
    uint8_t history_ticks;     /* 0x5B: counts 16 timer ticks */
    uint8_t half_second_ticks; /* 0x5C: counts 200 timer ticks */
    uint8_t half_seconds;      /* 0x5D: counts 2 */
    uint8_t history[18];       /* 0x5E-0x6F: six groups of (levels high, levels low, status), newest first */
    uint8_t port_d_sample;     /* 0x70 */
    uint8_t bar_ticks;         /* 0x71: counts 128 timer ticks */
    uint8_t hit_count;         /* 0x72: ticks with LHIT = 1 */
    uint8_t busy_count;        /* 0x73: ticks with LEV0 = 0 */
    uint8_t port_b;            /* output latch of port B: bit 5 = STAT4 (answered), bit 6 = READ; both go to PANS */
    uint8_t port_c;            /* output latch of port C between frames: bits 2..0 = STAT2..0, the PFUNC echo in PANS */
} u3_ram_t;

extern u3_ram_t u3_ram;

/* RESET (0x0110): clears the variables, reads the clock chip. */
void u3_reset(void);

/* The timer interrupt (0x08C8), 400 times a second on the real board: samples
 * the status lines, keeps the bars, the afterglow history and the clock. */
void u3_timer_tick(void);

/* The main loop (0x014E): while the FIFO holds a byte, take one command and
 * send one frame. Returns the number of frames sent. */
int u3_poll(void);

/* ---- supplied by the user of the firmware --------------------------------- */
int     u3_hal_fifo_not_empty(void);                  /* PD7 (EMP~) */
uint8_t u3_hal_fifo_read(void);                       /* RMM~: the oldest byte, taken off the FIFO */
uint8_t u3_hal_status(void);                          /* port D, bits 6..0 (U3_STATUS_*) */
uint8_t u3_hal_rtc_read(uint8_t reg);                 /* MM58274 register 0-15, 4 bits */
void    u3_hal_rtc_write(uint8_t reg, uint8_t value); /* MM58274 register 0-15, 4 bits */
void    u3_hal_answer(uint8_t value);                 /* WMM~: the byte the CPU reads back as PANS bits 7..0 */
void    u3_hal_frame(const uint8_t frame[U3_FRAME_BYTES]); /* channel 1, 2, 3 to the operator panel */

#endif
