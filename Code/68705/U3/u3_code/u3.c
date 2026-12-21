/*
 * Panel processor firmware as C - see u3.h. Addresses in the comments are the
 * ROM addresses of the routine that the code below translates.
 */
#include "u3.h"
#include "u3_tables.h"

#include <string.h>

u3_ram_t u3_ram;
#define R u3_ram

#define TABLE_DIGIT(x)        ROM(0x0CF8 + (uint8_t)(x))
#define TABLE_CHARACTER(x)    ROM(0x0D22 + (uint8_t)(x))
#define TABLE_MONTH_LENGTH(x) ROM(0x0DDE + (uint8_t)(x))
#define TABLE_MONTH_START(x)  ROM(0x0DEB + (uint8_t)(x))
#define TABLE_HOUR_START(x)   ROM(0x0E1F + (uint8_t)(x))
#define TABLE_MONTH_DAYS(x)   ROM(0x0E37 + (uint8_t)(x))
#define TABLE_DECIMAL(x)      ROM(0x0E44 + (uint8_t)(x))
#define TABLE_RING_BIT(x)     ROM(0x0F0C + (uint8_t)(x))

#define PORT_B_PB5 0x20
#define PORT_B_PB6 0x40

/*
 * Two faults of the ROM can be switched off when this file is compiled. Without the switches the
 * code does what the ROM does, and that is what test_u3_c.py compares.
 *
 *   U3_FIX_YEAR_2000   The year is kept as years since 1900, as in the ROM, but its two digits are
 *                      taken as year modulo 100 where the ROM looks up the whole number in a table of
 *                      100 entries, and a year below 79 read from the clock chip is taken as 20xx.
 *                      Dates are then right up to the end of the ND-100 clock format itself (65535
 *                      half-days after 1 January 1979: 17 September 2068).
 *   U3_FIX_DECEMBER    The software clock goes from 30 November to 1 December.
 */
#ifdef U3_FIX_YEAR_2000
#define YEAR_TWO_DIGITS(year) ((uint8_t)((year) % 100))
#else
#define YEAR_TWO_DIGITS(year) (year)
#endif

#define HALF_DAYS_PER_YEAR 730        /* 0x0080: 02 DA */
#define SECONDS_PER_HOUR   3600       /* 0x0082: 0E 10 */
#define FIRST_YEAR         0x4F       /* 1979, as years since 1900 */

/* The eight pattern bytes of one channel (0x52-0x59). */
typedef uint8_t pattern_t[8];

/* ---- clock chip (MM58274) ------------------------------------------------- */
static uint8_t RtcRead(uint8_t reg)
{
    return (uint8_t)(u3_hal_rtc_read(reg) & 0x0F);
}

static void RtcWrite(uint8_t address_and_value)      /* port A = register in bits 7..4, value in bits 3..0 */
{
    u3_hal_rtc_write((uint8_t)(address_and_value >> 4), (uint8_t)(address_and_value & 0x0F));
}

static uint8_t RtcReadTwoDigits(uint8_t units_reg)   /* tens * 8 + tens * 2 + units */
{
    uint8_t units = RtcRead(units_reg);
    uint8_t tens = RtcRead((uint8_t)(units_reg + 1));
    return (uint8_t)((tens << 3) + (tens << 1) + units);
}

static void ReadClockChip(void)                      /* 0x0AC0 */
{
    do {
        (void)RtcRead(0x0);                          /* clears the chip's "data changed" flag */
        R.leap = (uint8_t)(RtcRead(0xF) >> 2);
        R.year = RtcReadTwoDigits(0xC);
        R.month = RtcReadTwoDigits(0xA);
        R.day = RtcReadTwoDigits(0x8);
        R.hour = RtcReadTwoDigits(0x6);
        R.minute = RtcReadTwoDigits(0x4);
        R.second = RtcReadTwoDigits(0x2);
    } while (RtcRead(0x0) & 0x08);                   /* the time moved while it was read: again */
#ifdef U3_FIX_YEAR_2000
    if (R.year < FIRST_YEAR) {
        R.year = (uint8_t)(R.year + 100);            /* 00-78 on the chip: 2000-2078 */
    }
#endif
}

static void WriteClockChip(void)                     /* 0x09EE */
{
    RtcWrite(0x0F);                                  /* control register: stop */
    RtcWrite(0xF0);
    RtcWrite(0x05);
    RtcWrite((uint8_t)(((R.leap & 0x03) << 2) | 0xF1));   /* leap year counter, 24-hour mode */
    RtcWrite((uint8_t)(TABLE_DECIMAL(YEAR_TWO_DIGITS(R.year) << 1) | 0xD0));
    RtcWrite((uint8_t)(TABLE_DECIMAL((YEAR_TWO_DIGITS(R.year) << 1) + 1) | 0xC0));
    RtcWrite((uint8_t)(TABLE_DECIMAL(R.month << 1) | 0xB0));
    RtcWrite((uint8_t)(TABLE_DECIMAL((R.month << 1) + 1) | 0xA0));
    RtcWrite((uint8_t)(TABLE_DECIMAL(R.day << 1) | 0x90));
    RtcWrite((uint8_t)(TABLE_DECIMAL((R.day << 1) + 1) | 0x80));
    RtcWrite((uint8_t)(TABLE_DECIMAL(R.hour << 1) | 0x70));
    RtcWrite((uint8_t)(TABLE_DECIMAL((R.hour << 1) + 1) | 0x60));
    RtcWrite((uint8_t)(TABLE_DECIMAL(R.minute << 1) | 0x50));
    RtcWrite((uint8_t)(TABLE_DECIMAL((R.minute << 1) + 1) | 0x40));
    RtcWrite((uint8_t)(TABLE_DECIMAL(R.second << 1) | 0x30));
    RtcWrite((uint8_t)(TABLE_DECIMAL(R.second) | 0x20));  /* 0x0AA8: the ROM leaves out the "times 2, plus 1"
                                                              here, so the units of the seconds are wrong */
    RtcWrite(0x01);                                  /* control register: run */
}

/* ---- the four clock bytes of the ND-100 <-> year, month, day, time -------- */
static void ClockBytesToDate(void)                   /* 0x0715 */
{
    uint16_t rest = (uint16_t)((R.clock_bytes[0] << 8) | R.clock_bytes[1]);
    uint16_t length = HALF_DAYS_PER_YEAR;
    uint16_t seconds;

    R.year = R.month = R.day = R.hour = R.minute = R.second = 0;
    R.leap = 3;                                      /* 1979 is the third year after a leap year */
    while (rest >= length) {
        rest = (uint16_t)(rest - length);
        R.year++;
        length = HALF_DAYS_PER_YEAR;
        R.leap++;
        if (R.leap & 0x04) {
            length = HALF_DAYS_PER_YEAR + 2;
            R.leap = 0;
        }
    }
    R.year = (uint8_t)(R.year + FIRST_YEAR);
    R.month = 1;
    length = 62;                                     /* January */
    while (rest >= length) {
        rest = (uint16_t)(rest - length);
        R.month++;
        length = TABLE_MONTH_LENGTH(R.month);
        if (R.month == 2 && R.leap == 0) {
            length = (uint8_t)(length + 2);
        }
    }
    if (rest & 1) {
        R.hour = 12;                                 /* second half of the day */
    }
    R.day = (uint8_t)(((rest & 0xFF) >> 1) + 1);

    seconds = (uint16_t)((R.clock_bytes[2] << 8) | R.clock_bytes[3]);
    while (seconds >= SECONDS_PER_HOUR) {
        seconds = (uint16_t)(seconds - SECONDS_PER_HOUR);
        R.hour++;
    }
    while (seconds >= 60) {
        seconds = (uint16_t)(seconds - 60);
        R.minute++;
    }
    R.second = (uint8_t)seconds;
}

static void DateToClockBytes(void)                   /* 0x0803 */
{
    uint16_t half_days = 0;
    uint16_t length = HALF_DAYS_PER_YEAR;
    uint16_t seconds;
    uint16_t minute_value = 60;
    uint8_t count = 0;
    uint8_t index;
    uint8_t hour;
    uint8_t minute;
    int bit;

    R.year = (uint8_t)(R.year - FIRST_YEAR);
    R.leap = 3;
    for (;;) {
        count++;
        if (count > R.year) {
            break;
        }
        if (count == 0) {
            break;      /* NOT IN THE ROM: with a year of 78 from the clock chip (R.year = 255 here)
                           the ROM never leaves this loop. This code gives up after 255 years. */
        }
        half_days = (uint16_t)(half_days + length);
        length = HALF_DAYS_PER_YEAR;
        R.leap++;
        if (R.leap & 0x04) {
            length = HALF_DAYS_PER_YEAR + 2;
            R.leap = 0;
        }
    }
    index = R.month;
    if (R.leap == 0) {
        index = (uint8_t)(index + 13);               /* the leap-year half of the table */
    }
    index = (uint8_t)(index << 1);
    half_days = (uint16_t)(half_days + ((TABLE_MONTH_START(index) << 8) | TABLE_MONTH_START(index + 1)));
    half_days = (uint16_t)(half_days + (uint8_t)((R.day - 1) << 1));
    R.clock_bytes[0] = (uint8_t)(half_days >> 8);
    R.clock_bytes[1] = (uint8_t)half_days;

    hour = R.hour;
    if (hour >= 12) {
        hour = (uint8_t)(hour - 12);
        R.clock_bytes[1]++;
        if (R.clock_bytes[1] == 0) {
            R.clock_bytes[0]++;
        }
    }
    index = (uint8_t)(hour << 1);
    seconds = (uint16_t)((TABLE_HOUR_START(index) << 8) | TABLE_HOUR_START(index + 1));
    minute = R.minute;
    for (bit = 0; bit < 6; bit++) {                  /* minutes times 60, six bits of the minutes */
        if (minute & 1) {
            seconds = (uint16_t)(seconds + minute_value);
        }
        minute >>= 1;
        minute_value = (uint16_t)(minute_value << 1);
    }
    seconds = (uint16_t)(seconds + R.second);
    R.clock_bytes[2] = (uint8_t)(seconds >> 8);
    R.clock_bytes[3] = (uint8_t)seconds;
    R.year = (uint8_t)(R.year + FIRST_YEAR);
}

/* ---- timer interrupt ------------------------------------------------------- */
static void SampleStatus(void)                       /* 0x09D4 */
{
    uint8_t port_d = u3_hal_status();

    R.port_d_sample = port_d;
    R.status = (uint8_t)((port_d & (U3_STATUS_IONI | U3_STATUS_PONI)) << 2);
    if (port_d & U3_STATUS_PONI) {                   /* the ring only means something with paging on */
        R.status |= TABLE_RING_BIT(port_d & U3_STATUS_RING);
    }
}

static void HoldStatus(void)                         /* 0x06B2 */
{
    /* keep what was seen lately, drop what the oldest history group still holds */
    R.status = (uint8_t)(((uint8_t)~R.history[17] & R.history[2]) | R.status);
    R.history[2] = R.status;
}

static uint8_t BarCode(uint8_t *count)               /* 0x098D / 0x099E */
{
    uint8_t value = *count;

    if (value != 0) {
        value >>= 1;
        *count = value;                              /* half of it is carried into the next window */
        value = (uint8_t)((value >> 4) + 1);
    }
    return (uint8_t)(value + 0x21);                  /* character codes 0x21 ..: the bar with 0, 1, 2 .. elements */
}

static void CountBars(void)                          /* 0x0985 */
{
    R.bar_ticks--;
    if (R.bar_ticks == 0) {
        R.bar_ticks = 0x80;
        R.character[1] = BarCode(&R.hit_count);
        R.character[0] = BarCode(&R.busy_count);
    }
    if (u3_hal_status() & U3_STATUS_LHIT) {
        R.hit_count++;
    }
    if (!(u3_hal_status() & U3_STATUS_LEV0)) {
        R.busy_count++;
    }
}

static void ShiftHistory(void)                       /* 0x0948 */
{
    int index;

    for (index = 17; index >= 3; index--) {
        R.history[index] = R.history[index - 3];
    }
}

static void ClockSecond(void)                        /* 0x08F9 */
{
    uint8_t days;

    R.second++;
    if (60 > R.second) {
        return;
    }
    R.second = 0;
    R.minute++;
    if (60 > R.minute) {
        return;
    }
    R.minute = 0;
    R.hour++;
    if (24 > R.hour) {
        return;
    }
    R.hour = 0;
    days = TABLE_MONTH_DAYS(R.month);
    if (days == 28 && R.leap == 0) {
        days++;
    }
    R.day++;
    if (days >= R.day) {
        return;
    }
    R.day = 1;
    R.month++;
#ifdef U3_FIX_DECEMBER
    if (12 >= R.month) {
        return;
    }
#else
    if (12 > R.month) {                              /* 0x0933, as in the ROM: after November comes */
        return;                                      /* January of the next year (see U3-COMPLETE.MD) */
    }
#endif
    R.month = 1;
    R.year++;
    R.leap++;
    if (R.leap > 3) {
        R.leap = 0;
    }
}

void u3_timer_tick(void)                             /* 0x08C8 */
{
    SampleStatus();
    HoldStatus();
    if (R.mode & U3_MODE_STATISTICS) {
        CountBars();
    }
    R.history_ticks--;
    if (R.history_ticks == 0) {
        ShiftHistory();
        R.history_ticks = 16;
    }
    R.half_second_ticks--;
    if (R.half_second_ticks == 0) {
        R.half_second_ticks = 200;
        R.half_seconds--;
        if (R.half_seconds == 0) {
            R.half_seconds = 2;
            ClockSecond();
        }
    }
}

/* ---- commands ---------------------------------------------------------------- */
static void DecodeField(void)                        /* 0x066B */
{
    uint8_t top = (R.mode & U3_MODE_WIDE) ? R.data[2] : 0;
    uint32_t value = ((uint32_t)top << 16) | ((uint32_t)R.data[3] << 8) | R.data[4];
    uint16_t one_bit;

    value = (R.shift >= 24) ? 0 : (value >> R.shift);    /* shift is at most 63 */
    one_bit = (uint16_t)(1u << (value & 0x0F));
    R.data[3] = (uint8_t)(one_bit >> 8);
    R.data[4] = (uint8_t)one_bit;
}

static void MixWithHistory(int index)                /* 0x0694, index 0 = high byte, 1 = low byte */
{
    uint8_t oldest = R.history[15 + index];          /* 0x6D, 0x6E */
    uint8_t newest = R.history[index];               /* 0x5E, 0x5F */
    uint8_t glow = 0;
    uint8_t value = R.data[3 + index];

    if (R.format & U3_FORMAT_AFTERGLOW) {
        glow = (uint8_t)((uint8_t)~oldest & newest);
    }
    if (R.format & U3_FORMAT_HOLD) {
        value = (uint8_t)(((uint8_t)~oldest | newest) & value);
    }
    value |= glow;
    R.history[index] = value;
    R.data[3 + index] = value;
}

static void AfterDisplayCommand(void)                /* 0x04ED */
{
    if (R.format & U3_FORMAT_DECODED) {
        DecodeField();
    }
    MixWithHistory(0);
    MixWithHistory(1);
}

static void CommandExamine(void)                     /* 0x051B, command 0 */
{
    R.data[0] = u3_hal_fifo_read();
    R.data[2] = u3_hal_fifo_read();
    R.data[1] = u3_hal_fifo_read();
    R.data[4] = u3_hal_fifo_read();
    R.data[3] = u3_hal_fifo_read();
    R.mode &= (uint8_t)~(U3_MODE_STATISTICS | U3_MODE_WIDE | U3_MODE_LABELLED);
    R.character[0] = 'P';
    if (R.config & 0x04) {                           /* "PT" and a number from the config byte */
        uint8_t number = (uint8_t)(((R.config & 0x18) >> 1) | (R.config & 0x03));

        R.character[1] = 'T';
        R.character[3] = (number < 8) ? (uint8_t)(number + '0') : number;
        R.character[2] = 0;
    } else {
        R.character[1] = 'E';
        R.character[2] = 'X';
        R.character[3] = 'M';
    }
}

static void CommandTwoNumbers(void)                  /* 0x0575, command 1 */
{
    R.data[4] = u3_hal_fifo_read();
    R.data[3] = u3_hal_fifo_read();
    R.data[2] = u3_hal_fifo_read();
    R.data[1] = u3_hal_fifo_read();
    R.data[0] = 0;
    R.mode |= U3_MODE_LABELLED;
    R.mode &= (uint8_t)~(U3_MODE_STATISTICS | U3_MODE_WIDE);
}

static void CommandStatistics(void)                  /* 0x0594, command 2 */
{
    R.data[4] = u3_hal_fifo_read();                  /* the active levels, low byte first */
    R.data[3] = u3_hal_fifo_read();
    R.mode |= U3_MODE_STATISTICS;
    R.mode &= (uint8_t)~(U3_MODE_LABELLED | U3_MODE_WIDE);
    R.format = U3_FORMAT_AFTERGLOW;
    R.shift = 0;
    R.character[2] = (uint8_t)((R.status & 0x0F) + 0x10);          /* ring */
    R.character[3] = (uint8_t)(((R.status & 0x30) >> 4) + 0x3A);   /* interrupt system and paging */
}

static void CommandWideNumber(void)                  /* 0x05C3, command 3 */
{
    R.mode |= U3_MODE_WIDE;
    R.mode &= (uint8_t)~(U3_MODE_STATISTICS | U3_MODE_LABELLED);
    R.data[2] = u3_hal_fifo_read();
    R.data[1] = 0;
    R.data[0] = 0;
    R.data[4] = u3_hal_fifo_read();
    R.data[3] = u3_hal_fifo_read();
}

static void CommandFixedLabel(void)                  /* 0x05DF, command 4 */
{
    uint8_t select = u3_hal_fifo_read();
    uint8_t index = (uint8_t)((select & 0x03) << 1);

    R.character[3] = ROM(0x0D12 + index);
    R.character[2] = ROM(0x0D12 + index + 1);
    index = (uint8_t)((select & 0x18) >> 2);
    R.character[1] = ROM(0x0D1A + index);
    R.character[0] = ROM(0x0D1A + index + 1);
}

static void CommandConfig(void)                      /* 0x0608, command 5 */
{
    R.config = u3_hal_fifo_read();
}

static void CommandText(void)                        /* 0x0610, command 6 */
{
    R.character[1] = u3_hal_fifo_read();
    R.character[0] = u3_hal_fifo_read();
    R.character[3] = u3_hal_fifo_read();
    R.character[2] = u3_hal_fifo_read();
}

static int CommandFormat(void)                       /* 0x0627, command 7; 0 = the chip restarted */
{
    uint8_t kind;

    R.format = u3_hal_fifo_read();
    R.shift = u3_hal_fifo_read();
    kind = R.shift & 0xF0;
    if (kind == 0x40) {
        u3_reset();                                  /* 0x0637: JMP 0x0110 */
        return 0;
    }
    R.mode &= (uint8_t)~U3_MODE_DATE;
    if (kind == 0x10) {
        R.mode |= U3_MODE_DATE;
    }
    R.shift = (uint8_t)(((R.shift << 2) | (R.format >> 6)) & 0x3F);
    R.format &= 0x3F;
    return 1;
}

static void ClockCommand(void)                       /* 0x06BE */
{
    uint8_t command = R.command;
    uint8_t value;

    R.command = command & 0x07;
    R.port_c = (uint8_t)((R.port_c & 0xF8) | R.command);
    if (!(command & U3_COMMAND_CLOCK)) {
        return;                                      /* 0-3: nothing more, and no further byte is taken */
    }
    R.port_b &= (uint8_t)~PORT_B_PB5;
    R.command = (uint8_t)((command & 0x03) ^ 0x03);  /* which of the four clock bytes */
    if (command & U3_COMMAND_READ) {                 /* 0x06FA */
        R.port_b |= PORT_B_PB6;
        (void)u3_hal_fifo_read();
        if (R.command == 3) {                        /* the first byte asked for: take the time from the chip */
            ReadClockChip();
            DateToClockBytes();
        }
        u3_hal_answer(R.clock_bytes[R.command]);
        R.port_b |= PORT_B_PB5;
    } else {                                         /* 0x06E1 */
        R.port_b &= (uint8_t)~PORT_B_PB6;
        value = u3_hal_fifo_read();
        R.clock_bytes[R.command] = value;
        u3_hal_answer(value);
        R.port_b |= PORT_B_PB5;
        if (R.command == 0) {                        /* the last byte written: set the clock */
            ClockBytesToDate();
            WriteClockChip();
        }
    }
}

static int TakeCommand(void)                         /* 0x04D8; 0 = the chip restarted */
{
    R.command = u3_hal_fifo_read();
    if (!(R.command & U3_COMMAND_DISPLAY)) {
        ClockCommand();
        return 1;
    }
    switch (R.command & 0x07) {
    case 0: CommandExamine(); break;
    case 1: CommandTwoNumbers(); break;
    case 2: CommandStatistics(); break;
    case 3: CommandWideNumber(); break;
    case 4: CommandFixedLabel(); break;
    case 5: CommandConfig(); break;
    case 6: CommandText(); break;
    default:
        if (!CommandFormat()) {
            return 0;
        }
        break;
    }
    AfterDisplayCommand();
    return 1;
}

/* ---- the picture -------------------------------------------------------------- */
static uint8_t Octal(uint8_t value)
{
    return TABLE_DIGIT((value & 0x07) + 0x10);
}

static uint8_t Decimal(uint8_t index)                /* index = 2 * n for the tens, 2 * n + 1 for the units */
{
    return TABLE_DIGIT(TABLE_DECIMAL(index) + 0x10);
}

static void BlankLeadingZeros(pattern_t digit, int first)    /* 0x028B, 0x03EB, 0x042B */
{
    int index = first;

    while (digit[index] == 0x77) {                   /* the pattern of "0" */
        digit[index] = 0;
        index++;
        if (index == 7) {
            break;                                   /* the last digit always stays */
        }
    }
}

static void TwoBitsPerPlace(pattern_t digit, uint8_t high, uint8_t low)     /* 0x02AA, 0x043C */
{
    int index;

    for (index = 3; index >= 0; index--) {
        digit[4 + index] = TABLE_DIGIT((low & 0x03) + 4);
        low >>= 2;
    }
    for (index = 3; index >= 0; index--) {
        digit[index] = TABLE_DIGIT((high & 0x03) + 4);
        high >>= 2;
    }
}

static void Characters(pattern_t pattern)            /* 0x01B4: channel 1 */
{
    int position;

    for (position = 0; position < 4; position++) {
        uint8_t index = (uint8_t)(R.character[position] << 1);

        pattern[2 * position + 1] = TABLE_CHARACTER(index);          /* high byte */
        pattern[2 * position] = TABLE_CHARACTER(index + 1);          /* low byte */
    }
}

static void DayAndTime(pattern_t digit)              /* 0x02E7 */
{
    const uint8_t value[4] = { R.day, R.hour, R.minute, R.second };
    int index;

    for (index = 0; index < 4; index++) {
        digit[2 * index] = Decimal((uint8_t)(value[index] << 1));
        digit[2 * index + 1] = Decimal((uint8_t)((value[index] << 1) + 1));
    }
    digit[7] |= 0x80;                                /* decimal points: flags for the operator panel */
    digit[5] |= 0x80;
    digit[3] |= 0x80;
}

static void YearAndMonth(pattern_t digit)            /* 0x0323 */
{
#ifdef U3_FIX_YEAR_2000
    if (R.year >= FIRST_YEAR && R.year < 100) {
#else
    if (R.year >= FIRST_YEAR) {
#endif
        digit[0] = 0x11;                             /* "1" */
        digit[1] = 0x3F;                             /* "9" */
    } else {
        digit[0] = 0x6B;                             /* "2" */
        digit[1] = 0x77;                             /* "0" */
    }
    digit[2] = Decimal((uint8_t)(YEAR_TWO_DIGITS(R.year) << 1));
    digit[3] = Decimal((uint8_t)((YEAR_TWO_DIGITS(R.year) << 1) + 1));
    digit[4] = 0;
    digit[5] = 0x80;
    digit[6] = Decimal((uint8_t)(R.month << 1));
    digit[7] = Decimal((uint8_t)((R.month << 1) + 1));
}

static void UpperDigits(pattern_t digit)             /* 0x01ED: channel 2 */
{
    if (R.mode & U3_MODE_STATISTICS) {
        if (R.mode & U3_MODE_DATE) {
            YearAndMonth(digit);
        } else {
            DayAndTime(digit);
        }
        return;
    }
    if (R.format & (U3_FORMAT_DECODED | U3_FORMAT_BINARY)) {
        TwoBitsPerPlace(digit, R.data[1], R.data[2]);
        return;
    }
    if (R.mode & U3_MODE_WIDE) {                     /* 0x0205: two dashes, the number is on the lower digits */
        memset(digit, 0, 8);
        digit[3] = 0x08;
        digit[4] = 0x08;
        return;
    }
    /* 0x0213: data[0..2] as eight octal digits */
    digit[7] = Octal(R.data[2]);
    digit[6] = Octal((uint8_t)(R.data[2] >> 3));
    digit[5] = Octal((uint8_t)((R.data[1] << 2) | (R.data[2] >> 6)));
    digit[4] = Octal((uint8_t)(R.data[1] >> 1));
    digit[3] = Octal((uint8_t)(R.data[1] >> 4));
    digit[2] = Octal((uint8_t)((R.data[0] << 1) | (R.data[1] >> 7)));
    digit[1] = Octal((uint8_t)(R.data[0] >> 2));
    digit[0] = Octal((uint8_t)(R.data[0] >> 5));
    BlankLeadingZeros(digit, 0);
    if (R.mode & U3_MODE_LABELLED) {                 /* 0x029F: two marks that the operator panel knows */
        digit[0] = 0x4F;
        digit[1] = 0x66;
        digit[3] |= 0x80;
    }
}

static void LowerDigits(pattern_t digit)             /* 0x037B: channel 3 */
{
    if ((R.mode & U3_MODE_STATISTICS) || (R.format & (U3_FORMAT_DECODED | U3_FORMAT_BINARY))) {
        TwoBitsPerPlace(digit, R.data[3], R.data[4]);
        return;
    }
    digit[7] = Octal(R.data[4]);
    digit[6] = Octal((uint8_t)(R.data[4] >> 3));
    digit[5] = Octal((uint8_t)((R.data[3] << 2) | (R.data[4] >> 6)));
    digit[4] = Octal((uint8_t)(R.data[3] >> 1));
    digit[3] = Octal((uint8_t)(R.data[3] >> 4));
    if (R.mode & U3_MODE_WIDE) {                     /* 0x03FD: 24 bits */
        digit[2] = Octal((uint8_t)((R.data[2] << 1) | (R.data[3] >> 7)));
        digit[1] = Octal((uint8_t)(R.data[2] >> 2));
        digit[0] = Octal((uint8_t)(R.data[2] >> 5));
        BlankLeadingZeros(digit, 0);
    } else {                                         /* 0x03D9: 16 bits */
        digit[2] = TABLE_DIGIT(((R.data[3] >> 7) & 0x01) + 0x10);
        digit[1] = 0;
        digit[0] = 0;
        BlankLeadingZeros(digit, 2);
    }
}

static void SendFrame(void)                          /* 0x0164-0x01A1 */
{
    uint8_t frame[U3_FRAME_BYTES];

    Characters(&frame[0]);
    UpperDigits(&frame[8]);
    LowerDigits(&frame[16]);
    R.port_b &= (uint8_t)~PORT_B_PB5;
    u3_hal_frame(frame);                             /* 0x04A7: 64 clocks on PC7, data on PC6, PC5, PC4 */
}

/* ---- reset and main loop ---------------------------------------------------- */
void u3_reset(void)                                  /* 0x0110 */
{
    memset(&R, 0, sizeof R);
    R.history_ticks = 16;
    R.half_second_ticks = 200;
    R.half_seconds = 2;
    R.bar_ticks = 0x80;
    R.port_b = 0x2F;
    R.port_c = 0xF8;
    ReadClockChip();
}

int u3_poll(void)                                    /* 0x014E */
{
    int frames = 0;

    while (u3_hal_fifo_not_empty()) {
        if (TakeCommand()) {
            SendFrame();
            frames++;
        }
    }
    return frames;
}
