// optional<C function pointer> crosses a C boundary as a pointer that may
// be NULL (D-058).
// C-SOURCE: optional_callback.c
@mode(controlled) module optional_callback;
extern "C" c_int printf(const c_char* fmt, ...);
extern "C" c_int call_opt(optional<@callconv(c) c_int fn(c_int)> f, c_int v);
extern "C" optional<@callconv(c) c_int fn(c_int)> get_cb(c_int which);
extern "C" c_int add_one(c_int v) { return v + 1; }

i32 main() {
    unsafe {
        c_int a = call_opt(add_one, 41);
        c_int b = call_opt(none, 1);
        optional<@callconv(c) c_int fn(c_int)> t = get_cb(1);
        optional<@callconv(c) c_int fn(c_int)> n = get_cb(0);
        c_int c = 0;
        if (t is some(f)) { c = f(5); }
        printf(c"%d %d %d %d\n", a, b, c, c_int(n is none));
    }
    return 0;
}
// STDOUT: 42 -1 15 1
