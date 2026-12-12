// Function pointers (D-049): never null, so never zero-filled or left
// unset; calling through a C one is unsafe; the conventions do not mix;
// an unsafe function is only an unsafe function pointer (D-088).
@mode(controlled) module fpd;
struct S { i32 v; }
union U { u64 bits; i32 fn(i32) f; }
i32 add1(i32 x) { return x + 1; }
unsafe i32 danger(i32 x) { return x; }
extern "C" c_int cfn(c_int x) { return x; }
static i32 fn(i32) Z;                                    // ERROR E4086
struct Ops { i32 fn(i32) f; }
static Ops O = {};                                       // ERROR E4081
static U W = {.f = add1};                                // ERROR E9001
static const i32 fn(i32) K = add1;
void f1() {
    i32 fn(i32) a = add1;
    a(1, 2);                                             // ERROR E4002
    i64 fn(i32) b = add1;                                // ERROR E4001
    i32 fn(i32) c = danger;                              // ERROR E4001
    i32 fn(i32) d = cfn;                                 // ERROR E4001
    @callconv(c) c_int fn(c_int) e = cfn;
    e(1);                                                // ERROR E6003
    unsafe { e(1); }
    i32 fn(i32) g = null;                                // ERROR E4001
    i32 x = 3;
    x(1);                                                // ERROR E4003
    K(2);
    K = add1;                                            // ERROR E4004
    @callconv(c) i32 fn(bool) n = add1;                  // ERROR E4001
    c_void* raw = ptr_cast::<c_void*>(e);
    e = ptr_cast::<@callconv(c) c_int fn(c_int)>(raw);   // ERROR E6003
    unsafe { a = ptr_cast::<i32 fn(i32)>(raw); }          // ERROR E4007
}
void takes(@callconv(c) void fn(i32 fn(i32)) f) { }     // ERROR E7030
