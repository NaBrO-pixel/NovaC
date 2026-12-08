// gdt64.nc - NovarisOS kernel/gdt64.c ported to NovaC: the long-mode GDT
// and TSS, one of each per CPU, with IST stacks for the double fault and
// NMI vectors. The same symbols and layouts as the C file
// (include/gdt64.h); the design notes are in the C original.
//
// Port notes:
// - The C file points a static `gdt` at the CPU being filled in; here
//   set_entry and set_tss_entry take the CPU instead.
// - The C file's #define aliases for the current CPU's TSS, stacks and
//   GDT pointer become locals and indices.
@mode(kernel) module gdt64;

// include/smp64.h, include/gdt64.h
constexpr usize SMP64_MAX_CPUS = 8;
constexpr u16 GDT64_TSS_SEL = 0x28;
// null, kcode, kdata, udata, ucode, then each CPU's TSS (2 slots) at 5 + 2 * cpu
constexpr usize GDT_ENTRIES = 7 + 2 * (SMP64_MAX_CPUS - 1);

@packed struct gdt64_entry {
    u16 limit_low;
    u16 base_low;
    u8 base_mid;
    u8 access;
    u8 limit_high_flags;
    u8 base_high;
}
// A system descriptor is two slots wide in long mode: the base is 64-bit.
@packed struct gdt64_tss_entry {
    u16 limit_low;
    u16 base_low;
    u8 base_mid;
    u8 access;
    u8 limit_high_flags;
    u8 base_high;
    u32 base_upper;
    u32 reserved;
}
@packed struct gdt64_ptr {
    u16 limit;
    u64 base;
}
@packed struct tss64 {
    u32 reserved0;
    u64[3] rsp;   // rsp0-2
    u64 reserved1;
    u64[7] ist;   // ist1-7
    u64 reserved2;
    u16 reserved3;
    u16 iomap_base;
}

static gdt64_entry[GDT_ENTRIES][SMP64_MAX_CPUS] gdt_all = {};
static gdt64_ptr[SMP64_MAX_CPUS] gdt_ptr_all = {};
static tss64[SMP64_MAX_CPUS] tss_all = {};
// 16KB per CPU, in .bss: they must exist before the heap does.
@align(16) static u8[16384][SMP64_MAX_CPUS] df_stack_all = {};
@align(16) static u8[16384][SMP64_MAX_CPUS] nmi_stack_all = {};

extern "C" {
    void gdt64_flush(gdt64_ptr* ptr);
    void tss64_flush(u16 selector);
}

// Base and limit are ignored for code and data in long mode; they are
// written as zero.
unsafe void set_entry(usize cpu, usize i, u8 access, u8 flags) {
    gdt64_entry* e = &mut gdt_all[cpu][i];
    e->limit_low = 0;
    e->base_low = 0;
    e->base_mid = 0;
    e->access = access;
    e->limit_high_flags = flags;
    e->base_high = 0;
}

unsafe void set_tss_entry(usize cpu, usize i, u64 base, u32 limit) {
    gdt64_tss_entry* e = ptr_cast::<gdt64_tss_entry*>(&mut gdt_all[cpu][i]);
    e->limit_low = truncate::<u16>(limit & 0xFFFF);
    e->base_low = truncate::<u16>(base & 0xFFFF);
    e->base_mid = truncate::<u8>((base >> 16) & 0xFF);
    e->access = 0x89; // P=1, DPL=0, type=9: available 64-bit TSS
    e->limit_high_flags = truncate::<u8>((limit >> 16) & 0x0F);
    e->base_high = truncate::<u8>((base >> 24) & 0xFF);
    e->base_upper = truncate::<u32>(base >> 32);
    e->reserved = 0;
}

extern "C" void gdt64_set_kernel_stack_cpu(c_int cpu, u64 rsp0) {
    unsafe { tss_all[usize(cpu)].rsp[0] = rsp0; }
}

extern "C" void gdt64_set_kernel_stack(u64 rsp0) { gdt64_set_kernel_stack_cpu(0, rsp0); }

extern "C" u64 gdt64_ist_stack(c_int index) {
    if (index >= 1 && index <= 7) unsafe { return tss_all[0].ist[usize(index - 1)]; }
    return 0;
}

extern "C" void gdt64_install() { gdt64_install_cpu(0); }

extern "C" void gdt64_install_cpu(c_int cpu_arg) {
    usize cpu = usize(cpu_arg);
    unsafe {
        tss64* t = &mut tss_all[cpu];
        u8* p = ptr_cast::<u8*>(t);
        for (usize i = 0; i < sizeof(tss64); i++) p[i] = 0;

        // A stack grows down: the CPU wants the top, rounded to 16.
        t->ist[0] = (u64(addr(&df_stack_all[cpu])) + u64(sizeof(u8[16384]))) & ~0xF;
        t->ist[1] = (u64(addr(&nmi_stack_all[cpu])) + u64(sizeof(u8[16384]))) & ~0xF;
        // No I/O permission bitmap: the base past the end of the segment.
        t->iomap_base = u16(sizeof(tss64));

        set_entry(cpu, 0, 0, 0);       // null
        set_entry(cpu, 1, 0x9A, 0xA0); // kernel code: P,S,exec,read, L=1
        set_entry(cpu, 2, 0x92, 0x00); // kernel data: P,S,write
        // User data before user code: sysret derives cs and ss from one MSR.
        set_entry(cpu, 3, 0xF2, 0x00); // user data: DPL=3
        set_entry(cpu, 4, 0xFA, 0xA0); // user code: DPL=3, L=1
        set_tss_entry(cpu, 5 + 2 * cpu, u64(addr(t)), u32(sizeof(tss64)) - 1);

        gdt64_ptr* gp = &mut gdt_ptr_all[cpu];
        gp->limit = u16(sizeof(gdt64_entry[GDT_ENTRIES])) - 1;
        gp->base = u64(addr(&gdt_all[cpu]));
        gdt64_flush(gp);
        tss64_flush(GDT64_TSS_SEL + 16 * u16(cpu));
    }
}

// Which CPU this is, from the task register: each CPU's TSS has its own slot.
extern "C" c_int gdt64_cpu() {
    u16 tr = 0;
    unsafe { asm volatile ("str %0" : "=r"(tr)); }
    return c_int((tr - GDT64_TSS_SEL) / 16);
}
