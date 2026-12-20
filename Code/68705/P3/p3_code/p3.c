/*
 * Operator panel firmware as C - see p3.h. Addresses in the comments are the
 * ROM addresses of the routine or label that the code below translates.
 */
#include "p3.h"

#include <string.h>

p3_ram_t p3_ram;
#define R p3_ram

static int resume_at_wait_poll;

/* ---- tables, copied from the ROM ------------------------------------------- */
static const uint8_t KEYMAP_NORMAL[] = { 0x01, 1, 0x02, 0, 0x10, 5, 0x20, 6, 0x05, 7, 0xFF };          /* 0x0080 */
static const uint8_t KEYMAP_SERVICE[] = { 0x01, 1, 0x02, 2, 0x04, 3, 0x08, 4, 0x10, 5, 0x20, 6, 0xFF }; /* 0x008B */

static const char STR_ON[] = "ON \"";            /* 0x0098 */
static const char STR_OFF[] = "OFF\"";           /* 0x009C */
static const char STR_DAY[] = "DAY:\"";          /* 0x00A0 */
static const char STR_TIME[] = "  TIME:\"";      /* 0x00A5 */
static const char STR_UTC[] = "   UTC:\"";       /* 0x00AD */
static const char STR_ADDRESS[] = "ADDRESS:\"";  /* 0x00B5 */
static const char STR_P_COUNT[] = "P COUNT:\"";  /* 0x00BE */
static const char STR_YEAR[] = "YEAR:\"";        /* 0x00C7 */
static const char STR_MONTH[] = "  MONTH:\"";    /* 0x00CD */

static const uint8_t ALPHA_HI_TABLE[] = {         /* 0x06BC: seg_hi, value; 0xFE ends */
    0x08, 0x80, 0x0E, 0x80, 0x0F, 0x80, 0x8F, 0x80, 0xEF, 0x80, 0xFF, 0x80, 0x00, 0x00, 0xD5, 0x54,
    0xD4, 0x4C, 0x22, 0x2C, 0x40, 0xCC, 0x63, 0xCD, 0x1C, 0x1E, 0x1D, 0x26, 0x41, 0x46, 0x0D, 0x16,
    0x03, 0xB1, 0x05, 0x08, 0x09, 0xB4, 0x0C, 0x10, 0x02, 0xAF, 0x16, 0xDA, 0x54, 0x32, 0x55, 0x38,
    0x61, 0xCE, 0x80, 0xAD, 0x42, 0xD6, 0x88, 0xAB, 0x95, 0xC0, 0xAA, 0xAA, 0xC1, 0xC8, 0xC2, 0xCB,
    0xFE
};
static const uint8_t ALPHA_LO_GROUPS[] = {        /* 0x06FD: per group seg_lo, ASCII; 0xFF ends a group */
    0x00, 0x20, 0x20, 0x2E, 0x80, 0x2C, 0xFF, 0xFF, 0x02, 0x37, 0x0B, 0x33, 0x19, 0x32, 0xFF, 0xFF,
    0x0B, 0x35, 0x1B, 0x36, 0xFF, 0xFF, 0x0B, 0x39, 0x1A, 0x30, 0x1B, 0x38, 0xFF, 0xFF, 0x10, 0x54,
    0x38, 0x49, 0xB0, 0x4A, 0xFF, 0xFF, 0x3A, 0x44, 0x3B, 0x42, 0xFF, 0xFF, 0x10, 0x59, 0x44, 0x58,
    0xFF, 0xFF, 0xA8, 0x43, 0xAB, 0x47, 0xFF, 0xFF, 0x11, 0x3F, 0xAA, 0x4F, 0xAE, 0x51, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xAA, 0x55, 0xC6, 0x57, 0xFF, 0xFF, 0x2B, 0x53, 0x80, 0x46,
    0xA8, 0x45, 0xFF, 0xFF, 0x81, 0x50, 0x83, 0x41, 0x85, 0x52, 0xFF, 0xFF
};
static const uint8_t SEVENSEG_TABLE[] = {         /* 0x0759: pattern, ASCII; key 0xFF ends */
    0x00, 0x20, 0x77, 0x30, 0x11, 0x31, 0x6B, 0x32, 0x3B, 0x33, 0x1D, 0x34, 0x3E, 0x35, 0x7E, 0x36,
    0x13, 0x37, 0x7F, 0x38, 0x3F, 0x39, 0x50, 0xFF, 0x51, 0xFF, 0x54, 0xFF, 0x55, 0xFF, 0x4F, 0x20,
    0x66, 0x20, 0xFF
};

/* ---- ports -------------------------------------------------------------------- */
static void port_b(uint8_t value)
{
    R.port_b = value;
    p3_hal_write_port_b(value);
}

static void port_c_set(uint8_t mask)
{
    R.port_c |= mask;
    p3_hal_write_port_c(R.port_c);
}

static void port_c_clear(uint8_t mask)
{
    R.port_c &= (uint8_t)~mask;
    p3_hal_write_port_c(R.port_c);
}

/* ---- output latch and delays ---------------------------------------------------- */
static void HostSendByte(uint8_t a)               /* 0x023C; the ROM returns with A = 0 */
{
    port_c_clear(P3_PC0_LATCH_CLOCK);
    port_b(a);
    port_c_set(P3_PC0_LATCH_CLOCK);               /* rising edge clocks the latch */
}

static void HostSendCode(uint8_t a)               /* 0x0238 */
{
    HostSendByte((uint8_t)((a | R.status_flags) & 0x7F));
}

static void DelayLong(void)                       /* 0x024B */
{
    R.frame_timeout = 0x30;
    R.loop_count = 0;                             /* counted down from 6 by the delay */
}

/* ---- LCD -------------------------------------------------------------------------- */
static void LcdCommand(uint8_t a)                 /* 0x05FC */
{
    port_b(a);
    port_c_clear(P3_PC2_LCD_RS);
    port_c_set(P3_PC3_LCD_E);
    port_c_clear(P3_PC3_LCD_E);
    port_c_set(P3_PC2_LCD_RS);
}

static void LcdSetAddress(uint8_t a)              /* 0x06B0 */
{
    R.lcd_ddram_addr = a;
    R.lcd_column = a;
    R.lcd_ddram_addr |= 0x80;
    LcdCommand(R.lcd_ddram_addr);
}

static void LcdGoto(uint8_t a)                    /* 0x0690 */
{
    if ((uint8_t)(a - 0x28) & 0x80) {             /* line 1 */
        a = (uint8_t)(a + R.lcd_scroll_offset);
        R.lcd_ddram_addr = a;
        if (!((uint8_t)(a - 0x28) & 0x80)) {
            a = (uint8_t)(a - 0x28);
            R.lcd_ddram_addr = a;
        }
    }
    else {                                        /* line 2 */
        a = (uint8_t)(a - 0x40);
        a = (uint8_t)(a + R.lcd_scroll_offset);
        R.lcd_ddram_addr = a;
        if (!((uint8_t)(a - 0x28) & 0x80)) {
            a = (uint8_t)(a - 0x28);
        }
        a = (uint8_t)(a + 0x40);
        R.lcd_ddram_addr = a;
    }
    R.lcd_column = a;
    R.lcd_ddram_addr |= 0x80;
    LcdCommand(R.lcd_ddram_addr);
}

static uint8_t LcdPutChar(uint8_t a)              /* 0x05D2; returns '_' like the ROM */
{
    R.lcd_char_temp = a;
    if (R.lcd_column == 0x28) {
        LcdSetAddress(0x00);
    }
    else if (R.lcd_column == 0x68) {
        LcdSetAddress(0x40);
    }
    port_b(R.lcd_char_temp);
    port_c_set(P3_PC3_LCD_E);
    port_c_clear(P3_PC3_LCD_E);
    R.lcd_column++;
    return 0x5F;
}

static void LcdPrintString(const char *text)      /* 0x060C */
{
    while (*text != '"') {
        LcdPutChar((uint8_t)*text);
        text++;
    }
}

static void LcdClear(void)                        /* 0x0618 */
{
    LcdCommand(0x01);
}

/* ---- segment decoding ---------------------------------------------------------------- */
static uint8_t SevenSegToAscii(uint8_t a, uint8_t x)   /* 0x0623 */
{
    unsigned index;

    R.saved_x = (uint8_t)(x + 1);
    R.seg_lo = (uint8_t)(a & 0x7F);
    for (index = 0;; index += 2) {
        uint8_t key = SEVENSEG_TABLE[index];
        if (key == R.seg_lo) {
            return SEVENSEG_TABLE[index + 1];
        }
        if (key == 0xFF) {
            return 0x20;
        }
    }
}

static uint8_t AlphaSegToAscii(uint8_t x)         /* 0x0641; uses seg_lo, seg_hi */
{
    unsigned index;

    R.saved_x = x;
    R.decoded_char = 0;
    for (index = 0;; index += 2) {
        uint8_t key = ALPHA_HI_TABLE[index];
        if (key == R.seg_hi) {
            unsigned group;
            R.decoded_char = ALPHA_HI_TABLE[index + 1];
            if (R.decoded_char & 0x80) {
                R.decoded_char &= 0x7F;           /* the value is the character (0x80 gives 0) */
                return R.decoded_char;
            }
            for (group = R.decoded_char;; group += 2) {
                uint8_t low = ALPHA_LO_GROUPS[group];
                if (low == 0xFF) {
                    if (ALPHA_LO_GROUPS[group + 1] == 0xFF) {
                        return 0x20;
                    }
                    R.decoded_char = ALPHA_LO_GROUPS[group + 1];
                    return R.decoded_char;
                }
                if (low == R.seg_lo) {
                    R.decoded_char = ALPHA_LO_GROUPS[group + 1];
                    return R.decoded_char;
                }
            }
        }
        if (key == 0xFE) {
            return 0x20;
        }
    }
}

/* ---- digits ------------------------------------------------------------------------------ */
static void LcdPrintGroupDot(void)                /* 0x05C8 */
{
    LcdPutChar('.');
    R.bit_group_count = 0;
}

static void LcdPrintBinaryPair(void)              /* 0x0597 */
{
    if (++R.bit_group_count == 3) {
        LcdPrintGroupDot();
    }
    LcdPutChar((R.seg_lo & 0x04) ? '1' : '0');
    if (++R.bit_group_count == 3) {
        LcdPrintGroupDot();
    }
    LcdPutChar((R.seg_lo & 0x01) ? '1' : '0');
}

static void LcdPrintLevelPair(void)               /* 0x057C */
{
    LcdPutChar((R.seg_lo & 0x04) ? '|' : '.');
    LcdPutChar((R.seg_lo & 0x01) ? '|' : '.');
}

static void LcdPrint8Digits(uint8_t first)        /* 0x03CF; first = index in frame[] */
{
    R.saved_x = (uint8_t)(0x2D + first);          /* the ROM keeps the RAM address here */
    R.loop_count = 9;
    R.bit_group_count = 1;
    while (--R.loop_count != 0) {
        uint8_t x = R.saved_x;
        uint8_t a = SevenSegToAscii(R.frame[x - 0x2D], x);
        if (a == 0xFF) {
            LcdPrintBinaryPair();
            R.display_mode |= P3_MODE_BINARY;
        }
        else {
            LcdPutChar(a);
        }
    }
}

static void print_ch2_digit(void)                 /* one digit of channel 2 at index saved_x */
{
    uint8_t x = R.saved_x;
    LcdPutChar(SevenSegToAscii(R.frame[P3_FRAME_CH2 + x], x));
}

/* ---- pictures ------------------------------------------------------------------------------ */
static void RenderDateTimeLine(void)              /* 0x04D6 */
{
    const uint8_t *ch2 = &R.frame[P3_FRAME_CH2];
    uint8_t x;

    LcdGoto(0x40);
    LcdPrintString((ch2[3] & 0x80) ? STR_DAY : STR_YEAR);
    R.saved_x = 0;
    print_ch2_digit();
    print_ch2_digit();
    if (ch2[3] & 0x80) {
        const char *label = (ch2[7] & 0x80) ? STR_TIME : STR_UTC;
        R.display_mode |= P3_MODE_TIME_LABEL;
        LcdPrintString(label);
    }
    print_ch2_digit();
    print_ch2_digit();
    if (ch2[3] & 0x80) {
        LcdPutChar(':');
        print_ch2_digit();
        print_ch2_digit();
        LcdPutChar(':');
        print_ch2_digit();
    }
    else {
        LcdPrintString(STR_MONTH);
        x = (uint8_t)(R.saved_x + 2);             /* digits 4 and 5 are skipped */
        LcdPutChar(SevenSegToAscii(ch2[x], x));
    }
    print_ch2_digit();
    LcdGoto(0x57);
    LcdPutChar(' ');
    for (x = 0; x < 8; x++) {
        R.seg_lo = R.frame[P3_FRAME_CH3 + x];
        LcdPrintLevelPair();
    }
}

static void RenderStatistics(uint8_t x)           /* 0x041D; x = 1, seg_lo/seg_hi = character 0 */
{
    uint8_t a;

    R.display_mode = P3_MODE_STATISTICS;
    R.loop_count = 0;
    LcdGoto(0x00);
    do {                                          /* stats_bar_loop, 0x042A */
        R.saved_x = x;
        a = 0x5F;
        if (R.seg_hi & 0x02) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_lo & 0x01) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_lo & 0x04) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_lo & 0x10) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_lo & 0x40) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_hi & 0x80) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_hi & 0x20) a = 0xDB;
        a = LcdPutChar(a);
        if (R.seg_hi & 0x10) a = 0xDB;
        LcdPutChar(a);
        x = R.saved_x;
        R.seg_lo = R.frame[++x];
        R.seg_hi = R.frame[++x];
        R.loop_count++;
        LcdGoto(0x0C);
    } while (R.loop_count <= 1);

    LcdGoto(0x18);                                /* stats_ring, 0x0487 */
    a = 0x5F;
    if (R.seg_hi & 0x01) a = '0';
    a = LcdPutChar(a);
    if (R.seg_lo & 0x02) a = '1';
    a = LcdPutChar(a);
    if (R.seg_lo & 0x80) a = '2';
    a = LcdPutChar(a);
    if (R.seg_hi & 0x40) a = '3';
    LcdPutChar(a);

    LcdGoto(0x1F);
    R.seg_lo = R.frame[++x];
    R.seg_hi = R.frame[++x];
    LcdPrintString((R.seg_lo & 0x80) ? STR_ON : STR_OFF);     /* INTERRUPT */
    LcdGoto(0x24);
    LcdPrintString((R.seg_lo & 0x10) ? STR_ON : STR_OFF);     /* PAGING */
    RenderDateTimeLine();
}

static void RenderLabelAndCh3Digits(void)         /* 0x03F4 */
{
    LcdGoto(0x40);
    if (!(R.display_mode & P3_MODE_TEXT)) {
        uint8_t x;
        for (x = 0; x != 4; x++) {
            LcdPutChar(R.label_char[x]);
        }
        LcdGoto(0x47);
        LcdPutChar(':');
    }
    LcdPrint8Digits(P3_FRAME_CH3);
}

static void print_ch2_digits(void)                /* 0x03AB */
{
    LcdGoto(R.digits_lcd_pos);
    R.display_mode |= P3_MODE_DIGITS;
    if (!(R.display_mode & P3_MODE_TEXT)) {
        LcdPrintString(R.label_char[0] == ' ' ? STR_P_COUNT : STR_ADDRESS);
    }
    LcdPrint8Digits(P3_FRAME_CH2);
    RenderLabelAndCh3Digits();
}

static void digits_or_datetime(void)              /* 0x0341, 0x0356, 0x039D */
{
    if (R.frame[P3_FRAME_CH2 + 5] & 0x80) {
        RenderDateTimeLine();
    }
    else {
        print_ch2_digits();
    }
}

static void frame_done(void)                      /* 0x02DE: draw the frame just received */
{
    uint8_t a;
    uint8_t x;

    if (R.display_mode != R.display_mode_prev) {
        R.display_mode_prev = R.display_mode;
        LcdClear();
        R.lcd_scroll_offset = 0;
    }
    R.display_mode = 0;
    R.seg_lo = R.frame[0];
    R.seg_hi = R.frame[1];
    a = AlphaSegToAscii(1);
    R.decoded_char = a;
    if (a == 0) {
        RenderStatistics(1);
        return;
    }

    x = 1;                                        /* label_first_char, 0x0308 */
    a = R.decoded_char;
    R.saved_x = x;
    for (;;) {                                    /* label_store_char, 0x030E */
        R.label_char[x >> 1] = a;
        x = R.saved_x;
        R.seg_lo = R.frame[++x];                  /* after the last character this reads channel 2 byte 0 */
        ++x;
        if (x == 9) {
            break;
        }
        R.seg_hi = R.frame[x];
        a = AlphaSegToAscii(x);
    }

    if (!(R.display_mode_prev & P3_MODE_TEXT)) {  /* label_ready, 0x0327 */
        for (x = 3;; x--) {
            a = R.label_char[x];
            R.label_prev[x] = a;
            if (a != 0x20) {                      /* label_examine_layout, 0x03A2 */
                R.digits_lcd_pos = 0;
                LcdGoto(0x40);
                print_ch2_digits();
                return;
            }
            if (x == 0) {
                break;
            }
        }
        R.lcd_scroll_offset = 0;                  /* blank label: text layout from here on */
        R.digits_lcd_pos = 0x60;
        R.display_mode |= P3_MODE_TEXT;
        digits_or_datetime();
        return;
    }

    R.display_mode |= P3_MODE_TEXT;               /* label_compare_prev, 0x0349 */
    for (x = 3;; x--) {
        if (R.label_char[x] != R.label_prev[x]) {
            goto label_changed;
        }
        if (x == 0) {
            break;
        }
    }
    digits_or_datetime();
    return;

label_changed:                                    /* 0x035B */
    /* How far did the text move? The ROM loads label_char[0] once and then
     * compares the A register with label_prev[x] for x = 1, 2, 3 - but after
     * the first comparison A holds x itself (TXA at 0x0364). So only a move of
     * one place is recognised; for anything else all four characters are new. */
    x = 1;
    a = R.label_char[0];
    for (;;) {
        if (a == R.label_prev[x]) {
            break;
        }
        x++;
        a = x;
        if (x == 4) {
            break;
        }
    }
    R.saved_x = x;                                /* label_shift_found, 0x0369 */
    x = (uint8_t)(4 - R.saved_x);
    do {                                          /* label_append_loop, 0x0370 */
        if (R.lcd_scroll_offset == 0x28) {
            R.lcd_scroll_offset = 0;
        }
        LcdCommand(0x18);                         /* shift the display one place left */
        R.lcd_scroll_offset++;
        LcdGoto(0x27);
        LcdPutChar(R.label_char[x]);
        x++;
    } while (x != 4);
    memcpy(R.label_prev, R.label_char, 4);
    digits_or_datetime();
}

/* ---- keys ----------------------------------------------------------------------------------- */
static void WaitReleased(void)                    /* 0x01B7 */
{
    while ((p3_hal_read_port_a() & 0x3F) != 0) {
    }
}

static void finish_status(void)                   /* key_finish_status, 0x01C6 */
{
    HostSendByte(R.status_flags);
    WaitReleased();
}

static void SendCodeAndFinish(uint8_t code)       /* 0x01C0 */
{
    HostSendCode(code);
    HostSendCode(0);                              /* the delay left A = 0: key code off again */
    finish_status();
}

static void dispatch_key(void)                    /* key_dispatch, 0x0189 */
{
    const uint8_t *entry;
    uint8_t handler;
    uint8_t a;

    R.idle_timer_hi = 0x50;
    entry = (R.status_flags & P3_STATUS_SERVICE) ? KEYMAP_SERVICE : KEYMAP_NORMAL;
    for (;; entry += 2) {
        if (entry[0] == R.key_code) {
            break;
        }
        if (entry[0] == 0xFF) {
            return;                               /* not in the map: ignored */
        }
    }
    handler = entry[1];

    switch (handler) {
    case 0:                                       /* 0x01DB key 2, START */
        if (R.pa_snapshot & 0x80) {
            finish_status();
            break;
        }
        HostSendCode(P3_CODE_MCL);
        HostSendCode(0);
        DelayLong();
        SendCodeAndFinish(P3_CODE_LOAD);
        break;
    case 1:                                       /* 0x01D1 key 1, STOP */
        if (!(R.status_flags & P3_STATUS_SERVICE) && (R.pa_sample & 0x08)) {
            finish_status();                      /* locked */
            break;
        }
        SendCodeAndFinish(P3_CODE_STOP);
        break;
    case 2:                                       /* 0x01ED service mode key 2, MCL while held */
        HostSendCode(P3_CODE_MCL);
        WaitReleased();
        HostSendCode(0);
        DelayLong();
        finish_status();
        break;
    case 3:                                       /* 0x01FD service mode key 3, LOAD */
        SendCodeAndFinish(P3_CODE_LOAD);
        break;
    case 4:                                       /* 0x0201 service mode key 4, OPCOM */
        SendCodeAndFinish(P3_CODE_OPCOM);
        break;
    case 5:                                       /* 0x0205 key 5, LOCAL / REMOTE */
        if (R.pa_previous & 0x40) {
            R.status_flags ^= P3_STATUS_LOCAL;
        }
        finish_status();
        break;
    case 6:                                       /* 0x0213 key 6, LISTEN; with key 1: service mode */
        for (;;) {
            a = (uint8_t)(p3_hal_read_port_a() & 0x3F);
            if (a == 0x21) {
                R.status_flags ^= P3_STATUS_SERVICE;
                break;
            }
            if (a == 0) {
                if (R.pa_previous & 0x40) {
                    R.status_flags ^= P3_STATUS_LISTEN_OFF;
                }
                break;
            }
        }
        finish_status();
        break;
    default:                                      /* 7: 0x01D7 keys 1+3, STOP without lock check */
        SendCodeAndFinish(P3_CODE_STOP);
        break;
    }
}

/* ---- reset and the main loop ----------------------------------------------------------------- */
void p3_power_on(void)
{
    memset(&R, 0xFF, sizeof R);
    resume_at_wait_poll = 0;
}

void p3_reset(void)                               /* 0x00D6 */
{
    R.status_flags = P3_STATUS_LOCAL | P3_STATUS_LISTEN_OFF;
    port_c_set(P3_PC1_FRAME_CLOCK);
    if (p3_hal_read_port_a() & 0x08) {
        R.status_flags |= P3_STATUS_LOCKED;
    }
    else {
        R.status_flags &= (uint8_t)~P3_STATUS_LOCKED;
    }
    HostSendByte(R.status_flags);
    R.digits_lcd_pos = 0;
    R.display_mode_prev = 0;
    R.pa_snapshot = 0;
    p3_hal_write_tdr(0);
    DelayLong();
    LcdCommand(0x38);
    LcdCommand(0x0C);
    LcdCommand(0x06);
    LcdClear();
    while (!p3_hal_int_pin()) {                   /* 0x0117 */
    }
    while (p3_hal_int_pin()) {                    /* 0x011B */
    }
    resume_at_wait_poll = 0;
}

void p3_run(void)
{
    uint8_t a;
    uint8_t x;
    unsigned long wait;

    if (resume_at_wait_poll) {
        goto wait_poll;
    }

main_loop:                                        /* 0x011F */
    a = (uint8_t)(R.pa_snapshot & 0xC0);
    R.pa_previous = a;
main_pa_changed:                                  /* 0x0125 */
    R.pa_snapshot = a;
    R.debounce_count = 5;
main_idle_tick:                                   /* 0x012B */
    if (--R.idle_timer_lo == 0 && --R.idle_timer_hi == 0) {
        R.status_flags &= (uint8_t)~P3_STATUS_SERVICE;
        if (!(R.display_mode & P3_MODE_TEXT)) {
            LcdClear();
            R.idle_timer_hi = 6;
        }
    }

    port_b(R.status_flags);                       /* WaitFrameOrKey, 0x025E */
    p3_hal_write_tdr(0);
wait_poll:                                        /* 0x0266 */
    if (!p3_hal_int_pin()) {
        if ((p3_hal_read_port_a() & 0x3F) == 0) {
            resume_at_wait_poll = 1;              /* nothing to do: give control back */
            return;
        }
        goto scan_keys;
    }

    R.rx_bit_count = 0;                           /* frame_start, 0x0272 */
    port_c_set(P3_PC1_FRAME_CLOCK);
    port_c_clear(P3_PC0_LATCH_CLOCK);
    port_c_set(P3_PC0_LATCH_CLOCK);               /* latches the status byte still on port B */
    R.loop_count = R.frame_timeout;
    for (wait = 0; p3_hal_int_pin(); wait++) {    /* wait for INT low, with a time-out */
        if (wait >= 1280UL + (unsigned long)(R.frame_timeout - 1) * 65536UL) {
            R.loop_count = 0;
            R.frame_timeout = 1;
            goto scan_keys;
        }
    }

    x = 8;                                        /* rx_frame, 0x0295 */
    do {
        do {
            a = p3_hal_read_port_a();
            port_c_clear(P3_PC1_FRAME_CLOCK);
            port_c_set(P3_PC1_FRAME_CLOCK);
            R.pa_sample = a;
            R.rx_shift[0] = (uint8_t)((R.rx_shift[0] >> 1) | ((a & 0x01) ? 0x00 : 0x80));
            R.rx_shift[1] = (uint8_t)((R.rx_shift[1] >> 1) | ((a & 0x02) ? 0x00 : 0x80));
            R.rx_shift[2] = (uint8_t)((R.rx_shift[2] >> 1) | ((a & 0x04) ? 0x00 : 0x80));
        } while (++R.rx_bit_count != 8);
        R.rx_bit_count = 0;
        x--;
        R.frame[P3_FRAME_CH1 + x] = R.rx_shift[0];
        R.frame[P3_FRAME_CH2 + x] = R.rx_shift[1];
        R.frame[P3_FRAME_CH3 + x] = R.rx_shift[2];
    } while (x != 0);
    frame_done();

scan_keys:                                        /* ScanKeys, 0x0142 */
    if (R.pa_sample & 0x08) {
        R.status_flags |= P3_STATUS_LOCKED;
    }
    else {
        R.status_flags &= (uint8_t)~P3_STATUS_LOCKED;
    }
    port_c_clear(P3_PC1_FRAME_CLOCK);
    a = p3_hal_read_port_a();
    if (a != R.pa_snapshot) {
        goto main_pa_changed;
    }
    if (--R.debounce_count != 0) {
        goto main_idle_tick;
    }
    R.pa_changed = (uint8_t)(p3_hal_read_port_a() ^ R.pa_previous);
    if (R.pa_changed & 0x40) {                    /* the Telefix line changed */
        if (R.pa_snapshot & 0x40) {
            if (p3_hal_read_tdr() == 0) {
                R.status_flags |= P3_STATUS_LOCAL;
            }
            else {
                R.status_flags &= (uint8_t)~P3_STATUS_LOCAL;
            }
        }
        else {
            R.status_flags |= P3_STATUS_LOCAL | P3_STATUS_LISTEN_OFF;
        }
    }
    else {
        a = (uint8_t)(R.pa_snapshot & 0x3F);
        if (a != 0) {
            R.key_code = a;
            dispatch_key();
            goto main_loop;
        }
    }
    R.pa_previous = R.pa_snapshot;                /* scan_accept, 0x0175 */
    goto main_idle_tick;
}
