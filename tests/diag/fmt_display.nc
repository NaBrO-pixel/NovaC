// core.fmt.Display (D-085): an implementation must match the declaration,
// radix specs stay integer-only, and a type without Display is rejected.
@mode(controlled) module fmt_display;
import core.fmt;
import std.io;

struct D { i32 x; }
impl fmt.Display for D { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "{}", self->x); } }
struct Bad { i32 x; }
impl fmt.Display for Bad { void fmt(Self& self, fmt.Out& o) {} }      // ERROR E4102
struct Short { i32 x; }
impl fmt.Display for Short { void fmt(const Self& self) {} }         // ERROR E4102
struct N { i32 x; }

void show<T>(const T& v) { io.println("{}", *v); }                  // ERROR E4112

void f(D d, N n, Bad b) {
    io.println("{:X}", d);                                           // ERROR E4112
    io.println("{:<8}", n);                                          // ERROR E4112
    io.println("{}", b);                                             // ERROR E4112
}
int main(void) { return 0; }
