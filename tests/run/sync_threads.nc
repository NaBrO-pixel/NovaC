// core.sync (F-700, D-070) under real concurrency: four POSIX threads
// increment shared counters 100000 times each, through atomic<u64>
// (fetch_add), a compare_exchange loop, and a plain counter guarded by a
// spin_lock. All three must reach exactly 400000. The atomics are `const`
// statics, which are interior-mutable and so in writable memory.
@mode(controlled) module sync_threads;
import core.sync.{atomic, atomic_bool, atomic_ptr, spin_lock, Ordering};
import std.io;

extern "C" c_int pthread_create(u64* t, const c_void* attr, @callconv(c) c_void* fn(c_void*) f, c_void* arg);
extern "C" c_int pthread_join(u64 t, c_void** ret);

constexpr u64 N = 100000;
static const atomic<u64> adds = {};
static const atomic<u32> cas_count = {};
static const spin_lock lock = {};
static u64 guarded = 0;
static const atomic_bool started = {};

extern "C" c_void* worker(c_void* arg) {
    started.store(true, Ordering.release);
    for (u64 i = 0; i < N; i++) {
        adds.fetch_add(1, Ordering.relaxed);
        u32 cur = cas_count.load(Ordering.relaxed);
        while (cas_count.compare_exchange(cur, cur + 1, Ordering.acq_rel, Ordering.relaxed) is err(now)) { cur = now; }
        lock.lock();
        unsafe { guarded = guarded + 1; }
        lock.unlock();
    }
    return arg;
}

int main(void) {
    u64[4] t = {};
    unsafe {
        for (usize i = 0; i < 4; i++)
            if (pthread_create(&mut t[i], null, worker, null) != 0) return 1;
        for (usize i = 0; i < 4; i++) pthread_join(t[i], null);
    }
    i32 x = 7;
    i32 y = 8;
    atomic_ptr<i32> p = {};
    unsafe {
        i32* first = p.swap(&mut x, Ordering.seq_cst);
        bool moved = p.compare_exchange(&mut x, &mut y, Ordering.seq_cst, Ordering.seq_cst) is ok;
        bool stale = p.compare_exchange(&mut x, &mut y, Ordering.seq_cst, Ordering.seq_cst) is err;
        io.println("{} {} {} {}", first == null, moved, stale, *p.load(Ordering.acquire));
    }
    atomic<i8> small = {};
    small.set(127);
    i8 before = small.fetch_add(1, Ordering.relaxed);           // wraps
    u64 g = 0;
    unsafe { g = guarded; }
    io.println("{} {} {} {}", adds.load(Ordering.seq_cst), cas_count.load(Ordering.acquire), g,
               started.load(Ordering.acquire));
    io.println("{} {} {} {}", before, small.get(), lock.is_locked(), lock.try_lock());
    return 0;
}
// STDOUT: true true true 8
// STDOUT: 400000 400000 400000 true
// STDOUT: 127 -128 false true
