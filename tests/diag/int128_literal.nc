// Integer literals may have up to 128 bits (D-076).
module int128_literal;
void f() {
    u128 x = 340282366920938463463374607431768211456; // ERROR E1023
}
