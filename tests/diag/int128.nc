// 128-bit integers: range checks on constants, no implicit mixing with
// other widths, and isize/usize never widen to them implicitly.
module int128_diag;
void f(i64 a, usize n) {
    u128 neg = -1;                                               // ERROR E4041
    i128 big = 170141183460469231731687303715884105728;          // ERROR E4041
    u128 ok = 340282366920938463463374607431768211455;
    i128 mixed = i128(1) + a;                                    // ERROR E4010
    u128 from_size = n;                                          // ERROR E4001
    i128 shifted = i128(1) << 128;                               // ERROR E4040
    u64 narrowed = ok;                                           // ERROR E4001
    u64 past_u64 = 18446744073709551616;                         // ERROR E4041
    u64 past_u64_hex = 0x1_0000_0000_0000_0000;                  // ERROR E4041
}
