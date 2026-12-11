// core.arch (F-607): the processor operations NovaC code needs without
// writing assembly itself, for x86-64, AArch64 and RISC-V 64. The safe ones
// work at any privilege level; the `unsafe` ones are privileged (kernel
// mode, or machine/supervisor mode) or touch I/O ports. RISC-V interrupt
// control is supervisor-level (sstatus.SIE).
@mode(kernel) module core.arch;

// A hint inside a spin-wait loop (pause / yield / the Zihintpause hint,
// which older cores execute as an ordinary fence).
@cfg(target.arch == "x86_64") public void spin_hint() { unsafe { asm volatile("pause"); } }
@cfg(target.arch == "aarch64") public void spin_hint() { unsafe { asm volatile("yield"); } }
@cfg(target.arch == "riscv64") public void spin_hint() { unsafe { asm volatile(".4byte 0x0100000f"); } }

// Orders device (MMIO) accesses against each other and against ordinary
// memory (NOVAC_MEMORY_MODEL.md §8.5). x86-64 orders uncached accesses
// itself, so there it only stops the compiler from moving memory accesses.
@cfg(target.arch == "x86_64") public void io_barrier() { unsafe { asm volatile("" : : : "memory"); } }
@cfg(target.arch == "aarch64") public void io_barrier() { unsafe { asm volatile("dsb sy" : : : "memory"); } }
@cfg(target.arch == "riscv64") public void io_barrier() { unsafe { asm volatile("fence iorw, iorw" : : : "memory"); } }

// A free-running counter: the time-stamp counter (x86-64), the virtual
// counter (AArch64) or the `time` CSR (RISC-V). Its frequency is the
// platform's.
@cfg(target.arch == "x86_64") public u64 ticks() {
    u32 lo = 0;
    u32 hi = 0;
    unsafe { asm volatile("rdtsc" : "=a"(lo), "=d"(hi)); }
    return (u64(hi) << 32) | u64(lo);
}
@cfg(target.arch == "aarch64") public u64 ticks() {
    u64 v = 0;
    unsafe { asm volatile("mrs %0, cntvct_el0" : "=r"(v)); }
    return v;
}
@cfg(target.arch == "riscv64") public u64 ticks() {
    u64 v = 0;
    unsafe { asm volatile("rdtime %0" : "=r"(v)); }
    return v;
}

// Wait for an interrupt (privileged).
@cfg(target.arch == "x86_64") public unsafe void halt() { asm volatile("hlt"); }
@cfg(target.arch != "x86_64") public unsafe void halt() { asm volatile("wfi"); }

// Disable interrupts and return the previous state, for irq_restore.
@cfg(target.arch == "x86_64") public unsafe u64 irq_save() {
    u64 flags = 0;
    asm volatile("pushfq\n popq %0\n cli" : "=r"(flags) : : "memory");
    return flags;
}
@cfg(target.arch == "aarch64") public unsafe u64 irq_save() {
    u64 daif = 0;
    asm volatile("mrs %0, daif\n msr daifset, #2" : "=r"(daif) : : "memory");
    return daif;
}
@cfg(target.arch == "riscv64") public unsafe u64 irq_save() {
    u64 s = 0;
    asm volatile("csrrci %0, sstatus, 2" : "=r"(s) : : "memory");
    return s;
}

// Restore the state irq_save returned.
@cfg(target.arch == "x86_64") public unsafe void irq_restore(u64 flags) {
    asm volatile("pushq %0\n popfq" : : "r"(flags) : "memory", "cc");
}
@cfg(target.arch == "aarch64") public unsafe void irq_restore(u64 daif) {
    asm volatile("msr daif, %0" : : "r"(daif) : "memory");
}
@cfg(target.arch == "riscv64") public unsafe void irq_restore(u64 s) {
    asm volatile("csrs sstatus, %0" : : "r"(s & 2) : "memory");
}

@cfg(target.arch == "x86_64") public unsafe void irq_enable() { asm volatile("sti" : : : "memory"); }
@cfg(target.arch == "aarch64") public unsafe void irq_enable() { asm volatile("msr daifclr, #2" : : : "memory"); }
@cfg(target.arch == "riscv64") public unsafe void irq_enable() { asm volatile("csrsi sstatus, 2" : : : "memory"); }

@cfg(target.arch == "x86_64") public unsafe void irq_disable() { asm volatile("cli" : : : "memory"); }
@cfg(target.arch == "aarch64") public unsafe void irq_disable() { asm volatile("msr daifset, #2" : : : "memory"); }
@cfg(target.arch == "riscv64") public unsafe void irq_disable() { asm volatile("csrci sstatus, 2" : : : "memory"); }

// x86-64 I/O ports.
@cfg(target.arch == "x86_64") public unsafe u8 inb(u16 port) {
    u8 v = 0;
    asm volatile("inb %1, %0" : "=a"(v) : "Nd"(port));
    return v;
}
@cfg(target.arch == "x86_64") public unsafe void outb(u16 port, u8 v) { asm volatile("outb %0, %1" : : "a"(v), "Nd"(port)); }
@cfg(target.arch == "x86_64") public unsafe u16 inw(u16 port) {
    u16 v = 0;
    asm volatile("inw %1, %0" : "=a"(v) : "Nd"(port));
    return v;
}
@cfg(target.arch == "x86_64") public unsafe void outw(u16 port, u16 v) { asm volatile("outw %0, %1" : : "a"(v), "Nd"(port)); }
@cfg(target.arch == "x86_64") public unsafe u32 inl(u16 port) {
    u32 v = 0;
    asm volatile("inl %1, %0" : "=a"(v) : "Nd"(port));
    return v;
}
@cfg(target.arch == "x86_64") public unsafe void outl(u16 port, u32 v) { asm volatile("outl %0, %1" : : "a"(v), "Nd"(port)); }
