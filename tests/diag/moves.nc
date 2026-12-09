// Moves (NOVAC_MEMORY_MODEL.md §3.2, D-053): a value of a moving type
// (a destructor, @nocopy, or a field of one) is moved by a by-value use,
// cannot be used afterwards, and only a whole local can be moved out of.
@mode(controlled) module mv;
struct R { i32 v; }
impl R { void drop(Self& self) { } }
@nocopy struct K { i32 v; }
struct H { R r; i32 n; }
static R G = {0};
void take(R r) { }
void take_k(K k) { }
i32 twice(R a) {
    take(a);
    take(a);                                            // ERROR E5001
    return 0;
}
i32 maybe(bool c, R a) {
    if (c) take(a);
    return a.v;                                         // ERROR E5001
}
void loop_move(R a) {
    for (i32 i = 0; i < 2; i++) take(a);                // ERROR E5001
}
void tokens(K k) {
    take_k(k);
    K j = k;                                            // ERROR E5001
}
void fields(H h, R[2] arr, R* p) {
    take(h.r);                                          // ERROR E5002
    take(arr[0]);                                       // ERROR E5002
    unsafe { take(G); }                                 // ERROR E5002
    unsafe { take(*p); }                                // ERROR E5002
}
void reinit(R a) {
    take(a);
    a = R{1};
    take(a);
}
i32 copies(i32 x) {
    i32 y = x;
    return x + y;
}
