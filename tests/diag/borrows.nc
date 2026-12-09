// The non-lexical borrow checker (NOVAC_MEMORY_MODEL.md §4, §5.1; D-054).
@mode(controlled) module borrows;
struct R { i32 v; }
impl R { void drop(Self& self) { } }
struct P { i32 a; i32 b; }
void take(R r) { }
i32 shared_then_write() {
    i32 x = 1;
    const i32& r = &x;
    x = 2;                      // ERROR E5011
    return *r;
}
i32 excl_then_read() {
    i32 x = 1;
    i32& m = &mut x;
    i32 y = x;                  // ERROR E5012
    *m = 2;
    return y;
}
i32 excl_twice() {
    i32 x = 1;
    i32& a = &mut x;
    i32& b = &mut x;            // ERROR E5012
    *a = 2;
    return *b;
}
i32 shared_then_excl() {
    i32 x = 1;
    const i32& a = &x;
    i32& b = &mut x;            // ERROR E5011
    *b = 2;
    return *a;
}
void move_borrowed() {
    R r = R{1};
    const R& p = &r;
    take(r);                    // ERROR E5010
    i32 v = p->v;
}
i32 dangling() {
    const i32& r = &G0;
    {
        i32 x = 5;
        r = &x;                 // ERROR E5020
    }
    return *r;
}
static const i32 G0 = 0;
const i32& ret_local(const i32& p) {
    i32 x = 1;
    return &x;                  // ERROR E5021
}
P fields() {
    P s = {1, 2};
    i32& a = &mut s.a;
    s.b = 3;                    // OK: disjoint
    *a = 4;
    return s;
}
i32 loop_borrow() {
    i32 x = 0;
    const i32& r = &x;
    for (i32 i = 0; i < 3; i++) {
        x = i;                  // ERROR E5011: r is used after the loop
    }
    return *r;
}
