// @align(N) raises the alignment of a static, never lowers it: page
// tables and DMA rings in a kernel need 4096 (NOVAC_SPEC.md §9).
@mode(kernel) module al;
@align(4096) static u64[512] pml4 = {};
@align(16) static u8[64] stack = {};
@align(2) static u64 wide = 0;
public u64 first() { unsafe { return pml4[0] + u64(stack[0]) + wide; } }
// CHECK: @_NC2alM4pml4 = internal global [512 x i64] zeroinitializer, align 4096
// CHECK: @_NC2alM5stack = internal global [64 x i8] zeroinitializer, align 16
// CHECK: @_NC2alM4wide = internal global i64 0, align 8
