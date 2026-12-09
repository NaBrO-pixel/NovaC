// optional<T>, result<T, E>, `is` patterns and `try` (Phase 6, D-058).
@mode(controlled) module optional_result;
extern "C" c_int printf(const c_char* fmt, ...);

enum Error : u8 { NOT_FOUND = 1, TOO_BIG = 2 }

optional<i32> find(slice<const i32> s, i32 x) {
    for (usize i = 0; i < s.len; i++) {
        if (s[i] == x) { return i32(i); }   // T converts to optional<T>
    }
    return none;
}

result<i32, Error> checked(i32 v) {
    if (v > 100) { return err(Error.TOO_BIG); }
    return ok(v * 2);
}

// try propagates none and errors.
optional<i32> both(slice<const i32> s, i32 a, i32 b) {
    i32 i = try find(s, a);
    i32 j = try find(s, b);
    return some(i + j);
}

result<i32, Error> sum_checked(i32 a, i32 b) {
    i32 x = try checked(a);
    i32 y = try checked(b);
    return ok(x + y);
}

result<void, Error> validate(i32 v) {
    if (v < 0) { return err(Error.NOT_FOUND); }
    return ok();
}

i32 apply(optional<i32 fn(i32)> f, i32 v) {
    if (f is some(g)) { return g(v); }
    return -1;
}
i32 twice(i32 v) { return v * 2; }

struct Pair { i32 a; i32 b; }

const i32&'a pick<'a>(optional<const i32&'a> r, const i32&'a d) {
    if (r is some(p)) { return p; }
    return d;
}

i32 main() {
    i32[4] a = {5, 6, 7, 8};
    optional<i32> f = find(&a, 7);
    optional<i32> g = find(&a, 9);
    i32 found = -1;
    if (f is some(i) && i > 1) { found = i; }
    unsafe { printf(c"%d %d %d %d\n", found, f.unwrap(), g.or(-1), i32(g is none)); }
    unsafe { printf(c"%d %d\n", i32(f.is_some()), i32(g.is_none())); }

    result<i32, Error> r1 = checked(21);
    result<i32, Error> r2 = checked(500);
    i32 code = 0;
    if (r2 is err(e)) { code = i32(e); }
    unsafe { printf(c"%d %d %d %d\n", r1.unwrap(), code, r2.or(0), i32(r1.is_ok())); }

    optional<i32> b1 = both(&a, 6, 8);
    optional<i32> b2 = both(&a, 6, 100);
    unsafe { printf(c"%d %d\n", b1.unwrap(), i32(b2.is_none())); }

    result<i32, Error> s1 = sum_checked(1, 2);
    result<i32, Error> s2 = sum_checked(1, 200);
    unsafe { printf(c"%d %d\n", s1.unwrap(), i32(s2.unwrap_err())); }

    unsafe { printf(c"%d %d\n", i32(validate(1).is_ok()), i32(validate(-1).unwrap_err())); }
    unsafe { printf(c"%d %d\n", apply(twice, 21), apply(none, 1)); }

    optional<Pair> op = some(Pair{3, 4});
    i32 n = 0;
    while (op is some(p)) {
        n += p.a * p.b;
        op = none;
    }
    i32 x = 10, y = 20;
    optional<const i32&> rx = &x;
    unsafe { printf(c"%d %d %d\n", n, *pick(rx, &y), *pick(none, &y)); }
    unsafe { printf(c"%zu %zu %zu %zu\n", sizeof(optional<i32>), sizeof(optional<const i32&'static>),
                    sizeof(result<i32, Error>), sizeof(optional<str>)); }
    return 0;
}
// STDOUT: 2 2 -1 1
// STDOUT: 1 1
// STDOUT: 42 2 0 1
// STDOUT: 4 1
// STDOUT: 6 2
// STDOUT: 1 1
// STDOUT: 42 -1
// STDOUT: 12 10 20
// STDOUT: 8 8 8 16
