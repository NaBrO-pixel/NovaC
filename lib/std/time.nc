// std.time (F-507, D-087): clocks, for hosted Linux targets.
//
//     import std.time;
//     u64 t0 = time.monotonic_ns();
//     work();
//     u64 spent = time.monotonic_ns() - t0;
@mode(controlled) module std.time;

struct timespec { i64 sec; i64 nsec; }
extern "C" c_int clock_gettime(c_int clock, timespec* ts);

constexpr c_int CLOCK_REALTIME = 0;
constexpr c_int CLOCK_MONOTONIC = 1;

u64 read(c_int clock) {
    timespec ts = {0, 0};
    timespec* p = &mut ts;
    unsafe {
        if (clock_gettime(clock, p) != 0) { panic("clock_gettime failed"); }
    }
    return u64(ts.sec) * 1000000000 + u64(ts.nsec);
}

// Nanoseconds from an arbitrary fixed point; never goes backwards. For
// measuring intervals.
public u64 monotonic_ns() { return read(CLOCK_MONOTONIC); }

// Nanoseconds since 1970-01-01 00:00:00 UTC (wall-clock time; can jump).
public u64 unix_ns() { return read(CLOCK_REALTIME); }
