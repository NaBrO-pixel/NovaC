// @naked functions get the `naked` and `noinline` attributes and a body of
// their assembly alone; module-level asm is copied verbatim (F-606).
// ARGS: --target=x86_64-novaris-kernel
@mode(kernel) module nk;
asm(".pushsection .boot, \"ax\"\nboot_stub: jmp boot_stub\n.popsection");
@section(".text.isr") @naked extern "C" void isr_stub() {
    asm("pushq $0\n jmp common_isr");
}
// CHECK: module asm ".pushsection .boot, \22ax\22"
// CHECK: module asm "boot_stub: jmp boot_stub"
// CHECK: module asm ".popsection"
// CHECK: define void @isr_stub() #1 section ".text.isr" {
// CHECK: entry:
// CHECK: call void asm sideeffect "pushq $$0\0A jmp common_isr"
// CHECK: unreachable
// CHECK: attributes #1 = { naked noinline noredzone nounwind "no-builtins" }
