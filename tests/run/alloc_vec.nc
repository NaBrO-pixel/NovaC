// alloc (F-507, D-087): Vec and Box over std.heap.Heap and over a Bump on a
// static buffer; elements with destructors dropped exactly once (by pop,
// remove, clear, into_inner, and the containers' own destructors);
// zero-sized elements; Bump exhaustion reported as null.
@mode(controlled) module alloc_vec;
import std.io;
import alloc.allocator.{Allocator, Bump};
import alloc.vec.{Vec};
import alloc.boxed.{Box};
import std.heap.{Heap};

struct R { i32 id; }
impl R { void drop(Self& self) { io.println("drop {}", self->id); } }
struct Unit {}

static u8[256] arena = {};

i64 sum(const Vec<i32, Heap>& v) {
    i64 s = 0;
    for (usize i = 0; i < v->len(); i++) { s += i64(*v->at(i)); }
    return s;
}

int main(void) {
    Vec<i32, Heap> v = Vec::<i32, Heap>.with(Heap.new());
    io.println("{} {}", v.is_empty(), v.capacity());
    for (i32 i = 0; i < 100; i++) { v.push(i); }
    v.insert(0, -1);
    i32 removed = v.remove(50);
    *v.at_mut(1) = 1000;
    io.println("{} {} {} {} {} {}", v.len(), *v.at(0), *v.at(1), removed, *v.at(99), sum(&v));
    v.reserve(500);
    io.println("cap {}", v.capacity() >= 600);

    Vec<R, Heap> rs = Vec::<R, Heap>.with(Heap.new());
    rs.push(R{1});
    rs.push(R{2});
    rs.push(R{3});
    rs.push(R{4});
    R mid = rs.remove(1);
    io.println("mid {}", mid.id);
    if (rs.pop() is some(r)) { io.println("popped {}", r.id); }
    rs.clear();
    io.println("cleared {}", rs.len());
    rs.push(R{5});

    Box<R, Heap> b = Box::<R, Heap>.new(Heap.new(), R{6});
    b.get_mut()->id = 60;
    io.println("box {}", b.get()->id);
    Box<R, Heap> b2 = Box::<R, Heap>.new(Heap.new(), R{7});
    R inner = b2.into_inner();
    io.println("inner {}", inner.id);

    Bump bump = Bump.empty();
    unsafe { bump = Bump.over(&mut arena[0], 256); }
    Vec<u64, Bump> bv = Vec::<u64, Bump>.with(bump);
    for (u64 i = 0; i < 10; i++) { bv.push(i * i); }
    io.println("bump {} {}", *bv.at(9), bv.capacity());
    Bump small = Bump.empty();
    unsafe { small = Bump.over(&mut arena[0], 16); }
    io.println("{} {}", addr(small.alloc(8, 8)) != 0, addr(small.alloc(16, 8)) == 0);

    Vec<Unit, Heap> units = Vec::<Unit, Heap>.with(Heap.new());
    for (i32 i = 0; i < 1000; i++) { units.push(Unit{}); }
    io.println("units {}", units.len());
    io.println("end");
    return 0;
}
// STDOUT: true 0
// STDOUT: 100 -1 1000 49 99 5900
// STDOUT: cap true
// STDOUT: mid 2
// STDOUT: popped 4
// STDOUT: drop 3
// STDOUT: drop 1
// STDOUT: cleared 0
// STDOUT: box 60
// STDOUT: inner 7
// STDOUT: bump 81 16
// STDOUT: true true
// STDOUT: units 1000
// STDOUT: end
// STDOUT: drop 7
// STDOUT: drop 60
// STDOUT: drop 4
// STDOUT: drop 2
// STDOUT: drop 5
