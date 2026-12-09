// @overflow(wrap|trap) (D-016): wrapping needs a controlled or kernel
// module; the argument is `wrap` or `trap`; it applies to functions with a
// body and to the module.
@overflow(wrap) module ov;                              // ERROR E6001
struct S { i32 v; }
@overflow(wrap) i32 f(i32 a) { return a + 1; }          // ERROR E6001
@overflow(trap) i32 g(i32 a) { return a + 1; }
@overflow(saturate) i32 h(i32 a) { return a; }          // ERROR E3041
@overflow i32 k(i32 a) { return a; }                    // ERROR E3041
@overflow(wrap) struct T { i32 v; }                     // ERROR E3041
extern "C" { @overflow(wrap) c_int abs(c_int x); }      // ERROR E3041
i32 typed() { i32 m = 2147483647; return m + 1; }
constexpr i32 BIG = 2147483647;
i32 folded() { return BIG + 1; }                        // ERROR E4040
