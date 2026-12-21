/*
 * See panel_core.h. The models of the LCD and of the frame transfer are the ones of
 * ../../P3/p3_code/p3_host.c, which test_p3_c.py compares with the ROM.
 */
#include "panel_core.h"
#include "panel_link.h"

#include "../../U3/u3_code/u3.h"
#include "../../P3/p3_code/p3.h"

#include <string.h>

/* A CYD has no Telefix board. With PA6 of the panel chip high ("Telefix present") the LOCAL/REM.
 * and LISTEN keys change their states as on a machine with Telefix; with 0 they only report. */
#ifndef PANEL_TELEFIX_PRESENT
#define PANEL_TELEFIX_PRESENT 1
#endif

#define LINK_ALIVE_MS      500
#define FIFO_STALE_MS      200       /* an unfinished command older than this is thrown away */

/* ---- LCD: HD44780, 2 x 40, as far as the panel program uses it ------------------------- */
static uint8_t lcd_ddram[128];
static uint8_t lcd_address;
static unsigned lcd_shift;

static void lcd_reset(void)
{
    memset(lcd_ddram, 0x20, sizeof lcd_ddram);
    lcd_address = 0;
    lcd_shift = 0;
}

static void lcd_command(uint8_t value)
{
    if (value == 0x01) {
        lcd_reset();
    } else if (value == 0x18) {
        lcd_shift = (lcd_shift + 1) % 40;
    } else if (value & 0x80) {
        lcd_address = (uint8_t)(value & 0x7F);
    }
}

static void lcd_data(uint8_t value)
{
    lcd_ddram[lcd_address & 0x7F] = value;
    if (lcd_address == 0x27) {
        lcd_address = 0x40;
    } else if (lcd_address == 0x67) {
        lcd_address = 0x00;
    } else {
        lcd_address = (uint8_t)((lcd_address + 1) & 0x7F);
    }
}

uint8_t panel_core_lcd(int line, int column)
{
    return lcd_ddram[(line ? 0x40 : 0x00) + ((unsigned)column + lcd_shift) % 40];
}

/* ---- from the link to the panel processor (u3.c) ---------------------------------------- */
#define FIFO_SIZE 256
#define FRAME_QUEUE 16

static uint8_t fifo[FIFO_SIZE];
static unsigned fifo_head, fifo_count;
static uint32_t fifo_last_ms;
static int high_half = -1;

static uint8_t status_lines;
static int run_lamp;
static uint32_t status_last_ms;
static int status_seen;
static int restart_wanted;

static uint8_t frame_queue[FRAME_QUEUE][U3_FRAME_BYTES];
static unsigned frame_queue_head, frame_queue_count;

/* The panel processor's clock chip. The CYD has none: what the program "reads from the chip" is
 * its own software clock as it stood last, so a clock read changes nothing, and the time comes
 * from the clock commands the CPU side sends. */
static struct { uint8_t year, month, day, hour, minute, second, leap; } clock_now = { 79, 1, 1, 0, 0, 0, 3 };

static void remember_clock(void)
{
    clock_now.year = u3_ram.year;
    clock_now.month = u3_ram.month;
    clock_now.day = u3_ram.day;
    clock_now.hour = u3_ram.hour;
    clock_now.minute = u3_ram.minute;
    clock_now.second = u3_ram.second;
    clock_now.leap = u3_ram.leap;
}

static unsigned command_length(uint8_t command)       /* the bytes u3.c takes for this command */
{
    static const uint8_t DATA_BYTES[8] = { 5, 4, 2, 3, 1, 1, 4, 2 };

    if (command & U3_COMMAND_DISPLAY) {
        return 1u + DATA_BYTES[command & 0x07];
    }
    return (command & U3_COMMAND_CLOCK) ? 2u : 1u;
}

int u3_hal_fifo_not_empty(void)                       /* only a whole command counts */
{
    return fifo_count > 0 && fifo_count >= command_length(fifo[fifo_head]);
}

uint8_t u3_hal_fifo_read(void)
{
    uint8_t value;

    if (fifo_count == 0) {
        return 0xFF;
    }
    value = fifo[fifo_head];
    fifo_head = (fifo_head + 1) % FIFO_SIZE;
    fifo_count--;
    return value;
}

uint8_t u3_hal_status(void)
{
    return status_lines;
}

uint8_t u3_hal_rtc_read(uint8_t reg)
{
    switch (reg) {
    case 0x2: return (uint8_t)(clock_now.second % 10);
    case 0x3: return (uint8_t)(clock_now.second / 10);
    case 0x4: return (uint8_t)(clock_now.minute % 10);
    case 0x5: return (uint8_t)(clock_now.minute / 10);
    case 0x6: return (uint8_t)(clock_now.hour % 10);
    case 0x7: return (uint8_t)(clock_now.hour / 10);
    case 0x8: return (uint8_t)(clock_now.day % 10);
    case 0x9: return (uint8_t)(clock_now.day / 10);
    case 0xA: return (uint8_t)(clock_now.month % 10);
    case 0xB: return (uint8_t)(clock_now.month / 10);
    case 0xC: return (uint8_t)((clock_now.year % 100) % 10);
    case 0xD: return (uint8_t)((clock_now.year % 100) / 10);
    case 0xF: return (uint8_t)((clock_now.leap << 2) | 1);
    default:  return 0;
    }
}

void u3_hal_rtc_write(uint8_t reg, uint8_t value)
{
    (void)reg;
    (void)value;
}

void u3_hal_answer(uint8_t value)                     /* the CPU side has its own clock model */
{
    (void)value;
}

void u3_hal_frame(const uint8_t frame[U3_FRAME_BYTES])
{
    unsigned slot;

    if (frame_queue_count == FRAME_QUEUE) {           /* the panel chip is busy with a key: drop the oldest */
        frame_queue_head = (frame_queue_head + 1) % FRAME_QUEUE;
        frame_queue_count--;
    }
    slot = (frame_queue_head + frame_queue_count) % FRAME_QUEUE;
    memcpy(frame_queue[slot], frame, U3_FRAME_BYTES);
    frame_queue_count++;
}

/* ---- the operator panel chip (p3.c): its pins --------------------------------------------- */
static uint8_t port_b_pins;
static uint8_t port_c_pins;
static uint8_t keys;
static int lock_line;
static uint8_t tdr;

static uint8_t frame_bits[64];                        /* bit 0, 1, 2 = channel 1, 2, 3 */
static unsigned frame_position, frame_length;
static int frame_waiting, int_pin, sync_calls;

static uint8_t output_byte;

static void send_output(void)
{
    uint8_t high = (uint8_t)(output_byte >> 4);
    uint8_t low = (uint8_t)(output_byte & 0x0F);

    panel_platform_send((uint8_t)(LINK_HIGH_HALF | high));
    panel_platform_send((uint8_t)(LINK_LOW_HALF | low));
    panel_platform_send((uint8_t)(LINK_CHECK | LINK_CHECK_OF(high, low)));
}

static void offer_frame(void)                         /* announce the next frame, if the last one is through */
{
    const uint8_t *bytes;
    unsigned bit;
    int index;

    if (frame_queue_count == 0 || frame_waiting || (frame_position > 0 && frame_position < frame_length)) {
        return;
    }
    bytes = frame_queue[frame_queue_head];
    frame_length = 0;
    for (index = 7; index >= 0; index--) {            /* byte 7 first, bit 0 first */
        for (bit = 0; bit < 8; bit++) {
            frame_bits[frame_length++] = (uint8_t)(
                ((bytes[index] >> bit) & 1) |
                (((bytes[8 + index] >> bit) & 1) << 1) |
                (((bytes[16 + index] >> bit) & 1) << 2));
        }
    }
    frame_queue_head = (frame_queue_head + 1) % FRAME_QUEUE;
    frame_queue_count--;
    frame_position = 0;
    frame_waiting = 1;
    int_pin = 1;
}

uint8_t p3_hal_read_port_a(void)
{
    uint8_t value = 0;

    panel_platform_idle();
    offer_frame();
    if (port_c_pins & P3_PC1_FRAME_CLOCK) {
        uint8_t bits = (frame_position < frame_length) ? frame_bits[frame_position] : 0;

        value |= (uint8_t)((bits & 1 ? 0 : 1) | (bits & 2 ? 0 : 2) | (bits & 4 ? 0 : 4));
        if (lock_line) {
            value |= 0x08;
        }
    } else {
        value |= (uint8_t)(keys & 0x3F);
    }
    if (PANEL_TELEFIX_PRESENT) {
        value |= 0x40;
    }
    return value;
}

void p3_hal_write_port_b(uint8_t value)
{
    port_b_pins = value;
}

void p3_hal_write_port_c(uint8_t value)
{
    uint8_t rising = (uint8_t)(~port_c_pins & value);
    uint8_t falling = (uint8_t)(port_c_pins & ~value);

    port_c_pins = value;
    if (rising & P3_PC0_LATCH_CLOCK) {
        output_byte = port_b_pins;
        send_output();
        if (frame_waiting) {
            int_pin = 0;
            frame_waiting = 0;
        }
    }
    if ((rising & P3_PC1_FRAME_CLOCK) && frame_position < frame_length && !frame_waiting) {
        frame_position++;
    }
    if (falling & P3_PC3_LCD_E) {
        if (value & P3_PC2_LCD_RS) {
            lcd_data(port_b_pins);
        } else {
            lcd_command(port_b_pins);
        }
    }
}

int p3_hal_int_pin(void)
{
    if (sync_calls > 0) {                             /* the high-low cycle that RESET waits for */
        sync_calls--;
        return 1;
    }
    return int_pin;
}

uint8_t p3_hal_read_tdr(void)                         /* no pulses on the TIMER pin: LOCAL after reset */
{
    return tdr;
}

void p3_hal_write_tdr(uint8_t value)
{
    tdr = value;
}

/* ---- the interface ------------------------------------------------------------------------ */
void panel_core_init(void)
{
    lcd_reset();
    fifo_head = fifo_count = 0;
    high_half = -1;
    frame_queue_head = frame_queue_count = 0;
    restart_wanted = 0;
    u3_reset();
    remember_clock();

    port_b_pins = 0xFF;
    port_c_pins = 0xFF;
    tdr = 0;
    frame_position = frame_length = 0;
    frame_waiting = int_pin = 0;
    sync_calls = 1;
    p3_power_on();
    p3_reset();
    p3_run();
}

void panel_core_link_byte(uint8_t value)
{
    if ((value & LINK_KIND_MASK) == LINK_STATUS) {
        status_lines = value & LINK_STATUS_LINES;
        status_last_ms = panel_platform_millis();
        status_seen = 1;
        u3_timer_tick();
        remember_clock();
        return;
    }
    switch (value & LINK_TAG_MASK) {
    case LINK_HIGH_HALF:
        high_half = value & 0x0F;
        break;
    case LINK_LOW_HALF:
        if (high_half >= 0 && fifo_count < FIFO_SIZE) {
            fifo[(fifo_head + fifo_count) % FIFO_SIZE] = (uint8_t)((high_half << 4) | (value & 0x0F));
            fifo_count++;
            fifo_last_ms = panel_platform_millis();
            u3_poll();
            remember_clock();
        }
        high_half = -1;
        break;
    default:
        if (value == LINK_HELLO) {
            send_output();
        } else if (value == LINK_RESTART) {
            restart_wanted = 1;                       /* done in panel_core_run, not inside the panel program */
        } else if ((value & 0xFE) == LINK_RUN_LAMP) {
            run_lamp = value & 1;
        }
        break;                                        /* everything else, ASCII included: ignored */
    }
}

void panel_core_set_keys(uint8_t mask)
{
    keys = mask & 0x3F;
}

void panel_core_set_lock(int locked)
{
    lock_line = locked != 0;
}

void panel_core_run(void)
{
    if (restart_wanted) {
        panel_core_init();
    }
    if (fifo_count > 0 && !u3_hal_fifo_not_empty()
        && (uint32_t)(panel_platform_millis() - fifo_last_ms) > FIFO_STALE_MS) {
        fifo_head = fifo_count = 0;                   /* a byte was lost on the link: start clean */
    }
    do {
        offer_frame();
        p3_run();
    } while (frame_queue_count > 0);
}

uint8_t panel_core_output(void)
{
    return output_byte;
}

int panel_core_running(void)
{
    return run_lamp && panel_core_link_alive();
}

int panel_core_link_alive(void)
{
    return status_seen && (uint32_t)(panel_platform_millis() - status_last_ms) < LINK_ALIVE_MS;
}

int panel_core_statistics_picture(void)
{
    return (p3_ram.display_mode & P3_MODE_STATISTICS) != 0;
}
