// C half of generic_structs.nc: instances appear as Pair_<args> structs.
#include "generic_structs_api.h"

_Static_assert(sizeof(Pair_i32_u8) == 8, "Pair<i32, u8> layout");
_Static_assert(sizeof(Pair_u8_Pair_i16_bool) == 6, "nested instance layout");

int c_run(void)
{
    Pair_i32_u8 p = {.first = 40, .second = 2};
    if (pair_sum(p) != 42) return 10;
    Pair_i64_i64 q = {.first = 1, .second = 2};
    pair_swap(&q);
    if (q.first != 2 || q.second != 1) return 11;
    Pair_u8_Pair_i16_bool n = nested();
    if (n.first != 3 || n.second.first != -4 || !n.second.second) return 12;
    return 0;
}
