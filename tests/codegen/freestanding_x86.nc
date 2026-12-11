// x86_64-unknown-none (F-600, D-068): static, non-PIC code with no red zone,
// no SSE, no implicit library calls, no default panic handler and no main
// wrapper.
// ARGS: --target=x86_64-unknown-none
@mode(controlled) module fx;
@export("entry") extern "C" i32 entry(i32 x) { return x * 3; }
// CHECK: target triple = "x86_64-unknown-none-elf"
// CHECK: declare void @__nova_panic(ptr) #0
// CHECK: define i32 @entry(i32 %0) #1
// CHECK: attributes #1 = { noredzone nounwind "no-builtins" }
// CHECK-NOT: define i32 @main
