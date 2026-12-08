// A kernel target has no floating point (NOVAC_ABI.md §10.2, E7010): the
// kernel does not save the FPU and SSE state on entry.
// ARGS: --target=x86_64-novaris-kernel
@mode(kernel) module kf;
f64 half(i32 x) { return 0.5; }                    // ERROR E7010 ERROR E7010
i32 g() { f32 y = 0; return 0; }                             // ERROR E7010
i32 h() { return i32(1.5); }                                 // ERROR E7010
