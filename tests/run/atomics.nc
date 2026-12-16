// The atomic builtins (F-700, D-070), single-threaded: each returns the old
// value, CAS succeeds only when the expected value matches, and fences are
// safe. The multi-threaded behaviour is tested with core.sync (sync_*.nc).
@mode(controlled) module atomics;
import std.io;

static u64 counter = 0;

int main(void) {
    u32 x = 5;
    i64 y = -3;
    u8 b = 0;
    u64 old = 0;
    unsafe {
        u32* px = &mut x;
        atomic_store::<u32>(px, 10, release);
        u32 a = atomic_load::<u32>(px, acquire);
        u32 s = atomic_swap::<u32>(px, 7, acq_rel);
        u32 f = atomic_fetch_add::<u32>(px, 3, seq_cst);   // 7 -> 10
        u32 g = atomic_fetch_sub::<u32>(px, 4, relaxed);   // 10 -> 6
        u32 h = atomic_fetch_or::<u32>(px, 9, relaxed);    // 6 -> 15
        u32 i = atomic_fetch_and::<u32>(px, 12, relaxed);  // 15 -> 12
        u32 j = atomic_fetch_xor::<u32>(px, 5, relaxed);   // 12 -> 9
        io.println("{} {} {} {} {} {} {} {}", a, s, f, g, h, i, j, x);
        i64 c1 = atomic_cas::<i64>(&mut y, -3, 40, seq_cst, relaxed);  // succeeds
        i64 c2 = atomic_cas::<i64>(&mut y, -3, 50, acq_rel, acquire);  // fails: y is 40
        io.println("{} {} {}", c1, c2, y);
        u8 o = atomic_fetch_add::<u8>(&mut b, 255, relaxed);
        u8 w = atomic_fetch_add::<u8>(&mut b, 2, relaxed);              // wraps
        io.println("{} {} {}", o, w, b);
        for (u32 k = 0; k < 5; k += 1) old = atomic_fetch_add::<u64>(&mut counter, 2, relaxed);
        i32* p = null;
        i32 z = 1;
        i32* q = atomic_swap::<i32*>(&mut p, &mut z, seq_cst);
        i32* r = atomic_load::<i32*>(&p, relaxed);
        io.println("{} {} {} {}", old, atomic_load::<u64>(&counter, seq_cst), q == null, *r);
    }
    fence(seq_cst);
    fence(acquire);
    compiler_fence(release);
    return 0;
}
// STDOUT: 10 10 7 10 6 15 12 9
// STDOUT: -3 40 40
// STDOUT: 0 255 1
// STDOUT: 8 10 true 1
