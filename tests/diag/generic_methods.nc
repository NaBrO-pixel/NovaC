// Methods with type parameters of their own (D-080): negative tests.
module generic_methods_diag;

interface Score { i64 score(const Self& self); }
struct Acc { i64 total; }
impl Acc {
    U pick<U>(const Self& self, U a, U b) { return a; }
    U make<U>(const Self& self) { return self->total; }      // ERROR E4001
    void add<T: Score>(Self& self, const T& x) { }
    i64 plain(const Self& self) { return 0; }
    void dup<T, T>(const Self& self) { }                     // ERROR E3002
}
struct Box<T> { T v; }
impl<T> Box<T> {
    U conv<U>(const Self& self, U u) { return u; }
}

void use(void) {
    Acc a = {1};
    i32 x = a.pick(1, true);                                // ERROR E4001, ERROR E4001
    u8 y = a.pick::<u8, u8>(1, 2);                          // ERROR E4101
    i64 z = a.plain::<i32>();                               // ERROR E4101
    a.add(&a);                                              // ERROR E4100
    Box<i32> b = {1};
    bool w = b.conv(1, 2);                                  // ERROR E4002
}
void infer(void) {
    Acc a = {1};
    i64 v = a.make();                                       // ERROR E4101
}
