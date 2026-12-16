// Borrows that depend on the path taken, temporaries, loops and methods
// returning references (D-054).
@mode(controlled) module borrows2;
struct V { i32[4] d; i32 n; }
impl V {
    void push(Self& self, i32 x) { self->d[usize(self->n)] = x; self->n = self->n + 1; }
    i32& at(Self& self, i32 i) { return &mut self->d[usize(i)]; }
    const i32& first(const Self& self) { return &self->d[0]; }
}
struct P { i32 a; i32 b; }
P mk() { return P{1, 2}; }
i32 cond(bool c) {
    i32 a = 1;
    i32 b = 2;
    const i32& r = &a;
    if (c) r = &b;
    a = 3;                       // ERROR E5011: r may still borrow a
    return *r;
}
V mkv() { return V{}; }
i32 temp() {
    const i32& t = mkv().first(); // ERROR E5020: the temporary ends with the statement
    return *t;
}
i32 across_iterations() {
    i32 z = 0;
    const i32& keep = &z;
    i32 s = 0;
    for (i32 i = 0; i < 3; i++) {
        s = s + *keep;
        i32 inner = i;
        keep = &inner;           // ERROR E5020: used on the next iteration
    }
    return s;
}
i32 method_ref() {
    V v = {};
    i32& e = v.at(0);
    v.push(1);                   // ERROR E5012
    *e = 2;
    return v.n;
}
i32 method_shared() {
    V v = {};
    const i32& f = v.first();
    v.push(1);                   // ERROR E5011
    return *f;
}
