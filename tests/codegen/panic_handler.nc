// With a @panic_handler, __nova_panic is defined in the module: it loads
// the six fields of __nova_panic_info, calls the handler and, if the
// handler returns, halts in a loop (NOVAC_ABI.md §9.1).
// ARGS: --target=x86_64-novaris-kernel -O0
@mode(kernel) module ph;
@panic_handler
void halt(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) { }
// CHECK: define void @__nova_panic(ptr %0)
// CHECK: load ptr, ptr
// CHECK: load i64, ptr
// CHECK: load i32, ptr
// CHECK: call void @_NC2phM4halt(ptr
// CHECK: br label %halt
// CHECK: halt:
// CHECK: br label %halt
// CHECK-NOT: dprintf
