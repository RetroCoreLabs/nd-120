/*
 * Replica operator panel for the ND-120 on a "Cheap Yellow Display" (ESP32-2432S028R):
 * 320 x 240 ILI9341 screen, XPT2046 resistive touch, serial link on connector P1 (UART0).
 *
 * This file is only the board: screen, touch and serial port. The panel itself is
 * panel_core.c (the two original panel programs as C) and panel_ui.c (what is drawn).
 * The same two files run on a PC as sim/sim_main.c; that is where they are tested.
 *
 * NOT BUILT OR RUN ON A BOARD YET (2026-12-21): written against the Arduino core for the ESP32,
 * TFT_eSPI and XPT2046_Touchscreen, pins as in platformio.ini. See README.md.
 */
#include <Arduino.h>
#include <SPI.h>
#include <TFT_eSPI.h>
#include <XPT2046_Touchscreen.h>

#include "panel_core.h"
#include "panel_ui.h"

/* touch controller: its own SPI bus on this board */
#define TOUCH_IRQ   36
#define TOUCH_MOSI  32
#define TOUCH_MISO  39
#define TOUCH_CLK   25
#define TOUCH_CS    33

/* raw touch readings at the screen edges, landscape; adjust for the board at hand */
#define TOUCH_X_LEFT    200
#define TOUCH_X_RIGHT   3700
#define TOUCH_Y_TOP     240
#define TOUCH_Y_BOTTOM  3800

#define BACKLIGHT_PIN   21
#define LINK_BAUD       115200
#define TOUCH_PERIOD_MS 10
#define DRAW_PERIOD_MS  40

static TFT_eSPI tft;
static SPIClass touchBus(VSPI);
static XPT2046_Touchscreen touch(TOUCH_CS, TOUCH_IRQ);

static bool ready;
static uint32_t lastTouchMs, lastDrawMs;
static bool fingerDown;
static int fingerSamples;
static int fingerX, fingerY;

/* ---- what the panel code calls ------------------------------------------------ */
void panel_platform_fill(int x, int y, int width, int height, uint16_t colour)
{
    tft.fillRect(x, y, width, height, colour);
}

void panel_platform_glyph(int x, int y, const uint8_t rows[16], uint16_t ink, uint16_t paper)
{
    tft.drawBitmap(x, y, rows, 8, 16, ink, paper);
}

void panel_platform_send(uint8_t value)
{
    Serial.write(value);
}

uint32_t panel_platform_millis(void)
{
    return millis();
}

static void readLink()
{
    while (Serial.available() > 0) {
        panel_core_link_byte((uint8_t)Serial.read());
    }
}

static void readTouch()
{
    uint32_t now = millis();

    if (now - lastTouchMs < TOUCH_PERIOD_MS) {
        return;
    }
    lastTouchMs = now;
    if (touch.tirqTouched() && touch.touched()) {
        TS_Point point = touch.getPoint();

        fingerX = constrain(map(point.x, TOUCH_X_LEFT, TOUCH_X_RIGHT, 0, PANEL_SCREEN_WIDTH - 1), 0, PANEL_SCREEN_WIDTH - 1);
        fingerY = constrain(map(point.y, TOUCH_Y_TOP, TOUCH_Y_BOTTOM, 0, PANEL_SCREEN_HEIGHT - 1), 0, PANEL_SCREEN_HEIGHT - 1);
        if (fingerSamples < 2) {
            fingerSamples++;                      /* two readings in a row: the finger is down */
        }
    } else {
        fingerSamples = 0;
    }
    fingerDown = fingerSamples >= 2;
    if (ready) {
        panel_ui_touch(fingerDown, fingerX, fingerY, now);
    }
}

/* The panel program waits here while a key is held: keep the link, the touch and the screen going. */
void panel_platform_idle(void)
{
    readLink();
    readTouch();
    if (ready && millis() - lastDrawMs >= DRAW_PERIOD_MS) {
        lastDrawMs = millis();
        panel_ui_refresh();
    }
}

void setup()
{
    Serial.setRxBufferSize(2048);
    Serial.begin(LINK_BAUD);

    pinMode(BACKLIGHT_PIN, OUTPUT);
    digitalWrite(BACKLIGHT_PIN, HIGH);
    tft.init();
    tft.setRotation(1);                           /* landscape, 320 x 240 */

    touchBus.begin(TOUCH_CLK, TOUCH_MISO, TOUCH_MOSI, TOUCH_CS);
    touch.begin(touchBus);
    touch.setRotation(1);

    panel_core_init();
    panel_ui_init();
    ready = true;
}

void loop()
{
    readLink();
    readTouch();
    panel_core_run();
    if (millis() - lastDrawMs >= DRAW_PERIOD_MS) {
        lastDrawMs = millis();
        panel_ui_refresh();
    }
}
