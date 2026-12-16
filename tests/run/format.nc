// Compile-time-checked formatting (D-066): std.io.print/println over every
// formattable kind, radix specs, escaped braces, extremes, floats, str
// arguments that borrow locals, output interleaved with C's printf,
// core.fmt.format into a caller's buffer (cut at its end) and
// formatted_len; the most arguments one call takes.
@mode(controlled) module format;
import core.fmt;
import std.io;
extern "C" c_int printf(const c_char* fmt, ...);

int main(void) {
    int result = 10 + 20;
    io.println("Result: {}", result);                                     // STDOUT: Result: 30
    io.println("{} {} {} {}", i8(-128), u8(255), i16(-300), u16(65535));   // STDOUT: -128 255 -300 65535
    io.println("{} {}", i64(-9223372036854775807) - 1, u64(18446744073709551615));  // STDOUT: -9223372036854775808 18446744073709551615
    usize n = 7;
    isize m = -7;
    io.println("{} {} {}", n, m, c_int(-1));                                // STDOUT: 7 -7 -1
    io.println("{:x} {:X} {:b} {:x}", 255, 48879, 10, i32(-255));           // STDOUT: ff BEEF 1010 -ff
    io.println("{} {}", true, false);                                       // STDOUT: true false
    io.println("{} {} {} {}", 3.25, -0.5, f32(1.5), 0.9999996);             // STDOUT: 3.250000 -0.500000 1.500000 1.000000
    f64 zero = 0.0;
    io.println("{} {} {}", zero / zero, 1.0e300 * 1.0e300, -(1.0e300 * 1.0e300));  // STDOUT: nan inf -inf
    io.println("{{}} {{{}}} }}{{", 5);                                      // STDOUT: {} {5} }{
    io.println("");                                                         // STDOUT:
    io.println("no placeholders");                                          // STDOUT: no placeholders

    u8[5] word = {104, 101, 108, 108, 111};
    str w = &word;
    io.println("[{}] [{}] [{}]", w, w.sub(1, 3), "lit");                    // STDOUT: [hello] [el] [lit]

    io.print("a");
    unsafe { printf(c"b"); }
    io.print("{}", 'c');
    io.println("");                                                         // STDOUT: ab99

    u8[8] buf = {};
    usize k = fmt.format(&mut buf, "ab{}cd{}", 12345, true);
    str got = &buf;
    io.println("{} [{}] {}", k, got.sub(0, k), fmt.formatted_len("ab{}cd{}", 12345, true));  // STDOUT: 8 [ab12345c] 13

    io.println("{}{}{}{}{}{}{}{}{}{}{}{}{}{}{}{}", 1, 2, 3, 4, 5, 6, 7, 8, 9, 0, 1, 2, 3, 4, 5, 6);  // STDOUT: 1234567890123456
    return 0;
}
