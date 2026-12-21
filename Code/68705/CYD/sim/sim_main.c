/*
 * cyd_sim - the replica panel on a PC: the same panel_core.c and panel_ui.c as on the CYD, with a
 * 320 x 240 picture in memory instead of the screen and a script instead of the link and the finger.
 *
 * Commands on standard input, one per line, each answered by zero or more lines and "ok":
 *
 *   link HH HH ...        bytes from the CPU side (hex)
 *   touch X Y MS          finger down at pixel X, Y for MS milliseconds, then up
 *   wait MS               let MS milliseconds pass
 *   lcd                   the two LCD lines:            lcd1 |....|   lcd2 |....|
 *   out                   the bytes sent to the CPU side since the last "out" (hex)
 *   state                 output byte, RUN, link, statistics picture
 *   screenshot FILE       the screen as a 24-bit BMP file
 *   quit
 *
 * Time only passes with "wait" and "touch".
 */
#include "../src/panel_core.h"
#include "../src/panel_ui.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint16_t screen[PANEL_SCREEN_HEIGHT][PANEL_SCREEN_WIDTH];
static uint32_t now_ms;
static uint8_t sent[65536];
static unsigned sent_count;

static int finger_down, finger_x, finger_y;
static uint32_t finger_up_at;

/* ---- what the panel code calls ------------------------------------------------ */
void panel_platform_fill(int x, int y, int width, int height, uint16_t colour)
{
    int row, column;

    for (row = y; row < y + height; row++) {
        for (column = x; column < x + width; column++) {
            if (row >= 0 && row < PANEL_SCREEN_HEIGHT && column >= 0 && column < PANEL_SCREEN_WIDTH) {
                screen[row][column] = colour;
            }
        }
    }
}

void panel_platform_glyph(int x, int y, const uint8_t rows[16], uint16_t ink, uint16_t paper)
{
    int row, column;

    for (row = 0; row < 16; row++) {
        for (column = 0; column < 8; column++) {
            int px = x + column, py = y + row;

            if (py >= 0 && py < PANEL_SCREEN_HEIGHT && px >= 0 && px < PANEL_SCREEN_WIDTH) {
                screen[py][px] = (rows[row] & (0x80 >> column)) ? ink : paper;
            }
        }
    }
}

void panel_platform_send(uint8_t value)
{
    if (sent_count < sizeof sent) {
        sent[sent_count++] = value;
    }
}

uint32_t panel_platform_millis(void)
{
    return now_ms;
}

/* The panel program waits for the finger to lift: here a millisecond passes per call. */
void panel_platform_idle(void)
{
    if (finger_down) {
        now_ms++;
        if ((int32_t)(now_ms - finger_up_at) >= 0) {
            finger_down = 0;
        }
        panel_ui_touch(finger_down, finger_x, finger_y, now_ms);
    }
}

/* ---- commands ------------------------------------------------------------------- */
static void pass_time(uint32_t milliseconds)
{
    uint32_t end = now_ms + milliseconds;

    while ((int32_t)(end - now_ms) > 0) {
        now_ms++;
        if (finger_down && (int32_t)(now_ms - finger_up_at) >= 0) {
            finger_down = 0;
        }
        panel_ui_touch(finger_down, finger_x, finger_y, now_ms);
        panel_core_run();
    }
    panel_ui_refresh();
}

static int command_link(const char *text)
{
    int high = -1;

    for (; *text; text++) {
        int digit;

        if (isspace((unsigned char)*text)) {
            continue;
        }
        if (!isxdigit((unsigned char)*text)) {
            return 0;
        }
        digit = isdigit((unsigned char)*text) ? *text - '0' : tolower(*text) - 'a' + 10;
        if (high < 0) {
            high = digit;
            continue;
        }
        panel_core_link_byte((uint8_t)((high << 4) | digit));
        panel_core_run();
        high = -1;
    }
    panel_ui_refresh();
    return high < 0;
}

static int command_screenshot(const char *name)
{
    unsigned char header[54] = { 'B', 'M' };
    unsigned size = 54 + PANEL_SCREEN_WIDTH * PANEL_SCREEN_HEIGHT * 3;
    FILE *file;
    int row, column;

    while (isspace((unsigned char)*name)) {
        name++;
    }
    file = fopen(name, "wb");
    if (file == NULL) {
        return 0;
    }
    header[2] = (unsigned char)size;
    header[3] = (unsigned char)(size >> 8);
    header[4] = (unsigned char)(size >> 16);
    header[10] = 54;
    header[14] = 40;
    header[18] = (unsigned char)PANEL_SCREEN_WIDTH;
    header[19] = (unsigned char)(PANEL_SCREEN_WIDTH >> 8);
    header[22] = (unsigned char)PANEL_SCREEN_HEIGHT;
    header[26] = 1;
    header[28] = 24;
    fwrite(header, 1, sizeof header, file);
    for (row = PANEL_SCREEN_HEIGHT - 1; row >= 0; row--) {          /* BMP rows run bottom to top */
        for (column = 0; column < PANEL_SCREEN_WIDTH; column++) {
            uint16_t colour = screen[row][column];
            unsigned char pixel[3];

            pixel[0] = (unsigned char)((colour & 0x1F) << 3);        /* blue */
            pixel[1] = (unsigned char)(((colour >> 5) & 0x3F) << 2); /* green */
            pixel[2] = (unsigned char)(((colour >> 11) & 0x1F) << 3);/* red */
            fwrite(pixel, 1, 3, file);
        }
    }
    fclose(file);
    return 1;
}

int main(void)
{
    char line[65536];

    panel_core_init();
    panel_ui_init();
    while (fgets(line, sizeof line, stdin)) {
        char *end = line + strlen(line);
        int good = 1;

        while (end > line && isspace((unsigned char)end[-1])) {
            *--end = '\0';
        }
        if (strcmp(line, "quit") == 0) {
            break;
        } else if (strncmp(line, "link ", 5) == 0) {
            good = command_link(line + 5);
        } else if (strncmp(line, "touch ", 6) == 0) {
            int x, y;
            unsigned long milliseconds;

            good = sscanf(line + 6, "%d %d %lu", &x, &y, &milliseconds) == 3 && milliseconds > 0;
            if (good) {
                finger_down = 1;
                finger_x = x;
                finger_y = y;
                finger_up_at = now_ms + (uint32_t)milliseconds;
                pass_time((uint32_t)milliseconds + 20);
            }
        } else if (strncmp(line, "wait ", 5) == 0) {
            pass_time((uint32_t)strtoul(line + 5, NULL, 10));
        } else if (strcmp(line, "lcd") == 0) {
            int row, column;

            for (row = 0; row < 2; row++) {
                printf("lcd%d |", row + 1);
                for (column = 0; column < 40; column++) {
                    uint8_t code = panel_core_lcd(row, column);

                    putchar(code == 0xDB ? '#' : (code >= 0x20 && code < 0x7F ? code : '?'));
                }
                printf("|\n");
            }
        } else if (strcmp(line, "out") == 0) {
            unsigned index;

            printf("out");
            for (index = 0; index < sent_count; index++) {
                printf(" %02x", sent[index]);
            }
            printf("\n");
            sent_count = 0;
        } else if (strcmp(line, "state") == 0) {
            printf("state output=%02x run=%d link=%d statistics=%d\n", panel_core_output(), panel_core_running(),
                   panel_core_link_alive(), panel_core_statistics_picture());
        } else if (strncmp(line, "screenshot ", 11) == 0) {
            panel_ui_refresh();
            good = command_screenshot(line + 11);
        } else if (line[0] != '\0') {
            good = 0;
        }
        printf(good ? "ok\n" : "error: %s\n", line);
        fflush(stdout);
    }
    return 0;
}
