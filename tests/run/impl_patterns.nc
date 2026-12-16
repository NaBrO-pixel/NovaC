// Generic impl targets other than `Name<T, U>` (D-081): parameters in
// another order, fixed arguments (`Pair<T, i32>`), nested instances
// (`Box<Box<T>>`), and a generic interface impl for a pattern. A method of
// such an impl applies only to the instances its target matches.
@mode(controlled) module impl_patterns;
import std.io;

interface Show { i64 show(const Self& self); }
struct Pair<A, B> { A a; B b; }
struct Box<T> { T v; }

impl<A: Copy, B: Copy> Pair<B, A> { Pair<A, B> swapped(const Self& self) { return Pair<A, B>{self->b, self->a}; } }
impl<T: Copy> Pair<T, i32> { i32 second(const Self& self) { return self->b; } }
impl<T: Copy> Box<Box<T>> { T inner(const Self& self) { return self->v.v; } }
impl<T> Show for Pair<T, bool> { i64 show(const Self& self) { return self->b ? 1 : 0; } }

i64 shown<S: Show>(const S& s) { return s->show(); }

int main(void) {
    Pair<u8, i32> p = {3, 40};
    Pair<i32, u8> q = p.swapped();
    Box<Box<i64>> bb = {{-5}};
    Pair<f64, bool> f = {1.5, true};
    io.println("{} {} {} {} {}", q.a, q.b, p.second(), bb.inner(), shown(&f));   // STDOUT: 40 3 40 -5 1
    return 0;
}
