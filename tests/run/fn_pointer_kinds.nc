// Pointers to unsafe functions, methods and variadic C functions (D-088):
// `R unsafe fn(P...)` (a safe function converts to it), `Type.method` with
// its receiver as the first parameter, associated functions, and
// `@callconv(c) R fn(P, ...)` called with promoted variadic arguments,
// also as an optional callback and in a struct field.
@mode(controlled) module fn_pointer_kinds;
import std.io;

extern "C" c_int printf(const c_char* fmt, ...);
extern "C" c_int snprintf(c_char* buf, usize n, const c_char* fmt, ...);

unsafe i32 peek(const i32* p) { return *p; }
i32 answer(const i32* p) { return 42; }

struct Point { i32 x; i32 y; }
impl Point {
    i32 sum(const Self& self) { return self->x + self->y; }
    void bump(Self& self, i32 d) { self->x += d; }
    const i32& yref(const Self& self) { return &self->y; }
    Self origin() { return Self{0, 0}; }
}

struct Ops { i32 unsafe fn(const i32*) read; @callconv(c) c_int fn(const c_char*, ...) log; }

i32 apply(i32 unsafe fn(const i32*) f, const i32* p) { unsafe { return f(p); } }

int main(void) {
    i32 v = 7;
    i32 unsafe fn(const i32*) f = peek;
    i32 unsafe fn(const i32*) g = answer;      // a safe function where an unsafe one is expected
    unsafe { io.println("{} {}", f(&v), g(&v)); }
    io.println("{} {}", apply(peek, &v), apply(answer, &v));

    i32 fn(const Point&) s = Point.sum;
    void fn(Point&, i32) b = Point.bump;
    const i32& fn(const Point&) y = Point.yref;
    Point fn() o = Point.origin;
    Point p = {3, 4};
    b(&mut p, 10);
    io.println("{} {} {}", s(&p), *y(&p), o().x);

    @callconv(c) c_int fn(const c_char*, ...) pf = printf;
    unsafe { pf(c"%d-%s-%.1f-%ld\n", 42, c"ok", 2.5, i64(-3)); }
    optional<@callconv(c) c_int fn(c_char*, usize, const c_char*, ...)> sn = snprintf;
    c_char[32] buf = {};
    if (sn is some(h)) { unsafe { h(&mut buf[0], 32, c"%d%d", 4, 2); } }
    io.println("{} {}", buf[0], buf[1]);

    Ops ops = {peek, printf};
    unsafe {
        ops.log(c"field %d\n", ops.read(&v));
    }
    return 0;
}
// STDOUT: 7 42
// STDOUT: 7 42
// STDOUT: 17 4 0
// STDOUT: 42-ok-2.5--3
// STDOUT: 52 50
// STDOUT: field 7
