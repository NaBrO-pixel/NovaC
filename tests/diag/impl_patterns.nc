// Generic impl targets (D-081): a method applies only to the instances its
// impl's target matches; every parameter must appear in the target; a
// destructor must be for every instance.
module impl_patterns_diag;

interface Show { i64 show(const Self& self); }
struct Pair<A, B> { A a; B b; }
struct Box<T> { T v; }
impl<T> Pair<T, i32> { i32 second(const Self& self) { return self->b; } }
impl<T> Show for Pair<T, bool> { i64 show(const Self& self) { return 1; } }
impl<T, U> Box<T> { void f(const Self& self) { } }                 // ERROR E4104
impl<T> Box<Box<T>> { void drop(Self& self) { } }                   // ERROR E4094
i64 shown<S: Show>(const S& s) { return s->show(); }

void use(void) {
    Pair<u8, u8> p = {1, 2};
    i32 x = p.second();                                            // ERROR E4084
    i64 y = shown(&p);                                             // ERROR E4100
}
