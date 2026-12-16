/* C half of tests/run/c_int128.nc: __int128 at the C ABI (D-076). */
#include <stddef.h>
#include <stdint.h>

struct Pair { uint8_t tag; __int128 v; };

unsigned __int128 nova_square(unsigned __int128 x);

__int128 c_mul_add(__int128 a, __int128 b, __int128 c) { return a * b + c; }

unsigned __int128 c_shift(uint64_t hi, uint64_t lo) { return ((unsigned __int128)hi << 64) | lo; }

__int128 c_sum8(__int128 a, __int128 b, __int128 c, __int128 d, __int128 e, __int128 f, __int128 g, __int128 h)
{
    return a + b + c + d + e + f + g + h;
}

/* Calls back into NovaC: 2^60 squared is 2^120. */
__int128 c_pair(struct Pair p)
{
    if (nova_square((unsigned __int128)1 << 60) != (unsigned __int128)1 << 120) return 0;
    return p.v - p.tag;
}

size_t c_pair_offset(void) { return offsetof(struct Pair, v); }
