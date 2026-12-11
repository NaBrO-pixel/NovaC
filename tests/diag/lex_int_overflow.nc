// Integer literals may have up to 128 bits (D-076); a larger one is E1023
// (one that fits 128 bits but not its type: tests/diag/int128.nc, E4041).
void f() {
    u128 max = 340282366920938463463374607431768211455;
    u128 c = 340282366920938463463374607431768211456;    // ERROR E1023
    u128 d = 0x1_0000_0000_0000_0000_0000_0000_0000_0000; // ERROR E1023
    u128 e = 0o4_000_000_000_000_000_000_000_000_000_000_000_000_000_000; // ERROR E1023
}
