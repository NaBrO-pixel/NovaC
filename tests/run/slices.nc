// Slices and `str` (Phase 6, D-057): a pointer and a length, indexing
// checked against the length, `sub` checked against both ends.
@mode(controlled) module slices;
extern "C" c_int printf(const c_char* fmt, ...);

i32 sum(slice<const i32> s) {
    i32 total = 0;
    for (usize i = 0; i < s.len; i++) { total += s[i]; }
    return total;
}

void double_all(slice<i32> s) {
    for (usize i = 0; i < s.len; i++) { s[i] = s[i] * 2; }
}

// The result borrows from its parameter (D-055 elision).
slice<const i32> tail(slice<const i32> s) { return s.sub(1, s.len); }

usize count(str s, u8 c) {
    usize n = 0;
    for (usize i = 0; i < s.len; i++) {
        if (s[i] == c) { n++; }
    }
    return n;
}

void put(str s) {
    unsafe { printf(c"%.*s", c_int(s.len), s.as_ptr()); }
}

// A string literal lives for the whole program.
str<'static> sign(i32 k) {
    if (k < 0) { return "minus"; }
    return "plus";
}

struct Named<'a> {
    str name;
    slice<const i32,'a> values;
}

i32 main() {
    i32[5] a = {1, 2, 3, 4, 5};
    unsafe { printf(c"%d %d\n", sum(&a), sum(tail(&a))); }
    double_all(&mut a);
    slice<i32> m = &mut a;
    m[0] = 100;
    unsafe { printf(c"%d %d %d\n", a[0], a[4], sum(&a)); }
    slice<const i32> all = &a;
    slice<const i32> mid = all.sub(1, 4);
    unsafe { printf(c"%zu %d %d\n", mid.len, mid[0], mid[2]); }
    slice<const i32> empty = mid.sub(2, 2);
    unsafe { printf(c"%zu %d\n", empty.len, sum(empty)); }
    str hello = "hello, world\n";
    put(hello);
    put(hello.sub(7, 12));
    put("\n");
    unsafe { printf(c"%zu %zu %zu\n", hello.len, count(hello, 'l'), count("", 'x')); }
    Named n = {"ab", &a};
    unsafe { printf(c"%zu %d\n", n.name.len, n.values[1]); }
    const u8* p = hello.as_ptr();
    unsafe { printf(c"%c\n", c_int(p[1])); }
    put(sign(-1));
    put(sign(1));
    put("\n");
    return 0;
}
// STDOUT: 15 14
// STDOUT: 100 10 128
// STDOUT: 3 4 8
// STDOUT: 0 0
// STDOUT: hello, world
// STDOUT: world
// STDOUT: 13 3 0
// STDOUT: 2 4
// STDOUT: e
// STDOUT: minusplus
