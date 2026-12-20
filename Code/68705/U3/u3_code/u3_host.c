/*
 * u3_panel - the panel processor firmware (u3.c) as a program that a script can talk to.
 *
 * It reads commands from standard input, one per line, and answers each with
 * zero or more lines followed by "ok" (or "error ..."):
 *
 *   reset                 power-on reset (reads the clock chip)
 *   rtc HHHHHHHHHHHHHHHH  set the 16 registers of the clock chip, register 0 first, one hex digit each
 *   rtc                   print them:                       rtc HHHHHHHHHHHHHHHH
 *   status HH             the status lines on port D (bit 0-1 ring, 2 PONI, 3 IONI, 4 LHIT, 5 LEV0)
 *   tick N                N timer interrupts (400 a second on the real board)
 *   send HH HH ...        bytes written with TRR PANC, in the order they enter the FIFO;
 *                         prints, in the order they happen:
 *                           frame <48 hex digits>   one per command, for "p3_panel frame"
 *                           answer HH               the byte the CPU reads back (clock commands)
 *                           rtcwrite R V            a write to the clock chip
 *   ram                   the variables:                    ram name=hex name=hex ...
 *   quit
 *
 * A byte read from an empty FIFO is FF, as in the emulator u3_sim.py.
 */
#include "u3.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FIFO_SIZE 4096

static uint8_t fifo[FIFO_SIZE];
static int fifo_head;
static int fifo_count;
static uint8_t rtc[16];
static uint8_t status_lines;

/* ---- what the firmware calls -------------------------------------------- */
int u3_hal_fifo_not_empty(void)
{
    return fifo_count > 0;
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
    return (uint8_t)(status_lines & 0x7F);
}

uint8_t u3_hal_rtc_read(uint8_t reg)
{
    return rtc[reg & 0x0F];
}

void u3_hal_rtc_write(uint8_t reg, uint8_t value)
{
    rtc[reg & 0x0F] = value & 0x0F;
    printf("rtcwrite %X %X\n", reg & 0x0F, value & 0x0F);
}

void u3_hal_answer(uint8_t value)
{
    printf("answer %02x\n", value);
}

void u3_hal_frame(const uint8_t frame[U3_FRAME_BYTES])
{
    int index;

    printf("frame ");
    for (index = 0; index < U3_FRAME_BYTES; index++) {
        printf("%02x", frame[index]);
    }
    printf("\n");
}

/* ---- commands ------------------------------------------------------------- */
static int hex_digit(int character)
{
    if (character >= '0' && character <= '9') {
        return character - '0';
    }
    character = tolower(character);
    if (character >= 'a' && character <= 'f') {
        return character - 'a' + 10;
    }
    return -1;
}

static void print_bytes(const char *name, const uint8_t *bytes, int count)
{
    int index;

    printf(" %s=", name);
    for (index = 0; index < count; index++) {
        printf("%02x", bytes[index]);
    }
}

static void print_ram(void)
{
    const u3_ram_t *r = &u3_ram;

    printf("ram");
    print_bytes("character", r->character, 4);
    print_bytes("data", r->data, 5);
    print_bytes("status", &r->status, 1);
    print_bytes("config", &r->config, 1);
    print_bytes("mode", &r->mode, 1);
    print_bytes("command", &r->command, 1);
    print_bytes("format", &r->format, 1);
    print_bytes("shift", &r->shift, 1);
    print_bytes("year", &r->year, 1);
    print_bytes("month", &r->month, 1);
    print_bytes("day", &r->day, 1);
    print_bytes("hour", &r->hour, 1);
    print_bytes("minute", &r->minute, 1);
    print_bytes("second", &r->second, 1);
    print_bytes("leap", &r->leap, 1);
    print_bytes("clock_bytes", r->clock_bytes, 4);
    print_bytes("history_ticks", &r->history_ticks, 1);
    print_bytes("half_second_ticks", &r->half_second_ticks, 1);
    print_bytes("half_seconds", &r->half_seconds, 1);
    print_bytes("history", r->history, 18);
    print_bytes("port_d_sample", &r->port_d_sample, 1);
    print_bytes("bar_ticks", &r->bar_ticks, 1);
    print_bytes("hit_count", &r->hit_count, 1);
    print_bytes("busy_count", &r->busy_count, 1);
    print_bytes("port_b", &r->port_b, 1);
    print_bytes("port_c", &r->port_c, 1);
    printf("\n");
}

static int command_send(const char *text)
{
    int high = -1;

    for (; *text; text++) {
        int digit;

        if (isspace((unsigned char)*text)) {
            continue;
        }
        digit = hex_digit(*text);
        if (digit < 0) {
            return 0;
        }
        if (high < 0) {
            high = digit;
            continue;
        }
        if (fifo_count == FIFO_SIZE) {
            return 0;
        }
        fifo[(fifo_head + fifo_count) % FIFO_SIZE] = (uint8_t)((high << 4) | digit);
        fifo_count++;
        high = -1;
    }
    if (high >= 0) {
        return 0;
    }
    u3_poll();
    return 1;
}

static int command_rtc(const char *text)
{
    uint8_t value[16];
    int index;

    while (isspace((unsigned char)*text)) {
        text++;
    }
    if (*text == '\0') {
        printf("rtc ");
        for (index = 0; index < 16; index++) {
            printf("%X", rtc[index]);
        }
        printf("\n");
        return 1;
    }
    for (index = 0; index < 16; index++) {
        int digit = hex_digit(text[index]);

        if (digit < 0) {
            return 0;
        }
        value[index] = (uint8_t)digit;
    }
    memcpy(rtc, value, sizeof rtc);
    return 1;
}

int main(void)
{
    char line[16384];

    u3_reset();
    while (fgets(line, sizeof line, stdin)) {
        char *end = line + strlen(line);
        int good = 1;

        while (end > line && isspace((unsigned char)end[-1])) {
            *--end = '\0';
        }
        if (strcmp(line, "quit") == 0) {
            break;
        } else if (strcmp(line, "reset") == 0) {
            fifo_head = 0;
            fifo_count = 0;
            u3_reset();
        } else if (strncmp(line, "rtc", 3) == 0) {
            good = command_rtc(line + 3);
        } else if (strncmp(line, "status ", 7) == 0) {
            status_lines = (uint8_t)strtoul(line + 7, NULL, 16);
        } else if (strncmp(line, "tick", 4) == 0) {
            long count = line[4] ? strtol(line + 4, NULL, 10) : 1;

            while (count-- > 0) {
                u3_timer_tick();
            }
        } else if (strncmp(line, "send ", 5) == 0) {
            good = command_send(line + 5);
        } else if (strcmp(line, "ram") == 0) {
            print_ram();
        } else if (line[0] != '\0') {
            good = 0;
        }
        printf(good ? "ok\n" : "error: %s\n", line);
        fflush(stdout);
    }
    return 0;
}
