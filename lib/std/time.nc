// std.time (F-507, D-087): clocks, for hosted Linux targets.
//
//     import std.time;
//     u64 t0 = time.monotonic_ns();
//     work();
//     u64 spent = time.monotonic_ns() - t0;
@mode(controlled) module std.time;
import std.sys;

constexpr i32 CLOCK_REALTIME = 0;
constexpr i32 CLOCK_MONOTONIC = 1;

u64 read(i32 clock) { return u64(sys.clock_ns(clock)); }

// Nanoseconds from an arbitrary fixed point; never goes backwards. For
// measuring intervals.
public u64 monotonic_ns() { return read(CLOCK_MONOTONIC); }

// Nanoseconds since 1970-01-01 00:00:00 UTC (wall-clock time; can jump).
public u64 unix_ns() { return read(CLOCK_REALTIME); }
