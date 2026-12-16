// alloc.string, alloc.map, core.hash, Vec slices, slice_from_raw, str
// comparison and generic @format functions (F-523, D-090).
@mode(controlled) module alloc_string_map;
import core.fmt;
import core.hash;
import core.ops;
import alloc.vec.{Vec};
import alloc.string.{String};
import alloc.map.{Map};
import alloc.allocator.{Bump};
import std.heap.{Heap};
import std.io;

struct D { i32 id; }
impl D { void drop(Self& self) { io.println("drop {}", self->id); } }
struct Pt { i32 x; i32 y; }
impl hash.Hash for Pt { u64 hash(const Self& self) { return hash.combine(self->x.hash(), self->y.hash()); } }
impl ops.Eq for Pt { bool eq(const Self& self, const Self& o) { return self->x == o->x && self->y == o->y; } }

// A generic @format function: any Write sink.
@format void log_to<W: fmt.Write>(W& w, fmt.Args args) {
    w->write_str("[log] ");
    fmt.write(w, &args);
}

i32 sum(slice<const i32> s) {
    i32 t = 0;
    for (usize i = 0; i < s.len; i++) { t += s[i]; }
    return t;
}

int main(void) {
    // Vec slices
    Vec<i32, Heap> v = Vec::<i32, Heap>.with(Heap.new());
    io.println("{} {}", sum(v.as_slice()), v.as_slice().len);
    for (i32 i = 1; i <= 4; i++) { v.push(i); }
    slice<i32> m = v.as_mut_slice();
    m[0] = 10;
    io.println("{}", sum(v.as_slice()));
    i32[3] raw = {7, 8, 9};
    unsafe {
        slice<const i32> r = slice_from_raw(ptr_cast::<const i32*>(&raw), 2);
        io.println("{} {}", r.len, sum(r));
    }

    // String
    String<Heap> s = String::<Heap>.from("n = ", Heap.new());
    usize n0 = s.len();
    fmt.write_to(&mut s, "{} {:>4}|", 42, n0);
    io.println("{} [{}] {}", s, s.as_str(), s.len());
    String<Heap> t = String::<Heap>.with(Heap.new());
    t.push_str("n = 42    4|");
    io.println("{} {} {}", s == t, t.equals("x"), t.pop());
    t.truncate(1);
    io.println("{}|{}|{}", t, t.is_empty(), s.hash() == hash.bytes(s.as_str()));
    log_to(&mut t, "x={}", 1.5);
    io.println("{}", t);

    // str comparison (core.ops)
    str a = "abcd";
    str b = "abce";
    io.println("{} {} {} {} {}", a == b, a == "abcd", a < b, "b" > "abc", a != b);

    // Map with str keys
    Map<str, i32, Heap> ages = Map::<str, i32, Heap>.with(Heap.new());
    ages.insert("ada", 36);
    ages.insert("bob", 20);
    io.println("{} {}", ages.insert("ada", 37), ages.len());
    str ada = "ada";
    str bob = "bob";
    str zed = "zed";
    if (ages.get(&ada) is some(x)) { io.println("ada {}", *x); }
    if (ages.get_mut(&bob) is some(y)) { *y += 1; }
    io.println("{} {} {}", ages.get(&bob), ages.contains(&zed), ages.remove(&ada));

    // Map with droppable values, growth and removal
    Map<i32, D, Heap> dm = Map::<i32, D, Heap>.with(Heap.new());
    for (i32 i = 0; i < 6; i++) { dm.insert(i, D{i}); }
    dm.insert(2, D{20});
    for (i32 i = 0; i < 6; i += 2) { if (dm.remove(&i) is some(d)) { io.println("removed {}", d.id); } }
    i64 rest = 0;
    for (usize i = 0; i < dm.slots(); i++) {
        if (dm.key_at(i) is some(k)) { rest += i64(*k); }
    }
    io.println("rest {} len {}", rest, dm.len());

    // Struct keys, String keys, a Bump allocator
    u8[4096] arena = {};
    Bump bp = Bump.empty();
    unsafe { bp = Bump.over(ptr_cast::<u8*>(&mut arena), 4096); }
    Map<Pt, str, Bump> pts = Map::<Pt, str, Bump>.with(bp);
    pts.insert(Pt{1, 2}, "a");
    pts.insert(Pt{2, 1}, "b");
    Pt q = Pt{2, 1};
    io.println("{} {}", pts.get(&q), pts.len());
    Map<String<Heap>, i32, Heap> sm = Map::<String<Heap>, i32, Heap>.with(Heap.new());
    sm.insert(String::<Heap>.from("k", Heap.new()), 1);
    String<Heap> key = String::<Heap>.from("k", Heap.new());
    io.println("{}", sm.get(&key));
    return 0;
}
// STDOUT: 0 0
// STDOUT: 19
// STDOUT: 2 15
// STDOUT: n = 42    4| [n = 42    4|] 12
// STDOUT: true false some(124)
// STDOUT: n|false|true
// STDOUT: n[log] x=1.500000
// STDOUT: false true true true true
// STDOUT: some(36) 2
// STDOUT: ada 37
// STDOUT: some(21) false some(37)
// STDOUT: drop 2
// STDOUT: removed 0
// STDOUT: drop 0
// STDOUT: removed 20
// STDOUT: drop 20
// STDOUT: removed 4
// STDOUT: drop 4
// STDOUT: rest 9 len 3
// STDOUT: some(b) 2
// STDOUT: some(1)
// STDOUT: drop 3
// STDOUT: drop 1
// STDOUT: drop 5
