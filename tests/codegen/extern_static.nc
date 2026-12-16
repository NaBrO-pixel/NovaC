// An imported static is an external declaration under its C symbol
// (D-051), constant when declared const, and never mangled.
@mode(controlled) module extern_static;

extern "C" {
    static c_int c_counter;
    static const u32[4] c_table;
    @link_name("real_name") static u64 alias;
}

u32 total() {
    unsafe { return u32(c_counter) + c_table[1] + u32(alias); }
}
// CHECK: @c_counter = external global i32, align 4
// CHECK: @c_table = external constant [4 x i32], align 4
// CHECK: @real_name = external global i64, align 8
// CHECK-NOT: extern_static.c_counter
