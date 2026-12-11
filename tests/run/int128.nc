// i128 and u128 (F-805, D-076): literals past 64 bits, checked and
// wrapping arithmetic, shifts, division, conversions to and from narrower
// integers and f64, constant folding, and formatting in decimal and hex.
module int128;
import std.io;

constexpr u128 U128_MAX = 340282366920938463463374607431768211455;
constexpr i128 I128_MIN = -170141183460469231731687303715884105728;
constexpr u128 FOLDED = (1 << 100) +% (U128_MAX >> 120); // folded at compile time
constexpr i128 sq(i128 x) { return x * x; }

struct Wide { u8 tag; u128 v; }

u128 mul_full(u64 a, u64 b) { return u128(a) * u128(b); }
i128 neg(i128 x) { return -x; }

int main(void) {
    io.println("{} {}", U128_MAX, I128_MIN);
    io.println("{:x} {:X}", U128_MAX, u128(0xDEADBEEF) << 96);
    io.println("{}", mul_full(18446744073709551615, 18446744073709551615));
    io.println("{} {}", FOLDED, sq(10000000000000000000));
    i128 a = i128(1) << 100;
    io.println("{} {} {}", a / 7, a % 7, neg(a) / 7);
    io.println("{} {}", -a >> 90, u128(a) >> 99);
    u128 w = U128_MAX;
    w = w +% 2;
    io.println("{} {}", w, u128(0) -% 1 == U128_MAX);
    i64 small = -42;
    i128 widened = small;        // i64 -> i128 widens implicitly
    u128 uw = u64(7);            // u64 -> u128 too
    io.println("{} {} {}", widened, uw, i64(widened) == small);
    f64 d = 1.0e30;
    i128 fi = i128(d);
    io.println("{} {}", fi, f64(fi) == d);
    io.println("{}", u64(u128(1) << 63));
    Wide x = {.tag = 1, .v = U128_MAX};
    io.println("{} {} {}", sizeof(Wide), alignof(u128), x.v == U128_MAX);
    io.println("{}", a > i128(1) << 99 && I128_MIN < 0);
    io.println("{} {}", -170141183460469231731687303715884105728i128, 18446744073709551616u128 * 2);
    return 0;
}
// STDOUT: 340282366920938463463374607431768211455 -170141183460469231731687303715884105728
// STDOUT: ffffffffffffffffffffffffffffffff DEADBEEF000000000000000000000000
// STDOUT: 340282366920938463426481119284349108225
// STDOUT: 1267650600228229401496703205631 100000000000000000000000000000000000000
// STDOUT: 181092942889747057356671886482 2 -181092942889747057356671886482
// STDOUT: -1024 2
// STDOUT: 1 true
// STDOUT: -42 7 true
// STDOUT: 1000000000000000019884624838656 true
// STDOUT: 9223372036854775808
// STDOUT: 32 16 true
// STDOUT: true
// STDOUT: -170141183460469231731687303715884105728 36893488147419103232
