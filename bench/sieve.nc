// Sieve of Eratosthenes: array indexing (bounds checks) in tight loops.
module sieve;
import std.io;
@config constexpr usize N = 2000000;
@config constexpr u32 REPS = 60;
int main(void) {
    u8[N] composite = {};
    usize count = 0;
    for (u32 r = 0; r < REPS; r++) {
        for (usize i = 0; i < N; i++) composite[i] = 0;
        count = 0;
        for (usize i = 2; i < N; i++) {
            if (composite[i] == 0) {
                count++;
                for (usize j = i * i; j < N; j += i) composite[j] = 1;
            }
        }
    }
    io.println("{}", count);
    return 0;
}
