// `try` returning early runs deferred statements and destructors, and drops
// temporaries of the statement it is in (D-058, D-034).
@mode(controlled) module try_drops;
extern "C" c_int printf(const c_char* fmt, ...);

struct Noisy { i32 id; }
impl Noisy {
    void drop(Self& self) { unsafe { printf(c"drop %d\n", self->id); } }
}

i32 take(Noisy n, i32 v) { return n.id + v; }

optional<i32> half(i32 v) {
    if (v % 2 != 0) { return none; }
    return v / 2;
}

optional<i32> run(i32 v) {
    Noisy a = {1};
    defer unsafe { printf(c"defer\n"); }
    i32 r = take(Noisy{2}, try half(v));
    unsafe { printf(c"got %d\n", r); }
    return r;
}

i32 main() {
    optional<i32> x = run(4);
    unsafe { printf(c"-- %d\n", x.unwrap()); }
    optional<i32> y = run(3);
    unsafe { printf(c"-- %d\n", i32(y.is_none())); }
    return 0;
}
// STDOUT: drop 2
// STDOUT: got 4
// STDOUT: defer
// STDOUT: drop 1
// STDOUT: -- 4
// STDOUT: drop 2
// STDOUT: defer
// STDOUT: drop 1
// STDOUT: -- 1
