// sched64.nc - NovarisOS kernel/sched64.c ported to NovaC: round-robin
// preemption inside the timer interrupt, blocking and waking (futexes,
// deadlines, signals), and handing tasks to the other CPUs.
//
// Differences from the C file:
// - task64_t's 512-byte FXSAVE area must be 16-byte aligned. C aligns the
//   member; NovaC has no field alignment, so the layout puts it at offset
//   272 (with explicit padding) and the table is @align(16) with a size
//   that is a multiple of 16. A constant below checks the layout at
//   compile time; sched64_init checks the address and prints a
//   `NOVARIS64: FAIL` line, which fails the test, if it is wrong.
// - C's `volatile` statics (each CPU's idling flag, the exported
//   sched64_external_wakers and sched64_idle_cycles) are read and written
//   with volatile_load/volatile_store; smp64's `smp64_active` is an
//   imported static (D-051), read the same way.
// - `#ifndef SCHED64_SLICE_TICKS` is an @config constexpr (D-050).
// - The function statics (tasks_full's flag, sched64_resume's per-CPU
//   frame copies) are module statics.
// - Counters C lets wrap (the TSC difference, idle cycles) use `+%`/`-%`.
@mode(kernel) module sched64;

// include/sched64.h, include/smp64.h
constexpr c_int SCHED64_MAX_TASKS = 1024;
constexpr u64 SCHED64_COND_KEY = 0xFFFFFFFFFFFFFF01;
constexpr usize SMP64_MAX_CPUS = 8;

constexpr u64 UCODE_SEL_RPL3 = 0x23;
constexpr u64 UDATA_SEL_RPL3 = 0x1B;
constexpr u64 RFLAGS_IF = 0x202; // IF, plus the bit that is always set

constexpr u32 IA32_FS_BASE = 0xC0000100;
constexpr u32 IA32_GS_BASE = 0xC0000101;

// How long a task keeps the processor before the timer takes it, in ticks.
@config constexpr u64 SCHED64_SLICE_TICKS = 4;

// include/idt64.h
struct registers64_t {
    u64 rax;
    u64 rbx;
    u64 rcx;
    u64 rdx;
    u64 rsi;
    u64 rdi;
    u64 rbp;
    u64 r8;
    u64 r9;
    u64 r10;
    u64 r11;
    u64 r12;
    u64 r13;
    u64 r14;
    u64 r15;
    u64 int_no;
    u64 err_code;
    u64 rip;
    u64 cs;
    u64 rflags;
    u64 rsp;
    u64 ss;
}
struct vmspace64_t {
    u64 pml4_phys;
}

extern "C" {
    static const c_int smp64_active; // volatile in C; read with volatile_load

    u64 clock64_ticks();
    c_int smp64_this();
    void smp64_set_halted(c_int on);
    c_int smp64_release_all();
    void smp64_reacquire(c_int depth);
    void smp64_kernel_space();
    c_int smp64_quiescing();
    @noreturn void smp64_ap_idle();
    void smp64_kick_halted();
    void smp64_leave_to_user();
    c_int proc64_current_pid();
    c_int proc64_cpu_of(c_int pid);
    void proc64_set_current(c_int pid);
    c_int idt64_irq_is_masked(c_int irq);
    void vmspace64_switch(const vmspace64_t* vs);
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    void serial64_puthex(u64 v);
    void serial64_putc(c_char c);
    @noreturn void sched64_resume_raw(const registers64_t* regs); // syscall64.s
}

struct task64_t {
    registers64_t regs;
    vmspace64_t space;
    u64 fs_base;     // the thread pointer, per thread
    u64 gs_base;     // and the TEB, which Wine keeps at GS
    u64 wait_addr;   // the futex it is blocked on, 0 if awake
    u64 wake_rax;    // what rax becomes when this thread is woken
    u64 timeout_rax; // what rax becomes when the deadline ends the wait
    u32 wait_bits;   // FUTEX_WAIT_BITSET's mask; all ones otherwise
    u64 deadline;    // the tick this thread stops waiting at, or 0
    u64 signal_restart; // the syscall to re-run if a signal ends the wait
    c_int pid;       // the process this thread belongs to
    c_int cpu;       // the CPU it runs on: its process's
    c_int blocked;
    c_int used;
    u8[8] pad;       // to offset 272, so that fpu is 16-byte aligned
    u8[512] fpu;     // the x87/SSE register file, as FXSAVE writes it
}

unsafe void fpu_save(u8* area) { asm volatile ("fxsave64 (%0)" : : "r"(area) : "memory"); }
unsafe void fpu_restore(const u8* area) { asm volatile ("fxrstor64 (%0)" : : "r"(area) : "memory"); }

// What a thread that has never run starts with, taken from the hardware.
@align(16) static u8[512] fpu_initial = {};

unsafe u64 read_msr_base(u32 msr) {
    u32 lo;
    u32 hi;
    asm volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
    return (u64(hi) << 32) | u64(lo);
}
unsafe void write_msr_base(u32 msr, u64 v) {
    u32 lo = truncate::<u32>(v);
    u32 hi = truncate::<u32>(v >> 32);
    asm volatile ("wrmsr" : : "c"(msr), "a"(lo), "d"(hi));
}
unsafe u64 read_fs_base() { return read_msr_base(IA32_FS_BASE); }
unsafe void write_fs_base(u64 v) { write_msr_base(IA32_FS_BASE, v); }
// GS is per thread too: Wine keeps the Windows TEB there, and this kernel
// does not use swapgs.
unsafe u64 read_gs_base() { return read_msr_base(IA32_GS_BASE); }
unsafe void write_gs_base(u64 v) { write_msr_base(IA32_GS_BASE, v); }

@align(16) static task64_t[usize(SCHED64_MAX_TASKS)] tasks = {};

unsafe task64_t* task(c_int i) { return &mut tasks[usize(i)]; }

// A task this CPU may run: its process is pinned here.
unsafe bool mine(c_int i) { return task(i)->used != 0 && task(i)->cpu == smp64_this(); }

static c_int task_total = 0;
static c_int current = -1;
// One past the highest slot handed out since sched64_init; every scan
// stops here.
static c_int task_hwm = 0;
static u64 switch_count = 0;
static u64 slice_start = 0;
static u64 stop_after = 0;
static u64 stop_rip = 0;

extern "C" void sched64_init() {
    unsafe {
        // A clean x87 state, then the default MXCSR (0x1F80) over it.
        asm volatile ("fninit");
        fpu_save(&mut fpu_initial[0]);
        u32* mxcsr = ptr_cast::<u32*>(&mut fpu_initial[24]);
        *mxcsr = 0x1F80;

        // FXSAVE needs every task's area 16-byte aligned (see the top).
        if ((addr(&tasks[1].fpu) & 15) != 0)
            serial64_puts(c"NOVARIS64: FAIL sched64: the FXSAVE areas are not 16-byte aligned\n");

        for (c_int i = 0; i < SCHED64_MAX_TASKS; i++) task(i)->used = 0;
        task_hwm = 0;
        task_total = 0;
        current = -1;
        switch_count = 0;
        stop_after = 0;
        stop_rip = 0;
    }
}

// Says once that the task table is full.
static c_int said_full = 0;

unsafe void tasks_full() {
    if (said_full != 0) return;
    said_full = 1;
    c_int blocked = 0;
    c_int running = 0;
    for (c_int k = 0; k < task_hwm; k++) {
        if (task(k)->blocked != 0) blocked += 1;
        else running += 1;
    }
    serial64_puts(c"NOVARIS64: [sched] all ");
    serial64_putdec(u64(SCHED64_MAX_TASKS));
    serial64_puts(c" task slots in use - ");
    serial64_putdec(u64(running));
    serial64_puts(c" runnable, ");
    serial64_putdec(u64(blocked));
    serial64_puts(c" blocked\n");
}

// Every task, and what it is waiting for: printed when a run gives up.
extern "C" void sched64_dump_blocked() {
    unsafe {
        c_int live = 0;
        c_int blocked = 0;
        serial64_puts(c"\nNOVARIS64: [tasks] --- every live task at the deadline ---\n");
        for (c_int i = 0; i < task_hwm; i++) {
            task64_t* t = task(i);
            if (t->used == 0) continue;
            live += 1;
            if (t->blocked != 0) blocked += 1;
            serial64_puts(c"NOVARIS64: [tasks] slot ");
            serial64_putdec(u64(i));
            serial64_puts(c" pid ");
            serial64_putdec(bitcast::<u64>(i64(t->pid)));
            serial64_puts(t->blocked != 0 ? c" BLOCKED on " : c" runnable   ");
            if (t->blocked != 0) serial64_puthex(t->wait_addr);
            serial64_puts(c" rip=");
            serial64_puthex(t->regs.rip);
            serial64_putc(c_char(10));
        }
        serial64_puts(c"NOVARIS64: [tasks] ");
        serial64_putdec(u64(live));
        serial64_puts(c" live, ");
        serial64_putdec(u64(blocked));
        serial64_puts(c" blocked, ");
        serial64_putdec(u64(live - blocked));
        serial64_puts(c" runnable\n");
    }
}

// Enough of a task to read its stacks from outside. 0 if the slot is empty.
extern "C" c_int sched64_task_peek(c_int i, c_int* pid, u64* wait, u64* gs, u64* rsp, vmspace64_t* space) {
    unsafe {
        if (i < 0 || i >= SCHED64_MAX_TASKS || task(i)->used == 0) return 0;
        task64_t* t = task(i);
        *pid = t->pid;
        *wait = t->blocked != 0 ? t->wait_addr : 0;
        *gs = t->gs_base;
        *rsp = t->regs.rsp;
        *space = t->space;
        return 1;
    }
}

// What slot `i` is blocked on, or 0 if it is not blocked.
extern "C" u64 sched64_blocked_on(c_int i) {
    unsafe {
        if (i < 0 || i >= SCHED64_MAX_TASKS) return 0;
        if (task(i)->used == 0 || task(i)->blocked == 0) return 0;
        return task(i)->wait_addr;
    }
}

extern "C" c_int sched64_blocked_pid(c_int i) {
    unsafe {
        if (i < 0 || i >= SCHED64_MAX_TASKS) return -1;
        if (task(i)->used == 0 || task(i)->blocked == 0) return -1;
        return task(i)->pid;
    }
}

extern "C" c_int sched64_pid_tasks(c_int pid) {
    unsafe {
        c_int n = 0;
        for (c_int i = 0; i < task_hwm; i++)
            if (task(i)->used != 0 && task(i)->pid == pid) n += 1;
        return n;
    }
}

extern "C" c_int sched64_space_in_use(u64 pml4_phys) {
    unsafe {
        if (pml4_phys == 0) return 1; // never free nothing
        for (c_int i = 0; i < task_hwm; i++)
            if (task(i)->used != 0 && task(i)->space.pml4_phys == pml4_phys) return 1;
        return 0;
    }
}

// A free slot, raising the high-water mark; -1 (said once) when full.
unsafe c_int free_slot() {
    c_int i = 0;
    while (i < SCHED64_MAX_TASKS && task(i)->used != 0) i += 1;
    if (i < SCHED64_MAX_TASKS && i + 1 > task_hwm) task_hwm = i + 1;
    if (i == SCHED64_MAX_TASKS) {
        tasks_full();
        return -1;
    }
    return i;
}

unsafe void initial_fpu(task64_t* t) {
    for (usize b = 0; b < 512; b++) t->fpu[b] = fpu_initial[b];
}

extern "C" c_int sched64_add(u64 rip, u64 rsp, u64 arg, const vmspace64_t* space) {
    unsafe {
        c_int i = free_slot();
        if (i < 0) return -1;
        task64_t* t = task(i);

        registers64_t zero = {};
        t->regs = zero;

        // A thread that has never run still needs a valid register file.
        t->gs_base = read_gs_base();
        initial_fpu(t);

        // The frame iretq consumes the first time: ring-3 selectors, and
        // IF set, since only the timer preempts it.
        t->regs.rip = rip;
        t->regs.rsp = rsp;
        t->regs.cs = UCODE_SEL_RPL3;
        t->regs.ss = UDATA_SEL_RPL3;
        t->regs.rflags = RFLAGS_IF;
        t->regs.rdi = arg;

        t->space = *space;
        t->fs_base = 0; // a task that has never run has no TLS yet
        t->blocked = 0;
        t->wait_addr = 0;
        // Belongs to whoever is running.
        t->pid = proc64_current_pid();
        t->cpu = proc64_cpu_of(t->pid);
        t->used = 1;
        task_total += 1;
        return i;
    }
}

extern "C" c_int sched64_add_frame_for(const registers64_t* regs, const vmspace64_t* space, u64 fs_base, c_int pid) {
    unsafe {
        c_int i = free_slot();
        if (i < 0) return -1;
        task64_t* t = task(i);
        t->pid = pid;
        t->cpu = proc64_cpu_of(pid);
        t->regs = *regs;
        t->space = *space;
        t->fs_base = fs_base;
        t->blocked = 0;
        t->wait_addr = 0;
        t->used = 1;
        // The path clone and fork take: a register file nobody wrote is
        // one FXRSTOR may refuse.
        t->gs_base = read_gs_base();
        initial_fpu(t);
        task_total += 1;
        return i;
    }
}

// A thread of the process that is running (clone(2)).
extern "C" c_int sched64_add_frame(const registers64_t* regs, const vmspace64_t* space, u64 fs_base) {
    unsafe { return sched64_add_frame_for(regs, space, fs_base, proc64_current_pid()); }
}

// execve replaces the address space under a running task.
extern "C" void sched64_set_current_space(const vmspace64_t* space) {
    unsafe {
        if (current < 0 || task(current)->used == 0) return;
        task(current)->space = *space;
    }
}

extern "C" const vmspace64_t* sched64_current_space() {
    unsafe {
        if (current < 0 || task(current)->used == 0) return null;
        return &task(current)->space;
    }
}

extern "C" void sched64_set_current(c_int index) {
    unsafe {
        current = index;
        // The first task is entered directly rather than switched to.
        if (index >= 0 && index < SCHED64_MAX_TASKS) task(index)->fs_base = read_fs_base();
    }
}

extern "C" c_int sched64_current() { unsafe { return current; } }
extern "C" u64 sched64_switches() { unsafe { return switch_count; } }

extern "C" void sched64_stop_after(u64 switches, u64 exit_rip) {
    unsafe {
        stop_after = switches;
        stop_rip = exit_rip;
    }
}

// syscall64.s reaches into registers64_t by byte offsets; the C file
// asserts them with _Static_assert. Here each is a constant that divides
// by zero, an error at compile time (E4040), if its offset is wrong.
constexpr u64 RAX_AT_0 = 1 / (offsetof(registers64_t, rax) == 0 ? 1 : 0);
constexpr u64 RDI_AT_40 = 1 / (offsetof(registers64_t, rdi) == 40 ? 1 : 0);
constexpr u64 RBP_AT_48 = 1 / (offsetof(registers64_t, rbp) == 48 ? 1 : 0);
constexpr u64 R15_AT_112 = 1 / (offsetof(registers64_t, r15) == 112 ? 1 : 0);
constexpr u64 RIP_AT_136 = 1 / (offsetof(registers64_t, rip) == 136 ? 1 : 0);
constexpr u64 CS_AT_144 = 1 / (offsetof(registers64_t, cs) == 144 ? 1 : 0);
constexpr u64 RFLAGS_AT_152 = 1 / (offsetof(registers64_t, rflags) == 152 ? 1 : 0);
constexpr u64 RSP_AT_160 = 1 / (offsetof(registers64_t, rsp) == 160 ? 1 : 0);
constexpr u64 SS_AT_168 = 1 / (offsetof(registers64_t, ss) == 168 ? 1 : 0);
// And the FXSAVE area's place in a task (see the top).
constexpr u64 FPU_AT_272 = 1 / (offsetof(task64_t, fpu) == 272 && sizeof(task64_t) % 16 == 0 ? 1 : 0);

// --- idling, per CPU -------------------------------------------------------

// True while this CPU has nothing to run and waits for an interrupt: the
// timer must not switch away from the parked thread then.
static c_int[SMP64_MAX_CPUS] idling_cpu = {}; // volatile
@export("sched64_external_wakers") static c_int sched64_external_wakers = 0; // volatile
// Cycles spent halted with nothing to run, for the [cycles] report.
@export("sched64_idle_cycles") static u64 sched64_idle_cycles = 0; // volatile

unsafe bool idling() { return volatile_load::<c_int>(&idling_cpu[usize(smp64_this())]) != 0; }
unsafe void set_idling(c_int v) { volatile_store::<c_int>(&mut idling_cpu[usize(smp64_this())], v); }
unsafe bool smp_active() { return volatile_load::<c_int>(&smp64_active) != 0; }
unsafe bool external_wakers() { return volatile_load::<c_int>(&sched64_external_wakers) != 0; }

unsafe c_int first_runnable() {
    for (c_int i = 0; i < task_hwm; i++)
        if (mine(i) && task(i)->blocked == 0) return i;
    return -1;
}

// Whether anything is waiting on the clock rather than on an event: the
// difference between idle and deadlock.
unsafe bool any_deadline() {
    for (c_int i = 0; i < task_hwm; i++)
        if (task(i)->used != 0 && task(i)->blocked != 0 && task(i)->deadline != 0) return true;
    return false;
}

// Release every blocked thread whose deadline has passed.
unsafe void expire_deadlines() {
    u64 now = clock64_ticks();
    for (c_int i = 0; i < task_hwm; i++) {
        task64_t* t = task(i);
        if (t->used == 0 || t->blocked == 0) continue;
        if (t->deadline == 0 || now < t->deadline) continue;
        t->blocked = 0;
        t->wait_addr = 0;
        t->deadline = 0;
        t->regs.rax = t->timeout_rax;
    }
}

unsafe u64 idle_tsc() {
    u32 lo;
    u32 hi;
    asm volatile ("rdtsc" : "=a"(lo), "=d"(hi));
    return (u64(hi) << 32) | u64(lo);
}

// Halt until an interrupt makes something runnable (`sti; hlt` is one
// unit on x86). -1 when nothing anyone could wake is left.
unsafe c_int idle_until_runnable() {
    c_int n = -1;
    u64 t0 = idle_tsc();

    set_idling(1);
    while (true) {
        // With other CPUs, the lock goes for the halt.
        smp64_set_halted(1);
        c_int depth = smp64_release_all();
        smp64_kernel_space();
        asm volatile ("sti; hlt; cli");
        smp64_reacquire(depth);
        smp64_set_halted(0);
        if (smp64_this() != 0 && smp64_quiescing() != 0) {
            set_idling(0);
            smp64_ap_idle(); // the run is over
        }
        expire_deadlines();
        n = first_runnable();
        if (n >= 0) break;
        // Nothing anyone could wake: the end of the run, on the
        // bootstrap CPU alone.
        if (smp64_this() == 0 && !smp_active() && !any_deadline() && !external_wakers()) {
            n = -1;
            break;
        }
    }
    set_idling(0);
    u64 spent = idle_tsc() -% t0;
    volatile_store::<u64>(&mut sched64_idle_cycles, volatile_load::<u64>(&sched64_idle_cycles) +% spent);
    return n;
}

unsafe c_int next_task(c_int from) {
    for (c_int n = 1; n <= task_hwm; n++) {
        c_int i = (from + n) % task_hwm;
        if (mine(i) && task(i)->blocked == 0) return i;
    }
    return from;
}

// The switch to `next` once the outgoing task (if any) is saved: shared
// by every path that hands the CPU over.
unsafe c_int enter(c_int next, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base) {
    current = next;
    slice_start = clock64_ticks();
    task64_t* t = task(next);
    fpu_restore(&t->fpu[0]);
    write_gs_base(t->gs_base);
    if (out_regs != null) *out_regs = t->regs;
    if (out_space != null) *out_space = t->space;
    if (out_fs_base != null) *out_fs_base = t->fs_base;
    proc64_set_current(t->pid);
    return 1;
}

unsafe void save_current_fpu_gs() {
    task(current)->gs_base = read_gs_base();
    fpu_save(&mut task(current)->fpu[0]);
}

// After the running task has ended: a runnable successor, or an idle wait
// for one when something sleeps on the clock (or this is an AP).
unsafe c_int successor_after_exit() {
    c_int next = 0;
    while (next < task_hwm && !(mine(next) && task(next)->blocked == 0)) next += 1;
    if (next == task_hwm && (smp64_this() != 0 || (idt64_irq_is_masked(0) == 0 && any_deadline())))
        next = idle_until_runnable();
    return next;
}

extern "C" c_int sched64_exit_current(registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base) {
    unsafe {
        if (current < 0 || task(current)->used == 0) return 0;
        task(current)->used = 0;
        if (task_total > 0) task_total -= 1;

        // A runnable one, not merely a used one.
        c_int next = successor_after_exit();
        if (next < 0 || next >= task_hwm) {
            current = -1;
            return 0;
        }
        // Nothing to save: the task that was running has ended.
        return enter(next, out_regs, out_space, out_fs_base);
    }
}

// Every task of `pid` out of the table, without choosing a successor.
extern "C" c_int sched64_remove_pid(c_int pid) {
    unsafe {
        c_int n = 0;
        for (c_int i = 0; i < task_hwm; i++) {
            if (task(i)->used == 0 || task(i)->pid != pid) continue;
            task(i)->used = 0;
            if (task_total > 0) task_total -= 1;
            if (i == current) current = -1;
            n += 1;
        }
        return n;
    }
}

extern "C" c_int sched64_exit_process(c_int pid, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base) {
    unsafe {
        // exit_group ends every thread of the process.
        for (c_int i = 0; i < task_hwm; i++) {
            if (task(i)->used == 0 || task(i)->pid != pid) continue;
            task(i)->used = 0;
            if (task_total > 0) task_total -= 1;
        }
        c_int next = successor_after_exit();
        if (next < 0 || next >= task_hwm) {
            current = -1;
            return 0;
        }
        return enter(next, out_regs, out_space, out_fs_base);
    }
}

static u64 next_signal_restart = 0;

extern "C" void sched64_signal_restart(u64 nr) { unsafe { next_signal_restart = nr; } }

// A thread woken by a signal rather than by what it waited for: a wait
// that resumes past its syscall is pointed back at it, so the re-run
// takes the signal.
unsafe void woken_by_signal(c_int i) {
    task64_t* t = task(i);
    t->blocked = 0;
    t->wait_addr = 0;
    if (t->signal_restart != 0) {
        t->regs.rip -= 2; // the syscall instruction
        t->regs.rax = t->signal_restart;
        t->signal_restart = 0;
    } else {
        t->regs.rax = t->wake_rax;
    }
}

extern "C" c_int sched64_block_until_ex(const registers64_t* regs, u64 wait_addr, u64 wake_rax, u64 timeout_rax,
                                        u64 deadline, u32 bits, registers64_t* out_regs, vmspace64_t* out_space,
                                        u64* out_fs_base) {
    unsafe {
        if (current < 0 || task(current)->used == 0) return 0;

        // The frame the caller built is this thread's whole continuation,
        // the thread pointer included.
        task64_t* t = task(current);
        t->fs_base = read_fs_base();
        t->regs = *regs;
        t->blocked = 1;
        t->wait_addr = wait_addr;
        t->wake_rax = wake_rax;
        t->timeout_rax = timeout_rax;
        t->wait_bits = bits;
        t->deadline = deadline;
        t->signal_restart = next_signal_restart;
        next_signal_restart = 0;

        c_int next = next_task(current);
        if (next == current || task(next)->blocked != 0) {
            // Nothing else can run right now: halt and let the clock
            // decide, unless nothing waits on it (or the timer is masked),
            // when halting would hang.
            if (idt64_irq_is_masked(0) != 0 || (!any_deadline() && !external_wakers() && !smp_active())) {
                t->blocked = 0;
                t->wait_addr = 0;
                t->deadline = 0;
                return 0;
            }
            next = idle_until_runnable();
            if (next < 0) {
                t->blocked = 0;
                t->wait_addr = 0;
                t->deadline = 0;
                return 0;
            }
        }

        save_current_fpu_gs();
        return enter(next, out_regs, out_space, out_fs_base);
    }
}

extern "C" c_int sched64_block_until(const registers64_t* regs, u64 wait_addr, u64 wake_rax, u64 deadline,
                                     registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base) {
    unsafe {
        return sched64_block_until_ex(regs, wait_addr, wake_rax, wake_rax, deadline, 0xFFFFFFFF, out_regs, out_space,
                                      out_fs_base);
    }
}

extern "C" c_int sched64_block_current(const registers64_t* regs, u64 wait_addr, u64 wake_rax,
                                       registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base) {
    unsafe { return sched64_block_until(regs, wait_addr, wake_rax, 0, out_regs, out_space, out_fs_base); }
}

// Give somebody else a turn, and stay runnable. 0 when there is nobody
// else to run.
extern "C" c_int sched64_yield_current(const registers64_t* regs, registers64_t* out_regs, vmspace64_t* out_space,
                                       u64* out_fs_base) {
    unsafe {
        if (current < 0 || task(current)->used == 0) return 0;
        task(current)->fs_base = read_fs_base();
        task(current)->regs = *regs;

        c_int next = next_task(current);
        if (next == current) return 0;

        save_current_fpu_gs();
        return enter(next, out_regs, out_space, out_fs_base);
    }
}

// Wake every blocked thread of one process: what a signal does to a wait.
extern "C" c_int sched64_wake_pid(c_int pid) {
    unsafe {
        c_int woken = 0;
        for (c_int i = 0; i < task_hwm; i++) {
            if (task(i)->used == 0 || task(i)->blocked == 0) continue;
            if (task(i)->pid != pid) continue;
            woken_by_signal(i);
            woken += 1;
        }
        if (woken != 0) smp64_kick_halted();
        return woken;
    }
}

extern "C" c_int sched64_task_pid(c_int tid) {
    unsafe {
        if (tid < 0 || tid >= SCHED64_MAX_TASKS) return -1;
        if (task(tid)->used == 0) return -1;
        return task(tid)->pid;
    }
}

extern "C" c_int sched64_wake_tid(c_int tid) {
    unsafe {
        if (tid < 0 || tid >= SCHED64_MAX_TASKS) return 0;
        if (task(tid)->used == 0 || task(tid)->blocked == 0) return 0;
        woken_by_signal(tid);
        smp64_kick_halted();
        return 1;
    }
}

extern "C" c_int sched64_wake_futex(u64 wait_addr, c_int max, u32 bits, c_int pid) {
    unsafe {
        c_int woken = 0;
        for (c_int i = 0; i < task_hwm && woken < max; i++) {
            task64_t* t = task(i);
            if (t->used == 0 || t->blocked == 0) continue;
            if (t->wait_addr != wait_addr) continue;
            // A private futex is an address in one process.
            if (pid >= 0 && t->pid != pid) continue;
            if ((t->wait_bits & bits) == 0) continue; // a different bitset
            t->blocked = 0;
            t->wait_addr = 0;
            // futex(2) returns 0 to a waiter that was woken.
            t->regs.rax = t->wake_rax;
            woken += 1;
        }

        // Any wake also releases the threads parked on the shared
        // condition key (poll), uncounted.
        for (c_int i = 0; i < task_hwm; i++) {
            task64_t* t = task(i);
            if (t->used == 0 || t->blocked == 0) continue;
            if (t->wait_addr != SCHED64_COND_KEY) continue;
            t->blocked = 0;
            t->wait_addr = 0;
            t->deadline = 0;
            t->regs.rax = t->wake_rax;
        }
        // A task woken here may belong to a halted CPU.
        smp64_kick_halted();
        return woken;
    }
}

extern "C" c_int sched64_wake_bits(u64 wait_addr, c_int max, u32 bits) {
    return sched64_wake_futex(wait_addr, max, bits, -1);
}

extern "C" c_int sched64_wake(u64 wait_addr, c_int max) { return sched64_wake_bits(wait_addr, max, 0xFFFFFFFF); }

extern "C" void sched64_tick(registers64_t* frame) {
    unsafe {
        expire_deadlines();

        // While idling the frame is the idle loop's, not a task's.
        if (idling()) return;

        if (current < 0 || task_total < 2) return;
        if (clock64_ticks() -% slice_start < SCHED64_SLICE_TICKS) return;

        c_int next = next_task(current);
        if (next == current) return;

        // Everything the outgoing task is, plus the thread pointer.
        task64_t* out = task(current);
        out->regs = *frame;
        out->fs_base = read_fs_base();
        out->gs_base = read_gs_base();
        fpu_save(&mut out->fpu[0]);

        current = next;
        slice_start = clock64_ticks();
        task64_t* t = task(current);
        fpu_restore(&t->fpu[0]);
        write_gs_base(t->gs_base);

        // The incoming task, written over the same frame iretq reloads.
        *frame = t->regs;
        vmspace64_switch(&t->space);
        write_fs_base(t->fs_base);
        // The process changes with the thread.
        proc64_set_current(t->pid);
        switch_count += 1;

        // Ending the run by redirecting a resume.
        if (stop_after != 0 && switch_count >= stop_after && stop_rip != 0) frame->rip = stop_rip;
    }
}

// For smp64, which keeps each CPU's `current` while another holds the lock.
extern "C" void sched64_set_current_raw(c_int i) { unsafe { current = i; } }

// An application processor with nothing running: start a task pinned to
// it, if there is one. Does not return if there is.
extern "C" c_int sched64_run_this_cpu() {
    unsafe {
        c_int n = first_runnable();
        if (n < 0) return 0;
        current = n;
        slice_start = clock64_ticks();
        task64_t* t = task(n);
        fpu_restore(&t->fpu[0]);
        write_gs_base(t->gs_base);
        write_fs_base(t->fs_base);
        vmspace64_switch(&t->space);
        proc64_set_current(t->pid);
        sched64_resume(&t->regs); // releases the lock
    }
    return 1;
}

// Into a task, for good. The frame is copied to this CPU's own buffer and
// the lock given up before the assembly loads it.
static registers64_t[SMP64_MAX_CPUS] resume_copy = {};

extern "C" void sched64_resume(const registers64_t* regs) {
    unsafe {
        registers64_t* mine_copy = &mut resume_copy[usize(smp64_this())];
        *mine_copy = *regs;
        smp64_leave_to_user();
        sched64_resume_raw(mine_copy);
    }
}

// A task interrupted on an AP at the end of a run: its frame saved as a
// switch away would save it, and nothing current on this CPU.
extern "C" void sched64_park_current(const registers64_t* frame) {
    unsafe {
        if (current < 0 || task(current)->used == 0) return;
        task64_t* t = task(current);
        t->regs = *frame;
        t->fs_base = read_fs_base();
        t->gs_base = read_gs_base();
        fpu_save(&mut t->fpu[0]);
        current = -1;
    }
}
