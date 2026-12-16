// optional and result of values with destructors (D-086): the payload the
// tag names is dropped once; `is`, `unwrap`, `or` and `try` move it out and
// the emptied optional or result is not dropped again. Also fields, arrays
// and nested optionals of them, and sizeof(T) in a generic body.
@mode(controlled) module optional_drops;
import std.io;

struct R { i32 id; }
impl R { void drop(Self& self) { io.println("drop {}", self->id); } }
struct H { optional<R> slot; i32 n; }

optional<R> mk(bool b, i32 id) { if (b) { return some(R{id}); } return none; }
result<R, R> rk(bool b, i32 id) { if (b) { return ok(R{id}); } return err(R{id + 100}); }
optional<i32> idof(optional<R> o) { R r = try o; return some(r.id * 10); }

// A generic slot that stores T in raw memory: sizeof(T) per instance.
struct Slot<T> { u8[64] raw; bool full; }
impl<T> Slot<T> {
    Self empty() { return Self{{}, false}; }
    void put(Self& self, T v) {
        if (sizeof(T) > 64 || alignof(T) > 8) { panic("too big"); }
        unsafe { ptr_write::<T>(ptr_cast::<T*>(&mut self->raw[0]), v); }
        self->full = true;
    }
    optional<T> take(Self& self) {
        if (!self->full) { return none; }
        self->full = false;
        unsafe { return some(ptr_read::<T>(ptr_cast::<const T*>(&self->raw[0]))); }
    }
    void drop(Self& self) { optional<T> left = self->take(); }
}

int main(void) {
    optional<R> a = mk(true, 1);
    optional<R> b = mk(false, 2);
    if (mk(true, 3) is some(r)) { io.println("got {}", r.id); }
    R u = mk(true, 4).unwrap();
    io.println("u {}", u.id);
    result<R, R> e = rk(false, 5);
    result<R, R> g = rk(true, 6);
    if (g is ok(x)) { io.println("ok {}", x.id); }
    a = mk(true, 7);                 // drops R 1
    io.println("idof {}", idof(mk(true, 8)).unwrap());
    io.println("none {}", idof(none).is_none());
    optional<R> sw = some(R{10});
    R w = sw.or(R{11});              // the unused default is dropped
    optional<optional<R>> nn = some(some(R{12}));
    if (nn is some(inner)) {
        if (inner is some(q)) { io.println("q {}", q.id); }
    }
    H h = {some(R{13}), 1};
    H h2 = {none, 2};
    optional<R>[2] arr = {some(R{14}), none};
    Slot<R> s = Slot::<R>.empty();
    s.put(R{15});
    Slot<R> s2 = Slot::<R>.empty();
    s2.put(R{16});
    if (s2.take() is some(t)) { io.println("took {}", t.id); }
    Slot<i64> si = Slot::<i64>.empty();
    si.put(-5);
    io.println("sizes {} {}", sizeof(R), si.take().unwrap());
    io.println("end");
    return 0;
}
// STDOUT: got 3
// STDOUT: u 4
// STDOUT: ok 6
// STDOUT: drop 1
// STDOUT: drop 8
// STDOUT: idof 80
// STDOUT: none true
// STDOUT: drop 11
// STDOUT: q 12
// STDOUT: drop 12
// STDOUT: took 16
// STDOUT: sizes 4 -5
// STDOUT: end
// STDOUT: drop 16
// STDOUT: drop 15
// STDOUT: drop 14
// STDOUT: drop 13
// STDOUT: drop 10
// STDOUT: drop 6
// STDOUT: drop 105
// STDOUT: drop 4
// STDOUT: drop 3
// STDOUT: drop 7
