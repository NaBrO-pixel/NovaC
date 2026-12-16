// A Display value is formatted through a shared borrow (D-085), which the
// borrow checker sees like any other.
@mode(controlled) module fmt_display_borrow;
import core.fmt;
import std.io;

struct D { i32 x; }
impl fmt.Display for D { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "{}", self->x); } }

int main(void) {
    D d = {2};
    D& m = &mut d;
    io.println("{:>4}", d);                                          // ERROR E5012
    m->x = 3;
    return 0;
}
