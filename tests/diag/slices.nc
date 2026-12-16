// Slices and `str` (D-057): what the checker rejects.
@mode(controlled) module slices_diag;
extern "C" void take(slice<const i32> s);     // ERROR E7030
void f(slice<const i32> s, slice<i32> m, str t) {
    s[0] = 1;                                  // ERROR E4004
    m[0] = 1;                                  // OK: a mutable slice
    s.len = 2;                                 // ERROR E4004
    usize n = s.size;                          // ERROR E4084
    s.reverse();                               // ERROR E4084
    auto a = s.sub(1);                         // ERROR E4002
    auto b = s.as_ptr(1);                      // ERROR E4002
    str u = t.sub(0, t.len);                   // OK
    slice<const i32> c = m;                    // OK: slice<T> -> slice<const T>
    slice<i32> d = s;                          // ERROR E4001
    u8 x = t[0];                               // OK
    i32* p = s.as_ptr();                       // ERROR E4001
}
void g() {
    const i32[3] k = {1, 2, 3};
    slice<i32> e = &k;                         // ERROR E4001
    i32[3] v = {1, 2, 3};
    slice<const i64> w = &v;                   // ERROR E4001
    slice<const i32> ok = &v;                  // OK
    str s = c"abc";                            // ERROR E4001
}
str nothing() { return "x"; }                 // ERROR E5022
str<'static> fine() { return "x"; }           // OK: a literal lives for the whole program
