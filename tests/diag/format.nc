// Format strings are checked at compile time (D-066): a non-literal format,
// malformed placeholders, argument counts, values that cannot be formatted,
// radix specs on non-integers, and misdeclared @format functions. Raw
// pointers and enums format (D-089).
@mode(controlled) module format_errors;
import core.fmt;
import std.io;

struct P { i32 x; }
enum E { A }

@format void no_args(i32 x) {}                       // ERROR E3041
@format void generic_args<T>(T x, fmt.Args a) {}     // generic: allowed (D-090)
impl P { @format void m(const Self& self, fmt.Args a) {} }  // ERROR E3041
@format extern "C" void cf(i32 x);                   // ERROR E3041

void f(str s, P p, i32* q, optional<P> o, slice<i32> si) {
    io.println(s);                                   // ERROR E4110
    io.println("{");                                 // ERROR E4110
    io.println("{:q}", 1);                           // ERROR E4110
    io.println("}");                                 // ERROR E4110
    io.println("{} {}", 1);                          // ERROR E4111
    io.println("{}", 1, 2);                          // ERROR E4111
    io.println("{}{}{}{}{}{}{}{}{}{}{}{}{}{}{}{}{}", 1, 2, 3, 4, 5, 6, 7, 8, 9, 0, 1, 2, 3, 4, 5, 6, 7);  // ERROR E4111
    io.println("{}", p);                             // ERROR E4112
    io.println("{}", q);
    io.println("{}", o);                             // ERROR E4112
    io.println("{}", E.A);
    io.println("{}", si);                            // ERROR E4112
    io.println("{}", f);                             // ERROR E4112
    io.println("{:x}", 1.5);                         // ERROR E4112
    io.println("{:b}", true);                        // ERROR E4112
    io.println("{:256}", 1);                         // ERROR E4110
    io.println("{:{^5}", 1);                         // ERROR E4110
    io.println("{:5q}", 1);                          // ERROR E4110
    io.println("{:>5}", p);                          // ERROR E4112
    io.println();                                    // ERROR E4002
    io.println("{}", missing);                       // ERROR E3001
    io.println("{}", 1, missing2);                   // ERROR E4111, ERROR E3001
}
int main(void) { return 0; }
