// Signed 128-bit multiplication checks overflow without compiler-rt's
// __muloti4 (D-076): 2^64 * 2^63 = 2^127 does not fit in i128.
module panic_mul_i128;
i128 mul(i128 a, i128 b) {
    return a * b; // PANIC: integer overflow in '*'
}
int main(void) {
    if (mul(-(i128(1) << 64), i128(1) << 63) != -170141183460469231731687303715884105728) return 1; // -2^127 fits
    mul(i128(1) << 64, i128(1) << 63);
    return 0;
}
