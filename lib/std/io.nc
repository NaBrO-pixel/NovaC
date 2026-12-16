// std.io (D-021, D-066): formatted output to the standard streams. On a
// hosted target it binds to the C library's stdio (std.sys over the C ABI),
// so it interleaves with C code's printf output.
@mode(controlled) module std.io;
import core.fmt;

extern "C" c_int printf(const c_char* fmt, ...);
extern "C" c_int dprintf(c_int fd, const c_char* fmt, ...);
extern "C" c_int fflush(c_void* stream);

struct Stdout { u8 unused; }
impl fmt.Write for Stdout {
    void write_str(Self& self, str s) {
        if (s.len > 0) { unsafe { printf(c"%.*s", c_int(s.len), s.as_ptr()); } }
    }
}

struct Stderr { u8 unused; }
impl fmt.Write for Stderr {
    void write_str(Self& self, str s) {
        if (s.len > 0) { unsafe { dprintf(2, c"%.*s", c_int(s.len), s.as_ptr()); } }
    }
}

// print("x = {}", x): the format string is checked at compile time.
@format public void print(fmt.Args args) {
    Stdout o = {0};
    fmt.write(&mut o, &args);
}

@format public void println(fmt.Args args) {
    Stdout o = {0};
    fmt.write(&mut o, &args);
    o.write_str("\n");
}

// To standard error, unbuffered; standard output is flushed first.
@format public void eprintln(fmt.Args args) {
    unsafe { fflush(null); }
    Stderr e = {0};
    fmt.write(&mut e, &args);
    e.write_str("\n");
}
