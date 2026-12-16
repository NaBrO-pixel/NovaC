// @thread_local (D-092) applies to statics only, takes no arguments and
// cannot be combined with @section.
@mode(controlled) module tl;
@thread_local("x") static u64 a = 0;                         // ERROR E3041
@thread_local @section(".data.x") static u64 b = 0;          // ERROR E3041
@thread_local void f() {}                                    // ERROR E3041
@thread_local struct S { i32 x; }                            // ERROR E3041
@thread_local static u64 ok = 0;
