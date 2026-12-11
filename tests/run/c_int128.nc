// i128 and u128 are C's __int128 and unsigned __int128 at the C boundary
// (F-805, D-076): passed and returned in registers or on the stack exactly
// as the C compiler does on each target, and aligned to 16 in structs.
// C-SOURCE: c_int128.c
@mode(controlled) module c_int128;
import std.io;

struct Pair { u8 tag; i128 v; }

extern "C" {
    i128 c_mul_add(i128 a, i128 b, i128 c);
    u128 c_shift(u64 hi, u64 lo);
    // eight 128-bit arguments: the later ones go on the stack
    i128 c_sum8(i128 a, i128 b, i128 c, i128 d, i128 e, i128 f, i128 g, i128 h);
    i128 c_pair(Pair p);
    usize c_pair_offset();
}

extern "C" u128 nova_square(u128 x) { return x * x; }

int main(void) {
    unsafe {
        io.println("{}", c_mul_add(i128(1) << 80, -3, 5));
        io.println("{:x}", c_shift(0x0123456789abcdef, 0xfedcba9876543210));
        io.println("{}", c_sum8(1, -2, 3 << 100, 4, 5, 6, 7, -(i128(1) << 120)));
        Pair p = {.tag = 9, .v = -(i128(1) << 70)};
        io.println("{} {} {}", c_pair(p), c_pair_offset(), offsetof(Pair, v));
    }
    return 0;
}
// STDOUT: -3626777458843887524118523
// STDOUT: 123456789abcdeffedcba9876543210
// STDOUT: -1329224192833115188215602570170728427
// STDOUT: -1180591620717411303433 16 16
