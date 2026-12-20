/*
 * u3_frame - print the statistics frame for the values on the command line, as the
 * 48 hex digits that p3_panel takes with "frame".
 *
 *   u3_frame UTIL HIT RING IONI PONI DAY HOUR MINUTE SECOND UTC LEVELS
 *   RING: 0..3, or -1 for none.  LEVELS: active levels as a hex word.
 */
#include "u3_display.h"

#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    u3_statistics_t state;
    uint8_t frame[U3_FRAME_BYTES];
    int index;

    if (argc != 12) {
        fprintf(stderr, "usage: u3_frame UTIL HIT RING IONI PONI DAY HOUR MINUTE SECOND UTC LEVELS\n");
        return 2;
    }
    state.utilization = (uint8_t)atoi(argv[1]);
    state.cache_hit = (uint8_t)atoi(argv[2]);
    state.ring = atoi(argv[3]);
    state.interrupt_on = atoi(argv[4]);
    state.paging_on = atoi(argv[5]);
    state.day = (uint8_t)atoi(argv[6]);
    state.hour = (uint8_t)atoi(argv[7]);
    state.minute = (uint8_t)atoi(argv[8]);
    state.second = (uint8_t)atoi(argv[9]);
    state.utc = atoi(argv[10]);
    state.active_levels = (uint16_t)strtoul(argv[11], NULL, 16);
    u3_frame_statistics(&state, frame);
    for (index = 0; index < U3_FRAME_BYTES; index++) {
        printf("%02x", frame[index]);
    }
    printf("\n");
    return 0;
}
