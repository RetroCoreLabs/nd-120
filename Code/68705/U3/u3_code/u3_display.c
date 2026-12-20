/*
 * See u3_display.h. Patterns and encodings are those of the ROM
 * MC68705U3_35C.BIN: the character table at 0x0D22 (two bytes per character
 * code: high, low) and the digit patterns at 0x0CF8 + 0x10.
 */
#include "u3_display.h"

typedef struct {
    uint8_t high;
    uint8_t low;
} pattern_t;

static const pattern_t BAR[9] = {              /* character codes 0x21..0x29: 0 to 8 elements */
    { 0x08, 0x00 }, { 0x0E, 0x00 }, { 0x0F, 0x01 }, { 0x0F, 0x07 }, { 0x0F, 0x1F },
    { 0x0F, 0x7F }, { 0x8F, 0xFF }, { 0xEF, 0xFF }, { 0xFF, 0xFF }
};
static const pattern_t RING_NONE = { 0x88, 0x11 };     /* code 0x10 */
static const pattern_t RING[4] = {             /* codes 0x11, 0x12, 0x14, 0x18 */
    { 0x8D, 0x11 }, { 0x88, 0x1B }, { 0x88, 0xB1 }, { 0xD8, 0x11 }
};
static const pattern_t MODE[4] = {             /* codes 0x3A..0x3D: index = IONI * 2 + PONI */
    { 0x00, 0x00 }, { 0x0D, 0x11 }, { 0x40, 0x80 }, { 0x4D, 0x91 }
};
static const uint8_t DIGIT[10] = { 0x77, 0x11, 0x6B, 0x3B, 0x1D, 0x3E, 0x7E, 0x13, 0x7F, 0x3F };

#define DECIMAL_POINT 0x80

static void put_character(uint8_t frame[U3_FRAME_BYTES], int position, pattern_t pattern)
{
    frame[2 * position] = pattern.low;         /* the panel chip takes the low byte first */
    frame[2 * position + 1] = pattern.high;
}

void u3_frame_statistics(const u3_statistics_t *state, uint8_t frame[U3_FRAME_BYTES])
{
    uint8_t *digits = &frame[8];
    uint8_t *levels = &frame[16];
    int pair;

    /* channel 1: utilisation bar, cache-hit bar, ring, interrupt/paging */
    put_character(frame, 0, BAR[state->utilization > 8 ? 8 : state->utilization]);
    put_character(frame, 1, BAR[state->cache_hit > 8 ? 8 : state->cache_hit]);
    put_character(frame, 2, (state->ring >= 0 && state->ring <= 3) ? RING[state->ring] : RING_NONE);
    put_character(frame, 3, MODE[(state->interrupt_on ? 2 : 0) | (state->paging_on ? 1 : 0)]);

    /* channel 2: DAY dd, then hh:mm:ss. Three decimal points are flags for the panel chip:
       digit 3 = day/time form, digit 5 = draw the date line, digit 7 = TIME (clear = UTC) */
    digits[0] = DIGIT[(state->day / 10) % 10];
    digits[1] = DIGIT[state->day % 10];
    digits[2] = DIGIT[(state->hour / 10) % 10];
    digits[3] = DIGIT[state->hour % 10] | DECIMAL_POINT;
    digits[4] = DIGIT[(state->minute / 10) % 10];
    digits[5] = DIGIT[state->minute % 10] | DECIMAL_POINT;
    digits[6] = DIGIT[(state->second / 10) % 10];
    digits[7] = DIGIT[state->second % 10] | (state->utc ? 0 : DECIMAL_POINT);

    /* channel 3: the 16 program levels, two per byte, level 15 first. The lower two vertical
       segments are always lit (0x50); the upper left one is the first level of the pair. */
    for (pair = 0; pair < 8; pair++) {
        int first = 15 - 2 * pair;
        levels[pair] = (uint8_t)(0x50
            | (((state->active_levels >> first) & 1) ? 0x04 : 0)
            | (((state->active_levels >> (first - 1)) & 1) ? 0x01 : 0));
    }
}

uint8_t u3_bar_from_count(uint8_t *count)
{
    if (*count == 0) {
        return 0;
    }
    *count >>= 1;
    return (uint8_t)((*count >> 4) + 1);
}
