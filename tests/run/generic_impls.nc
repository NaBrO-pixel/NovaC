// Generic impl blocks (D-065): methods of `impl<T> Name<T>` instantiated per
// type argument, through `.`, `->` and `Name<T>.f(...)`; methods calling
// each other and generic functions; a bound the impl requires; a generic
// destructor run for each instance; instances of instances.
@mode(controlled) module gimpls;
extern "C" c_int printf(const c_char* fmt, ...);

struct Cell<T> { T val; i32 reads; }

impl<T: Copy> Cell<T> {
    Cell<T> new(T v) { return Cell<T>{v, 0}; }
    T get(Self& self) { self->reads = self->reads + 1; return self->val; }
    void set(Self& self, T v) { self->val = v; }
    T twice_get(Self& self) { self->get(); return self->get(); }
    i32 reads(const Self& self) { return self->reads; }
}

interface Weigh { i32 weight(const Self& self); }
struct Kg { i32 n; }
impl Weigh for Kg { i32 weight(const Self& self) { return self->n * 1000; } }

struct Scale<W: Weigh> { W item; }
impl<W: Weigh> Scale<W> {
    i32 read(const Self& self) { return self->item.weight() + 1; }
}

static i32 FREED = 0;
struct Owned<T> { T v; i32 tag; }
impl<T> Owned<T> {
    i32 tag(const Self& self) { return self->tag; }
    void drop(Self& self) { unsafe { FREED += self->tag; } }
}

struct Pair<A, B> { A a; B b; }
impl<A: Copy, B: Copy> Pair<A, B> {
    Pair<B, A> swapped(const Self& self) { return Pair<B, A>{self->b, self->a}; }
    A first(const Self& self) { return self->a; }
}

T pass<T: Copy>(Cell<T>& c) { return c->get(); }

i32 main() {
    Cell<i32> c = Cell::<i32>.new(5);
    c.set(7);
    i32 x = c.get() + c.twice_get();
    Cell<i64> d = Cell::<i64>.new(i64(1) << 40);
    i64 y = d.get();
    i32 z = pass(&mut c);
    unsafe { printf(c"%d %lld %d %d\n", x, y, z, c.reads()); }  // STDOUT: 14 1099511627776 7 4

    Scale<Kg> s = {Kg{3}};
    Cell<Cell<u8>> nested = Cell::<Cell<u8>>.new(Cell::<u8>.new(u8(9)));
    Cell<u8> inner = nested.get();
    unsafe { printf(c"%d %d %d\n", s.read(), i32(inner.get()), nested.reads()); }  // STDOUT: 3001 9 1

    Pair<i32, u8> p = {.a = 300, .b = 4};
    Pair<u8, i32> q = p.swapped();
    unsafe { printf(c"%d %d %d\n", i32(q.first()), q.b, p.first()); }  // STDOUT: 4 300 300

    {
        Owned<i32> o1 = {1, 10};
        Owned<u64> o2 = {u64(2), 20};
        unsafe { printf(c"%d %d\n", o1.tag() + o2.tag(), FREED); }  // STDOUT: 30 0
    }
    i32 freed = 0;
    unsafe { freed = FREED; }
    unsafe { printf(c"%d\n", freed); }  // STDOUT: 30
    return 0;
}
