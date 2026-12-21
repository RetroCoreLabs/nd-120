/*
 * See panel_ui.h. Everything on the screen is drawn from the state of panel_core and redrawn
 * only where that state changed.
 */
#include "panel_ui.h"
#include "panel_core.h"
#include "font8x16.h"

#include <string.h>

#define RGB(r, g, b) ((uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | ((b) >> 3)))

#define COLOUR_BACK        RGB(0x20, 0x24, 0x2C)
#define COLOUR_LEGEND      RGB(0xB0, 0xB8, 0xC0)
#define COLOUR_LCD_PAPER   RGB(0xA8, 0xC4, 0x4C)
#define COLOUR_LCD_INK     RGB(0x18, 0x24, 0x10)
#define COLOUR_KEY         RGB(0x48, 0x50, 0x5C)
#define COLOUR_KEY_DOWN    RGB(0xE8, 0xE8, 0xE0)
#define COLOUR_KEY_TEXT    RGB(0xF0, 0xF0, 0xF0)
#define COLOUR_KEY_DIM     RGB(0x88, 0x90, 0x98)
#define COLOUR_KEY_INK     RGB(0x10, 0x10, 0x10)
#define COLOUR_LAMP_OFF    RGB(0x30, 0x30, 0x30)
#define COLOUR_RED         RGB(0xF0, 0x30, 0x28)
#define COLOUR_GREEN       RGB(0x30, 0xE0, 0x50)
#define COLOUR_YELLOW      RGB(0xF8, 0xD0, 0x20)

#define CELL_WIDTH   8
#define CELL_HEIGHT  16

#define LEGEND_TOP_Y     6
#define LCD_FRAME_Y      24
#define LCD_FRAME_HEIGHT 42
#define LCD_LINE1_Y      28
#define LCD_LINE2_Y      46
#define LEGEND_BOTTOM_Y  68
#define LAMPS_Y          96
#define KEYS_Y           124
#define KEYS_HEIGHT      112
#define KEY_PITCH        53
#define KEY_WIDTH        51
#define KEY_COUNT        6

/* the legends printed on the front of the original panel, at the LCD columns they belong to */
static const char LEGEND_TOP[] =    "UTILIZATION CACHE HIT   RING   INT  PAGE";
static const char LEGEND_BOTTOM[] = "                        15 ACTIVE LVL  0";

static uint8_t drawn_lcd[2][40];
static int drawn_legends = -1;
static int drawn_lamps = -1;
static int drawn_key[KEY_COUNT];

static int touch_down;
static int touch_key = -1;
static uint32_t touch_since;

static void text(int x, int y, const char *string, uint16_t ink, uint16_t paper)
{
    for (; *string; string++, x += CELL_WIDTH) {
        uint8_t code = (uint8_t)*string;

        if (code < FONT_FIRST || code > FONT_LAST) {
            code = '?';
        }
        panel_platform_glyph(x, y, &FONT8X16[(code - FONT_FIRST) * 16], ink, paper);
    }
}

static void centred(int x, int width, int y, const char *string, uint16_t ink, uint16_t paper)
{
    text(x + (width - (int)strlen(string) * CELL_WIDTH) / 2, y, string, ink, paper);
}

static void lcd_cell(int line, int column, uint8_t code)
{
    const uint8_t *rows;

    if (code == 0xDB) {
        rows = &FONT8X16[FONT_BOX * 16];              /* the LCD's hollow box: a lit bar element */
    } else if (code >= FONT_FIRST && code <= FONT_LAST) {
        rows = &FONT8X16[(code - FONT_FIRST) * 16];
    } else {
        rows = &FONT8X16[('?' - FONT_FIRST) * 16];
    }
    panel_platform_glyph(column * CELL_WIDTH, line ? LCD_LINE2_Y : LCD_LINE1_Y, rows, COLOUR_LCD_INK, COLOUR_LCD_PAPER);
}

static void lamp(int x, int y, const char *name, int lit, uint16_t colour)
{
    panel_platform_fill(x, y + 2, 12, 12, lit ? colour : COLOUR_LAMP_OFF);
    text(x + 16, y, name, lit ? COLOUR_KEY_TEXT : COLOUR_KEY_DIM, COLOUR_BACK);
}

/* What one key shows. The state is packed into one number, so a change is easy to see. */
static int key_state(int key, uint8_t output, int down)
{
    int service = (output & PANEL_OUT_SERVICE) != 0;
    int lit = 0;

    switch (key) {
    case 0: lit = panel_core_link_alive() && !panel_core_running(); break;     /* STOP: the machine stands */
    case 1: lit = service ? (output & PANEL_OUT_MCL) != 0 : panel_core_running(); break;
    case 2: lit = (output & PANEL_OUT_LOAD) != 0; break;
    case 3: lit = (output & PANEL_OUT_OPCOM) != 0; break;
    case 4: lit = (output & PANEL_OUT_LOCAL) != 0; break;
    default: lit = !(output & PANEL_OUT_LISTEN_OFF); break;
    }
    return (down ? 1 : 0) | (lit ? 2 : 0) | (service ? 4 : 0);
}

static void draw_key(int key, int state)
{
    static const uint16_t LAMP_COLOUR[KEY_COUNT] = { COLOUR_RED, COLOUR_GREEN, COLOUR_YELLOW, COLOUR_YELLOW, COLOUR_YELLOW, COLOUR_GREEN };
    int down = state & 1, lit = (state & 2) != 0, service = (state & 4) != 0;
    int x = 1 + key * KEY_PITCH;
    uint16_t paper = down ? COLOUR_KEY_DOWN : COLOUR_KEY;
    uint16_t bright = down ? COLOUR_KEY_INK : COLOUR_KEY_TEXT;
    uint16_t dim = down ? COLOUR_KEY_INK : COLOUR_KEY_DIM;
    const char *upper = "";
    const char *lower = "";
    int upper_active = !service;

    panel_platform_fill(x, KEYS_Y, KEY_WIDTH, KEYS_HEIGHT, paper);
    panel_platform_fill(x + 8, KEYS_Y + 8, KEY_WIDTH - 16, 10, lit ? LAMP_COLOUR[key] : COLOUR_LAMP_OFF);
    switch (key) {
    case 0: upper = "STOP"; lower = "STOP"; break;
    case 1: upper = "START"; lower = "MCL"; break;
    case 2: upper = ""; lower = "LOAD"; break;
    case 3: upper = ""; lower = "OPCOM"; break;
    case 4: upper = "LOCAL"; lower = "REM."; upper_active = lit; break;       /* the state, not the mode */
    default: upper = "LISTEN"; lower = lit ? "ON" : "OFF"; upper_active = 1; break;
    }
    centred(x, KEY_WIDTH, KEYS_Y + 36, upper, upper_active ? bright : dim, paper);
    centred(x, KEY_WIDTH, KEYS_Y + 64, lower, (key == 5 || !upper_active) ? bright : dim, paper);
}

void panel_ui_init(void)
{
    panel_platform_fill(0, 0, PANEL_SCREEN_WIDTH, PANEL_SCREEN_HEIGHT, COLOUR_BACK);
    panel_platform_fill(0, LCD_FRAME_Y, PANEL_SCREEN_WIDTH, LCD_FRAME_HEIGHT, COLOUR_LCD_PAPER);
    memset(drawn_lcd, 0, sizeof drawn_lcd);
    drawn_legends = -1;
    drawn_lamps = -1;
    memset(drawn_key, 0xFF, sizeof drawn_key);
    touch_down = 0;
    touch_key = -1;
    panel_ui_refresh();
}

void panel_ui_touch(int pressed, int x, int y, uint32_t now_ms)
{
    uint8_t mask = 0;

    if (!pressed) {
        touch_down = 0;
        touch_key = -1;
    } else if (!touch_down) {                         /* the key is chosen where the finger lands */
        touch_down = 1;
        touch_since = now_ms;
        touch_key = -1;
        if (y >= KEYS_Y && y < KEYS_Y + KEYS_HEIGHT && x >= 0 && x < PANEL_SCREEN_WIDTH) {
            touch_key = x / KEY_PITCH;
            if (touch_key >= KEY_COUNT) {
                touch_key = KEY_COUNT - 1;
            }
        }
    }
    if (touch_key >= 0) {
        mask = (uint8_t)(1u << touch_key);
        if (touch_key == 5 && (uint32_t)(now_ms - touch_since) >= PANEL_SERVICE_HOLD_MS) {
            mask |= PANEL_KEY_STOP;                   /* LISTEN held, then STOP: service mode */
        }
    }
    panel_core_set_keys(mask);
}

void panel_ui_refresh(void)
{
    uint8_t output = panel_core_output();
    int line, column, key, legends, lamps;

    legends = panel_core_statistics_picture();
    if (legends != drawn_legends) {
        drawn_legends = legends;
        panel_platform_fill(0, LEGEND_TOP_Y, PANEL_SCREEN_WIDTH, CELL_HEIGHT, COLOUR_BACK);
        panel_platform_fill(0, LEGEND_BOTTOM_Y, PANEL_SCREEN_WIDTH, CELL_HEIGHT, COLOUR_BACK);
        if (legends) {
            text(0, LEGEND_TOP_Y, LEGEND_TOP, COLOUR_LEGEND, COLOUR_BACK);
            text(0, LEGEND_BOTTOM_Y, LEGEND_BOTTOM, COLOUR_LEGEND, COLOUR_BACK);
        }
    }

    for (line = 0; line < 2; line++) {
        for (column = 0; column < 40; column++) {
            uint8_t code = panel_core_lcd(line, column);

            if (code != drawn_lcd[line][column]) {
                drawn_lcd[line][column] = code;
                lcd_cell(line, column, code);
            }
        }
    }

    lamps = (panel_core_running() ? 1 : 0) | ((output & PANEL_OUT_LOCKED) ? 2 : 0)
          | ((output & PANEL_OUT_SERVICE) ? 4 : 0) | (panel_core_link_alive() ? 8 : 0);
    if (lamps != drawn_lamps) {
        drawn_lamps = lamps;
        lamp(8, LAMPS_Y, "RUN", lamps & 1, COLOUR_GREEN);
        lamp(72, LAMPS_Y, "LOCK", lamps & 2, COLOUR_RED);
        lamp(144, LAMPS_Y, "SERVICE", lamps & 4, COLOUR_YELLOW);
        lamp(248, LAMPS_Y, "LINK", lamps & 8, COLOUR_GREEN);
    }

    for (key = 0; key < KEY_COUNT; key++) {
        int state = key_state(key, output, touch_key == key);

        if (state != drawn_key[key]) {
            drawn_key[key] = state;
            draw_key(key, state);
        }
    }
}
