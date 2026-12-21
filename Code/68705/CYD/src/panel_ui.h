/*
 * The screen of the replica panel, 320 x 240: the two LCD lines on top, six touch keys with
 * their lamps below. Portable C: it draws through two platform functions and is told where the
 * finger is.
 */
#ifndef PANEL_UI_H
#define PANEL_UI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PANEL_SCREEN_WIDTH   320
#define PANEL_SCREEN_HEIGHT  240

/* Holding the LISTEN key this long is "LISTEN held, then STOP pressed" on the original panel:
 * it switches service mode on or off. A touch screen takes one finger only. */
#define PANEL_SERVICE_HOLD_MS 1500

void panel_ui_init(void);                                          /* draws the whole screen */
void panel_ui_touch(int pressed, int x, int y, uint32_t now_ms);   /* where the finger is now */
void panel_ui_refresh(void);                                       /* redraws what changed */

/* ---- supplied by the platform; colours are RGB565 ---------------------------- */
void panel_platform_fill(int x, int y, int width, int height, uint16_t colour);
/* one character cell, 8 x 16: rows[0..15], most significant bit = leftmost pixel */
void panel_platform_glyph(int x, int y, const uint8_t rows[16], uint16_t ink, uint16_t paper);

#ifdef __cplusplus
}
#endif

#endif
