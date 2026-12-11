// The atomic builtins (F-700, D-070): orderings are fixed at compile time and
// must suit the operation (E4050); T is an integer or a raw pointer, and only
// an integer for arithmetic (E4007); everything but fences is unsafe (E6003).
@mode(controlled) module atomics_bad;
struct S { i32 a; }
static u32 n = 0;
void f(u32* p, bool* b, S* s, f64* d, u8** pp, u32 dyn) {
    u32 x = atomic_load::<u32>(p, relaxed);                    // ERROR E6003
    fence(seq_cst);
    compiler_fence(acq_rel);
    unsafe {
        x = atomic_load::<u32>(p, release);                    // ERROR E4050
        x = atomic_load::<u32>(p, acq_rel);                    // ERROR E4050
        atomic_store::<u32>(p, 1, acquire);                    // ERROR E4050
        x = atomic_cas::<u32>(p, 1, 2, seq_cst, release);      // ERROR E4050
        x = atomic_load::<u32>(p, dyn);                        // ERROR E4050
        x = atomic_load::<u32>(p, consume);                    // ERROR E4050
        bool y = atomic_load::<bool>(b, relaxed);              // ERROR E4007
        S z = atomic_load::<S>(s, relaxed);                    // ERROR E4007
        f64 w = atomic_fetch_add::<f64>(d, 1.0, relaxed);      // ERROR E4007
        u8* q = atomic_fetch_add::<u8*>(pp, null, relaxed);    // ERROR E4007
        u8* r = atomic_swap::<u8*>(pp, null, relaxed);
        x = atomic_load(p, relaxed);                           // ERROR E4002
        x = atomic_load::<u32>(p);                             // ERROR E4002
        x = atomic_load::<u32>(&n, relaxed);
        atomic_store::<u32>(&n, 1, relaxed);                   // ERROR E4001
        atomic_store::<u32>(p, -1, relaxed);                   // ERROR E4041
    }
    fence(relaxed);                                            // ERROR E4050
    fence::<u32>(seq_cst);                                     // ERROR E4002
}
