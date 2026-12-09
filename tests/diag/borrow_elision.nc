// References as locals and results (D-054): a returned reference borrows
// from the one reference parameter (lifetime elision); references cannot
// yet be stored in pointers, arrays or fields (Phase 5b).
@mode(controlled) module el;
struct S { i32 v; }
const i32& two(const i32& a, const i32& b) { return a; }    // ERROR E5022
const i32& none_given() { return none_given(); }             // ERROR E5022
const i32& one(const i32& a, i32 b) { return a; }
impl S {
    const i32& get(const Self& self) { return &self->v; }
    i32& get_mut(Self& self) { return &mut self->v; }
}
struct Holder { const i32& r; }                              // ERROR E5023
void f(i32 a) {
    const i32&* p = null;                                    // ERROR E5023
    i32& r = &mut a;
    r += 1;                                                  // ERROR E4011
    i32& m = &a;                                             // ERROR E4001
    auto q = &a;
    i32 x = *q;
}
