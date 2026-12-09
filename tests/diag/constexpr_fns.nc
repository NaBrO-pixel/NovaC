// constexpr functions (D-059): what cannot be evaluated at compile time.
@mode(controlled) module constexpr_fns_diag;
i32 plain(i32 x) { return x; }
static const i32 counter = 0;
struct P { i32 x; }
constexpr i32 calls_plain(i32 x) { return plain(x); }        // ERROR E4099
constexpr i32 reads_static() { return counter; }             // ERROR E4099
constexpr P makes_struct() { return P{1}; }                  // ERROR E4099
constexpr i32 uses_array(i32 i) {
    i32[2] a = {1, 2};                                       // ERROR E4099
    return 0;
}
constexpr i32 loops(i32 n) {
    while (true) { n++; }
    return n;
}
constexpr i32 divide(i32 a, i32 b) { return a / b; }
constexpr u8 grow(u8 x) { return x * 2; }
constexpr i32 deep(i32 n) { return n == 0 ? 0 : 1 + deep(n - 1); }
constexpr i32 ok(i32 n) { return n + 1; }                    // OK
constexpr i32 A = divide(1, 0);                              // ERROR E4040
constexpr u8 B = grow(200);                                  // ERROR E4040
constexpr i32 C = deep(1000);                                // ERROR E4040
constexpr i32 D = loops(0);                                  // ERROR E4099
void f(i32 v) {
    i32[usize(ok(v))] arr;                                   // ERROR E4089
    i32 runtime = ok(v);                                     // OK: called at run time
    i32 folded = ok(2);                                      // OK
}
