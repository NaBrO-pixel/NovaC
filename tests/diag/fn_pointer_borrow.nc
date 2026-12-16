// A reference a call through a function pointer returns borrows from every
// argument, since the pointer's type names no lifetimes (D-088).
@mode(controlled) module fn_pointer_borrow;
struct B { i32 v; i32 w; }
impl B {
    const i32& first(const Self& self) { return &self->v; }
    i32& second(Self& self) { return &mut self->w; }
}
const i32&'a pick<'a>(const i32&'a a, const i32&'a b) { return a; }

int main(void) {
    B b = {1, 2};
    const i32& fn(const B&) get = B.first;
    const i32& r = get(&b);
    b.v = 5;                                                 // ERROR E5011
    i32 k = *r;
    i32& fn(B&) mut_get = B.second;
    i32& m = mut_get(&mut b);
    i32 j = b.v;                                             // ERROR E5012
    *m = 3;
    i32 x = 1;
    i32 y = 2;
    const i32& fn(const i32&, const i32&) p = pick;
    const i32& q = p(&x, &y);
    y = 9;                                                   // ERROR E5011
    i32 z = *q;
    return 0;
}
