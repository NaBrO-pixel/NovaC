// Methods with type parameters of their own (D-080): on a concrete type
// and on a generic impl, inferred from the arguments or given with
// `x.m::<U>(...)`, with bounds, as associated functions, calling each
// other, called from a generic body, and imported from another module.
@mode(controlled) module generic_methods;
import mods.geo.shapes;
import std.io;

interface Score { i64 score(const Self& self); }
struct Bonus { i64 b; }
impl Score for Bonus { i64 score(const Self& self) { return self->b; } }

struct Acc { i64 total; }
impl Acc {
    void add<T: Score>(Self& self, const T& x) { self->total += x->score(); }
    U pick<U: Copy>(const Self& self, U a, U b) { return self->total > 50 ? a : b; }
    Self from<T: Score>(const T& x) { Acc a = {0}; a.add(x); return a; }
}

struct Pair<A, B> { A a; B b; }
struct Box<T> { T v; }
impl<T: Copy> Box<T> {
    T get(const Self& self) { return self->v; }
    Box<U> map_to<U: Copy>(const Self& self, U u) { return Box<U>{u}; }
    Pair<T, U> pair<U>(const Self& self, U u) { return Pair<T, U>{self->v, u}; }
    T via<U: Copy>(const Self& self, U u) { Box<U> b = self->map_to(u); return self->get(); }
}

// A generic body calling a generic method with its own parameter.
Pair<T, bool> tag<T: Copy>(Box<T> b) { return b.pair(true); }

int main(void) {
    Acc a = {1};
    Bonus b = {41};
    a.add(&b);
    a.add::<Bonus>(&b);
    Acc c = Acc.from(&b);
    io.println("{} {} {}", a.total, a.pick::<u8>(1, 2), c.total);     // STDOUT: 83 1 41
    Box<i32> x = {7};
    Box<i64> y = x.map_to(i64(-2));
    Pair<i32, bool> p = x.pair(true);
    io.println("{} {} {} {}", y.v, p.a, p.b, x.via::<u16>(3));        // STDOUT: -2 7 true 7
    Pair<u8, bool> t = tag(Box<u8>{9});
    shapes.Boxed<i64> sb = shapes.Boxed::<i64>.of(i64(5));
    shapes.Boxed<u16> rb = sb.rebox(u16(6));
    io.println("{} {} {}", t.a, rb.v, sb.rebox::<bool>(false).v);      // STDOUT: 9 6 false
    return 0;
}
