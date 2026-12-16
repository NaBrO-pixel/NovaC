// @noreturn becomes LLVM's noreturn on definitions and imports.
// ARGS: -O0
@mode(controlled) module nrc;
@noreturn extern "C" void abort();
@noreturn public void die() { unsafe { abort(); } }
// CHECK: declare void @abort() #1
// CHECK: define void @_NC3nrcM3die() #1
// CHECK: attributes #1 = { noreturn nounwind }
