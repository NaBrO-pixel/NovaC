// rtc.nc - NovarisOS kernel/rtc.c ported to NovaC: the CMOS real-time
// clock, read twice until two reads agree. The same symbols and
// rtc_time_t layout as the C file (include/rtc.h).
@mode(kernel) module rtc;

constexpr u8 CMOS_ADDRESS_PORT = 0x70;
constexpr u8 CMOS_DATA_PORT = 0x71;
constexpr u8 CMOS_SECOND = 0x00;
constexpr u8 CMOS_MINUTE = 0x02;
constexpr u8 CMOS_HOUR = 0x04;
constexpr u8 CMOS_WEEKDAY = 0x06;
constexpr u8 CMOS_DAY = 0x07;
constexpr u8 CMOS_MONTH = 0x08;
constexpr u8 CMOS_YEAR = 0x09;
constexpr u8 CMOS_STATUS_A = 0x0A;
constexpr u8 CMOS_STATUS_B = 0x0B;

// include/rtc.h
struct rtc_time_t {
    u16 year;   // full year, e.g. 2026
    u8 month;   // 1-12
    u8 day;     // 1-31
    u8 hour;    // 0-23
    u8 minute;
    u8 second;
    u8 weekday; // 0 = Sunday
}

// include/io.h
unsafe void outb(u16 port, u8 val) {
    asm volatile ("outb %0, %1" : : "a"(val), "Nd"(port));
}
unsafe u8 inb(u16 port) {
    u8 ret = 0;
    asm volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

// Bit 7 of the index port disables NMI during the read, so an NMI cannot
// land between the index write and the data read.
u8 cmos_read(u8 reg) {
    unsafe {
        outb(u16(CMOS_ADDRESS_PORT), 0x80 | reg);
        return inb(u16(CMOS_DATA_PORT));
    }
}

bool update_in_progress() { return (cmos_read(CMOS_STATUS_A) & 0x80) != 0; }

u8 from_bcd(u8 value) { return (value & 0x0F) + (value >> 4) * 10; }

extern "C" void rtc_read(rtc_time_t* out) {
    rtc_time_t first = {};
    // Read twice and require agreement: the clock can tick between the
    // register reads, and 10:59:59 could be sampled as 10:59:00.
    while (true) {
        while (update_in_progress()) { }
        first.second = cmos_read(CMOS_SECOND);
        first.minute = cmos_read(CMOS_MINUTE);
        first.hour = cmos_read(CMOS_HOUR);
        first.weekday = cmos_read(CMOS_WEEKDAY);
        first.day = cmos_read(CMOS_DAY);
        first.month = cmos_read(CMOS_MONTH);
        first.year = u16(cmos_read(CMOS_YEAR));
        while (update_in_progress()) { }
        if (first.second == cmos_read(CMOS_SECOND) && first.minute == cmos_read(CMOS_MINUTE) &&
            first.hour == cmos_read(CMOS_HOUR) && first.day == cmos_read(CMOS_DAY) &&
            first.month == cmos_read(CMOS_MONTH) && first.year == u16(cmos_read(CMOS_YEAR))) {
            break;
        }
    }
    u8 status_b = cmos_read(CMOS_STATUS_B);
    // Bit 2 clear: BCD values; bit 1 clear: 12-hour time, bit 7 of the
    // hour is the PM flag.
    bool pm = false;
    if ((status_b & 0x02) == 0 && (first.hour & 0x80) != 0) {
        pm = true;
        first.hour &= 0x7F;
    }
    if ((status_b & 0x04) == 0) {
        first.second = from_bcd(first.second);
        first.minute = from_bcd(first.minute);
        first.hour = from_bcd(first.hour);
        first.weekday = from_bcd(first.weekday);
        first.day = from_bcd(first.day);
        first.month = from_bcd(first.month);
        first.year = u16(from_bcd(truncate::<u8>(first.year)));
    }
    if ((status_b & 0x02) == 0) {
        if (pm && first.hour < 12) first.hour = first.hour + 12;
        if (!pm && first.hour == 12) first.hour = 0;
    }
    // Two-digit year, no reliable century register: 70-99 is 19xx.
    unsafe {
        out->year = first.year >= 70 ? 1900 + first.year : 2000 + first.year;
        out->month = first.month != 0 ? first.month : 1;
        out->day = first.day != 0 ? first.day : 1;
        out->hour = first.hour;
        out->minute = first.minute;
        out->second = first.second;
        out->weekday = first.weekday != 0 ? first.weekday - 1 : 0;
    }
}

// Days from civil, the era-based formulation: the year starts in March,
// so the leap day is its last day.
extern "C" i32 rtc_days_from_civil(i32 year, u32 month, u32 day) {
    if (month <= 2) year -= 1;
    i32 era = (year >= 0 ? year : year - 399) / 400;
    u32 yoe = u32(year - era * 400);                            // 0..399
    u32 doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1; // 0..365
    u32 doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;            // 0..146096
    return era * 146097 + i32(doe) - 719468;                    // 1970-01-01 is day 0
}

extern "C" u32 rtc_unix_time() {
    rtc_time_t t = {};
    rtc_read(&mut t);
    i32 days = rtc_days_from_civil(i32(t.year), u32(t.month), u32(t.day));
    // The C file's (uint32_t)days wraps for dates before 1970.
    return bitcast::<u32>(days) *% 86400 +% u32(t.hour) * 3600 + u32(t.minute) * 60 + u32(t.second);
}
