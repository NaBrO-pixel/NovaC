// Explicit-register constraints on RISC-V: `{a0}` is copied as written (x86
// letters such as 'a' are not rewritten off x86), and no x86 clobbers are
// added (F-600).
// ARGS: --target=riscv64-unknown-none
@mode(kernel) module ar;
@export("sys") extern "C" i64 sys(i64 n, i64 a) {
    i64 r = a;
    unsafe { asm volatile("ecall" : "+{a0}"(r) : "{a7}"(n) : "memory", "cc"); }
    return r;
}
// CHECK: asm sideeffect "ecall", "={a0},{a7},0,~{memory}"
// CHECK-NOT: dirflag
