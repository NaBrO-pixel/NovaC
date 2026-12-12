// Formatting without a Display impl (D-089): enums by name, optionals,
// results, raw pointers and references; float precision; widths and
// precisions from arguments; the Format bound; x.as_ref().
module fmt_more;
import core.fmt;
import std.io;

enum Color { Red, Green = 5, Blue }
enum Mode { On, Off }
impl fmt.Display for Mode {
    void fmt(const Self& self, fmt.Out& o) { o->write_str(*self == Mode.On ? "on!" : "off!"); }
}
struct P { i32 x; }
impl fmt.Display for P { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "P{}", self->x); } }
struct D { i32 id; }
impl D { void drop(Self& self) { io.println("drop {}", self->id); } }

void show<T: Format>(T v) { io.println("<{}>", v); }
void hex<T: Integer>(T v) { io.println("{:#>6x}", v); }
void both<A: Format, B: Format>(A a, B b) { io.println("{} {:>5}|", a, b); }

int main(void) {
    Color c = Color.Green;
    io.println("{} {} {:>7}|{:<6}|{:-^9}|", Color.Red, c, Color.Blue, c, Color.Red);
    io.println("{} {}", Mode.On, Mode.Off);
    optional<i32> a = 5;
    optional<i32> b = none;
    io.println("{} {} {:>9}|{:<6}|", a, b, a, b);
    optional<optional<str>> n = some(some("hi"));
    optional<optional<str>> m = some(none);
    io.println("{} {}", n, m);
    result<i32, Color> r = ok(3);
    result<i32, Color> r2 = err(Color.Blue);
    result<void, str> r3 = ok();
    io.println("{} {}", r, r2);
    optional<P> op = P{7};
    io.println("{}", op);
    optional<f64> of = 2.5;
    io.println("{}", of);
    io.println("{:.3}|{:.0}|{:.1}|{:8.2}|{:.*}|{:<8.1}|", 3.14159, 0.4, -0.06, 1.005, 4, 2.0, 9.99);
    io.println("{:.18}|{:.2}|{:.2}|{:09.3}|", 0.5, -1.0 / 0.0, 0.0 / 0.0, -3.14159);
    usize w = 6;
    io.println("[{:*}] [{:>*}] [{:0*}] [{:*.*}] [{:*}]", w, 42, 3, "ab", w, -5, 10, 2, 1.25, 0, "z");
    const i32* p = null;
    io.println("{} {:>5}|{:<5}|", p, p, p);
    i32 v = 41;
    const i32& rv = &v;
    io.println("{} {:>4}|", rv, rv);
    show(3); show(Color.Blue); show(a); show(P{1}); show("s"); show(rv); show(Mode.Off); show(r);
    hex(255);
    hex(u8(10));
    both(1.5, Color.Red);
    both(op, a);
    // as_ref borrows the payload; nothing moves.
    optional<D> od = D{9};
    if (od.as_ref() is some(d)) { io.println("id {}", d->id); }
    result<D, i32> rd = ok(D{8});
    if (rd.as_ref() is ok(d)) { io.println("id {}", d->id); }
    if (r3.as_ref().is_ok()) { io.println("void ok"); }
    u8[32] buf = {};
    usize len = fmt.format(&mut buf, "{:.2}/{}/{:*}", 1.0 / 3.0, b, 3, Color.Red);
    str s = &buf;
    io.println("{} {}", s.sub(0, len), len);
    return 0;
}
// STDOUT: Red Green    Blue|Green |---Red---|
// STDOUT: on! off!
// STDOUT: some(5) none   some(5)|none  |
// STDOUT: some(some(hi)) some(none)
// STDOUT: ok(3) err(Blue)
// STDOUT: some(P7)
// STDOUT: some(2.500000)
// STDOUT: 3.142|0|-0.1|    1.00|2.0000|10.0    |
// STDOUT: 0.500000000000000000|-inf|nan|-0003.142|
// STDOUT: [    42] [ ab] [-00005] [      1.25] [z]
// STDOUT: 0x0   0x0|0x0  |
// STDOUT: 41   41|
// STDOUT: <3>
// STDOUT: <Blue>
// STDOUT: <some(5)>
// STDOUT: <P1>
// STDOUT: <s>
// STDOUT: <41>
// STDOUT: <off!>
// STDOUT: <ok(3)>
// STDOUT: ####ff
// STDOUT: #####a
// STDOUT: 1.500000   Red|
// STDOUT: some(P7) some(5)|
// STDOUT: id 9
// STDOUT: id 8
// STDOUT: void ok
// STDOUT: 0.33/none/Red 13
// STDOUT: drop 8
// STDOUT: drop 9
