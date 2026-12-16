// Formatting without Display (D-089): precision, `*` widths and
// precisions, the Format bound, and as_ref. What the checker rejects.
@mode(controlled) module fmt_more_diag;
import core.fmt;
import std.io;

struct P { i32 x; }
enum E { A }
impl Format for P { }                                        // ERROR E4104
void show<T: Format>(T v) { io.println("{}", v); }
void hex<T: Format>(T v) { io.println("{:x}", v); }          // ERROR E4112
void prec<T: Format>(T v) { io.println("{:.2}", v); }        // ERROR E4112
void plain<T>(T v) { io.println("{}", v); }                  // ERROR E4112
void ints<T: Integer>(T v) { io.println("{:x} {:>4}", v, v); }

void f(P p, i32 n, u128 w) {
    io.println("{:.2}", 7);                                  // ERROR E4112
    io.println("{:.2}", "s");                                // ERROR E4112
    io.println("{:.19}", 1.0);                               // ERROR E4110
    io.println("{:.}", 1.0);                                 // ERROR E4110
    io.println("{:.x}", 1);                                  // ERROR E4110
    io.println("{:*5}", 3, 1);                               // ERROR E4110
    io.println("{:*}", n, 1);                                // ERROR E4112
    io.println("{:.*}", w, 1.0);                             // ERROR E4112
    io.println("{:*}", "w", 1);                              // ERROR E4112
    io.println("{:*}", 1);                                   // ERROR E4111
    io.println("{:*.*}", 1, 2);                              // ERROR E4111
    show(p);                                                 // ERROR E4100
    show(E.A);
    show(&n);
    optional<P> o = p;
    show(o);                                                 // ERROR E4100
    i32 fn(i32) g = abs;
    show(g);                                                 // ERROR E4100
    optional<i32> q = 1;
    i32 x = q.as_ref();                                      // ERROR E4001
    q.as_ref(1);                                             // ERROR E4002
}
i32 abs(i32 v) { return v < 0 ? -v : v; }
int main(void) { return 0; }
