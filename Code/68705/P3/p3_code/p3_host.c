/*
 * p3_panel - the panel firmware (p3.c) with models of what it talks to, driven
 * by text commands on standard input. One command per line; every command is
 * answered by zero or more lines and then a line "ok" (or "error ...").
 *
 *   reset                      power-on, RESET, run until the firmware waits
 *   set NAME VALUE             lock | pa6 | pa7 | timer   to 0 or 1
 *   frame HEX                  one frame: 48 hex digits = channel 1, 2, 3, eight
 *                              bytes each, as they end up in RAM (index 0 first)
 *   keys MASK READS [...]      key steps: PA5..PA0 = MASK (hex) for READS reads
 *                              of port A by the firmware, then the next step;
 *                              after the last step all keys are released
 *   lcd                        the two LCD lines as text (0xDB shown as #)
 *   lcdhex                     the two LCD lines as hex
 *   host                       the bytes latched by PC0 since "host clear"
 *   host clear
 *   ram                        the firmware variables
 *   quit
 *
 * The models are the ones of the ROM emulator p3_sim.py, so both can be driven
 * with the same inputs (test_p3_c.py does that and compares them):
 *   PC1 high: PA0..PA2 = frame bits (pin high = 0), PA3 = lock line
 *   PC1 low:  PA0..PA5 = keys
 *   the INT pin is high while a frame waits and goes low at the PC0 pulse
 *   the frame source steps to its next bit on the rising edge of PC1
 */
#include "p3.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---- LCD: HD44780, 2 x 40, as far as the firmware uses it ---------------------- */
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
    }
    else if (value == 0x18) {
        lcd_shift = (lcd_shift + 1) % 40;
    }
    else if (value & 0x80) {
        lcd_address = (uint8_t)(value & 0x7F);
    }
}

static void lcd_data(uint8_t value)
{
    lcd_ddram[lcd_address & 0x7F] = value;
    if (lcd_address == 0x27) {
        lcd_address = 0x40;
    }
    else if (lcd_address == 0x67) {
        lcd_address = 0x00;
    }
    else {
        lcd_address = (uint8_t)((lcd_address + 1) & 0x7F);
    }
}

static uint8_t lcd_visible(int line, unsigned column)
{
    return lcd_ddram[(line ? 0x40 : 0x00) + (column + lcd_shift) % 40];
}

/* ---- inputs and outputs of the chip ------------------------------------------------ */
#define MAX_HOST_BYTES 65536
#define MAX_KEY_STEPS  64

static uint8_t host_bytes[MAX_HOST_BYTES];
static unsigned host_count;

static uint8_t port_b_pins;
static uint8_t port_c_pins = 0xFF;

static uint8_t keys;
static int lock_line, pa6, pa7, timer_pulses;
static uint8_t tdr;

static uint8_t frame_bits[64];            /* bit 0, 1, 2 = channel 1, 2, 3 */
static unsigned frame_position, frame_length;
static int frame_waiting, int_pin, sync_calls;

static struct { uint8_t mask; unsigned long reads; } key_steps[MAX_KEY_STEPS];
static unsigned key_step, key_step_count;

uint8_t p3_hal_read_port_a(void)
{
    uint8_t value = 0;

    if (key_step < key_step_count) {
        keys = key_steps[key_step].mask;
    }
    if (port_c_pins & P3_PC1_FRAME_CLOCK) {
        uint8_t bits = (frame_position < frame_length) ? frame_bits[frame_position] : 0;
        value |= (uint8_t)((bits & 1 ? 0 : 1) | (bits & 2 ? 0 : 2) | (bits & 4 ? 0 : 4));
        if (lock_line) {
            value |= 0x08;
        }
    }
    else {
        value |= (uint8_t)(keys & 0x3F);
    }
    if (pa6) {
        value |= 0x40;
    }
    if (pa7) {
        value |= 0x80;
    }
    if (key_step < key_step_count && --key_steps[key_step].reads == 0) {
        key_step++;
        keys = (key_step < key_step_count) ? key_steps[key_step].mask : 0;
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
        if (host_count < MAX_HOST_BYTES) {
            host_bytes[host_count++] = port_b_pins;
        }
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
        }
        else {
            lcd_command(port_b_pins);
        }
    }
}

int p3_hal_int_pin(void)
{
    if (sync_calls > 0) {                 /* the high-low cycle RESET waits for */
        sync_calls--;
        return 1;
    }
    return int_pin;
}

uint8_t p3_hal_read_tdr(void)
{
    return timer_pulses ? 0xF0 : tdr;
}

void p3_hal_write_tdr(uint8_t value)
{
    tdr = value;
}

/* ---- commands ------------------------------------------------------------------------ */
static void command_reset(void)
{
    lcd_reset();
    host_count = 0;
    port_b_pins = 0xFF;
    port_c_pins = 0xFF;
    keys = 0;
    tdr = 0xFF;
    frame_position = frame_length = 0;
    frame_waiting = int_pin = 0;
    key_step = key_step_count = 0;
    sync_calls = 1;
    p3_power_on();
    p3_reset();
    p3_run();
}

static int command_frame(const char *hex)
{
    uint8_t bytes[24];
    unsigned index, bit;
    int byte_index;

    if (strlen(hex) != 48) {
        return 0;
    }
    for (index = 0; index < 24; index++) {
        unsigned value;
        if (sscanf(hex + 2 * index, "%2x", &value) != 1) {
            return 0;
        }
        bytes[index] = (uint8_t)value;
    }
    frame_length = 0;
    for (byte_index = 7; byte_index >= 0; byte_index--) {      /* index 7 first, bit 0 first */
        for (bit = 0; bit < 8; bit++) {
            frame_bits[frame_length++] = (uint8_t)(
                ((bytes[byte_index] >> bit) & 1) |
                (((bytes[8 + byte_index] >> bit) & 1) << 1) |
                (((bytes[16 + byte_index] >> bit) & 1) << 2));
        }
    }
    frame_position = 0;
    frame_waiting = 1;
    int_pin = 1;
    p3_run();
    return 1;
}

static int command_keys(char *arguments)
{
    char *token = strtok(arguments, " \t");

    key_step = key_step_count = 0;
    while (token != NULL) {
        char *reads = strtok(NULL, " \t");
        if (reads == NULL || key_step_count == MAX_KEY_STEPS) {
            key_step_count = 0;
            return 0;
        }
        key_steps[key_step_count].mask = (uint8_t)strtoul(token, NULL, 16);
        key_steps[key_step_count].reads = strtoul(reads, NULL, 10);
        if (key_steps[key_step_count].reads == 0) {
            key_step_count = 0;
            return 0;
        }
        key_step_count++;
        token = strtok(NULL, " \t");
    }
    do {
        p3_run();
    } while (key_step < key_step_count);
    return 1;
}

static int command_set(const char *name, int value)
{
    if (strcmp(name, "lock") == 0) {
        lock_line = value;
    }
    else if (strcmp(name, "pa6") == 0) {
        pa6 = value;
    }
    else if (strcmp(name, "pa7") == 0) {
        pa7 = value;
    }
    else if (strcmp(name, "timer") == 0) {
        timer_pulses = value;
    }
    else {
        return 0;
    }
    return 1;
}

static void print_lcd(int as_hex)
{
    int line;
    unsigned column;

    for (line = 0; line < 2; line++) {
        printf(as_hex ? "lcd%d " : "lcd%d |", line + 1);
        for (column = 0; column < 40; column++) {
            uint8_t value = lcd_visible(line, column);
            if (as_hex) {
                printf("%02x", value);
            }
            else {
                putchar(value == 0xDB ? '#' : (value >= 0x20 && value < 0x7F ? value : '?'));
            }
        }
        printf(as_hex ? "\n" : "|\n");
    }
}

static void print_ram(void)
{
    const p3_ram_t *r = &p3_ram;
    unsigned index;

    printf("ram idle_timer_lo=%02x idle_timer_hi=%02x pa_snapshot=%02x debounce_count=%02x status_flags=%02x",
           r->idle_timer_lo, r->idle_timer_hi, r->pa_snapshot, r->debounce_count, r->status_flags);
    printf(" pa_previous=%02x key_code=%02x pa_changed=%02x display_mode_prev=%02x display_mode=%02x",
           r->pa_previous, r->key_code, r->pa_changed, r->display_mode_prev, r->display_mode);
    printf(" rx_bit_count=%02x seg_lo=%02x seg_hi=%02x decoded_char=%02x loop_count=%02x saved_x=%02x pa_sample=%02x",
           r->rx_bit_count, r->seg_lo, r->seg_hi, r->decoded_char, r->loop_count, r->saved_x, r->pa_sample);
    printf(" rx_shift=%02x%02x%02x bit_group_count=%02x label_char=%02x%02x%02x%02x label_prev=%02x%02x%02x%02x frame=",
           r->rx_shift[0], r->rx_shift[1], r->rx_shift[2], r->bit_group_count,
           r->label_char[0], r->label_char[1], r->label_char[2], r->label_char[3],
           r->label_prev[0], r->label_prev[1], r->label_prev[2], r->label_prev[3]);
    for (index = 0; index < 24; index++) {
        printf("%02x", r->frame[index]);
    }
    printf(" digits_lcd_pos=%02x lcd_ddram_addr=%02x lcd_scroll_offset=%02x lcd_column=%02x lcd_char_temp=%02x frame_timeout=%02x\n",
           r->digits_lcd_pos, r->lcd_ddram_addr, r->lcd_scroll_offset, r->lcd_column, r->lcd_char_temp, r->frame_timeout);
}

int main(void)
{
    char line[512];
    int started = 0;

    while (fgets(line, sizeof line, stdin) != NULL) {
        char *command = strtok(line, " \t\r\n");
        char *rest = strtok(NULL, "\r\n");
        int good = 1;

        if (command == NULL) {
            continue;
        }
        if (strcmp(command, "quit") == 0) {
            break;
        }
        if (strcmp(command, "reset") == 0) {
            command_reset();
            started = 1;
        }
        else if (strcmp(command, "set") == 0) {
            char name[16];
            int value;
            good = rest != NULL && sscanf(rest, "%15s %d", name, &value) == 2 && command_set(name, value != 0);
        }
        else if (!started) {
            printf("error give the command reset first\n");
            fflush(stdout);
            continue;
        }
        else if (strcmp(command, "frame") == 0) {
            good = rest != NULL && command_frame(rest);
        }
        else if (strcmp(command, "keys") == 0) {
            good = rest != NULL && command_keys(rest);
        }
        else if (strcmp(command, "lcd") == 0) {
            print_lcd(0);
        }
        else if (strcmp(command, "lcdhex") == 0) {
            print_lcd(1);
        }
        else if (strcmp(command, "host") == 0) {
            if (rest != NULL && strncmp(rest, "clear", 5) == 0) {
                host_count = 0;
            }
            else {
                unsigned index;
                printf("host");
                for (index = 0; index < host_count; index++) {
                    printf(" %02x", host_bytes[index]);
                }
                printf("\n");
            }
        }
        else if (strcmp(command, "ram") == 0) {
            print_ram();
        }
        else {
            good = 0;
        }
        printf(good ? "ok\n" : "error bad command or arguments\n");
        fflush(stdout);
    }
    return 0;
}
