// Lifetime parameters on generic types (D-077): `struct G<'a, T>`, its
// uses with lifetimes written or elided, `impl<'a, T> G<'a, T>` with
// results tied to 'a or to self, and generic functions mixing lifetime
// and type parameters. Instances are keyed by their type arguments.
@mode(controlled) module glts;
import std.io;

struct Cell<T> { T v; }
struct Guard<'a, T> { Cell<T>&'a c; }
impl<'a, T> Guard<'a, T> {
    T& get(Self& self) { return &mut self->c->v; }
}
Guard<'a, T> lock<'a, T>(Cell<T>&'a c) { return Guard<'a, T>{.c = c}; }

struct View<'a, T> { const T&'a p; usize n; }
impl<'a, T: Copy> View<'a, T> {
    const T&'a item(const Self& self) { return self->p; }
    T value(const Self& self) { return *self->p; }
}
View<'a, T> view<'a, T>(const T&'a x) { return View<'a, T>{.p = x, .n = 1}; }
T first<'a, T: Copy>(View<'a, T> v) { return *v.p; }
const T&'a pick<'a, T>(View<'a, T> v, View<'a, T> w, bool left) { return left ? v.p : w.p; }

// A generic type holding another with lifetimes: the field writes them.
struct Pair<'a, T> { View<'a, T> l; View<'a, T> r; }

int main(void) {
    Cell<i32> c = {.v = 1};
    Guard<i32> g = lock(&mut c);
    *g.get() = 5;
    *g.get() += 1;
    io.println("{}", c.v);

    i64 a = 7;
    i64 b = 9;
    View<i64> va = view(&a);
    const i64& r = va.item();
    io.println("{} {} {}", *r, va.value(), first(va));
    View<i64> vb = view(&b);
    io.println("{}", *pick(va, vb, false));
    Pair<i64> p = {.l = va, .r = vb};
    io.println("{}", *p.l.p + *p.r.p);

    u8 three = 3;
    View<u8> vu = view(&three);
    io.println("{}", vu.value());
    return 0;
}
// STDOUT: 6
// STDOUT: 7 7 7
// STDOUT: 9
// STDOUT: 16
// STDOUT: 3
