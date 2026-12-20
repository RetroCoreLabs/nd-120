/*
 * The display source of the ND-120 panel: what the panel processor on the CPU
 * board (MC68705U3) sends to the operator panel, written as C from the ROM.
 *
 * A frame is 24 bytes: channel 1, 2 and 3, eight bytes each, exactly as the
 * panel chip (MC68705P3, ../../P3/p3_code/p3.c) stores them and as p3_panel
 * takes them with its "frame" command.
 *
 * This file builds one picture directly from values, without commands and timer
 * ticks: the statistics picture, the one the panel shows while the machine runs.
 * The whole firmware, with the examine and message pictures, the clock and the
 * statistics counted from the status lines, is u3.c.
 * test_u3_display.py compares the result with frames recorded from the ROM.
 */
#ifndef U3_DISPLAY_H
#define U3_DISPLAY_H

#include <stdint.h>

#define U3_FRAME_BYTES 24

typedef struct {
    uint8_t utilization;      /* bar, 0..8 elements lit */
    uint8_t cache_hit;        /* bar, 0..8 elements lit */
    int     ring;             /* protect ring 0..3; -1 = none shown (paging off) */
    int     interrupt_on;     /* IONI */
    int     paging_on;        /* PONI */
    uint8_t day;              /* day of the month */
    uint8_t hour, minute, second;
    int     utc;              /* 0: the label is TIME, 1: UTC (the operator panel knows it; this ROM never sends it) */
    uint16_t active_levels;   /* bit n = program level n */
} u3_statistics_t;

/* Build the frame of the statistics picture. */
void u3_frame_statistics(const u3_statistics_t *state, uint8_t frame[U3_FRAME_BYTES]);

/* The bar value the ROM derives from a count of timer ticks (0x0985): every
 * 128 ticks the count is halved and the bar is count / 16 + 1, or 0 for a count
 * of 0. *count is the running counter ($72 for cache hits, $73 for busy ticks);
 * call this once per 128-tick window, after the window's ticks were added. */
uint8_t u3_bar_from_count(uint8_t *count);

#endif
