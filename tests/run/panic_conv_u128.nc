// Narrowing a u128 checks the value fits (F-805).
module panic_conv_u128;
u64 narrow(u128 v) {
    return u64(v); // PANIC: value out of range in conversion to 'u64'
}
int main(void) {
    if (narrow(18446744073709551615) != 18446744073709551615) return 1;
    narrow(u128(1) << 64);
    return 0;
}
