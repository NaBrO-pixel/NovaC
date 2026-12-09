// constexpr functions (Phase 6, D-059): evaluated at compile time where
// their arguments are constant, and callable at run time otherwise.
@mode(controlled) module constexpr_fns;
extern "C" c_int printf(const c_char* fmt, ...);

constexpr u64 fact(u64 n) {
    if (n <= 1) { return 1; }
    return n * fact(n - 1);
}

constexpr u32 align_up(u32 v, u32 a) { return (v + a - 1) & ~(a - 1); }

constexpr i32 fib(i32 n) {
    i32 a = 0, b = 1;
    for (i32 i = 0; i < n; i++) {
        i32 t = a + b;
        a = b;
        b = t;
    }
    return a;
}

constexpr u32 popcount(u32 x) {
    u32 n = 0;
    while (x != 0) {
        n += x & 1;
        x >>= 1;
    }
    return n;
}

constexpr bool is_pow2(u64 x) { return x != 0 && (x & (x - 1)) == 0; }

constexpr f64 lerp(f64 a, f64 b, f64 t) { return a + (b - a) * t; }

enum Mode : u8 { SLOW = 1, FAST = 2 }
constexpr i32 cost(Mode m) { return m == Mode.FAST ? 10 : 100; }

@overflow(wrap)
constexpr u8 hash(u8 x) { return x * 31 + 7; }

constexpr u64 F10 = fact(10);
constexpr u32 PAGE = align_up(4000, 4096);
static const i32[4] FIBS = {fib(1), fib(2), fib(10), fib(20)};
constexpr i32 TABLE_LEN = fib(6);

static i32[usize(fib(7))] table = {};

i32 main() {
    i32 n = 12;
    u8 h = 200;
    u64 k = 10;
    unsafe {
        printf(c"%llu %u %d %d %d\n", F10, PAGE, FIBS[2], FIBS[3], TABLE_LEN);
        printf(c"%zu %u %d\n", sizeof(table) / 4, popcount(0xF0F0u32), i32(is_pow2(4096)));
        printf(c"%d %d %.2f %d %d\n", fib(n), cost(Mode.SLOW), lerp(1.0, 3.0, 0.25), i32(hash(200)), i32(hash(h)));
        printf(c"%llu\n", fact(k));
    }
    return 0;
}
// STDOUT: 3628800 4096 55 6765 8
// STDOUT: 13 8 1
// STDOUT: 144 100 1.50 63 63
// STDOUT: 3628800
