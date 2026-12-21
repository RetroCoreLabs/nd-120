/*
 * The replica panel without its screen: the two original panel programs as C (u3.c, the panel
 * processor of the CPU board; p3.c, the operator panel chip) and what stands between them and
 * the serial link. Portable C: the CYD firmware (main.cpp) and the PC model (sim/sim_main.c)
 * both use it.
 *
 *   bytes from the link --> panel_core_link_byte --> u3.c --> frames --> p3.c --> LCD characters
 *   keys (panel_core_set_keys) --> p3.c --> output byte --> panel_platform_send (to the link)
 */
#ifndef PANEL_CORE_H
#define PANEL_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* bits of the output byte of the operator panel chip (panel_core_output) */
#define PANEL_OUT_STOP        0x01
#define PANEL_OUT_MCL         0x02
#define PANEL_OUT_LOAD        0x04
#define PANEL_OUT_OPCOM       0x08
#define PANEL_OUT_SERVICE     0x10
#define PANEL_OUT_LOCAL       0x20
#define PANEL_OUT_LISTEN_OFF  0x40
#define PANEL_OUT_LOCKED      0x80

/* key masks for panel_core_set_keys: key 1 (left) to key 6 (right) */
#define PANEL_KEY_STOP    0x01
#define PANEL_KEY_START   0x02    /* MCL in service mode */
#define PANEL_KEY_LOAD    0x04    /* service mode only */
#define PANEL_KEY_OPCOM   0x08    /* service mode only */
#define PANEL_KEY_LOCAL   0x10
#define PANEL_KEY_LISTEN  0x20

void panel_core_init(void);                  /* power-on of both panel programs */
void panel_core_link_byte(uint8_t value);    /* one byte received from the CPU side */
void panel_core_set_keys(uint8_t mask);      /* the keys held down right now */
void panel_core_set_lock(int locked);        /* the key switch; a CYD has none, so 0 */
void panel_core_run(void);                   /* call again and again from the main loop */

uint8_t panel_core_lcd(int line, int column);    /* LCD character, line 0-1, column 0-39 */
uint8_t panel_core_output(void);                 /* the last output byte (PANEL_OUT_*) */
int     panel_core_running(void);                /* RUN lamp, from the link */
int     panel_core_link_alive(void);             /* a status byte arrived in the last half second */
int     panel_core_statistics_picture(void);     /* the LCD shows the statistics picture */

/* ---- supplied by the platform ---------------------------------------------- */
void     panel_platform_send(uint8_t value);     /* one byte to the CPU side */
uint32_t panel_platform_millis(void);
/* Called while the operator panel program waits for a key to be released (it then does not
 * return from panel_core_run): take the bytes from the link, read the touch screen, redraw. */
void     panel_platform_idle(void);

#ifdef __cplusplus
}
#endif

#endif
