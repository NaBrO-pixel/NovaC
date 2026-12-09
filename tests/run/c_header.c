// C half of c_header.nc: everything comes from the generated header.
#include "c_header_api.h"

_Static_assert(sizeof(Box) == 24, "Box layout");
_Static_assert(offsetof(Box, tags) == 18, "Box.tags offset");
_Static_assert(sizeof(Shape) == 1 && sizeof(Sign) == 4, "enum sizes");
_Static_assert(Shape_SQUARE == 4 && Sign_NEG == -1, "enum values");

static int twice(int x) { return 2 * x; }

int c_run(void)
{
    Box b = box_unit();
    if (b.tags[0] != 7 || b.tags[2] != 9 || !is_square(b)) return 10;
    b.hi.x = 3;
    b.hi.y = 4;
    box_grow(&b, 1);
    if (box_area(b) != 16) return 11;
    if (sign_of(-5) != Sign_NEG || sign_of(5) != Sign_POS) return 12;
    Bits bits;
    bits.word = 0x01020304u;
    if (bits_word(&bits) != 0x01020304u) return 13;
    if (text_len("hello") != 5) return 14;
    const char *argv[] = {"a", "b"};
    if (count_args(argv, 2) != 2) return 15;
    if (apply_cb(twice, 21) != 42) return 16;
    if (maybe_apply(twice, 4) != 8 || maybe_apply(NULL, 4) != -1) return 17;
    if (hidden_id((Hidden *)0) != (Hidden *)0) return 18;
    if (geo_scale(2.0, 1.5f) != 3.0) return 19;
    if (geo_version != 3 || geo_table[3] != 4) return 20;
    return 0;
}
