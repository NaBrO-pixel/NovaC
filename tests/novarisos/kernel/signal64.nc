// signal64.nc - NovarisOS kernel/signal64.c ported to NovaC: per-process
// handler tables, per-thread masks and alternate stacks, kill/tgkill
// pending sets, and the Linux x86-64 signal frame a ring-3 handler is
// entered on and returns off.
//
// Differences from the C file:
// - The `_Static_assert`s on Linux's frame offsets are compile-time
//   constants that fail to compile (E4040) when an offset is wrong; the
//   sizes of the four Linux structures are checked the same way.
// - The `handlers` macro is the function `cur_handlers()`.
// - The function statics (my_blocked's fallback word, sigreturn's aligned
//   FXRSTOR buffer) are module statics.
// - Address arithmetic on values a program chose (its rsp, its alternate
//   stack, the fpstate pointer) wraps with `+%`/`-%`, as it does in C;
//   NovaC would otherwise panic on a value C lets wrap.
// - siginfo's 32-bit words are written through a `u32*` over `info`, as C
//   casts it.
@mode(kernel) module signal64;

constexpr c_int NSIG = 64;
constexpr c_int PROC64_MAX = 128;         // include/proc64.h
constexpr c_int SCHED64_MAX_TASKS = 1024; // include/sched64.h

// include/signal64.h
constexpr c_int SIG64_KILLSIG = 9;
constexpr c_int SIG64_CHLD = 17;
constexpr c_int SIG64_CONT = 18;
constexpr c_int SIG64_STOP = 19;
constexpr c_int SIG64_TSTP = 20;
constexpr c_int SIG64_TTIN = 21;
constexpr c_int SIG64_TTOU = 22;
constexpr c_int SIG64_URG = 23;
constexpr c_int SIG64_WINCH = 28;

constexpr u64 SA_ONSTACK = 0x08000000;
constexpr u64 SA_RESTORER = 0x04000000;
constexpr u64 SA_NODEFER = 0x40000000;
constexpr u64 SA_RESETHAND = 0x80000000;

constexpr c_int SIG64_BLOCK = 0;
constexpr c_int SIG64_UNBLOCK = 1;
constexpr c_int SIG64_SETMASK = 2;

constexpr i32 SS_ONSTACK = 1;
constexpr i32 SS_DISABLE = 2;

constexpr u64 SIG64_IGN = 1;

constexpr c_int SIG64_DISP_TERM = 0;
constexpr c_int SIG64_DISP_IGNORE = 1;
constexpr c_int SIG64_DISP_HANDLER = 2;

constexpr c_int EINVAL = 22;
constexpr c_int ESRCH = 3;
constexpr c_int EPERM = 1;
constexpr c_int ENOMEM = 12;

constexpr u32 IA32_FS_BASE = 0xC0000100;
constexpr u32 IA32_GS_BASE = 0xC0000101;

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

// sigaltstack(2)'s stack_t, in Linux's layout.
struct altstack64_t {
    u64 ss_sp;
    i32 ss_flags;
    i32 pad;
    u64 ss_size;
}

// struct sigcontext_64, which is what uc_mcontext is. Field order is the
// kernel's and must not be tidied.
struct sigcontext64_t {
    u64 r8;
    u64 r9;
    u64 r10;
    u64 r11;
    u64 r12;
    u64 r13;
    u64 r14;
    u64 r15;
    u64 rdi;
    u64 rsi;
    u64 rbp;
    u64 rbx;
    u64 rdx;
    u64 rax;
    u64 rcx;
    u64 rsp;
    u64 rip;
    u64 eflags;
    u16 cs;
    u16 gs;
    u16 fs;
    u16 ss;
    u64 err;
    u64 trapno;
    u64 oldmask;
    u64 cr2;
    u64 fpstate;
    u64[8] reserved;
}

struct ucontext64_t {
    u64 uc_flags;
    u64 uc_link;
    u64 ss_sp; // stack_t uc_stack
    u32 ss_flags;
    u32 pad0;
    u64 ss_size;
    sigcontext64_t uc_mcontext;
    u64[16] uc_sigmask;
}

// What the kernel pushes on the user stack. The handler returns into
// pretcode, which is the restorer, which calls rt_sigreturn.
struct rt_sigframe64_t {
    u64 pretcode;
    ucontext64_t uc;
    u64[16] info; // siginfo_t, only partly filled
}

// The kernel's struct sigaction, which is NOT glibc's.
struct ksigaction64_t {
    u64 handler;
    u64 flags;
    u64 restorer;
    u64 mask;
}

// The offsets Linux's ABI fixes. A handler that rewrites RIP indexes
// uc_mcontext by these, so getting one wrong means a handler that appears
// to work and resumes somewhere arbitrary.
constexpr u64 UC_MCONTEXT_AT_40 = 1 / (offsetof(ucontext64_t, uc_mcontext) == 40 ? 1 : 0);
constexpr u64 SC_RSP_AT_120 = 1 / (offsetof(sigcontext64_t, rsp) == 120 ? 1 : 0);
constexpr u64 SC_RIP_AT_128 = 1 / (offsetof(sigcontext64_t, rip) == 128 ? 1 : 0);
constexpr u64 SC_EFLAGS_AT_136 = 1 / (offsetof(sigcontext64_t, eflags) == 136 ? 1 : 0);
constexpr u64 FRAME_UC_AT_8 = 1 / (offsetof(rt_sigframe64_t, uc) == 8 ? 1 : 0);
constexpr u64 SIZES_AS_C = 1 / (sizeof(sigcontext64_t) == 256 && sizeof(ucontext64_t) == 424 &&
                                sizeof(rt_sigframe64_t) == 560 && sizeof(ksigaction64_t) == 32 &&
                                sizeof(altstack64_t) == 24 ? 1 : 0);

extern "C" {
    c_int sched64_current();
    c_int sched64_task_pid(c_int tid);
    c_int proc64_current_slot();
    c_int proc64_current_pid();
    c_int proc64_slot_of(c_int pid);
    c_int paging64_translate(u64 virt, u64* phys_out);
    c_int uspace64_fault(u64 va, c_int write);
    void kmemset(c_void* dst, u8 value, usize n);
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    void serial64_puthex(u64 v);
    void serial64_putc(c_char c);
}

// One table per process, not one for the machine. Threads share their
// process's table, which falls out of indexing by process slot rather
// than by task.
static ksigaction64_t[usize(NSIG)][usize(PROC64_MAX)] handlers_by_slot = {};

// The calling process's handlers. Slot -1 - before there is a process,
// which is where the bring-up layers run - gets slot 0, so the early
// tests keep the single table they were written against.
unsafe ksigaction64_t* handlers_of(c_int slot) {
    c_int s = slot < 0 || slot >= PROC64_MAX ? 0 : slot;
    return &mut handlers_by_slot[usize(s)][0];
}
unsafe ksigaction64_t* cur_handlers() { return handlers_of(proc64_current_slot()); }

static u64 delivered = 0;
static u64 returns = 0;
static u64 raised = 0;

// What kill(2) has recorded and the target has not acted on yet, one bit
// per signal, indexed by process slot. A set rather than a queue, as
// Linux's non-realtime signals coalesce.
static u64[usize(PROC64_MAX)] pending_by_slot = {};

// The same for a signal addressed to one thread (tgkill), by task slot.
static u64[usize(SCHED64_MAX_TASKS)] pending_by_task = {};

// Who raised each pending signal, for the siginfo rt_sigtimedwait hands
// back.
static c_int taken_code = 0;
static c_int taken_pid = 0;
static c_int[usize(NSIG)][usize(PROC64_MAX)] sender_by_slot = {};
static c_int[usize(NSIG)][usize(SCHED64_MAX_TASKS)] sender_by_task = {};

// Each thread's blocked set, in the same encoding as the pending sets -
// bit `sig`, where a user sigset_t has bit sig-1.
static u64[usize(SCHED64_MAX_TASKS)] blocked_by_task = {};

// The mask a thread had before rt_sigsuspend or ppoll replaced it for the
// length of the call, and whether there is one. Linux's saved_sigmask.
static u64[usize(SCHED64_MAX_TASKS)] saved_by_task = {};
static u8[usize(SCHED64_MAX_TASKS)] has_saved_by_task = {};

// Each thread's alternate signal stack - see on_altstack below. ss_size 0
// means none set.
static u64[usize(SCHED64_MAX_TASKS)] sas_sp_by_task = {};
static u64[usize(SCHED64_MAX_TASKS)] sas_size_by_task = {};

// my_blocked's answer for a caller with no task.
static u64 none_blocked = 0;

u64 bit(c_int sig) { return 1u64 << u64(sig); }

// SIGKILL and SIGSTOP cannot be blocked; Linux drops them from any mask it
// is given rather than refusing the call.
constexpr u64 UNBLOCKABLE = (1u64 << 9) | (1u64 << 19);

bool task_ok(c_int t) { return t >= 0 && t < SCHED64_MAX_TASKS; }
bool slot_ok(c_int s) { return s >= 0 && s < PROC64_MAX; }

unsafe c_int my_task() {
    c_int t = sched64_current();
    return task_ok(t) ? t : -1;
}

unsafe u64* my_blocked() {
    c_int t = sched64_current();
    if (!task_ok(t)) {
        none_blocked = 0;
        return &mut none_blocked;
    }
    return &mut blocked_by_task[usize(t)];
}

// A user sigset_t's first word and the kernel's encoding, both ways.
u64 from_user_set(u64 u) { return (u << 1) & ~UNBLOCKABLE; }
u64 to_user_set(u64 k) { return k >> 1; }

// Replaces the calling thread's mask with `user_set` for the length of a
// call. Only the first turn of a call that parks and is re-issued saves.
extern "C" void signal64_push_mask(u64 user_set) {
    unsafe {
        c_int t = sched64_current();
        if (!task_ok(t)) return;
        usize i = usize(t);
        if (has_saved_by_task[i] == 0) {
            saved_by_task[i] = blocked_by_task[i];
            has_saved_by_task[i] = 1;
        }
        blocked_by_task[i] = from_user_set(user_set);
    }
}

// Puts the saved mask back, if there is one. Returns 1 if there was.
extern "C" c_int signal64_pop_mask() {
    unsafe {
        c_int t = sched64_current();
        if (!task_ok(t) || has_saved_by_task[usize(t)] == 0) return 0;
        blocked_by_task[usize(t)] = saved_by_task[usize(t)];
        has_saved_by_task[usize(t)] = 0;
        return 1;
    }
}

extern "C" u64 signal64_blocked(c_int tid) {
    unsafe {
        if (!task_ok(tid)) return 0;
        return blocked_by_task[usize(tid)];
    }
}

extern "C" c_int signal64_sigprocmask(c_int how, const u64* set, u64* oldset, u64 setsize) {
    unsafe {
        u64* b = my_blocked();
        u64 was = *b;

        // Linux insists on its own sigset_t size, eight bytes.
        if (setsize != 8) return -EINVAL;

        if (set != null) {
            u64 k = from_user_set(*set);
            switch (how) {
            case SIG64_BLOCK: *b = was | k; break;
            case SIG64_UNBLOCK: *b = was & ~k; break;
            case SIG64_SETMASK: *b = k; break;
            default: return -EINVAL;
            }
        }
        if (oldset != null) *oldset = to_user_set(was);
        return 0;
    }
}

// What is pending for the calling thread, blocked or not - which is the
// question rt_sigpending asks. (C's `to_user_set(k) & *my_blocked() >> 1`
// shifts before it masks.)
extern "C" u64 signal64_sigpending() {
    unsafe {
        c_int t = sched64_current();
        c_int slot = proc64_current_slot();
        u64 k = 0;
        if (task_ok(t)) k |= pending_by_task[usize(t)];
        if (slot_ok(slot)) k |= pending_by_slot[usize(slot)];
        return to_user_set(k) & (*my_blocked() >> 1);
    }
}

// A new task's mask: its creator's, as clone and fork give it on Linux, or
// empty for a task with no creator.
extern "C" void signal64_task_start(c_int tid, c_int from_tid) {
    unsafe {
        if (!task_ok(tid)) return;
        usize i = usize(tid);
        pending_by_task[i] = 0;
        blocked_by_task[i] = task_ok(from_tid) ? blocked_by_task[usize(from_tid)] : 0;
        has_saved_by_task[i] = 0;
        sas_sp_by_task[i] = 0;
        sas_size_by_task[i] = 0;
    }
}

// Whether the default action for a signal is to ignore it. The four
// stopping signals are recorded and dropped: there is no job control.
bool default_is_ignore(c_int sig) {
    switch (sig) {
    case SIG64_CHLD, SIG64_CONT, SIG64_URG, SIG64_WINCH: return true;
    case SIG64_STOP, SIG64_TSTP, SIG64_TTIN, SIG64_TTOU: return true;
    default: return false;
    }
}

extern "C" c_int signal64_disposition(c_int pid, c_int sig) {
    unsafe {
        if (sig <= 0 || sig >= NSIG) return SIG64_DISP_IGNORE;

        // SIGKILL cannot be caught or ignored; enforced here, where it is
        // acted on, since sigaction does not refuse it.
        if (sig == SIG64_KILLSIG) return SIG64_DISP_TERM;

        ksigaction64_t* h = handlers_of(proc64_slot_of(pid));
        u64 handler = h[usize(sig)].handler;
        if (handler == SIG64_IGN) return SIG64_DISP_IGNORE;
        if (handler != 0) return SIG64_DISP_HANDLER;
        return default_is_ignore(sig) ? SIG64_DISP_IGNORE : SIG64_DISP_TERM;
    }
}

extern "C" c_int signal64_raise(c_int pid, c_int sig) {
    unsafe {
        c_int slot = proc64_slot_of(pid);

        if (sig <= 0 || sig >= NSIG) return -EINVAL;
        if (!slot_ok(slot)) return -ESRCH;

        pending_by_slot[usize(slot)] |= bit(sig);
        sender_by_slot[usize(slot)][usize(sig)] = proc64_current_pid();
        raised = raised +% 1;
        return 0;
    }
}

// These, and their _task forms below, answer for the calling thread: what
// it blocks is not pending as far as it is concerned.
extern "C" c_int signal64_has_pending(c_int pid) {
    unsafe {
        c_int slot = proc64_slot_of(pid);
        if (!slot_ok(slot)) return 0;
        return (pending_by_slot[usize(slot)] & ~*my_blocked()) != 0 ? 1 : 0;
    }
}

extern "C" c_int signal64_take_pending(c_int pid) {
    unsafe {
        c_int slot = proc64_slot_of(pid);
        if (!slot_ok(slot)) return 0;
        usize s = usize(slot);
        u64 set = pending_by_slot[s] & ~*my_blocked();
        if (set == 0) return 0;

        for (c_int sig = 1; sig < NSIG; sig++) {
            if ((set & bit(sig)) == 0) continue;
            pending_by_slot[s] &= ~bit(sig);
            taken_code = 0; // SI_USER
            taken_pid = sender_by_slot[s][usize(sig)];
            return sig;
        }
        return 0;
    }
}

extern "C" c_int signal64_raise_task(c_int tid, c_int sig) {
    unsafe {
        if (sig <= 0 || sig >= NSIG) return -EINVAL;
        if (!task_ok(tid)) return -ESRCH;
        if (sched64_task_pid(tid) < 0) return -ESRCH;

        pending_by_task[usize(tid)] |= bit(sig);
        sender_by_task[usize(tid)][usize(sig)] = proc64_current_pid();
        raised = raised +% 1;
        return 0;
    }
}

extern "C" c_int signal64_has_pending_task(c_int tid) {
    unsafe {
        if (!task_ok(tid)) return 0;
        return (pending_by_task[usize(tid)] & ~blocked_by_task[usize(tid)]) != 0 ? 1 : 0;
    }
}

extern "C" c_int signal64_take_pending_task(c_int tid) {
    unsafe {
        if (!task_ok(tid)) return 0;
        usize i = usize(tid);
        u64 set = pending_by_task[i] & ~blocked_by_task[i];
        if (set == 0) return 0;

        for (c_int sig = 1; sig < NSIG; sig++) {
            if ((set & bit(sig)) == 0) continue;
            pending_by_task[i] &= ~bit(sig);
            taken_code = -6; // SI_TKILL
            taken_pid = sender_by_task[i][usize(sig)];
            return sig;
        }
        return 0;
    }
}

// rt_sigtimedwait's dequeue: the lowest signal in `user_set` pending for
// the calling thread, blocked or not - the thread's own first, then its
// process's. 0 if none.
extern "C" c_int signal64_take_in_set(u64 user_set, c_int* to_thread, c_int* sender) {
    unsafe {
        u64 want = from_user_set(user_set);
        c_int t = sched64_current();
        c_int slot = proc64_current_slot();

        for (c_int pass = 0; pass < 2; pass++) {
            u64* set = null;
            if (pass == 0) {
                if (!task_ok(t)) continue;
                set = &mut pending_by_task[usize(t)];
            } else {
                if (!slot_ok(slot)) continue;
                set = &mut pending_by_slot[usize(slot)];
            }
            for (c_int sig = 1; sig < NSIG; sig++) {
                if ((*set & want & bit(sig)) == 0) continue;
                *set &= ~bit(sig);
                if (to_thread != null) *to_thread = pass == 0 ? 1 : 0;
                if (sender != null) {
                    if (pass == 0) *sender = sender_by_task[usize(t)][usize(sig)];
                    else *sender = sender_by_slot[usize(slot)][usize(sig)];
                }
                return sig;
            }
        }
        return 0;
    }
}

// Is anything in `user_set` pending for the calling thread, blocked or
// not? What poll asks of a signalfd.
extern "C" c_int signal64_pending_in_set(u64 user_set) {
    unsafe {
        u64 want = from_user_set(user_set);
        u64 have = 0;
        c_int t = sched64_current();
        c_int slot = proc64_current_slot();
        if (task_ok(t)) have |= pending_by_task[usize(t)];
        if (slot_ok(slot)) have |= pending_by_slot[usize(slot)];
        return (have & want) != 0 ? 1 : 0;
    }
}

// Task slots are recycled, so a new thread must not inherit what was
// addressed to the one that used to live in its slot.
extern "C" void signal64_clear_task(c_int tid) {
    unsafe {
        if (!task_ok(tid)) return;
        pending_by_task[usize(tid)] = 0;
    }
}

// What is pending without taking any of it.
extern "C" u64 signal64_pending_set(c_int pid) {
    unsafe {
        c_int slot = proc64_slot_of(pid);
        if (!slot_ok(slot)) return 0;
        return pending_by_slot[usize(slot)] & ~*my_blocked();
    }
}

extern "C" u64 signal64_pending_set_task(c_int tid) {
    unsafe {
        if (!task_ok(tid)) return 0;
        return pending_by_task[usize(tid)] & ~blocked_by_task[usize(tid)];
    }
}

extern "C" u64 signal64_raised() { unsafe { return raised; } }

unsafe void clear_action(ksigaction64_t* a) {
    a->handler = 0;
    a->flags = 0;
    a->restorer = 0;
    a->mask = 0;
}

extern "C" void signal64_reset() {
    unsafe {
        ksigaction64_t* h = cur_handlers();
        for (c_int i = 0; i < NSIG; i++) clear_action(&mut h[usize(i)]);
        // Every slot, not just this one: a pending signal belongs to a
        // process that may since have gone.
        for (c_int i = 0; i < PROC64_MAX; i++) pending_by_slot[usize(i)] = 0;
        for (c_int i = 0; i < SCHED64_MAX_TASKS; i++) {
            usize k = usize(i);
            pending_by_task[k] = 0;
            blocked_by_task[k] = 0;
            has_saved_by_task[k] = 0;
            sas_sp_by_task[k] = 0;
            sas_size_by_task[k] = 0;
        }

        delivered = 0;
        returns = 0;
        raised = 0;
    }
}

// fork(2): the child starts with the parent's handlers and nothing
// pending.
extern "C" void signal64_fork(c_int parent_pid, c_int child_pid) {
    unsafe {
        ksigaction64_t* from = handlers_of(proc64_slot_of(parent_pid));
        ksigaction64_t* to = handlers_of(proc64_slot_of(child_pid));
        c_int cslot = proc64_slot_of(child_pid);

        if (slot_ok(cslot)) pending_by_slot[usize(cslot)] = 0;

        if (from == to) return;
        for (c_int i = 0; i < NSIG; i++) to[usize(i)] = from[usize(i)];
    }
}

// execve(2): a caught signal goes back to its default, an ignored one
// stays ignored. The alternate stack was an address in the old image.
extern "C" void signal64_exec() {
    unsafe {
        ksigaction64_t* h = cur_handlers();
        c_int t = my_task();

        if (t >= 0) {
            sas_sp_by_task[usize(t)] = 0;
            sas_size_by_task[usize(t)] = 0;
        }
        for (c_int i = 0; i < NSIG; i++) {
            if (h[usize(i)].handler == SIG64_IGN) continue;
            clear_action(&mut h[usize(i)]);
        }
    }
}

extern "C" u64 signal64_delivered() { unsafe { return delivered; } }
extern "C" u64 signal64_returns() { unsafe { return returns; } }

extern "C" c_int signal64_sigaction(c_int sig, const ksigaction64_t* act, ksigaction64_t* oact) {
    unsafe {
        if (sig <= 0 || sig >= NSIG) return -EINVAL;

        ksigaction64_t* h = cur_handlers();
        if (oact != null) *oact = h[usize(sig)];

        if (act != null) {
            // SA_RESTORER is not optional on x86-64: the kernel supplies no
            // return trampoline.
            if (act->handler != 0 && (act->flags & SA_RESTORER) == 0) return -EINVAL;
            h[usize(sig)] = *act;
        }
        return 0;
    }
}

unsafe u64 read_msr_base(u32 msr) {
    u32 lo;
    u32 hi;
    asm volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
    return (u64(hi) << 32) | u64(lo);
}

static c_int signal_trace = 0;
extern "C" void signal64_set_trace(c_int on) { unsafe { signal_trace = on; } }

// Is `sp` inside the calling thread's alternate stack? A handler that
// faults again while already running on it is delivered on the current
// stack.
unsafe bool on_altstack(u64 sp) {
    c_int t = my_task();
    if (t < 0) return false;
    usize i = usize(t);
    return sas_size_by_task[i] != 0 && sp >= sas_sp_by_task[i] &&
           sp < sas_sp_by_task[i] +% sas_size_by_task[i];
}

// fork and vfork: the child is a copy of the calling thread, alternate
// stack included.
extern "C" void signal64_task_inherit_altstack(c_int tid, c_int from_tid) {
    unsafe {
        if (!task_ok(tid) || !task_ok(from_tid)) return;
        sas_sp_by_task[usize(tid)] = sas_sp_by_task[usize(from_tid)];
        sas_size_by_task[usize(tid)] = sas_size_by_task[usize(from_tid)];
    }
}

extern "C" c_int signal64_sigaltstack(const altstack64_t* ss, altstack64_t* oss, u64 cur_rsp) {
    unsafe {
        c_int t = my_task();

        if (t < 0) return -EINVAL;
        usize i = usize(t);
        if (oss != null) {
            oss->ss_sp = sas_sp_by_task[i];
            oss->ss_size = sas_size_by_task[i];
            oss->ss_flags = on_altstack(cur_rsp) ? SS_ONSTACK : (sas_size_by_task[i] != 0 ? 0 : SS_DISABLE);
            oss->pad = 0;
        }
        if (ss != null) {
            // Changing it while running on it is what Linux refuses.
            if (on_altstack(cur_rsp)) return -EPERM;
            if ((ss->ss_flags & SS_DISABLE) != 0) {
                sas_sp_by_task[i] = 0;
                sas_size_by_task[i] = 0;
            } else {
                if (ss->ss_size < 2048) return -ENOMEM;
                sas_sp_by_task[i] = ss->ss_sp;
                sas_size_by_task[i] = ss->ss_size;
            }
        }
        return 0;
    }
}

// Is every page of [addr, addr+len) present? Asked before the kernel
// writes a signal frame through a pointer the program chose. A signal
// stack nobody has written to yet is backed first.
unsafe bool range_present(u64 addr, u64 len) {
    u64 end = addr +% len;
    u64 phys = 0;
    for (u64 p = addr & ~0xFFFu64; p < end; p = p +% 0x1000) {
        if (paging64_translate(p, &mut phys) != 0 && uspace64_fault(p, 1) == 0) return false;
    }
    return true;
}

// Who sent the signal the last take_pending call handed out, and how.
extern "C" void signal64_last_taken(c_int* code, c_int* pid) {
    unsafe {
        *code = taken_code;
        *pid = taken_pid;
    }
}

extern "C" c_int signal64_deliver(c_int sig, registers64_t* r, u64 fault_addr) {
    unsafe { return deliver_frame(sig, r, fault_addr, false, 0, 0); }
}

// A signal somebody sent, rather than one a fault raised: its siginfo
// says how it was sent and by whom.
extern "C" c_int signal64_deliver_from(c_int sig, registers64_t* r, c_int code, c_int pid) {
    unsafe { return deliver_frame(sig, r, 0, true, code, pid); }
}

unsafe void trace_delivery(c_int sig, const registers64_t* r, u64 fault_addr) {
    serial64_puts(c"NOVARIS64: [signal ");
    serial64_putdec(u64(sig));
    serial64_puts(c" pid ");
    serial64_putdec(bitcast::<u64>(i64(proc64_current_pid())));
    serial64_puts(c"] at rip=");
    serial64_puthex(r->rip);
    serial64_puts(c" rsp=");
    serial64_puthex(r->rsp);
    serial64_puts(c" addr=");
    serial64_puthex(fault_addr);
    serial64_puts(c" err=");
    serial64_puthex(r->err_code);
    // The segment bases, because the address a Windows program faults on
    // is very often reached through one of them.
    serial64_puts(c"\nNOVARIS64:   fsbase=");
    serial64_puthex(read_msr_base(IA32_FS_BASE));
    serial64_puts(c" gsbase=");
    serial64_puthex(read_msr_base(IA32_GS_BASE));
    serial64_putc(c_char(10));
}

unsafe c_int deliver_frame(c_int sig, registers64_t* r, u64 fault_addr, bool sent, c_int code, c_int pid) {
    if (sig <= 0 || sig >= NSIG) return 0;

    // Blocked: every asynchronous caller has left blocked signals pending,
    // so this is a fault the thread is blocking, and Linux kills it.
    // "Not handled" gives the caller exactly that.
    if ((*my_blocked() & bit(sig)) != 0) return 0;

    ksigaction64_t* sa = &mut cur_handlers()[usize(sig)];
    if (sa->handler == 0) return 0;
    // SIG_IGN is the value 1, not an address.
    if (sa->handler == SIG64_IGN) return 0;

    // Only a ring-3 fault can be handed to a ring-3 handler.
    if ((r->cs & 3) != 3) return 0;

    // On the alternate stack when the handler asked for one and we are
    // not already on it; otherwise below the caller's 128-byte red zone.
    u64 sp = 0;
    c_int t = my_task();
    if ((sa->flags & SA_ONSTACK) != 0 && t >= 0 && sas_size_by_task[usize(t)] != 0 && !on_altstack(r->rsp)) {
        sp = sas_sp_by_task[usize(t)] +% sas_size_by_task[usize(t)];
    } else {
        sp = r->rsp -% 128;
    }
    // The x87/SSE state, in the FXSAVE layout Linux uses, above the frame
    // and 64-byte aligned.
    sp = (sp -% 512) & ~63u64;
    u64 fpsp = sp;
    sp = sp -% u64(sizeof(rt_sigframe64_t));

    // Aligned the way a `call` leaves the stack: rsp % 16 == 8 at entry,
    // or the handler's movaps spills fault.
    sp = (sp & ~15u64) -% 8;

    // Refused rather than written blind: 0 hands the caller back the
    // fault it was trying to deliver.
    if (!range_present(sp, (fpsp +% 512) -% sp)) return 0;

    rt_sigframe64_t* frame = ptr_from_addr::<rt_sigframe64_t>(usize(sp));

    if (signal_trace != 0) trace_delivery(sig, r, fault_addr);

    kmemset(ptr_cast::<c_void*>(frame), 0, sizeof(rt_sigframe64_t));

    frame->pretcode = sa->restorer;

    sigcontext64_t* mc = &mut frame->uc.uc_mcontext;
    mc->r8 = r->r8;
    mc->r9 = r->r9;
    mc->r10 = r->r10;
    mc->r11 = r->r11;
    mc->r12 = r->r12;
    mc->r13 = r->r13;
    mc->r14 = r->r14;
    mc->r15 = r->r15;
    mc->rdi = r->rdi;
    mc->rsi = r->rsi;
    mc->rbp = r->rbp;
    mc->rbx = r->rbx;
    mc->rdx = r->rdx;
    mc->rax = r->rax;
    mc->rcx = r->rcx;
    mc->rsp = r->rsp;
    mc->rip = r->rip;
    mc->eflags = r->rflags;
    mc->cs = truncate::<u16>(r->cs);
    mc->ss = truncate::<u16>(r->ss);
    mc->err = r->err_code;
    mc->trapno = r->int_no;
    mc->cr2 = fault_addr;
    // The kernel is built without SSE, so the registers are still the
    // interrupted thread's own.
    asm volatile ("fxsave64 (%0)" : : "r"(fpsp) : "memory");
    mc->fpstate = fpsp;

    // The mask to go back to, where rt_sigreturn will look for it. Inside
    // rt_sigsuspend or ppoll it is the one the call replaced.
    c_int ct = sched64_current();
    u64 back = *my_blocked();
    if (task_ok(ct) && has_saved_by_task[usize(ct)] != 0) {
        back = saved_by_task[usize(ct)];
        has_saved_by_task[usize(ct)] = 0;
    }
    frame->uc.uc_sigmask[0] = to_user_set(back);
    mc->oldmask = frame->uc.uc_sigmask[0];

    // siginfo: si_signo, si_errno, si_code, then si_addr for a fault.
    u32* words = ptr_cast::<u32*>(&mut frame->info[0]);
    words[0] = u32(sig);      // si_signo
    words[1] = 0;             // si_errno
    words[2] = 1;             // si_code = SEGV_MAPERR
    frame->info[2] = fault_addr; // si_addr
    if (sent) {
        words[2] = bitcast::<u32>(code); // si_code
        frame->info[2] = 0;
        words[4] = bitcast::<u32>(pid);  // si_pid
        words[5] = 0;                    // si_uid
    }

    // Enter the handler: (signo, siginfo*, ucontext*).
    r->rip = sa->handler;
    r->rsp = sp;
    r->rdi = u64(sig);
    r->rsi = u64(addr(&mut frame->info[0]));
    r->rdx = u64(addr(&mut frame->uc));
    // Direction flag clear on entry, and traps off.
    r->rflags &= ~((1u64 << 10) | (1u64 << 8));

    // For the handler's duration: what sigaction asked to block, and the
    // signal itself unless SA_NODEFER said otherwise.
    u64* b = my_blocked();
    *b |= from_user_set(sa->mask);
    if ((sa->flags & SA_NODEFER) == 0) *b |= bit(sig);
    *b &= ~UNBLOCKABLE;

    // SA_RESETHAND: one delivery, then back to the default.
    if ((sa->flags & SA_RESETHAND) != 0) clear_action(sa);

    delivered = delivered +% 1;
    return 1;
}

// sigreturn's copy of the frame's FXSAVE area, checked before FXRSTOR.
@align(16) static u8[512] fx = {};

extern "C" c_int signal64_sigreturn(u64 user_rsp, registers64_t* out) {
    unsafe {
        // The handler's `ret` popped pretcode before the restorer ran, so
        // the ucontext starts exactly at the current rsp.
        const ucontext64_t* uc = ptr_from_addr::<const ucontext64_t>(usize(user_rsp));
        const sigcontext64_t* sc = &uc->uc_mcontext;

        out->r8 = sc->r8;
        out->r9 = sc->r9;
        out->r10 = sc->r10;
        out->r11 = sc->r11;
        out->r12 = sc->r12;
        out->r13 = sc->r13;
        out->r14 = sc->r14;
        out->r15 = sc->r15;
        out->rdi = sc->rdi;
        out->rsi = sc->rsi;
        out->rbp = sc->rbp;
        out->rbx = sc->rbx;
        out->rdx = sc->rdx;
        out->rax = sc->rax;
        out->rcx = sc->rcx;
        out->rsp = sc->rsp;
        out->rip = sc->rip;

        out->int_no = 0;
        out->err_code = 0;

        // The selectors and the interrupt flag are the kernel's to decide.
        out->cs = 0x23;
        out->ss = 0x1B;
        out->rflags = (sc->eflags & 0x0CD5) | 0x202;

        // The mask from before the handler ran - or whatever the handler
        // wrote there.
        *my_blocked() = from_user_set(uc->uc_sigmask[0]);

        // And the floating-point state, copied in and checked first:
        // FXRSTOR faults on an MXCSR with reserved bits set.
        u64 fp = sc->fpstate;
        if (fp != 0 && (fp & 15) == 0 && range_present(fp, 512)) {
            const u8* src = ptr_from_addr::<const u8>(usize(fp));
            for (usize i = 0; i < 512; i++) fx[i] = src[i];
            u32* mxcsr = ptr_cast::<u32*>(&mut fx[24]);
            *mxcsr &= 0xFFFF;
            u8* area = &mut fx[0];
            asm volatile ("fxrstor64 (%0)" : : "r"(area) : "memory");
        }

        returns = returns +% 1;
        return 1;
    }
}
