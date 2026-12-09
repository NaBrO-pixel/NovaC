// --emit=c-header (D-060): the C half includes the generated header and
// uses every kind of declaration it holds: by-value structs with nested
// structs and arrays, an enum with an explicit underlying type, opaque
// pointer-only aggregates, function pointers (plain and nullable), C type
// aliases, an exported static and an @export rename.
// C-SOURCE: c_header.c
// C-HEADER: c_header_api.h
@mode(controlled) module demo.geo;

extern "C" c_int c_run(void);

enum Shape : u8 { CIRCLE, SQUARE = 4 }
enum Sign : i32 { NEG = -1, POS = 1 }
struct Point { i32 x; i32 y; }
struct Box { Point lo; Point hi; Shape kind; u16[3] tags; }
struct Hidden { i64 secret; }
union Bits { u32 word; u8[4] bytes; }

extern "C" i32 box_area(Box b) { return (b.hi.x - b.lo.x) * (b.hi.y - b.lo.y); }
extern "C" void box_grow(Box* b, i32 by) { unsafe { b->hi.x = b->hi.x + by; } }
extern "C" Box box_unit(void) {
    Box b = {.lo = {0, 0}, .hi = {1, 1}, .kind = Shape.SQUARE, .tags = {7, 8, 9}};
    return b; }
extern "C" bool is_square(Box b) { return b.kind == Shape.SQUARE; }
extern "C" Sign sign_of(i64 v) { return v < 0 ? Sign.NEG : Sign.POS; }
extern "C" u32 bits_word(const Bits* b) { unsafe { return b->word; } }
extern "C" usize text_len(const c_char* s) {
    usize n = 0;
    unsafe { while (s[n] != c_char(0)) n = n + 1; }
    return n;
}
extern "C" c_int count_args(const c_char** argv, c_int argc) { return argc; }
extern "C" c_int apply_cb(@callconv(c) c_int fn(c_int) f, c_int v) { unsafe { return f(v); } }
extern "C" c_int maybe_apply(optional<@callconv(c) c_int fn(c_int)> f, c_int v) {
    if (f is some(g)) { unsafe { return g(v); } }
    return -1;
}
extern "C" Hidden* hidden_id(Hidden* h) { return h; }
@export("geo_scale") extern "C" f64 scale(f64 x, f32 by) { return x * f64(by); }
@export("geo_version") static const u32 VERSION = 3;
@export("geo_table") static const i32[4] TABLE = {1, 2, 3, 4};

// Not exported: absent from the header.
i32 private_helper(i32 x) { return x; }
static i32 PRIVATE = 5;

int main(void) {
    c_int r = 0;
    unsafe { r = c_run(); }
    return r;
}
