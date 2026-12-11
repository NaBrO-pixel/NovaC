// A call of every core.arch operation (F-607), checked for each target by the
// driver cases in tests/run_tests.py, which also assemble lib/core/arch.nc
// itself per target; the privileged operations cannot run in a test.
@mode(kernel) module arch_all;
import core.arch;
@export("arch_all") extern "C" u64 arch_all() {
    arch.spin_hint();
    arch.io_barrier();
    u64 t = arch.ticks();
    unsafe {
        u64 s = arch.irq_save();
        arch.irq_disable();
        arch.irq_enable();
        arch.irq_restore(s);
        arch.halt();
    }
    return t;
}
@cfg(target.arch == "x86_64") @export("ports") extern "C" u32 ports() {
    unsafe {
        arch.outb(0x3f8, arch.inb(0x3fd));
        arch.outw(0x1ce, arch.inw(0x1cf));
        arch.outl(0xcf8, arch.inl(0xcfc));
        return arch.inl(0xcfc);
    }
}
