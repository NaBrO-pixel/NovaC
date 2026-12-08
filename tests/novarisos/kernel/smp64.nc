// smp64.nc - NovarisOS kernel/smp64.c ported to NovaC: finding and
// starting the application processors, and the big kernel lock.
//
// Differences from the C file:
// - The trampoline's bytes and length, defined by boot/ap_blob.s, are
//   imported statics (D-051). `ap_trampoline_bin` is a C array of unknown
//   length, so it is imported as its first byte and copied from `&`.
// - C's `volatile int` statics (the lock word, its owner, the per-CPU
//   flags) are plain statics read and written only through volatile_load
//   and volatile_store; the exported `smp64_active` too.
// - NovaC has no atomics yet (F-700). The lock's
//   __atomic_exchange_n(&bkl, 1, __ATOMIC_ACQUIRE) is `xchgl` in `asm`
//   with a memory clobber: on x86 an xchg with memory is locked and a full
//   barrier, which is what GCC emits for it. The release store is a
//   compiler barrier and a volatile store: x86 does not reorder a store
//   after earlier loads and stores, which is what GCC relies on for
//   __atomic_store_n(..., __ATOMIC_RELEASE), a plain mov.
// - The two interrupt handlers, static in C, are registered with idt64 as
//   C function pointers, so they are extern "C" and global here, named
//   smp64_ap_timer_irq and smp64_kick_irq.
// - The values handed to the trampoline are written with volatile_store,
//   so they are in memory before the STARTUP IPI that makes the AP read
//   them; the C file relies on the call that follows.
@mode(kernel) module smp64;

// include/smp64.h
constexpr usize SMP64_MAX_CPUS = 8;
constexpr u8 SMP64_TIMER_VECTOR = 0xF0;
constexpr u8 SMP64_KICK_VECTOR = 0xF1;

// include/paging64.h
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;
constexpr u64 MMIO64_BASE = 0xFFFF888000000000;

constexpr u64 KERNEL_VMA_ = 0xFFFFFFFF80000000;

// The local APIC, mapped in the MMIO window above the framebuffer.
constexpr u64 LAPIC_VIRT = MMIO64_BASE + 0x100000000;
constexpr u32 LAPIC_ID = 0x020;
constexpr u32 LAPIC_EOI = 0x0B0;
constexpr u32 LAPIC_SVR = 0x0F0;
constexpr u32 LAPIC_ICR_LO = 0x300;
constexpr u32 LAPIC_ICR_HI = 0x310;
constexpr u32 LAPIC_LVT_TMR = 0x320;
constexpr u32 LAPIC_TMR_INIT = 0x380;
constexpr u32 LAPIC_TMR_CUR = 0x390;
constexpr u32 LAPIC_TMR_DIV = 0x3E0;

constexpr u64 TRAMPOLINE_PHYS = 0x8000;
constexpr usize AP_STACK = 16384;

// include/idt64.h: rax..r15, int_no, err_code, rip, cs, rflags, rsp, ss.
struct registers64_t {
    u64[22] regs;
}
constexpr usize REG_CS = 18;

extern "C" {
    // boot/ap_blob.s
    static const u8 ap_trampoline_bin;
    static const u64 ap_trampoline_len;

    u64 clock64_ticks();
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    void serial64_putc(c_char c);
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    c_int paging64_map_mmio(u64 virt, u64 phys, u64 bytes);
    c_int gdt64_cpu();
    void gdt64_install_cpu(c_int cpu);
    void gdt64_set_kernel_stack_cpu(c_int cpu, u64 rsp0);
    void idt64_load();
    void syscall64_init_cpu(c_int cpu);
    void register_interrupt_handler64(u8 n, @callconv(c) void fn(registers64_t*) handler);
    c_int sched64_current();
    void sched64_set_current_raw(c_int i);
    c_int proc64_current_pid();
    void proc64_set_current(c_int pid);
    c_int sched64_run_this_cpu();
    void sched64_tick(registers64_t* frame);
    void sched64_park_current(const registers64_t* frame);
}

static u64 lapic = 0; // the APIC's virtual address, or 0 before smp64_init
static c_int ncpus = 1;
static c_int[SMP64_MAX_CPUS] online = {}; // volatile
static u64 kernel_cr3 = 0;

// The trampoline's page tables: an identity map of the first 2MB beside
// the kernel's own upper half, in the image and so below 4GB (the
// trampoline loads CR3 with a 32-bit mov).
@align(4096) static u64[512] tr_pml4 = {};
@align(4096) static u64[512] tr_pdpt = {};
@align(4096) static u64[512] tr_pd = {};

// Each AP's first stack: where it runs until it has a task.
@align(16) static u8[AP_STACK][SMP64_MAX_CPUS] ap_stacks = {};

unsafe u64 image_phys(u64 a) { return a - KERNEL_VMA_; }

unsafe u32 lapic_read(u32 reg) { return volatile_load::<u32>(ptr_from_addr::<u32>(usize(lapic + u64(reg)))); }
unsafe void lapic_write(u32 reg, u32 v) {
    volatile_store::<u32>(ptr_from_addr::<u32>(usize(lapic + u64(reg))), v);
    lapic_read(LAPIC_ID); // posted write: read it back
}

unsafe u64 read_msr(u32 msr) {
    u32 lo;
    u32 hi;
    asm volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
    return (u64(hi) << 32) | u64(lo);
}

unsafe u64 read_cr3_() {
    u64 v;
    asm volatile ("mov %%cr3, %0" : "=r"(v));
    return v;
}

// Waits `ms` milliseconds on the PIT-driven clock, which the caller has
// running.
unsafe void wait_ms(u64 ms) {
    u64 until = clock64_ticks() + ms;
    while (clock64_ticks() < until) asm volatile ("hlt");
}

extern "C" c_int smp64_cpus() { unsafe { return ncpus; } }

extern "C" u32 smp64_lapic_id() {
    unsafe { return lapic != 0 ? lapic_read(LAPIC_ID) >> 24 : 0; }
}

extern "C" void smp64_lapic_eoi() {
    unsafe { if (lapic != 0) lapic_write(LAPIC_EOI, 0); }
}

unsafe void lapic_enable() {
    // Software-enable, spurious vector 0xFF.
    lapic_write(LAPIC_SVR, 0x100 | 0xFF);
}

// --- the big kernel lock (see the C file for the design) ---------------

@export("smp64_active") static c_int smp64_active = 0; // volatile
@export("smp64_cpu") static c_int smp64_cpu = 0;       // the lock holder's CPU

// What the lock costs, per CPU (smp64_report).
static u64[SMP64_MAX_CPUS] smp64_spin_cycles = {};
static u64[SMP64_MAX_CPUS] smp64_contended = {};
static u64[SMP64_MAX_CPUS] smp64_acquired = {};
static u64 smp64_kicks = 0;

unsafe u64 tsc_now() {
    u32 lo;
    u32 hi;
    asm volatile ("rdtsc" : "=a"(lo), "=d"(hi));
    return (u64(hi) << 32) | u64(lo);
}

static c_int bkl = 0;        // volatile
static c_int bkl_owner = -1; // volatile
static c_int bkl_depth = 0;

struct cpu_ctx {
    c_int sched_current;
    c_int proc_pid;
}
static cpu_ctx[SMP64_MAX_CPUS] ctx = {};

unsafe c_int vload(const c_int* p) { return volatile_load::<c_int>(p); }
unsafe void vstore(c_int* p, c_int v) { volatile_store::<c_int>(p, v); }
unsafe bool active() { return vload(&smp64_active) != 0; }

// __atomic_exchange_n(&bkl, v, __ATOMIC_ACQUIRE)
unsafe c_int bkl_exchange(c_int v) {
    c_int old = v;
    c_int* p = &mut bkl;
    asm volatile ("xchgl %0, (%1)" : "+r"(old) : "r"(p) : "memory");
    return old;
}

// __atomic_store_n(&bkl, 0, __ATOMIC_RELEASE)
unsafe void bkl_release() {
    asm volatile ("" : : : "memory");
    vstore(&mut bkl, 0);
}

unsafe c_int this_cpu() {
    c_int c = gdt64_cpu();
    return c >= 0 && c < c_int(SMP64_MAX_CPUS) ? c : 0;
}

extern "C" void smp64_enter() {
    unsafe {
        if (!active()) return;
        c_int cpu = this_cpu();
        usize i = usize(cpu);
        if (vload(&bkl_owner) == cpu) {
            bkl_depth += 1;
            return;
        }
        if (bkl_exchange(1) != 0) {
            u64 t0 = tsc_now();
            while (bkl_exchange(1) != 0)
                while (vload(&bkl) != 0) asm volatile ("pause");
            smp64_spin_cycles[i] = smp64_spin_cycles[i] +% (tsc_now() -% t0);
            smp64_contended[i] += 1;
        }
        smp64_acquired[i] += 1;
        vstore(&mut bkl_owner, cpu);
        bkl_depth = 1;
        smp64_cpu = cpu;
        sched64_set_current_raw(ctx[i].sched_current);
        proc64_set_current(ctx[i].proc_pid);
    }
}

unsafe void release() {
    usize cpu = usize(smp64_cpu);
    ctx[cpu].sched_current = sched64_current();
    ctx[cpu].proc_pid = proc64_current_pid();
    bkl_depth = 0;
    vstore(&mut bkl_owner, -1);
    bkl_release();
}

extern "C" void smp64_exit() {
    unsafe {
        if (!active() || vload(&bkl_owner) != this_cpu()) return;
        bkl_depth -= 1;
        if (bkl_depth > 0) return;
        release();
    }
}

// Out to ring 3 for good: whatever nesting the kernel was in is abandoned.
extern "C" void smp64_leave_to_user() {
    unsafe {
        if (!active() || vload(&bkl_owner) != this_cpu()) return;
        release();
    }
}

// Around a halt: give the lock up entirely, then take it back at the same
// depth.
extern "C" c_int smp64_release_all() {
    unsafe {
        if (!active() || vload(&bkl_owner) != this_cpu()) return 0;
        c_int depth = bkl_depth;
        release();
        return depth;
    }
}

extern "C" void smp64_reacquire(c_int depth) {
    if (depth == 0) return;
    smp64_enter();
    unsafe { bkl_depth = depth; }
}

// kernel_main's return from a run: whatever path brought the CPU back, it
// holds the lock once now.
extern "C" void smp64_kernel_holds() {
    unsafe {
        if (!active()) return;
        if (vload(&bkl_owner) != this_cpu()) smp64_enter();
        bkl_depth = 1;
    }
}

extern "C" c_int smp64_this() { unsafe { return active() ? smp64_cpu : 0; } }

// --- spreading processes -------------------------------------------------

static c_int spread_next = 0;
static c_int spreading = 0; // volatile

// The CPU a new process runs on: every CPU in turn while spreading, the
// bootstrap one otherwise.
extern "C" c_int smp64_pick_cpu() {
    unsafe {
        if (vload(&spreading) == 0 || ncpus < 2) return 0;
        spread_next = (spread_next + 1) % ncpus;
        return spread_next;
    }
}

// --- the application processors' scheduling ------------------------------

static u32 lapic_ticks_per_ms = 0;
@align(16) static u8[AP_STACK][SMP64_MAX_CPUS] ap_int_stacks = {};
static c_int quiesce = 0;                          // volatile
static c_int[SMP64_MAX_CPUS] halted = {};          // volatile
static c_int[SMP64_MAX_CPUS] parked = {};          // volatile

// Wakes every other CPU that is halted with nothing to run, with a fixed
// IPI on SMP64_KICK_VECTOR whose handler only acknowledges it.
extern "C" void smp64_kick_halted() {
    unsafe {
        if (!active()) return;
        c_int me = smp64_cpu;
        for (c_int c = 0; c < ncpus; c++) {
            if (c == me || vload(&halted[usize(c)]) == 0) continue;
            lapic_write(LAPIC_ICR_HI, u32(c) << 24);
            lapic_write(LAPIC_ICR_LO, 0x4000 | u32(SMP64_KICK_VECTOR)); // fixed, assert
            smp64_kicks += 1;
        }
    }
}

extern "C" void smp64_set_halted(c_int on) {
    unsafe { if (active()) vstore(&mut halted[usize(smp64_cpu)], on); }
}

extern "C" void smp64_kick_irq(registers64_t* r) { smp64_lapic_eoi(); }

unsafe void lapic_timer_start() {
    lapic_write(LAPIC_TMR_DIV, 0x3);                                     // divide by 16
    lapic_write(LAPIC_LVT_TMR, (u32(1) << 17) | u32(SMP64_TIMER_VECTOR)); // periodic
    // Every 4ms: the scheduler's timeslice.
    lapic_write(LAPIC_TMR_INIT, 4 * (lapic_ticks_per_ms != 0 ? lapic_ticks_per_ms : 100000));
}

unsafe void kernel_space() {
    asm volatile ("mov %0, %%cr3" : : "r"(kernel_cr3) : "memory");
}

// An AP with nothing to do: no lock, the kernel's own page tables,
// interrupts on for the timer. Picks up any task pinned to it.
@noreturn extern "C" void smp64_ap_idle() {
    while (true) {
        smp64_enter();
        unsafe {
            // Only once scheduling is on: before that the lock is not live.
            if (active() && vload(&quiesce) == 0) {
                vstore(&mut parked[usize(smp64_cpu)], 0);
                sched64_run_this_cpu(); // returns only if none
            }
            vstore(&mut parked[usize(smp64_cpu)], 1);
            vstore(&mut halted[usize(smp64_cpu)], 1);
            c_int me = smp64_cpu;
            smp64_leave_to_user();
            kernel_space();
            asm volatile ("sti; hlt; cli");
            vstore(&mut halted[usize(me)], 0);
        }
    }
}

// The APs' timer: a scheduler tick for whatever this CPU is running.
extern "C" void smp64_timer_tick(c_void* frame) {
    smp64_lapic_eoi();
    unsafe {
        // Before scheduling starts an AP has nothing to schedule.
        if (!active()) return;
        registers64_t* r = ptr_cast::<registers64_t*>(frame);
        // The run is over: whatever this CPU was running is dropped and it
        // parks. Only a tick that interrupted a program parks.
        if (vload(&quiesce) != 0) {
            if ((r->regs[REG_CS] & 3) != 3) return;
            sched64_park_current(r);
            smp64_ap_idle();
        }
        sched64_tick(r);
    }
}

extern "C" c_int smp64_quiescing() { unsafe { return vload(&quiesce); } }

extern "C" void smp64_ap_timer_irq(registers64_t* r) {
    unsafe { smp64_timer_tick(ptr_cast::<c_void*>(r)); }
}

// Starts scheduling on the APs: from here on new processes are spread
// over every CPU and the lock is live.
extern "C" void smp64_start_scheduling() {
    unsafe {
        if (ncpus < 2) return;
        vstore(&mut quiesce, 0);
        // This CPU is inside the kernel, and so holds the lock.
        vstore(&mut bkl, 1);
        vstore(&mut bkl_owner, 0);
        bkl_depth = 1;
        smp64_cpu = 0;
        // Every AP starts with nothing running.
        for (usize c = 1; c < SMP64_MAX_CPUS; c++) {
            ctx[c].sched_current = -1;
            ctx[c].proc_pid = -1;
        }
        vstore(&mut smp64_active, 1);
        vstore(&mut spreading, 1);
        serial64_puts(c"NOVARIS64: [smp] scheduling on ");
        serial64_putdec(u64(ncpus));
        serial64_puts(c" CPUs\n");
    }
}

// The end of a run: no more spreading, and every AP's task dropped and the
// AP parked. The caller holds the lock; it is let go while the APs park.
extern "C" void smp64_quiesce() {
    unsafe {
        if (!active()) return;
        vstore(&mut spreading, 0);
        vstore(&mut quiesce, 1);
        c_int depth = smp64_release_all();
        for (c_int spin = 0; spin < 2000; spin++) {
            bool all = true;
            for (c_int c = 1; c < ncpus; c++)
                if (vload(&parked[usize(c)]) == 0) all = false;
            if (all) break;
            asm volatile ("sti; hlt; cli");
        }
        smp64_reacquire(depth);
    }
}

// --- an application processor's first NovaC --------------------------------

extern "C" void smp64_ap_entry(u64 cpu) {
    unsafe {
        // SSE on (CR0.MP, not EM; CR4.OSFXSR, OSXMMEXCPT), and write
        // protection honoured in ring 0 (CR0.WP), as on the bootstrap CPU.
        u64 cr0;
        asm volatile ("mov %%cr0, %0" : "=r"(cr0));
        cr0 = (cr0 & 0xFFFFFFFFFFFFFFFB) | (u64(1) << 1) | (u64(1) << 16);
        asm volatile ("mov %0, %%cr0" : : "r"(cr0) : "memory");
        u64 cr4;
        asm volatile ("mov %%cr4, %0" : "=r"(cr4));
        cr4 = cr4 | (u64(1) << 9) | (u64(1) << 10);
        asm volatile ("mov %0, %%cr4" : : "r"(cr4) : "memory");

        // Off the trampoline's tables and onto the kernel's.
        asm volatile ("mov %0, %%cr3" : : "r"(kernel_cr3) : "memory");

        // This CPU's own descriptor tables and interrupt stack, the shared
        // IDT, and its SYSCALL entry.
        usize i = usize(cpu);
        c_int c = c_int(cpu);
        gdt64_install_cpu(c);
        gdt64_set_kernel_stack_cpu(c, u64(addr(&ap_int_stacks[i])) + u64(AP_STACK));
        idt64_load();
        syscall64_init_cpu(c);

        lapic_enable();
        lapic_timer_start();
        vstore(&mut parked[i], 1);
        vstore(&mut online[i], 1);
    }
    smp64_ap_idle();
}

// --- starting them -----------------------------------------------------------

unsafe void send_ipi(u32 apic_id, u32 low) {
    lapic_write(LAPIC_ICR_HI, apic_id << 24);
    lapic_write(LAPIC_ICR_LO, low);
    for (c_int spin = 0; spin < 1000000 && (lapic_read(LAPIC_ICR_LO) & (u32(1) << 12)) != 0; spin++)
        asm volatile ("pause");
}

u64 entry_addr(@callconv(c) void fn(u64) f) { return u64(addr(ptr_cast::<c_void*>(f))); }

extern "C" c_int smp64_init() {
    unsafe {
        u64 apic_base = read_msr(0x1B) & 0xFFFFF000;
        if (paging64_map_mmio(LAPIC_VIRT, apic_base, 4096) != 0) {
            serial64_puts(c"NOVARIS64: [smp] cannot map the local APIC\n");
            return 1;
        }
        lapic = LAPIC_VIRT;
        lapic_enable();

        kernel_cr3 = read_cr3_() & 0x000FFFFFFFFFF000;
        u64* boot_pml4 = ptr_from_addr::<u64>(usize(PHYSMAP64_BASE + kernel_cr3));

        kmemset(ptr_cast::<c_void*>(&mut tr_pml4), 0, sizeof(u64[512]));
        kmemset(ptr_cast::<c_void*>(&mut tr_pdpt), 0, sizeof(u64[512]));
        kmemset(ptr_cast::<c_void*>(&mut tr_pd), 0, sizeof(u64[512]));
        tr_pd[0] = 0 | 0x83; // 2MB, P|W|PS
        tr_pdpt[0] = image_phys(u64(addr(&tr_pd))) | 0x3;
        tr_pml4[0] = image_phys(u64(addr(&tr_pdpt))) | 0x3;
        for (usize i = 256; i < 512; i++) tr_pml4[i] = boot_pml4[i];

        // The LAPIC timer's rate, against the PIT: count down for 20ms.
        lapic_write(LAPIC_TMR_DIV, 0x3);
        lapic_write(LAPIC_LVT_TMR, u32(1) << 16); // masked, one-shot
        lapic_write(LAPIC_TMR_INIT, 0xFFFFFFFF);
        wait_ms(20);
        lapic_ticks_per_ms = (0xFFFFFFFF - lapic_read(LAPIC_TMR_CUR)) / 20;
        lapic_write(LAPIC_TMR_INIT, 0);

        register_interrupt_handler64(SMP64_TIMER_VECTOR, smp64_ap_timer_irq);
        register_interrupt_handler64(SMP64_KICK_VECTOR, smp64_kick_irq);

        u64 tramp = PHYSMAP64_BASE + TRAMPOLINE_PHYS;
        kmemcpy(ptr_from_addr::<c_void>(usize(tramp)), ptr_cast::<const c_void*>(&ap_trampoline_bin),
                usize(ap_trampoline_len));
        u64* params = ptr_from_addr::<u64>(usize(tramp + 4096 - 32));

        for (usize cpu = 1; cpu < SMP64_MAX_CPUS; cpu++) {
            volatile_store::<u64>(&mut params[0], image_phys(u64(addr(&tr_pml4))));
            volatile_store::<u64>(&mut params[1], u64(addr(&ap_stacks[cpu])) + u64(AP_STACK));
            volatile_store::<u64>(&mut params[2], entry_addr(smp64_ap_entry));
            volatile_store::<u64>(&mut params[3], u64(cpu));

            u32 startup = 0x4600 | u32(TRAMPOLINE_PHYS >> 12);
            send_ipi(u32(cpu), 0x4500); // INIT
            wait_ms(10);
            send_ipi(u32(cpu), startup); // STARTUP
            wait_ms(1);
            if (vload(&online[cpu]) == 0) send_ipi(u32(cpu), startup);
            u64 until = clock64_ticks() + 200;
            while (vload(&online[cpu]) == 0 && clock64_ticks() < until) asm volatile ("hlt");
            if (vload(&online[cpu]) == 0) break;
            ncpus = c_int(cpu) + 1;
        }

        serial64_puts(c"NOVARIS64: [smp] ");
        serial64_putdec(u64(ncpus));
        serial64_puts(ncpus == 1 ? c" CPU\n" : c" CPUs online\n");
        return ncpus;
    }
}

// The kernel's own page tables, for a CPU that has nothing loaded it can
// trust.
extern "C" void smp64_kernel_space() {
    unsafe { if (active()) kernel_space(); }
}

extern "C" void smp64_report() {
    unsafe {
        if (ncpus < 2) return;
        for (c_int c = 0; c < ncpus; c++) {
            usize i = usize(c);
            serial64_puts(c"NOVARIS64: [smp] cpu ");
            serial64_putdec(u64(c));
            serial64_puts(c": lock taken ");
            serial64_putdec(smp64_acquired[i]);
            serial64_puts(c", waited for ");
            serial64_putdec(smp64_contended[i]);
            serial64_puts(c" times, ");
            serial64_putdec(smp64_spin_cycles[i] / 1000000);
            serial64_puts(c"M cycles spinning\n");
        }
        serial64_puts(c"NOVARIS64: [smp] wake-up IPIs sent: ");
        serial64_putdec(smp64_kicks);
        serial64_putc(c_char(10));
    }
}
