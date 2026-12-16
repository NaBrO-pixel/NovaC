// Function pointers (D-049) are LLVM `ptr`s; a static initialiser takes a
// function's address; a call through a C pointer follows the C ABI
// (signext on i8 here), through a NovaC one NovaC's (an aggregate result
// through a leading pointer).
// ARGS: -O0
@mode(controlled) module fpc;
struct Big { i64 a; i64 b; i64 c; }
i32 add1(i32 x) { return x + 1; }
static const i32 fn(i32) K = add1;
public i32 call_c(@callconv(c) i8 fn(i8) f, i8 v) { unsafe { return i32(f(v)); } }
public i64 call_big(Big fn(i64) f) { Big b = f(1); return b.c; }
// CHECK: @_NC3fpcM1K = internal constant ptr @_NC3fpcM4add1, align 8
// CHECK: define i32 @_NC3fpcM6call_c(ptr %0, i8 %1)
// CHECK: = call signext i8 %2(i8 signext %3)
// CHECK: define i64 @_NC3fpcM8call_big(ptr %0)
// CHECK: call void %1(ptr %_1, i64 1)
