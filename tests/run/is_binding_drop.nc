// An `is` binding of a type with a destructor is dropped only on paths
// where its pattern matched (D-095): not after a failed test that falls
// through, not on an `else` that returns, not after a `while` test fails,
// and once where the test held. Before the fix, the unmatched binding's
// uninitialised storage was dropped, which crashed at -O0.
@mode(controlled) module is_binding_drop;
import std.io;
import std.fs;

static i32 DROPS = 0;
static i32 SUM = 0;

struct Res { i32 tag; }
impl Res { void drop(Self& self) { unsafe { DROPS += 1; SUM += self->tag; } } }

result<Res, i32> get(bool good, i32 tag) {
    if (good) return ok(Res{.tag = tag});
    return err(-1);
}

optional<Res> maybe(bool good, i32 tag) {
    if (good) return some(Res{.tag = tag});
    return none;
}

void fall_through(bool good) {
    if (get(good, 1) is ok(t)) { io.println("matched {}", t.tag); }
    io.println("after");
}

i32 else_returns(bool good) {
    if (get(good, 10) is ok(t)) {
        io.println("matched {}", t.tag);
    } else {
        return 4;
    }
    return 0;
}

i32 guard(bool good) {
    if (get(good, 100) is ok(t) && t.tag == 100) return t.tag;
    return 5;
}

void loop() {
    i32 n = 0;
    while (maybe(n < 2, 20000) is some(t)) n++;
    io.println("loop {}", n);
}

void optional_some(bool good) {
    auto o = maybe(good, 1000);
    if (o is some(t)) { io.println("some {}", t.tag); }
}

Res keep(bool good) {
    if (get(good, 10000) is ok(t)) return t; // moved out: not dropped here
    return Res{.tag = 0};
}

// The case found in Quasar: a String binding of a failed read.
i32 read_missing() {
    if (fs.read_to_string("/nonexistent/is_binding_drop") is ok(t)) {
        return i32(t.len());
    } else {
        return 4;
    }
}

i32 main() {
    io.println("read {}", read_missing());
    fall_through(false);
    fall_through(true);
    io.println("{} {}", else_returns(false), else_returns(true));
    io.println("{} {}", guard(false), guard(true));
    optional_some(false);
    optional_some(true);
    loop();
    unsafe { io.println("drops {} sum {}", DROPS, SUM); }
    Res k = keep(true);
    unsafe { io.println("drops {} sum {}", DROPS, SUM); }
    return k.tag == 10000 ? 0 : 1;
}
// STDOUT: read 4
// STDOUT: after
// STDOUT: matched 1
// STDOUT: after
// STDOUT: matched 10
// STDOUT: 4 0
// STDOUT: 5 100
// STDOUT: some 1000
// STDOUT: loop 2
// STDOUT: drops 6 sum 41111
// STDOUT: drops 6 sum 41111
