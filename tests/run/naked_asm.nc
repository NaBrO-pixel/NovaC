// Module-level asm and @naked functions (F-606, D-028): the assembly
// defines `asm_triple`, called through an extern "C" prototype, and the
// naked functions' bodies are their whole machine code.
@mode(kernel) module naked_asm;
@cfg(target.arch == "x86_64")
asm(".text\n.globl asm_triple\n.type asm_triple, @function\nasm_triple:\n  leal (%rdi,%rdi,2), %eax\n  ret\n");
@cfg(target.arch == "aarch64")
asm(".text\n.globl asm_triple\n.type asm_triple, %function\nasm_triple:\n  add w0, w0, w0, lsl #1\n  ret\n");
@cfg(target.arch == "riscv64")
asm(".text\n.globl asm_triple\n.type asm_triple, @function\nasm_triple:\n  slliw t0, a0, 1\n  addw a0, a0, t0\n  ret\n");
extern "C" i32 asm_triple(i32 x);

@cfg(target.arch == "x86_64") @naked extern "C" i32 forty_two() {
    asm("movl $42, %%eax");
    asm("ret");
}
@cfg(target.arch == "aarch64") @naked extern "C" i32 forty_two() {
    unsafe { asm("mov w0, #42\n ret"); }
}
@cfg(target.arch == "riscv64") @naked extern "C" i32 forty_two() {
    asm("li a0, 42\n ret");
}
// A NovaC-convention naked function: x86-64 passes the first i32 in edi.
@cfg(target.arch == "x86_64") @naked i32 plus_one(i32 x) {
    asm("leal 1(%%rdi), %%eax\n ret");
}
@cfg(target.arch != "x86_64") i32 plus_one(i32 x) { return x + 1; }

int main(void) {
    i32 t = 0;
    unsafe { t = asm_triple(5); }
    return t + forty_two() + plus_one(-58); // 15 + 42 - 57 = 0
}
