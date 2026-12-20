/*
 * Operator panel firmware (MC68705P3 on panel control board PCB 1834) as C.
 *
 * p3.c is a structured translation of the ROM PANEL-PCB1834-MC68705P3.BIN:
 * the same routines, variables and order of port accesses, with the names of
 * the annotated disassembly (../P3-Dissassembly.pdf, ../P3-COMPLETE.MD).
 * It is checked against the ROM itself: test_p3_c.py drives this code and the
 * ROM (in the emulator p3_sim.py) with the same inputs and compares the LCD,
 * the latched bytes and the variables after every step.
 *
 * The firmware talks to the outside through the p3_hal_* functions, which the
 * program that uses it must supply (p3_host.c does, for the scriptable model).
 */
#ifndef P3_H
#define P3_H

#include <stdint.h>

/* status_flags bits; also the upper bits of the byte latched by PC0 */
#define P3_STATUS_SERVICE     0x10   /* service ("advanced") mode */
#define P3_STATUS_LOCAL       0x20   /* 1 = LOCAL, 0 = REMOTE */
#define P3_STATUS_LISTEN_OFF  0x40   /* 1 = LISTEN OFF, 0 = LISTEN ON */
#define P3_STATUS_LOCKED      0x80

/* key codes in the latched byte */
#define P3_CODE_STOP   0x01
#define P3_CODE_MCL    0x02
#define P3_CODE_LOAD   0x04
#define P3_CODE_OPCOM  0x08

/* display_mode bits */
#define P3_MODE_STATISTICS  0x01
#define P3_MODE_DIGITS      0x02
#define P3_MODE_BINARY      0x04
#define P3_MODE_TIME_LABEL  0x10
#define P3_MODE_TEXT        0x20

/* port C bits */
#define P3_PC0_LATCH_CLOCK  0x01
#define P3_PC1_FRAME_CLOCK  0x02
#define P3_PC2_LCD_RS       0x04
#define P3_PC3_LCD_E        0x08

/* The RAM variables of the firmware, 0x0010-0x004C, with the listing's names. */
typedef struct {
    uint8_t idle_timer_lo;       /* 0x10 */
    uint8_t idle_timer_hi;       /* 0x11 */
    uint8_t pa_snapshot;         /* 0x12 */
    uint8_t debounce_count;      /* 0x13 */
    uint8_t status_flags;        /* 0x14 */
    uint8_t pa_previous;         /* 0x15 */
    uint8_t key_code;            /* 0x16 */
    uint8_t pa_changed;          /* 0x17 */
    uint8_t display_mode_prev;   /* 0x18 */
    uint8_t display_mode;        /* 0x19 */
    uint8_t rx_bit_count;        /* 0x1A */
    uint8_t seg_lo;              /* 0x1B */
    uint8_t seg_hi;              /* 0x1C */
    uint8_t decoded_char;        /* 0x1D */
    uint8_t loop_count;          /* 0x1E */
    uint8_t saved_x;             /* 0x1F */
    uint8_t pa_sample;           /* 0x20 */
    uint8_t rx_shift[3];         /* 0x21-0x23 */
    uint8_t bit_group_count;     /* 0x24 */
    uint8_t label_char[4];       /* 0x25-0x28 */
    uint8_t label_prev[4];       /* 0x29-0x2C */
    uint8_t frame[24];           /* 0x2D-0x44: channel 1, channel 2, channel 3, eight bytes each */
    uint8_t digits_lcd_pos;      /* 0x45 */
    uint8_t lcd_ddram_addr;      /* 0x46 */
    uint8_t lcd_scroll_offset;   /* 0x47 */
    uint8_t lcd_column;          /* 0x48 */
    uint8_t lcd_char_temp;       /* 0x49 */
    uint8_t frame_timeout;       /* 0x4C */
    uint8_t port_b;              /* output latch of port B */
    uint8_t port_c;              /* output latch of port C */
} p3_ram_t;

extern p3_ram_t p3_ram;

#define P3_FRAME_CH1  0          /* index of each channel in p3_ram.frame */
#define P3_FRAME_CH2  8
#define P3_FRAME_CH3  16

/* Fill the variables as after power-on. The real chip's RAM is undefined then;
 * 0xFF is what the emulator uses, so both start the same. */
void p3_power_on(void);

/* RESET (0x00D6): ports, status, LCD initialisation, then the wait for one
 * high-low cycle of the INT pin. */
void p3_reset(void);

/* Run the firmware from where it stopped until it sits in its wait loop with
 * no frame announced and no key down. Call it again after changing the inputs. */
void p3_run(void);

/* ---- supplied by the user of the firmware --------------------------------- */
uint8_t p3_hal_read_port_a(void);            /* PA7..PA0 */
void    p3_hal_write_port_b(uint8_t value);  /* LCD data bus and output latch data */
void    p3_hal_write_port_c(uint8_t value);  /* PC3..PC0 */
int     p3_hal_int_pin(void);                /* 1 = high */
uint8_t p3_hal_read_tdr(void);               /* timer data register: pulses on the TIMER pin */
void    p3_hal_write_tdr(uint8_t value);

#endif
