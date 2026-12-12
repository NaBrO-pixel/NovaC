// Recognised constructs of later phases are rejected with E9001.
@inline i32 attr() { return 0; }       // ERROR E9001
void n<constexpr usize N>() { }        // valid since D-083
void decl_only();                      // ERROR E9001
interface Gen<T> { }                   // ERROR E9001
void f(i32 a) {
    const i32&* r = null;              // ERROR E5023
    slice<u8> s = 0;                   // ERROR E4001: slices are implemented (D-057)
    atomic<u32> at = 0;                // ERROR E3001: in core.sync (D-070)
    mmio<u32> reg = 0;                 // ERROR E3001: a library type (core.mmio, D-069)
    a = "str";                         // ERROR E4001: a string literal is a `str`
    static i32 st = 0;                 // ERROR E9001
    auto p = &a;                       // a reference, `const i32&` (D-054)
    bool same = &a == &a;              // ERROR E4011
}
