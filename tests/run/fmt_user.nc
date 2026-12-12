// Width, fill and alignment in format strings, and user types formatted
// through core.fmt.Display (D-085): structs, enums, generic impls, nested
// Display calls, a type from another module, a type with a destructor
// (formatted by reference, not moved), T: Display in a generic body, and
// fmt.format / fmt.formatted_len.
@mode(controlled) module fmt_user;
import std.io;
import core.fmt;
import mods.shape.pt;

struct P { i32 x; i32 y; }
impl fmt.Display for P { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "({}, {})", self->x, self->y); } }

enum Color : u8 { Red, Green }
impl fmt.Display for Color {
    void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "{}", *self == Color.Red ? "red" : "green"); }
}

struct Line { P a; P b; }
impl fmt.Display for Line { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "{} -> {}", self->a, self->b); } }

struct Wrap<T> { T v; }
impl<T: fmt.Display> fmt.Display for Wrap<T> { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "<{}>", self->v); } }

struct Res { i32 id; }
impl Res { void drop(Self& self) { io.println("drop {}", self->id); } }
impl fmt.Display for Res { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "Res#{}", self->id); } }

void boxed<T: fmt.Display>(const T& v) { io.println("[{:>12}]", *v); }
P mk(i32 v) { return P{v, -v}; }

int main(void) {
    // Numbers align right by default, everything else left.
    io.println("[{:5}] [{:<5}] [{:^5}] [{:>5}] [{:05}] [{:08x}]", 42, 42, 42, "ab", -42, 255);
    io.println("[{:*^9}] [{:-<6}] [{:6}] [{:010}] [{:#>4}]", "mid", true, "s", -1.5, -3);
    io.println("[{:010b}] [{:>6X}] [{:3}] [{:>2}] [{:>}]", 5, 255, 12345, "abcd", 7);
    // The zero flag pads numbers after the sign; other values get spaces;
    // an explicit alignment wins over it.
    io.println("[{:05}] [{:05}] [{:<05}]", "ab", true, 7);
    u128 big = 1;
    big = big << 100;
    io.println("[{:>34}] [{:034}]", big, i128(0) - i128(big));

    P p = {3, -4};
    io.println("{} {} {}", p, Color.Green, Line{p, mk(7)});
    io.println("[{:>10}] [{:<10}] [{:^11}] [{:05}]", p, p, p, p);
    Wrap<Wrap<P>> ww = {Wrap<P>{P{1, 2}}};
    io.println("[{:>12}] {}", Wrap<Color>{Color.Red}, ww);
    pt.Pt q = {1, 2};
    io.println("[{:^7}]", q);
    boxed(&p);
    Color c = Color.Red;
    boxed(&c);

    Res r = {7};
    io.println("{} {:>6}", r, r);
    io.println("{}", Res{8});

    u8[64] buf = {};
    usize n = fmt.format(&mut buf, "{:^11}|{:3}", p, Color.Red);
    str s = &buf;
    io.println("{} [{}] {}", n, s.sub(0, n), fmt.formatted_len("{:>20}", p));
    return 0;
}
// STDOUT: [   42] [42   ] [ 42  ] [   ab] [-0042] [000000ff]
// STDOUT: [***mid***] [true--] [s     ] [-01.500000] [##-3]
// STDOUT: [0000000101] [    FF] [12345] [abcd] [7]
// STDOUT: [   ab] [ true] [7    ]
// STDOUT: [   1267650600228229401496703205376] [-001267650600228229401496703205376]
// STDOUT: (3, -4) green (3, -4) -> (7, -7)
// STDOUT: [   (3, -4)] [(3, -4)   ] [  (3, -4)  ] [(3, -4)]
// STDOUT: [       <red>] <<(1, 2)>>
// STDOUT: [  1:2  ]
// STDOUT: [     (3, -4)]
// STDOUT: [         red]
// STDOUT: Res#7  Res#7
// STDOUT: Res#8
// STDOUT: drop 8
// STDOUT: 15 [  (3, -4)  |red] 20
// STDOUT: drop 7
