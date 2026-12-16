// Formatting a moved-from Display value is a use after move (D-085).
@mode(controlled) module fmt_display_move;
import core.fmt;
import std.io;

struct R { i32 x; }
impl R { void drop(Self& self) {} }
impl fmt.Display for R { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "{}", self->x); } }

int main(void) {
    R r = {1};
    R s = r;
    io.println("{}", r);                                             // ERROR E5001
    io.println("{}", s);
    return 0;
}
