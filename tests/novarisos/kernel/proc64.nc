// proc64.nc - NovarisOS kernel/proc64.c ported to NovaC: the process
// table, fork's inheritance of descriptors, exit and reaping. The same
// symbols and layouts as the C file (include/proc64.h). The C files that
// use proc64_t (syscall64, uspace64, signal64 and others) read it
// directly, so the structures below are field for field the header's.
@mode(kernel) module proc64;

// include/proc64.h
constexpr c_int PROC64_MAX = 128;
constexpr usize PROC64_RESV_MAX = 4096;
constexpr usize PROC64_FD_MAX = 2048;
constexpr usize PROC64_PATH_MAX = 1024;
constexpr c_int FD64_FILE = 0;
constexpr c_int FD64_PIPE = 1;
constexpr c_int FD64_SOCKET = 2;
constexpr c_int FD64_SIGNALFD = 3;
constexpr c_int FD64_NETLINK = 4;
constexpr c_int FD64_INET = 5;

struct vmspace64_t {
    u64 pml4_phys;
}
struct proc64_fd_t {
    c_int kind;
    u64 sigmask; // FD64_SIGNALFD: the signals it reports
    c_int node;  // FD64_FILE: the ramfs node
    u64 pos;
    c_int rx; // FD64_PIPE: the pipe it reads, or -1
    c_int tx; // and the one it writes, or -1
    c_int sock; // FD64_SOCKET: the socket in sock64.c, or -1
    c_int nonblock;
    c_int cloexec;
    c_int used;
}
struct proc64_resv_t {
    u64 start;
    u64 end;
    u64 flags;
}
struct proc64_t {
    c_int used;
    c_int pid;
    c_int parent; // pid of the process that forked it
    c_int exited;
    c_int exit_status;
    c_int term_sig;     // the signal that ended it, or 0
    c_int vfork_parent; // a parent suspended in vfork for this one, or 0
    vmspace64_t space;
    u64 brk_base;
    u64 brk_current;
    u64 mmap_next;
    u32 nresv;
    proc64_resv_t[PROC64_RESV_MAX] resv;
    proc64_fd_t[PROC64_FD_MAX] fds;
    c_char[PROC64_PATH_MAX] exe_path;
    c_char[16] comm; // Linux's TASK_COMM_LEN
    c_char[PROC64_PATH_MAX] cwd;
    c_int cpu;
}

// include/ramfs64.h
constexpr c_int RAMFS64_DEV_WM = 7;

extern "C" {
    void kmemset(c_void* dst, u8 value, usize n);
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    c_int smp64_pick_cpu();
    void pipe64_ref(c_int p, c_int reader, c_int writer);
    void ramfs64_ref_node(c_int node);
    c_int ramfs64_device(c_int node);
    void wmdev64_ref(c_int win);
    void inet64_ref(c_int s);
}

static proc64_t[usize(PROC64_MAX)] procs = {};
static c_int current_pid = -1;
static c_int next_pid = 1;
static c_int said_full = 0;
// The signal that ended the process most recently reaped, for wait4.
static c_int reaped_signal = 0;

unsafe proc64_t* at(c_int i) { return &mut procs[usize(i)]; }

extern "C" void proc64_init() {
    unsafe {
        for (c_int i = 0; i < PROC64_MAX; i++) at(i)->used = 0;
        current_pid = -1;
        next_pid = 1;
    }
}

unsafe proc64_t* slot_for(c_int pid) {
    for (c_int i = 0; i < PROC64_MAX; i++)
        if (at(i)->used != 0 && at(i)->pid == pid) return at(i);
    return null;
}

extern "C" proc64_t* proc64_get(c_int pid) { unsafe { return slot_for(pid); } }
extern "C" proc64_t* proc64_current() { unsafe { return slot_for(current_pid); } }
extern "C" c_int proc64_current_pid() { unsafe { return current_pid; } }

// Which slot a pid occupies, for per-process tables kept elsewhere.
extern "C" c_int proc64_slot_of(c_int pid) {
    unsafe {
        for (c_int i = 0; i < PROC64_MAX; i++)
            if (at(i)->used != 0 && at(i)->pid == pid) return i;
    }
    return -1;
}

extern "C" c_int proc64_current_slot() { unsafe { return proc64_slot_of(current_pid); } }
extern "C" void proc64_set_current(c_int pid) { unsafe { current_pid = pid; } }

extern "C" c_int proc64_create() {
    unsafe {
        c_int i = 0;
        while (i < PROC64_MAX && at(i)->used != 0) i++;
        if (i == PROC64_MAX) {
            // Full. Said once, with the number that decides the fix:
            // running processes mean a small table, exited ones a missing reaper.
            if (said_full == 0) {
                u64 live = 0;
                u64 dead = 0;
                said_full = 1;
                for (c_int k = 0; k < PROC64_MAX; k++) {
                    if (at(k)->exited != 0) dead++;
                    else live++;
                }
                serial64_puts(c"NOVARIS64: [proc] all ");
                serial64_putdec(u64(PROC64_MAX));
                serial64_puts(c" slots in use - ");
                serial64_putdec(live);
                serial64_puts(c" running, ");
                serial64_putdec(dead);
                serial64_puts(c" exited and unreaped; clone now returns -EAGAIN\n");
            }
            return -1;
        }
        proc64_t* p = at(i);
        kmemset(ptr_cast::<c_void*>(p), 0, sizeof(proc64_t));
        p->used = 1;
        p->pid = next_pid;
        next_pid++;
        p->parent = 0;
        // A process always has a working directory; the root exists this early.
        kstrlcpy(&mut p->cwd[0], c"/", PROC64_PATH_MAX);
        return p->pid;
    }
}

extern "C" c_int proc64_fork_from(c_int pid) {
    unsafe {
        proc64_t* parent = slot_for(pid);
        if (parent == null) return -1;
        c_int child_pid = proc64_create();
        if (child_pid < 0) return -1;
        proc64_t* child = slot_for(child_pid);
        // A new process, so a CPU of its own choosing.
        child->cpu = smp64_pick_cpu();
        // Open files at the same offsets, and a reference of its own for
        // each pipe, node and socket. The address space is the caller's job.
        for (usize f = 0; f < PROC64_FD_MAX; f++) {
            child->fds[f] = parent->fds[f];
            const proc64_fd_t* d = &parent->fds[f];
            if (d->used == 0) continue;
            if (d->kind == FD64_FILE) {
                ramfs64_ref_node(d->node);
                // A window's descriptor: a second name for the same window.
                if (d->node >= 0 && ramfs64_device(d->node) == RAMFS64_DEV_WM && d->pos != 0)
                    wmdev64_ref(c_int(d->pos - 1));
            } else {
                pipe64_ref(d->rx, 1, 0);
                pipe64_ref(d->tx, 0, 1);
            }
            if (d->kind == FD64_INET) inet64_ref(d->sock);
        }
        child->brk_base = parent->brk_base;
        child->brk_current = parent->brk_current;
        child->mmap_next = parent->mmap_next;
        child->nresv = parent->nresv;
        for (u32 r = 0; r < parent->nresv; r++) child->resv[usize(r)] = parent->resv[usize(r)];
        kstrlcpy(&mut child->exe_path[0], &parent->exe_path[0], PROC64_PATH_MAX);
        // The name comes across too, until something execs.
        kstrlcpy(&mut child->comm[0], &parent->comm[0], 16);
        kstrlcpy(&mut child->cwd[0], &parent->cwd[0], PROC64_PATH_MAX);
        child->parent = parent->pid;
        return child_pid;
    }
}

extern "C" void proc64_exit(c_int pid, c_int status) {
    unsafe {
        proc64_t* p = slot_for(pid);
        if (p == null) return;
        p->exited = 1;
        p->exit_status = status;
        // The slot stays used until the parent reaps it.
    }
}

extern "C" c_int proc64_reaped_signal() { unsafe { return reaped_signal; } }

extern "C" void proc64_exit_signalled(c_int pid, c_int sig) {
    unsafe {
        proc64_t* p = slot_for(pid);
        if (p == null) return;
        p->term_sig = sig;
    }
    proc64_exit(pid, 128 + sig);
}

extern "C" c_int proc64_reap_child_pid(c_int parent, c_int want, c_int* status) {
    unsafe {
        for (c_int i = 0; i < PROC64_MAX; i++) {
            proc64_t* p = at(i);
            if (p->used == 0 || p->exited == 0) continue;
            if (p->parent != parent) continue;
            if (want > 0 && p->pid != want) continue;
            if (status != null) *status = p->exit_status;
            reaped_signal = p->term_sig;
            p->used = 0;
            return p->pid;
        }
        reaped_signal = 0;
    }
    return -1;
}

// Releases every exited process nobody is left to reap, repeating
// because releasing a parent orphans its exited children.
extern "C" c_int proc64_release_orphans() {
    c_int n = 0;
    unsafe {
        bool changed = true;
        while (changed) {
            changed = false;
            for (c_int i = 0; i < PROC64_MAX; i++) {
                proc64_t* p = at(i);
                if (p->used == 0 || p->exited == 0) continue;
                // Never the current process: early layers run program after
                // program as one process.
                if (p->pid == current_pid) continue;
                if (p->parent != 0 && slot_for(p->parent) != null) continue;
                p->used = 0;
                n++;
                changed = true;
            }
        }
    }
    return n;
}

extern "C" c_int proc64_reap_child(c_int parent, c_int* status) {
    return proc64_reap_child_pid(parent, -1, status);
}

extern "C" c_int proc64_has_child(c_int pid, c_int want) {
    unsafe {
        for (c_int i = 0; i < PROC64_MAX; i++) {
            const proc64_t* p = at(i);
            if (p->used == 0 || p->parent != pid) continue;
            if (want > 0 && p->pid != want) continue;
            return 1;
        }
    }
    return 0;
}

extern "C" c_int proc64_has_children(c_int pid) { return proc64_has_child(pid, -1); }

extern "C" u64 proc64_count() {
    u64 n = 0;
    unsafe {
        for (c_int i = 0; i < PROC64_MAX; i++)
            if (at(i)->used != 0) n++;
    }
    return n;
}

extern "C" c_int proc64_cpu_of(c_int pid) {
    unsafe {
        proc64_t* p = slot_for(pid);
        return p != null ? p->cpu : 0;
    }
}
