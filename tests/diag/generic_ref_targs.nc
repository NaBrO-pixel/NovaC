// Type arguments holding references (D-082) are borrow-checked like any
// reference: a result of `id(&loc)` cannot outlive `loc`, one picked from
// two borrows lives only as long as both, and an exclusive borrow held in
// a `Box<i32&>` excludes other uses of its referent.
module generic_ref_targs_bad;
struct Box<T> { T v; }
T id<T>(T x) { return x; }
T pick<T>(T a, T b, bool l) { return l ? a : b; }
const i32& dangle(const i32& keep) {
    i32 loc = 1;
    return id(&loc);                          // ERROR E5021
}
void outlive(void) {
    i32 a = 1;
    const i32& r = &a;
    {
        i32 b = 2;
        r = pick(&a, &b, true);               // ERROR E5020
    }
    i32 z = *r;
}
void excl(void) {
    i32 x = 1;
    Box<i32&> b = {&mut x};
    x = 2;                                    // ERROR E5012
    *b.v = 3;
}
Box<T> mk<T>(T x) { Box<T> b = {x}; return b; }
const i32& through_box(const i32& k) {
    i32 l = 3;
    Box<const i32&> b = mk(&l);
    return b.v;                               // ERROR E5021
}
int main(void) { return 0; }
