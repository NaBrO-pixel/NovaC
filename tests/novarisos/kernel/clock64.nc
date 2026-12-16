// clock64.nc - NovarisOS kernel/clock64.c ported to NovaC: the tick
// counter and time in Linux's units. `static volatile uint64_t ticks`,
// incremented from the timer interrupt, becomes a plain static read and
// written only through volatile_load / volatile_store (D-027).
@mode(kernel) module clock64;

constexpr u64 CLOCK64_HZ = 1000; // include/clock64.h
extern "C" u32 rtc_unix_time();  // include/rtc.h

static u64 ticks = 0;
static u64 boot_epoch = 0;

unsafe u64 load_ticks() { return volatile_load::<u64>(&ticks); }

extern "C" void clock64_tick() {
    // As `ticks++` on a volatile: a load and a store, not an atomic add.
    unsafe { volatile_store::<u64>(&mut ticks, load_ticks() +% 1); }
}

extern "C" u64 clock64_ticks() { unsafe { return load_ticks(); } }

extern "C" void clock64_now(u64* sec, u64* nsec) {
    unsafe {
        u64 t = load_ticks();
        if (sec != null) *sec = t / CLOCK64_HZ;
        if (nsec != null) *nsec = (t % CLOCK64_HZ) * (1000000000 / CLOCK64_HZ);
    }
}

extern "C" void clock64_set_epoch_from_rtc() {
    unsafe {
        // The RTC's time minus the time already elapsed, so realtime is
        // continuous across this call.
        u64 now = u64(rtc_unix_time());
        u64 up = load_ticks() / CLOCK64_HZ;
        boot_epoch = now > up ? now - up : now;
    }
}

extern "C" void clock64_realtime(u64* sec, u64* nsec) {
    unsafe {
        u64 t = load_ticks();
        if (sec != null) *sec = boot_epoch + t / CLOCK64_HZ;
        if (nsec != null) *nsec = (t % CLOCK64_HZ) * (1000000000 / CLOCK64_HZ);
    }
}
