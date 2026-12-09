// impl blocks, receivers and method calls (NOVAC_TYPE_SYSTEM.md §6).
struct S { i32 v; }
struct T { i32 w; }
impl S {
    i32 get(const Self& self) { return self->v; }
    void set(Self& self, i32 v) { self->v = v; }
    Self zero() { return Self{0}; }
    i32 get(const Self& self) { return 1; }             // ERROR E3002
    void second(i32 x, Self self) { }                   // ERROR E4091
    void wrong(T self) { }                              // ERROR E4091
    void drop(Self& self) { }                           // a destructor (D-053)
}
impl i32 { }                                            // ERROR E4093
impl<T> T { }                                           // ERROR E9001
void free_fn(S self) { }                                // ERROR E4091
Self nowhere() { return 0; }                            // ERROR E3001
void f(S s, const S& r, S& m) {
    i32 a = s.missing();                                // ERROR E4084
    i32 b = s.v();                                      // ERROR E4084
    S z = s.zero();                                     // ERROR E4092
    S y = S.nothing();                                  // ERROR E4084
    const S fixed = {1};
    fixed.set(2);                                       // ERROR E4004
    r->set(3);                                          // ERROR E4004
    i32 c = r.get();                                    // ERROR E4011
    i32 d = s->get();                                   // ERROR E4011
    i32 e = r.v;                                        // ERROR E4011
    i32 g = self;                                       // ERROR E3001
    m = r;                                              // ERROR E4001
    i32 h = S.get(&s) + m->get() + s.get();
    S w = S.zero();
}
const i32& give(const i32& x) { return x; }             // allowed: elision (D-054)
