// Generic `impl I for Name<T>` blocks (D-081): every instance whose type
// arguments meet the impl's bounds implements I, through methods, bounds of
// generic functions, nested instances (`Box<Box<N>>`), several parameters,
// and an interface of another module.
@mode(controlled) module generic_iface_impls;
import mods.geo.shapes;
import std.io;

interface Show { i64 show(const Self& self); }
struct N { i64 v; }
impl Show for N { i64 show(const Self& self) { return self->v; } }

struct Box<T> { T v; }
impl<T: Show> Show for Box<T> { i64 show(const Self& self) { return self->v.show() * 10; } }
struct Pair<A, B> { A a; B b; }
impl<A: Show, B: Show> Show for Pair<A, B> { i64 show(const Self& self) { return self->a.show() + self->b.show(); } }

// Another module's interface, for any Cell of Copy values.
struct Cell<T> { T v; }
impl<T: Copy> shapes.Show for Cell<T> { i32 show(const Self& self) { return 3; } }

i64 twice<T: Show>(const T& x) { return x->show() * 2; }

int main(void) {
    Box<N> b = {{4}};
    Box<Box<N>> bb = {b};
    Pair<N, Box<N>> p = {{1}, b};
    io.println("{} {} {} {}", b.show(), twice(&b), twice(&bb), twice(&p));   // STDOUT: 40 80 800 82
    Cell<u8> c = {1};
    io.println("{}", shapes.shown(&c));                                      // STDOUT: 3
    return 0;
}
