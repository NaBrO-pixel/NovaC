// syscall64.nc - NovarisOS kernel/syscall64.c ported to NovaC: the MSRs
// that make SYSCALL work, and the Linux x86-64 system call layer it
// dispatches to - descriptors, pipes, sockets (Unix, inet, netlink),
// files, memory, processes and threads, futexes, signals and time.
//
// Differences from the C file:
// - The `fds` macro (the calling process's descriptor table) is `fdp(i)`
//   / `fdu(i)`, a pointer to one entry.
// - Function statics are module statics; C's anonymous-struct tables have
//   named struct types.
// - C's one `goto` (stream_write's `goto full`) is a flag.
// - C's dispatch_body is a single 3,900-line switch; here it is split into
//   handler functions over ranges of its cases (body_a .. body_i), tried in
//   order, with the larger cases as sys_* helpers. Every C case returns, so
//   nothing depended on falling out of the switch. All 134 case labels are
//   present once each.
// - `#ifdef TRACE64_COMM` and `#ifdef CHROME64_STALL_SECS` are @config
//   constexprs (D-050, D-052): TRACE64_COMM is a C string, "" (the
//   default) for off; CHROME64_STALL_SECS is 0 for off. One difference:
//   C's `-DCHROME64_STALL_SECS=0` turns on the [inet-call] trace with the
//   stall check off; here 0 turns both off.
// - wmdev64's and signal64's request structs are passed through as opaque
//   `c_void*` (same ABI); this file never reads their fields.
// - A blocked call is restarted through `switch_to` (@noreturn), which is
//   C's vmspace64_switch/write_msr/sched64_resume sequence.
// - Arithmetic on values a program chose (addresses, lengths, offsets)
//   wraps with `+%`/`-%` where C's would.
// - `(uint64_t)-E` return values are `neg(-E)`.
@mode(kernel) module syscall64;

constexpr c_int PROC64_MAX = 128;
constexpr c_int FD_MAX = 2048; // PROC64_FD_MAX
constexpr usize PROC64_RESV_MAX = 4096;
constexpr usize PROC64_FD_MAX = 2048;
constexpr usize PROC64_PATH_MAX = 1024;
constexpr usize RAMFS64_PATH_MAX = 1024;
constexpr c_int FD64_FILE = 0;
constexpr c_int FD64_PIPE = 1;
constexpr c_int FD64_SOCKET = 2;
constexpr c_int FD64_SIGNALFD = 3;
constexpr c_int FD64_NETLINK = 4;
constexpr c_int FD64_INET = 5;
constexpr c_int SCHED64_MAX_TASKS = 1024;
constexpr u64 SCHED64_COND_KEY = 0xFFFFFFFFFFFFFF01;
constexpr u64 INET64_WAIT_KEY = 0x5000000000000000;
constexpr c_int INET64_STREAM = 1;
constexpr c_int INET64_DGRAM = 2;
constexpr u16 GDT64_KCODE_SEL = 0x08;
constexpr u16 GDT64_KDATA_SEL = 0x10;
constexpr c_int SIG64_DISP_TERM = 0;
constexpr c_int SIG64_DISP_IGNORE = 1;
constexpr c_int SIG64_DISP_HANDLER = 2;
constexpr c_int SIG64_KILLSIG = 9;
constexpr u64 WIN32_64_BASE = 0x2000;
constexpr u64 WIN32_64_EXIT = 0x2FFF;
constexpr c_int RAMFS64_DEV_NONE = 0;
constexpr c_int RAMFS64_DEV_FB = 1;
constexpr c_int RAMFS64_DEV_KBD = 2;
constexpr c_int RAMFS64_DEV_MOUSE = 3;
constexpr c_int RAMFS64_DEV_SOCK = 4;
constexpr c_int RAMFS64_DEV_NULL = 5;
constexpr c_int RAMFS64_DEV_CON = 6;
constexpr c_int RAMFS64_DEV_WM = 7;
constexpr u32 IA32_FS_BASE = 0xC0000100;
constexpr u64 CLOCK64_HZ = 1000;
constexpr c_int SOCK64_LISTENING = 2;
constexpr u32 IA32_GS_BASE = 0xC0000101;

constexpr c_char SLASH = 47;
constexpr c_char DOT = 46;
constexpr c_char NL = 10;

u64 neg(i64 e) { return bitcast::<u64>(e); }
u64 proc_wait_key(c_int pid) { return 0x1000000000000000 +% bitcast::<u64>(i64(pid)); }
u64 vfork_key(c_int pid) { return 0x2000000000000000 +% bitcast::<u64>(i64(pid)); }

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

// include/proc64.h
struct vmspace64_t {
    u64 pml4_phys;
}
struct proc64_fd_t {
    c_int kind;
    u64 sigmask;
    c_int node;
    u64 pos;
    c_int rx;
    c_int tx;
    c_int sock;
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
    c_int parent;
    c_int exited;
    c_int exit_status;
    c_int term_sig;
    c_int vfork_parent;
    vmspace64_t space;
    u64 brk_base;
    u64 brk_current;
    u64 mmap_next;
    u32 nresv;
    proc64_resv_t[PROC64_RESV_MAX] resv;
    proc64_fd_t[PROC64_FD_MAX] fds;
    c_char[PROC64_PATH_MAX] exe_path;
    c_char[16] comm;
    c_char[PROC64_PATH_MAX] cwd;
    c_int cpu;
}

// include/syscall64.h
struct syscall64_args_t {
    u64 nr; // rax
    u64 a1; // rdi, rsi, rdx, r10, r8, r9
    u64 a2;
    u64 a3;
    u64 a4;
    u64 a5;
    u64 a6;
    u64 rbx;
    u64 rbp;
    u64 r12;
    u64 r13;
    u64 r14;
    u64 r15;
    u64 pad;        // keeps the call 16-aligned
    u64 ret_rflags; // r11, as SYSCALL left it
    u64 ret_rip;    // rcx, likewise
}
struct iovec64_t {
    c_void* iov_base;
    u64 iov_len;
}
struct msghdr64_t {
    c_void* msg_name;
    u32 msg_namelen;
    u32 pad1;
    iovec64_t* msg_iov;
    u64 msg_iovlen;
    c_void* msg_control;
    u64 msg_controllen;
    i32 msg_flags;
    u32 pad2;
}
struct cmsghdr64_t {
    u64 cmsg_len;
    i32 cmsg_level;
    i32 cmsg_type;
}
struct sockaddr_un64_t {
    u16 sun_family;
    c_char[108] sun_path;
}

constexpr u64 LAYOUTS_AS_C = 1 / (sizeof(proc64_fd_t) == 56 && sizeof(syscall64_args_t) == 128 &&
                                  sizeof(msghdr64_t) == 56 && sizeof(sockaddr_un64_t) == 110 ? 1 : 0);

unsafe void putdec_i(c_int v) { serial64_putdec(bitcast::<u64>(i64(v))); }

// include/paging64.h's static inline: the direct map of physical memory.
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;
unsafe c_void* phys64_to_virt(u64 phys) { return ptr_from_addr::<c_void>(usize(PHYSMAP64_BASE + phys)); }
// include/syscall64.h, generated from its numeric #defines
constexpr u64 SYS64_READ = 0;
constexpr u64 SYS64_WRITE = 1;
constexpr u64 SYS64_OPEN = 2;
constexpr u64 SYS64_CLOSE = 3;
constexpr u64 SYS64_LSEEK = 8;
constexpr u64 SYS64_MKDIR = 83;
constexpr u64 SYS64_RMDIR = 84;
constexpr u64 SYS64_GETDENTS64 = 217;
constexpr u64 SYS64_UNLINK = 87;
constexpr u64 SYS64_STAT = 4;
constexpr u64 SYS64_PREAD64 = 17;
constexpr u64 SYS64_PWRITE64 = 18;
constexpr u64 SYS64_ACCESS = 21;
constexpr u64 WAIT64_NOHANG = 1;
constexpr u64 WAIT64_UNTRACED = 2;
constexpr u64 WAIT64_CONTINUED = 8;
constexpr u64 SYS64_KILL = 62;
constexpr u64 SYS64_TKILL = 200;
constexpr u64 SYS64_TGKILL = 234;
constexpr u64 SYS64_SCHED_YIELD = 24;
constexpr u64 SYS64_UNAME = 63;
constexpr u64 SYS64_GETRUSAGE = 98;
constexpr u64 SYS64_SETPRIORITY = 141;
constexpr u64 SYS64_SYSINFO = 99;
constexpr u64 SYS64_SETXATTR = 188;
constexpr u64 SYS64_LSETXATTR = 189;
constexpr u64 SYS64_FSETXATTR = 190;
constexpr u64 SYS64_REMOVEXATTR = 197;
constexpr u64 SYS64_LREMOVEXATTR = 198;
constexpr u64 SYS64_FREMOVEXATTR = 199;
constexpr u64 SYS64_SCHED_SETAFFINITY = 203;
constexpr u64 SYS64_SCHED_GETAFFINITY = 204;
constexpr u64 SYS64_PRLIMIT64 = 302;
constexpr u64 SYS64_STATFS = 137;
constexpr u64 SYS64_FSTATFS = 138;
constexpr u64 SYS64_GETXATTR = 191;
constexpr u64 SYS64_LGETXATTR = 192;
constexpr u64 SYS64_FGETXATTR = 193;
constexpr u64 SYS64_FACCESSAT = 269;
constexpr u64 SYS64_UTIMENSAT = 280;
constexpr u64 SYS64_FACCESSAT2 = 439;
constexpr u64 SYS64_NEWFSTATAT = 262;
constexpr u64 SYS64_OPENAT = 257;
constexpr u64 SYS64_LSTAT = 6;
constexpr u64 SYS64_GETCWD = 79;
constexpr u64 SYS64_CHDIR = 80;
constexpr u64 SYS64_FCHDIR = 81;
constexpr u64 SYS64_SYMLINK = 88;
constexpr u64 SYS64_MKDIRAT = 258;
constexpr u64 SYS64_UNLINKAT = 263;
constexpr u64 SYS64_SYMLINKAT = 266;
constexpr u64 SYS64_READLINKAT = 267;
constexpr i64 AT_FDCWD_ = -100;
constexpr u64 AT_SYMLINK_NOFOLLOW_ = 0x100;
constexpr u64 AT_REMOVEDIR_ = 0x200;
constexpr u64 O_WRONLY = 0x0001;
constexpr u64 O_RDWR = 0x0002;
constexpr u64 O_CREAT = 0x0040;
constexpr u64 O_TRUNC = 0x0200;
constexpr u64 O_APPEND = 0x0400;
constexpr u64 O_NONBLOCK = 0x0800;
constexpr u64 O_CLOEXEC = 0x80000;
constexpr u64 SYS64_PIPE2 = 293;
constexpr u64 SYS64_SOCKETPAIR = 53;
constexpr u64 SYS64_FCNTL = 72;
constexpr u64 SYS64_DUP = 32;
constexpr u64 SYS64_DUP2 = 33;
constexpr u64 SYS64_DUP3 = 292;
constexpr u64 SYS64_POLL = 7;
constexpr u64 SYS64_SOCKET = 41;
constexpr u64 SYS64_CONNECT = 42;
constexpr u64 SYS64_ACCEPT = 43;
constexpr u64 SYS64_SENDTO = 44;
constexpr u64 SYS64_RECVFROM = 45;
constexpr u64 SYS64_SHUTDOWN = 48;
constexpr u64 SYS64_GETPEERNAME = 52;
constexpr u64 SYS64_SENDMMSG = 307;
constexpr u64 SYS64_BIND = 49;
constexpr u64 SYS64_LISTEN = 50;
constexpr u64 SYS64_GETSOCKNAME = 51;
constexpr u64 SYS64_SETSOCKOPT = 54;
constexpr u64 SYS64_GETSOCKOPT = 55;
constexpr u64 SYS64_ACCEPT4 = 288;
constexpr u64 SYS64_SENDMSG = 46;
constexpr u64 SYS64_RECVMSG = 47;
constexpr u64 SOL_SOCKET_ = 1;
constexpr u64 SCM_RIGHTS_ = 1;
constexpr u64 MSG_CTRUNC_ = 0x08;
constexpr u64 MSG_CMSG_CLOEXEC_ = 0x40000000;
constexpr u64 SYS64_CHMOD = 90;
constexpr u64 SYS64_FCHMOD = 91;
constexpr u64 SYS64_SETSID = 112;
constexpr u64 SYS64_UMASK = 95;
constexpr u64 SYS64_RENAME = 82;
constexpr u64 SYS64_RENAMEAT = 264;
constexpr u64 SYS64_FTRUNCATE = 77;
constexpr u64 SYS64_TRUNCATE = 76;
constexpr u64 SYS64_GETTIMEOFDAY = 96;
constexpr u64 SYS64_NANOSLEEP = 35;
constexpr u64 SYS64_CLOCK_GETTIME = 228;
constexpr u64 SYS64_CLOCK_GETRES = 229;
constexpr u64 SYS64_CLOCK_NANOSLEEP = 230;
constexpr u64 SYS64_TIME = 201;
constexpr u64 SYS64_SIGALTSTACK = 131;
constexpr u64 POLL64_IN = 0x001;
constexpr u64 POLL64_OUT = 0x004;
constexpr u64 POLL64_HUP = 0x010;
constexpr u64 POLL64_NVAL = 0x020;
constexpr u64 AF_UNIX_ = 1;
constexpr u64 SOCK_STREAM_ = 1;
constexpr u64 F_DUPFD = 0;
constexpr u64 F_GETFD = 1;
constexpr u64 F_SETFD = 2;
constexpr u64 F_GETFL = 3;
constexpr u64 F_SETFL = 4;
constexpr u64 F_SETLK = 6;
constexpr u64 F_SETLKW = 7;
constexpr u64 F_GETLK = 5;
constexpr u64 F_DUPFD_CLOEXEC = 1030;
constexpr u64 FD_CLOEXEC = 1;
constexpr u64 PROT_READ = 0x1;
constexpr u64 PROT_WRITE = 0x2;
constexpr u64 PROT_EXEC = 0x4;
constexpr u64 MAP_SHARED = 0x01;
constexpr u64 MAP_PRIVATE = 0x02;
constexpr u64 MAP_FIXED = 0x10;
constexpr u64 MAP_ANONYMOUS = 0x20;
constexpr u64 MAP_FIXED_NOREPLACE = 0x100000;
constexpr u64 SEEK_SET_ = 0;
constexpr u64 SEEK_CUR_ = 1;
constexpr u64 SEEK_END_ = 2;
constexpr u64 SYS64_FSTAT = 5;
constexpr u64 SYS64_MMAP = 9;
constexpr u64 SYS64_MPROTECT = 10;
constexpr u64 SYS64_MUNMAP = 11;
constexpr u64 SYS64_BRK = 12;
constexpr u64 SYS64_RT_SIGACTION = 13;
constexpr u64 SYS64_RT_SIGPROCMASK = 14;
constexpr u64 SYS64_RT_SIGRETURN = 15;
constexpr u64 SYS64_RT_SIGPENDING = 127;
constexpr u64 SYS64_RT_SIGTIMEDWAIT = 128;
constexpr u64 SYS64_FSYNC = 74;
constexpr u64 SYS64_FDATASYNC = 75;
constexpr u64 SYS64_TIMES = 100;
constexpr u64 SYS64_PROCESS_VM_READV = 310;
constexpr u64 SYS64_PROCESS_VM_WRITEV = 311;
constexpr u64 SYS64_GETCPU = 309;
constexpr u64 SYS64_MADVISE = 28;
constexpr u64 SYS64_MSYNC = 26;
constexpr u64 SYS64_RT_SIGSUSPEND = 130;
constexpr u64 SYS64_PSELECT6 = 270;
constexpr u64 SYS64_SIGNALFD = 282;
constexpr u64 SYS64_SIGNALFD4 = 289;
constexpr u64 SYS64_PPOLL = 271;
constexpr u64 SYS64_IOCTL = 16;
constexpr u64 SYS64_WRITEV = 20;
constexpr u64 SYS64_READV = 19;
constexpr u64 SYS64_READLINK = 89;
constexpr u64 SYS64_FORK = 57;
constexpr u64 SYS64_EXECVE = 59;
constexpr u64 SYS64_WAIT4 = 61;
constexpr u64 SYS64_GETPID = 39;
constexpr u64 SYS64_GETPPID = 110;
constexpr u64 SYS64_GETUID = 102;
constexpr u64 SYS64_GETGID = 104;
constexpr u64 SYS64_GETEUID = 107;
constexpr u64 SYS64_GETEGID = 108;
constexpr u64 SYS64_CLONE = 56;
constexpr u64 SYS64_GETTID = 186;
constexpr u64 SYS64_PRCTL = 157;
constexpr u64 SYS64_ARCH_PRCTL = 158;
constexpr u64 PRCTL64_SET_NAME = 15;
constexpr u64 PRCTL64_GET_NAME = 16;
constexpr u64 PRCTL64_COMM_LEN = 16;
constexpr u64 SYS64_FUTEX = 202;
constexpr u64 SYS64_SET_TID_ADDRESS = 218;
constexpr u64 SYS64_EXIT_GROUP = 231;
constexpr u64 SYS64_SET_ROBUST_LIST = 273;
constexpr u64 SYS64_GETRANDOM = 318;
constexpr u64 SYS64_RSEQ = 334;
constexpr u64 SYS64_EXIT = 60;
constexpr u64 FUTEX_WAIT = 0;
constexpr u64 FUTEX_WAKE = 1;
constexpr u64 FUTEX_PRIVATE_FLAG = 128;
constexpr u64 FUTEX_WAIT_BITSET = 9;
constexpr u64 FUTEX_WAKE_BITSET = 10;
constexpr u64 FUTEX_CLOCK_REALTIME = 256;
constexpr u64 CLONE_VM = 0x00000100;
constexpr u64 CLONE_VFORK = 0x00004000;
constexpr u64 CLONE_THREAD = 0x00010000;
constexpr u64 CLONE_SETTLS = 0x00080000;
constexpr u64 CLONE_PARENT_SETTID = 0x00100000;
constexpr u64 CLONE_CHILD_CLEARTID = 0x00200000;
constexpr u64 CLONE_CHILD_SETTID = 0x01000000;
constexpr u64 SYS64_ECHO = 0x1000;
// --- syscall64.c lines 1-560: MSRs, accounting, paths, descriptors ---

constexpr u32 IA32_EFER = 0xC0000080;
constexpr u32 IA32_STAR = 0xC0000081;
constexpr u32 IA32_LSTAR = 0xC0000082;
constexpr u32 IA32_FMASK = 0xC0000084;
constexpr u64 EFER_SCE = 1;
constexpr u64 FMASK_BITS = (1u64 << 9) | (1u64 << 10) | (1u64 << 8);

static u64 call_count = 0;

// Where the time goes, by process and by syscall number.
static u64[usize(PROC64_MAX)] calls_by_slot = {};
static u64[512] calls_by_nr = {};
static c_int[usize(PROC64_MAX)] pid_of_slot = {};
static u64 last_arg = 0;
static u64 exit_code = 0;

unsafe u64 read_msr(u32 msr) {
    u32 lo;
    u32 hi;
    asm volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
    return (u64(hi) << 32) | u64(lo);
}

unsafe void write_msr(u32 msr, u64 value) {
    u32 lo = truncate::<u32>(value);
    u32 hi = truncate::<u32>(value >> 32);
    asm volatile ("wrmsr" : : "c"(msr), "a"(lo), "d"(hi));
}

u64 star_value() { return (u64(GDT64_KCODE_SEL) << 32) | (u64(GDT64_KDATA_SEL) << 48); }

// An application processor's half of syscall64_init: the MSRs are per
// CPU, and IA32_LSTAR points at this CPU's own entry stub.
extern "C" void syscall64_init_cpu(c_int cpu) {
    unsafe {
        write_msr(IA32_EFER, read_msr(IA32_EFER) | EFER_SCE);
        write_msr(IA32_STAR, star_value());
        const u64* table = &syscall64_entry_table;
        write_msr(IA32_LSTAR, table[usize(cpu)]);
        write_msr(IA32_FMASK, FMASK_BITS);
    }
}

extern "C" void syscall64_init() {
    unsafe {
        call_count = 0;
        last_arg = 0;
        exit_code = 0;
        // Without SCE the instruction raises #UD.
        write_msr(IA32_EFER, read_msr(IA32_EFER) | EFER_SCE);
        // STAR[47:32] is the SYSCALL base, STAR[63:48] the SYSRET base.
        write_msr(IA32_STAR, star_value());
        write_msr(IA32_LSTAR, u64(addr(ptr_cast::<c_void*>(syscall64_entry))));
        // Cleared in RFLAGS on entry: IF, DF and TF.
        write_msr(IA32_FMASK, FMASK_BITS);
    }
}

static u64 bytes_written = 0;
extern "C" u64 syscall64_bytes_written() { unsafe { return bytes_written; } }

// The number of the last call that had no implementation, and how many.
static u64 unimpl_count = 0;
static u64 last_unimpl = 0;

// How many threads ended through exit(2) without ending the process.
static u64 thread_exits = 0;

// The calling process's descriptor `i` (C's `fds[i]`).
unsafe proc64_fd_t* fdp(c_int i) { return &mut proc64_current()->fds[usize(i)]; }
unsafe proc64_fd_t* fdu(u64 i) { return &mut proc64_current()->fds[usize(i)]; }

// Gives this process descriptors 0, 1 and 2. stdin is /dev/null.
extern "C" void syscall64_open_std() {
    unsafe {
        c_int null_node = ramfs64_lookup(c"/dev/null");
        c_int con_node = ramfs64_lookup(c"/dev/console");
        for (c_int i = 0; i < 3; i++) {
            c_int node = i == 0 ? null_node : con_node;
            if (node < 0) continue;
            proc64_fd_t* f = fdp(i);
            f->kind = FD64_FILE;
            f->node = node;
            f->pos = 0;
            f->rx = -1;
            f->tx = -1;
            f->sock = -1;
            f->nonblock = 0;
            f->cloexec = 0;
            f->used = 1;
            ramfs64_ref_node(node);
        }
    }
}

extern "C" void syscall64_reset_files() {
    unsafe {
        if (proc64_current() == null) return;
        for (c_int i = 0; i < FD_MAX; i++) fdp(i)->used = 0;
        syscall64_open_std();
    }
}

// What /proc/self/exe resolves to. Per process.
extern "C" void syscall64_set_exe_path(const c_char* path) {
    unsafe {
        proc64_t* p = proc64_current();
        if (p == null) return;
        kstrlcpy(&mut p->exe_path[0], path, PROC64_PATH_MAX);
    }
}

// Every path a program hands this kernel goes through here first: a
// relative one is joined to the working directory. Returns 0 or -errno.
unsafe i64 abs_path(const c_char* in_path, c_char* out) {
    proc64_t* p = proc64_current();
    usize n = 0;

    if (in_path == null) return -14; // -EFAULT
    if (in_path[0] == 0) return -2;  // -ENOENT

    if (in_path[0] == SLASH) {
        for (usize i = 0; in_path[i] != 0; i++) {
            if (n + 1 >= PROC64_PATH_MAX) return -36; // -ENAMETOOLONG
            out[n] = in_path[i];
            n++;
        }
        out[n] = 0;
        return 0;
    }

    if (p == null) return -2;

    for (usize i = 0; p->cwd[i] != 0; i++) {
        if (n + 1 >= PROC64_PATH_MAX) return -36;
        out[n] = p->cwd[i];
        n++;
    }
    // "/" already ends in one; anything else needs the separator.
    if (n == 0 || out[n - 1] != SLASH) {
        if (n + 1 >= PROC64_PATH_MAX) return -36;
        out[n] = SLASH;
        n++;
    }
    for (usize i = 0; in_path[i] != 0; i++) {
        if (n + 1 >= PROC64_PATH_MAX) return -36;
        out[n] = in_path[i];
        n++;
    }
    out[n] = 0;
    return 0;
}

// --- the descriptor layer ---

// The address a task blocks on while waiting for a pipe.
u64 pipe_wait_key(c_int p) { return 0x3000000000000000 +% bitcast::<u64>(i64(p)); }

// Lowest free descriptor at or above `from`. Linux promises the lowest.
unsafe c_int fd_alloc(c_int from_in) {
    c_int from = from_in < 0 ? 0 : from_in;
    for (c_int fd = from; fd < FD_MAX; fd++) {
        if (fdp(fd)->used == 0) return fd;
    }
    fds_full(fdp(0));
    return -1;
}

static bool fds_full_said = false;

// Says once that a process has run out of descriptors, and what it spent
// them on.
unsafe void fds_full(const proc64_fd_t* t) {
    c_int files = 0;
    c_int pipes = 0;
    c_int socks = 0;
    if (fds_full_said) return;
    fds_full_said = true;
    for (c_int k = 0; k < FD_MAX; k++) {
        const proc64_fd_t* f = &t[usize(k)];
        if (f->used == 0) continue;
        if (f->kind == FD64_FILE) files++;
        else if (f->kind == FD64_SOCKET) socks++;
        else pipes++;
    }
    serial64_puts(c"NOVARIS64: [fd] pid ");
    putdec_i(proc64_current_pid());
    serial64_puts(c" used all ");
    putdec_i(FD_MAX);
    serial64_puts(c" descriptors - ");
    putdec_i(files);
    serial64_puts(c" files, ");
    putdec_i(pipes);
    serial64_puts(c" pipes, ");
    putdec_i(socks);
    serial64_puts(c" sockets; open now returns -EMFILE\n");
}

unsafe void fd_init_pipe(c_int fd, c_int rx, c_int tx, c_int nonblock, c_int cloexec) {
    proc64_fd_t* f = fdp(fd);
    f->kind = FD64_PIPE;
    f->node = -1;
    f->pos = 0;
    f->rx = rx;
    f->tx = tx;
    f->sock = -1;
    f->nonblock = nonblock;
    f->cloexec = cloexec;
    f->used = 1;
    pipe64_ref(rx, 1, 0);
    pipe64_ref(tx, 0, 1);
}

// A descriptor whose two ends were handed over already referenced: it
// must NOT take a reference.
unsafe void fd_adopt_pipe(c_int fd, c_int rx, c_int tx, c_int sock, c_int nonblock, c_int cloexec) {
    proc64_fd_t* f = fdp(fd);
    f->kind = sock >= 0 ? FD64_SOCKET : FD64_PIPE;
    f->node = -1;
    f->pos = 0;
    f->rx = rx;
    f->tx = tx;
    f->sock = sock;
    f->nonblock = nonblock;
    f->cloexec = cloexec;
    f->used = 1;
}

// Is this descriptor a byte stream - a pipe, or a connected socket?
unsafe bool fd_is_stream(c_int fd) {
    proc64_fd_t* f = fdp(fd);
    return f->kind == FD64_PIPE ||
           ((f->kind == FD64_SOCKET || f->kind == FD64_INET) && (f->rx >= 0 || f->tx >= 0));
}

// The window a /dev/wm descriptor made: its `pos` is the window plus one.
unsafe c_int wm_window(const proc64_fd_t* f) { return truncate::<c_int>(f->pos) - 1; }
unsafe bool is_wm_window(const proc64_fd_t* f) {
    return f->kind == FD64_FILE && f->node >= 0 && ramfs64_device(f->node) == RAMFS64_DEV_WM && f->pos != 0;
}

// A descriptor has just been copied into `fd`: whatever it refers to now
// has one more name.
unsafe void fd_take_ref(c_int fd) {
    if (fd < 0 || fd >= FD_MAX || fdp(fd)->used == 0) return;
    proc64_fd_t* f = fdp(fd);
    if (f->kind == FD64_FILE) {
        ramfs64_ref_node(f->node);
        if (is_wm_window(f)) wmdev64_ref(wm_window(f));
    } else {
        pipe64_ref(f->rx, 1, 0);
        pipe64_ref(f->tx, 0, 1);
        if (f->kind == FD64_INET) inet64_ref(f->sock);
    }
}

// Closing a descriptor, from close(2) and from dup2 replacing one. The
// unrefs are what make the other end see EOF or EPIPE.
unsafe void fd_release(c_int fd) {
    if (fd < 0 || fd >= FD_MAX || fdp(fd)->used == 0) return;
    proc64_fd_t* f = fdp(fd);

    // A listening socket first: its queue may hold unaccepted connections.
    if (f->kind == FD64_SOCKET && f->sock >= 0) {
        c_int s = f->sock;
        sched64_wake(sock64_wait_key(s), SCHED64_MAX_TASKS);
        sock64_destroy(s);
        f->sock = -1;
    }
    // A window belongs to the descriptor that made it.
    if (is_wm_window(f)) wmdev64_close(wm_window(f));

    if (f->kind == FD64_FILE && f->node >= 0) ramfs64_unref_node(f->node);

    if (fd_is_stream(fd)) {
        c_int rx = f->rx;
        c_int tx = f->tx;
        pipe64_unref(rx, 1, 0);
        pipe64_unref(tx, 0, 1);
        if (rx >= 0) sched64_wake(pipe_wait_key(rx), SCHED64_MAX_TASKS);
        if (tx >= 0) sched64_wake(pipe_wait_key(tx), SCHED64_MAX_TASKS);
    }
    // After the pipes, so the pump sees this descriptor's ends gone.
    if (f->kind == FD64_INET) {
        c_int s = f->sock;
        f->sock = -1;
        inet64_unref(s);
        inet64_poll();
    }
    f->used = 0;
    f->rx = -1;
    f->tx = -1;
}

// --- AF_INET descriptors ---

// Take the socket's pipes if it has them now (`pos` remembers it has).
unsafe void inet_fd_attach(c_int fd) {
    proc64_fd_t* f = fdp(fd);
    c_int s = f->sock;
    if (f->pos != 0 || inet64_rx(s) < 0) return;
    f->rx = inet64_rx(s);
    f->tx = inet64_tx(s);
    f->pos = 1;
    pipe64_ref(f->rx, 1, 0);
    pipe64_ref(f->tx, 0, 1);
}

unsafe void inet_fd_sync(c_int fd) {
    inet64_poll();
    inet_fd_attach(fd);
}

unsafe bool fd_is_inet(u64 fd) {
    return fd < u64(FD_MAX) && fdu(fd)->used != 0 && fdu(fd)->kind == FD64_INET;
}

// struct sockaddr_in, both ways. Host order inside, network order outside.
unsafe i64 inet_addr_in(u64 address, u64 len, u32* ip, u16* port) {
    if (address == 0 || len < 8 || !user_range_ok(address, 8)) return -22;
    const u8* a = ptr_from_addr::<const u8>(usize(address));
    if (*ptr_cast::<const u16*>(a) != 2) return -97; // -EAFNOSUPPORT
    *port = (u16(a[2]) << 8) | u16(a[3]);
    *ip = (u32(a[4]) << 24) | (u32(a[5]) << 16) | (u32(a[6]) << 8) | u32(a[7]);
    return 0;
}

unsafe i64 inet_addr_out(u64 address, u64 lenp, u32 ip, u16 port) {
    u8[16] sa = {};
    if (address == 0 || lenp == 0) return 0;
    if (!user_range_ok(lenp, 4)) return -14;
    u32 room = *ptr_from_addr::<u32>(usize(lenp));
    sa[0] = 2;
    sa[2] = truncate::<u8>(port >> 8);
    sa[3] = truncate::<u8>(port);
    sa[4] = truncate::<u8>(ip >> 24);
    sa[5] = truncate::<u8>(ip >> 16);
    sa[6] = truncate::<u8>(ip >> 8);
    sa[7] = truncate::<u8>(ip);
    if (room > 16) room = 16;
    if (room != 0 && !user_range_ok(address, u64(room))) return -14;
    kmemcpy(ptr_from_addr::<c_void>(usize(address)), ptr_cast::<const c_void*>(&sa[0]), usize(room));
    *ptr_from_addr::<u32>(usize(lenp)) = 16;
    return 0;
}

// --- which clock is which ---
constexpr c_int CLOCK64_KIND_NONE = 0; // not a clock this kernel has
constexpr c_int CLOCK64_KIND_REAL = 1; // a date
constexpr c_int CLOCK64_KIND_MONO = 2; // an interval

c_int clock64_kind(u64 id) {
    switch (id) {
    case 0, 5, 8: return CLOCK64_KIND_REAL; // REALTIME, _COARSE, _ALARM
    case 1, 2, 3, 4, 6, 7, 9: return CLOCK64_KIND_MONO;
    default: return CLOCK64_KIND_NONE;
    }
}

// Reads whichever clock the id names.
unsafe void clock64_read(u64 id, u64* sec, u64* nsec) {
    if (clock64_kind(id) == CLOCK64_KIND_REAL) clock64_realtime(sec, nsec);
    else clock64_now(sec, nsec);
}

// Leave, and come back to the same call: the deadline is kept here, per
// task, not in the caller's callee-saved registers.
static u64[usize(SCHED64_MAX_TASKS)] wait_deadline = {};
static u64[usize(SCHED64_MAX_TASKS)] wait_call = {};
static c_int[usize(SCHED64_MAX_TASKS)] wait_pending = {};

unsafe c_int wait_slot() {
    c_int t = sched64_current();
    return t >= 0 && t < SCHED64_MAX_TASKS ? t : 0;
}
// --- syscall64.c lines 560-1240: waiting, pipes, netlink, write ---

unsafe bool wait_expired() {
    c_int t = wait_slot();
    if (wait_pending[usize(t)] == 0) return false;
    if (wait_deadline[usize(t)] == 0) return false; // no timeout
    return clock64_ticks() >= wait_deadline[usize(t)];
}

unsafe bool wait_started() { return wait_pending[usize(wait_slot())] != 0; }

// Each thread's clear_child_tid: the word the kernel zeroes and
// futex-wakes when the thread is gone (pthread_join waits on it).
static u64[usize(SCHED64_MAX_TASKS)] clear_child_tid = {};

// Forget whatever the previous occupant of this task slot was waiting
// for: slots are recycled.
unsafe void wait_slot_reset(c_int t) {
    if (t < 0 || t >= SCHED64_MAX_TASKS) return;
    usize i = usize(t);
    clear_child_tid[i] = 0;
    wait_pending[i] = 0;
    wait_deadline[i] = 0;
    wait_call[i] = 0;
    // And anything tgkill addressed to whoever held this slot before; the
    // mask is the creating thread's.
    signal64_task_start(t, sched64_current());
}
unsafe void wait_done() { wait_pending[usize(wait_slot())] = 0; }

// Whether a signal is waiting that this thread would actually act on.
unsafe bool signal_interrupts_wait() {
    c_int me = proc64_current_pid();
    if (me < 0) return false;
    u64 set = signal64_pending_set_task(sched64_current()) | signal64_pending_set(me);
    if (set == 0) return false;
    for (c_int sig = 1; sig < 64; sig++) {
        if ((set & (1u64 << u64(sig))) == 0) continue;
        if (signal64_disposition(me, sig) != SIG64_DISP_IGNORE) return true;
    }
    return false;
}

// Hand the CPU to `next`, in its own address space and thread pointer.
@noreturn unsafe void switch_to(registers64_t* next, const vmspace64_t* space, u64 fs) {
    vmspace64_switch(space);
    write_msr(IA32_FS_BASE, fs);
    sched64_resume(next);
}

// The frame that re-runs this call: rewound over the two bytes of
// `syscall`, with the number back in rax.
unsafe void restart_frame(const syscall64_args_t* args, u64 nr, registers64_t* cur) {
    frame_from_args(args, nr, cur);
    cur->rip = args->ret_rip -% 2;
}

unsafe u64 wait_restart(const syscall64_args_t* args, u64 nr, u64 deadline) {
    registers64_t cur = uninit;
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;
    usize t = usize(wait_slot());

    // A signal waiting for this thread ends the call here rather than
    // parking, where it would be lost.
    if (signal_interrupts_wait()) {
        wait_pending[t] = 0;
        return neg(-4); // -EINTR
    }

    wait_deadline[t] = deadline;
    wait_call[t] = nr;
    wait_pending[t] = 1;

    restart_frame(args, nr, &mut cur);

    // Sleep rather than yield around a loop; the scheduler halts when
    // there is nothing to run and the clock wakes the thread.
    if (sched64_block_until(&cur, SCHED64_COND_KEY, nr, deadline, &mut next, &mut next_space, &mut next_fs) != 0)
        switch_to(&mut next, &next_space, next_fs);

    if (sched64_yield_current(&cur, &mut next, &mut next_space, &mut next_fs) != 0)
        switch_to(&mut next, &next_space, next_fs);
    sched64_resume(&cur);
}

// Parks a connect, accept or UDP receive until the network has news, then
// runs the call again. The deadline is a backstop.
unsafe u64 inet_block(const syscall64_args_t* args, u64 nr) {
    registers64_t cur = uninit;
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;

    if (signal_interrupts_wait()) return neg(-4); // -EINTR
    restart_frame(args, nr, &mut cur);
    if (sched64_block_until(&cur, INET64_WAIT_KEY, nr, clock64_ticks() + 1000, &mut next, &mut next_space,
                            &mut next_fs) == 0)
        return neg(-11);
    switch_to(&mut next, &next_space, next_fs);
}

// A datagram or a byte stream read with nothing else to say about it.
unsafe i64 inet_dgram_read(const syscall64_args_t* args, u64 nr, c_int fd, c_void* buf, u64 n, bool dontwait,
                           u32* ip, u16* port) {
    i64 r = inet64_recvfrom(fdp(fd)->sock, buf, n, 0, ip, port);
    if (r == -11 && fdp(fd)->nonblock == 0 && !dontwait) return bitcast::<i64>(inet_block(args, nr));
    return r;
}

static u8[1472] sendmsg_dg = {};

// sendmsg(2) on a UDP socket: the vectors gathered into one datagram.
unsafe i64 inet_sendmsg_dgram(c_int fd, const msghdr64_t* msg) {
    u64 len = 0;
    u32 ip = 0;
    u16 port = 0;

    for (u64 i = 0; i < msg->msg_iovlen; i++) {
        const iovec64_t* v = &msg->msg_iov[usize(i)];
        if (v->iov_len == 0) continue;
        if (len + v->iov_len > 1472) return -90; // -EMSGSIZE
        if (!user_range_ok(u64(addr(v->iov_base)), v->iov_len)) return -14;
        kmemcpy(ptr_cast::<c_void*>(&mut sendmsg_dg[usize(len)]), v->iov_base, usize(v->iov_len));
        len += v->iov_len;
    }
    if (msg->msg_name != null) {
        i64 e = inet_addr_in(u64(addr(msg->msg_name)), u64(msg->msg_namelen), &mut ip, &mut port);
        if (e != 0) return e;
    }
    return inet64_sendto(fdp(fd)->sock, ptr_cast::<const c_void*>(&sendmsg_dg[0]), len, ip, port);
}

// Everything this process still had open, given back, saying so when a
// write end outlives its owner.
unsafe void close_all_files() {
    if (proc64_current() == null) return;
    for (c_int fd = 0; fd < FD_MAX; fd++) {
        c_int tx = -1;
        c_int inflight = 0;
        if (fdp(fd)->used != 0 && fd_is_stream(fd)) {
            tx = fdp(fd)->tx;
            if (tx >= 0) inflight = pipe64_inflight(tx);
        }
        fd_release(fd);
        if (tx >= 0 && (pipe64_writers(tx) > 0 || inflight > 0)) {
            serial64_puts(c"NOVARIS64: [exitfd] pid ");
            putdec_i(proc64_current_pid());
            serial64_puts(c" fd ");
            putdec_i(fd);
            serial64_puts(c" tx ");
            putdec_i(tx);
            serial64_puts(c": writers still ");
            putdec_i(pipe64_writers(tx));
            serial64_puts(c", ");
            putdec_i(inflight);
            serial64_puts(c" descriptor batches never received\n");
        }
    }
}

unsafe i64 do_pipe_write(c_int fd, const c_void* buf, u64 n) {
    if (fdp(fd)->tx < 0) return -9; // -EBADF: read end
    i64 w = pipe64_write(fdp(fd)->tx, buf, n);
    // -EAGAIN means the ring is full; stream_write waits for room.
    if (w > 0) sched64_wake(pipe_wait_key(fdp(fd)->tx), SCHED64_MAX_TASKS);
    return w;
}

// What a blocked stream write had already sent, per thread, against the
// exact call it belongs to.
struct wprog_t {
    c_int active;
    u64 nr;
    u64 fd;
    u64 buf;
    u64 len;
    u64 done;
}
static wprog_t[usize(SCHED64_MAX_TASKS)] wprog = {};

i64 done_or(u64 done, i64 e) { return done != 0 ? bitcast::<i64>(done) : e; }

// write(2) and writev(2) on a pipe or a connected socket, all of it: a
// full pipe parks the writer, and the restart skips what has gone.
// (C's `goto full` is the `full` flag.)
unsafe i64 stream_write(const syscall64_args_t* args, u64 nr, c_int fd, const iovec64_t* iov, u64 cnt) {
    u64 done = 0;
    c_int t = sched64_current();
    bool tok = t >= 0 && t < SCHED64_MAX_TASKS;

    if (tok) {
        wprog_t* w = &mut wprog[usize(t)];
        if (w->active != 0 && w->nr == nr && w->fd == u64(fd) && w->buf == args->a2 && w->len == args->a3)
            done = w->done;
        w->active = 0;
    }

    u64 skip = done;
    bool full = false;
    for (u64 i = 0; i < cnt && !full; i++) {
        const u8* p = ptr_cast::<const u8*>(iov[usize(i)].iov_base);
        u64 left = iov[usize(i)].iov_len;
        if (skip >= left) {
            skip -= left;
            continue;
        }
        u64 off = skip;
        left -= skip;
        skip = 0;
        while (left != 0) {
            i64 w = do_pipe_write(fd, ptr_cast::<const c_void*>(&p[usize(off)]), left);
            if (w == -11) {
                full = true;
                break;
            }
            if (w < 0) return done_or(done, w);
            done += bitcast::<u64>(w);
            off += bitcast::<u64>(w);
            left -= bitcast::<u64>(w);
        }
    }
    if (!full) return bitcast::<i64>(done);

    if (fdp(fd)->nonblock != 0) return done_or(done, -11);
    if (signal_interrupts_wait()) return done_or(done, -4);
    if (!tok) return done_or(done, -11);
    wprog_t* w = &mut wprog[usize(t)];
    w->active = 1;
    w->nr = nr;
    w->fd = u64(fd);
    w->buf = args->a2;
    w->len = args->a3;
    w->done = done;

    registers64_t cur = uninit;
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;
    restart_frame(args, nr, &mut cur);
    if (sched64_block_current(&cur, pipe_wait_key(fdp(fd)->tx), nr, &mut next, &mut next_space, &mut next_fs) == 0) {
        // Nothing else can run, so nothing will ever drain this.
        w->active = 0;
        return done_or(done, -11);
    }
    switch_to(&mut next, &next_space, next_fs);
}

// read(2) on a pipe, including the part that waits. `nr` is which call to
// restart *as*: recvmsg reads through here too.
unsafe i64 do_pipe_read_ex(const syscall64_args_t* args, u64 nr, c_int fd, c_void* buf, u64 n, bool peek) {
    c_int rx = fdp(fd)->rx;
    if (rx < 0) return -9; // -EBADF: write end

    i64 r = peek ? pipe64_peek(rx, buf, n) : pipe64_read(rx, buf, n);
    // Room has been made, so a writer parked on a full pipe can go on.
    if (r > 0) sched64_wake(pipe_wait_key(rx), SCHED64_MAX_TASKS);
    if (r != -11) return r; // data, or EOF
    if (fdp(fd)->nonblock != 0) return -11; // -EAGAIN

    // Checked after the pipe: data already there is returned first.
    if (signal_interrupts_wait()) return -4; // -EINTR

    registers64_t cur = uninit;
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;
    restart_frame(args, nr, &mut cur);
    if (sched64_block_current(&cur, pipe_wait_key(rx), nr, &mut next, &mut next_space, &mut next_fs) == 0) {
        // Nothing else can run, so nobody can ever fill this pipe.
        return -11;
    }
    switch_to(&mut next, &next_space, next_fs);
}

unsafe i64 do_pipe_read(const syscall64_args_t* args, u64 nr, c_int fd, c_void* buf, u64 n) {
    return do_pipe_read_ex(args, nr, fd, buf, n, false);
}

// --- AF_NETLINK, NETLINK_ROUTE ---
//
// How glibc's if_nameindex() and getifaddrs() learn what interfaces
// exist: lo always, eth0 when inet64 has a card. The descriptor keeps
// only the request it is answering, in `pos`; the reply is built when it
// is read.
constexpr u16 AF_NETLINK_ = 16;
constexpr u16 NLM_F_MULTI_ = 2;
constexpr u16 NLMSG_DONE_ = 3;
constexpr u16 RTM_NEWLINK_ = 16;
constexpr u16 RTM_GETLINK_ = 18;
constexpr u16 RTM_NEWADDR_ = 20;
constexpr u16 RTM_GETADDR_ = 22;
constexpr u64 NL_PENDING = 1u64 << 63;
constexpr u64 NETLINK_WAIT_KEY = 0x4000000000000000;

struct nlhdr64_t {
    u32 len;
    u16 type;
    u16 flags;
    u32 seq;
    u32 pid;
}

unsafe void wr16(u8* b, u32 at, u16 v) { *ptr_cast::<u16*>(&mut b[usize(at)]) = v; }
unsafe void wr32(u8* b, u32 at, u32 v) { *ptr_cast::<u32*>(&mut b[usize(at)]) = v; }
unsafe void wri32(u8* b, u32 at, i32 v) { *ptr_cast::<i32*>(&mut b[usize(at)]) = v; }
unsafe void wr64(u8* b, u32 at, u64 v) { *ptr_cast::<u64*>(&mut b[usize(at)]) = v; }

unsafe u32 nl_attr(u8* out, u32 at, u16 type, const c_void* data, u16 n) {
    u16 len = 4 + n;
    u32 padded = (u32(len) + 3) & ~3u32;
    wr16(out, at, len);
    wr16(out, at + 2, type);
    kmemcpy(ptr_cast::<c_void*>(&mut out[usize(at + 4)]), data, usize(n));
    for (u32 i = u32(len); i < padded; i++) out[usize(at + i)] = 0;
    return at + padded;
}

unsafe nlhdr64_t* nl_hdr(u8* out, u32 at) { return ptr_cast::<nlhdr64_t*>(&mut out[usize(at)]); }

unsafe void nl_finish(nlhdr64_t* h, u32 len, u16 type, u32 seq, u32 pid) {
    h->len = len;
    h->type = type;
    h->flags = NLM_F_MULTI_;
    h->seq = seq;
    h->pid = pid;
}

// One interface in an RTM_NEWLINK message at `at`; returns the end.
unsafe u32 nl_link(u8* out, u32 at_in, u32 seq, u32 pid, c_int index, u16 arptype, u32 flags, const c_char* name,
                   const u8* mac, const u8* bcast, u32 mtu_in) {
    u32 mtu = mtu_in;
    u32 start = at_in;
    u32 at = at_in + u32(sizeof(nlhdr64_t));
    // ifinfomsg: family, pad, type, index, flags, change.
    out[usize(at)] = 0;
    out[usize(at + 1)] = 0;
    wr16(out, at + 2, arptype);
    wri32(out, at + 4, index);
    wr32(out, at + 8, flags);
    wr32(out, at + 12, 0);
    at += 16;
    at = nl_attr(out, at, 3, ptr_cast::<const c_void*>(name), truncate::<u16>(kstrlen(name) + 1)); // IFLA_IFNAME
    at = nl_attr(out, at, 1, ptr_cast::<const c_void*>(mac), 6);   // IFLA_ADDRESS
    at = nl_attr(out, at, 2, ptr_cast::<const c_void*>(bcast), 6); // IFLA_BROADCAST
    at = nl_attr(out, at, 4, ptr_cast::<const c_void*>(&mtu), 4);  // IFLA_MTU
    nl_finish(nl_hdr(out, start), at - start, RTM_NEWLINK_, seq, pid);
    return at;
}

// One IPv4 address in an RTM_NEWADDR message at `at`.
unsafe u32 nl_addr(u8* out, u32 at_in, u32 seq, u32 pid, c_int index, u8 prefix, u8 scope, const u8* ip,
                   const c_char* label) {
    u32 start = at_in;
    u32 at = at_in + u32(sizeof(nlhdr64_t));
    // ifaddrmsg: AF_INET, prefix, IFA_F_PERMANENT, scope, index.
    out[usize(at)] = 2;
    out[usize(at + 1)] = prefix;
    out[usize(at + 2)] = 0x80;
    out[usize(at + 3)] = scope;
    wr32(out, at + 4, bitcast::<u32>(index));
    at += 8;
    at = nl_attr(out, at, 1, ptr_cast::<const c_void*>(ip), 4); // IFA_ADDRESS
    at = nl_attr(out, at, 2, ptr_cast::<const c_void*>(ip), 4); // IFA_LOCAL
    at = nl_attr(out, at, 3, ptr_cast::<const c_void*>(label), truncate::<u16>(kstrlen(label) + 1)); // IFA_LABEL
    nl_finish(nl_hdr(out, start), at - start, RTM_NEWADDR_, seq, pid);
    return at;
}

// The reply to one dump request, into `out`. Returns its length.
unsafe u32 nl_reply(u16 type, u32 seq, u32 pid, u8* out) {
    u8[6] zero6 = {};
    u8[6] ones6 = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    bool eth = inet64_card_up() != 0;
    u32 at = 0;

    if (type == RTM_GETLINK_) {
        // IFF_UP|IFF_LOOPBACK|IFF_RUNNING|IFF_LOWER_UP
        at = nl_link(out, at, seq, pid, 1, 772, 0x1 | 0x8 | 0x40 | 0x10000, c"lo", &zero6[0], &zero6[0], 65536);
        // IFF_UP|IFF_BROADCAST|IFF_RUNNING|IFF_MULTICAST|IFF_LOWER_UP
        if (eth)
            at = nl_link(out, at, seq, pid, 2, 1, 0x1 | 0x2 | 0x40 | 0x1000 | 0x10000, c"eth0", inet64_mac(),
                         &ones6[0], 1500);
    } else if (type == RTM_GETADDR_) {
        u8[4] lo4 = { 127, 0, 0, 1 };
        at = nl_addr(out, at, seq, pid, 1, 8, 254, &lo4[0], c"lo");
        if (eth) {
            u32 ip = inet64_ip();
            u32 mask = inet64_netmask();
            u8[4] ip4 = { truncate::<u8>(ip >> 24), truncate::<u8>(ip >> 16), truncate::<u8>(ip >> 8),
                          truncate::<u8>(ip) };
            u8 prefix = 0;
            while (prefix < 32 && (mask & (0x80000000u32 >> u32(prefix))) != 0) prefix++;
            at = nl_addr(out, at, seq, pid, 2, prefix, 0, &ip4[0], c"eth0");
        }
    }
    // Every dump ends the same way.
    u32 hl = u32(sizeof(nlhdr64_t));
    nl_finish(nl_hdr(out, at), hl + 4, NLMSG_DONE_, seq, pid);
    wri32(out, at + hl, 0);
    return at + hl + 4;
}

unsafe i64 nl_send(c_int fd, const c_void* buf, u64 n) {
    const nlhdr64_t* h = ptr_cast::<const nlhdr64_t*>(buf);
    if (n < u64(sizeof(nlhdr64_t)) || !user_range_ok(u64(addr(buf)), u64(sizeof(nlhdr64_t)))) return -22;
    fdp(fd)->pos = NL_PENDING | (u64(h->seq) << 16) | u64(h->type);
    return bitcast::<i64>(n);
}

static u8[512] nl_reply_buf = {};

// Reads the pending reply, or waits for one that is never coming - which
// is what a socket listening for address changes is for.
unsafe i64 nl_recv(const syscall64_args_t* args, u64 nr, c_int fd, c_void* buf, u64 n_in, u64 flags, c_void* name,
                   u32* namelen, u32* msgflags) {
    u64 p = fdp(fd)->pos;
    u64 n = n_in;

    if ((p & NL_PENDING) == 0) {
        if (fdp(fd)->nonblock != 0 || (flags & 0x40) != 0) return -11; // -EAGAIN
        if (signal_interrupts_wait()) return -4;                         // -EINTR
        registers64_t cur = uninit;
        registers64_t next = uninit;
        vmspace64_t next_space = uninit;
        u64 next_fs = 0;
        restart_frame(args, nr, &mut cur);
        if (sched64_block_current(&cur, NETLINK_WAIT_KEY, nr, &mut next, &mut next_space, &mut next_fs) == 0)
            return -11;
        switch_to(&mut next, &next_space, next_fs);
    }

    u32 len = nl_reply(truncate::<u16>(p & 0xFFFF), truncate::<u32>(p >> 16),
                       bitcast::<u32>(proc64_current_pid()), &mut nl_reply_buf[0]);
    if (n > u64(len)) n = u64(len);
    if (!user_range_ok(u64(addr(buf)), n)) return -14; // -EFAULT
    kmemcpy(buf, ptr_cast::<const c_void*>(&nl_reply_buf[0]), usize(n));
    if ((flags & 0x2) == 0) fdp(fd)->pos = 0; // not MSG_PEEK
    if (name != null && namelen != null && *namelen >= 12 && user_range_ok(u64(addr(name)), 12)) {
        u8* a = ptr_cast::<u8*>(name);
        for (usize i = 0; i < 12; i++) a[i] = 0;
        wr16(a, 0, AF_NETLINK_);
        *namelen = 12;
    } else if (namelen != null) {
        *namelen = 0;
    }
    if (msgflags != null) *msgflags = n < u64(len) ? 0x20 : 0; // MSG_TRUNC
    // MSG_TRUNC asks for the real length back.
    return (flags & 0x20) != 0 ? i64(len) : bitcast::<i64>(n);
}

unsafe void console_write(const u8* buf, u64 n) {
    for (u64 i = 0; i < n; i++) serial64_putc(bitcast::<c_char>(buf[usize(i)]));
    bytes_written = bytes_written +% n;
}

// Writing to one descriptor, whatever it turns out to be; write and
// writev must not be able to disagree.
unsafe i64 fd_write_bytes(u64 fd, const u8* buf, u64 n) {
    const c_void* vbuf = ptr_cast::<const c_void*>(buf);
    if (fd < u64(FD_MAX) && fdu(fd)->used != 0) {
        proc64_fd_t* f = fdu(fd);
        c_int ifd = c_int(fd);
        if (fd_is_stream(ifd)) return do_pipe_write(ifd, vbuf, n);
        if (f->kind == FD64_SOCKET) return -107; // -ENOTCONN
        if (f->kind == FD64_INET) {
            if (inet64_type(f->sock) == INET64_DGRAM) return inet64_sendto(f->sock, vbuf, n, 0, 0);
            return -107;
        }
        if (f->kind == FD64_SIGNALFD) return -22; // -EINVAL, as Linux
        if (f->kind == FD64_NETLINK) return nl_send(ifd, vbuf, n);
        // /dev/null takes everything; the console is the serial port.
        if (ramfs64_device(f->node) == RAMFS64_DEV_NULL) return bitcast::<i64>(n);
        if (ramfs64_device(f->node) == RAMFS64_DEV_CON) {
            console_write(buf, n);
            return bitcast::<i64>(n);
        }
        i64 w = ramfs64_write(f->node, f->pos, vbuf, n);
        if (w > 0) f->pos += bitcast::<u64>(w);
        return w;
    }

    // A program set up by a layer that never opened the standard three.
    if (fd != 1 && fd != 2) return -9;
    console_write(buf, n);
    return bitcast::<i64>(n);
}

// read(2) on a signalfd: one 128-byte struct signalfd_siginfo per signal
// in its mask pending for the reader, as many as fit.
unsafe i64 signalfd_read(const syscall64_args_t* args, u64 nr, c_int fd, c_void* buf, u64 n) {
    u8* out = ptr_cast::<u8*>(buf);
    u64 done = 0;

    if (n < 128) return -22;                            // -EINVAL
    if (!user_range_ok(u64(addr(buf)), n)) return -14; // -EFAULT

    while (done + 128 <= n) {
        c_int to_thread = 0;
        c_int sender = 0;
        c_int sig = signal64_take_in_set(fdp(fd)->sigmask, &mut to_thread, &mut sender);
        if (sig == 0) break;
        for (u64 i = 0; i < 128; i++) out[usize(done + i)] = 0;
        u32 at = truncate::<u32>(done);
        wr32(out, at, bitcast::<u32>(sig));             // ssi_signo
        wri32(out, at + 8, to_thread != 0 ? -6 : 0);    // ssi_code
        wr32(out, at + 12, bitcast::<u32>(sender));     // ssi_pid
        done += 128;
    }
    if (done != 0) {
        wait_done();
        return bitcast::<i64>(done);
    }
    if (fdp(fd)->nonblock != 0) return -11; // -EAGAIN
    return bitcast::<i64>(wait_restart(args, nr, 0));
}
// --- syscall64.c lines 1240-1560: read, /proc files, open, stat ---

constexpr u64 O_EXCL = 0x0080;
constexpr u64 O_DIRECTORY = 0x10000;
constexpr u64 PAGE64_SIZE = 4096;
constexpr c_int INPUT64_KBD = 0;
constexpr c_int INPUT64_MOUSE = 1;

// And reading from one. `nr` is the call to restart as if this blocks.
unsafe i64 fd_read_bytes(const syscall64_args_t* args, u64 nr, u64 fd, c_void* buf, u64 n) {
    if (fd >= u64(FD_MAX)) return -9;
    proc64_fd_t* f = fdu(fd);
    if (f->used == 0) return fd < 3 ? 0 : -9; // stdin: end of file
    c_int ifd = c_int(fd);

    if (fd_is_stream(ifd)) return do_pipe_read(args, nr, ifd, buf, n);
    if (f->kind == FD64_SOCKET) return -107; // -ENOTCONN
    if (f->kind == FD64_INET) {
        if (inet64_type(f->sock) == INET64_DGRAM) return inet_dgram_read(args, nr, ifd, buf, n, false, null, null);
        return -107;
    }
    if (f->kind == FD64_SIGNALFD) return signalfd_read(args, nr, ifd, buf, n);
    if (f->kind == FD64_NETLINK) return nl_recv(args, nr, ifd, buf, n, 0, null, null, null);

    c_int dev = ramfs64_device(f->node);
    if (dev == RAMFS64_DEV_NULL) return 0; // end of file

    // An input device is a stream of whole event records, not a file.
    if (dev == RAMFS64_DEV_KBD || dev == RAMFS64_DEV_MOUSE)
        return bitcast::<i64>(input64_read(dev == RAMFS64_DEV_KBD ? INPUT64_KBD : INPUT64_MOUSE, buf, n));

    i64 r = ramfs64_read(f->node, f->pos, buf, n);
    if (r > 0) f->pos += bitcast::<u64>(r);
    return r;
}

// /proc/meminfo, written fresh every time it is opened: Wine has no
// other way to learn how much memory is free. Fields in kB, Linux's.
unsafe usize put_kb_line(c_char* out, usize o_in, const c_char* name, u64 kb_in) {
    c_char[24] digits = {};
    usize n = 0;
    usize o = o_in;
    u64 kb = kb_in;
    for (usize i = 0; name[i] != 0; i++) {
        out[o] = name[i];
        o++;
    }
    while (true) {
        digits[n] = c_char(48 + kb % 10);
        n++;
        kb /= 10;
        if (kb == 0) break;
    }
    for (usize pad = n; pad < 15; pad++) {
        out[o] = c_char(32);
        o++;
    }
    while (n > 0) {
        n--;
        out[o] = digits[n];
        o++;
    }
    out[o] = c_char(32);
    out[o + 1] = c_char(107); // 'k'
    out[o + 2] = c_char(66);  // 'B'
    out[o + 3] = NL;
    return o + 4;
}

static c_char[512] meminfo_text = {};

unsafe void refresh_meminfo() {
    u64 total = pmm64_total_frames() * (PAGE64_SIZE / 1024);
    u64 freek = pmm64_free_frames() * (PAGE64_SIZE / 1024);
    c_char* t = &mut meminfo_text[0];
    usize o = 0;

    o = put_kb_line(t, o, c"MemTotal:", total);
    o = put_kb_line(t, o, c"MemFree:", freek);
    o = put_kb_line(t, o, c"MemAvailable:", freek);
    o = put_kb_line(t, o, c"Buffers:", 0);
    o = put_kb_line(t, o, c"Cached:", 0);
    o = put_kb_line(t, o, c"SwapTotal:", 0);
    o = put_kb_line(t, o, c"SwapFree:", 0);

    c_int node = ramfs64_lookup(c"/proc/meminfo");
    if (node < 0) {
        ramfs64_mkdirp(c"/proc");
        node = ramfs64_create(c"/proc/meminfo", 0);
        if (node < 0) return;
        ramfs64_set_mode(node, 0o444);
    }
    ramfs64_truncate(node);
    ramfs64_write(node, 0, ptr_cast::<const c_void*>(t), u64(o));
}

// Why a name could not be created: its parent is missing (ENOENT) or is
// not a directory (ENOTDIR); 0 when the parent is a directory.
unsafe i64 parent_error(const c_char* path) {
    c_char[PROC64_PATH_MAX] parent = uninit;
    i64 last = -1;

    for (usize i = 0; path[i] != 0 && i < PROC64_PATH_MAX - 1; i++) {
        if (path[i] == SLASH) last = i64(i);
    }
    if (last < 0) return 0;
    if (last == 0) {
        parent[0] = SLASH;
        parent[1] = 0;
    } else {
        usize l = usize(last);
        for (usize i = 0; i < l; i++) parent[i] = path[i];
        parent[l] = 0;
    }
    c_int node = ramfs64_lookup(&parent[0]);
    if (node < 0) return -2;                  // -ENOENT
    if (ramfs64_is_dir(node) == 0) return -20; // -ENOTDIR
    return 0;
}

// mkdir(2) and mkdirat(2): EEXIST for a name that is there; the parent's
// error for one whose parent is not. The mode is kept.
unsafe u64 do_mkdir(const c_char* path, u32 mode) {
    if (ramfs64_lookup_nofollow(path) >= 0) return neg(-17); // -EEXIST
    i64 pe = parent_error(path);
    if (pe != 0) return neg(pe);
    c_int node = ramfs64_create(path, 1);
    if (node < 0) return neg(-28); // -ENOSPC
    ramfs64_set_mode(node, mode);
    return 0;
}

static c_char[1024] proc_net_text = {};

// /proc/net/route and /proc/net/dev, rebuilt on every open.
unsafe void refresh_proc_net(const c_char* path) {
    c_char* t = &mut proc_net_text[0];
    c_int len = 0;
    if (kstrcmp(path, c"/proc/net/route") == 0) len = inet64_proc_route(t);
    else if (kstrcmp(path, c"/proc/net/dev") == 0) len = inet64_proc_dev(t);
    else return;
    c_int node = ramfs64_lookup(path);
    if (node < 0) {
        ramfs64_mkdirp(c"/proc/net");
        node = ramfs64_create(path, 0);
        if (node < 0) return;
        ramfs64_set_mode(node, 0o444);
    }
    ramfs64_truncate(node);
    ramfs64_write(node, 0, ptr_cast::<const c_void*>(t), bitcast::<u64>(i64(len)));
}

unsafe u64 do_open(const c_char* path, u64 flags, u32 mode) {
    if (kstrcmp(path, c"/proc/meminfo") == 0) refresh_meminfo();
    refresh_proc_net(path);
    c_int node = ramfs64_lookup(path);

    if (node < 0) {
        if ((flags & O_CREAT) == 0) return neg(-2); // -ENOENT
        node = ramfs64_create(path, 0);
        if (node < 0) {
            i64 pe = parent_error(path);
            return neg(pe != 0 ? pe : -28); // -ENOSPC
        }
        ramfs64_set_mode(node, mode);
    } else {
        // O_CREAT|O_EXCL: the name being there is the failure; O_DIRECTORY:
        // only if this is a directory.
        if ((flags & O_CREAT) != 0 && (flags & O_EXCL) != 0) return neg(-17);
        if ((flags & O_DIRECTORY) != 0 && ramfs64_is_dir(node) == 0) return neg(-20);
        if ((flags & O_TRUNC) != 0) ramfs64_truncate(node);
    }

    c_int fd = 3;
    while (fd < FD_MAX && fdp(fd)->used != 0) fd++;
    if (fd == FD_MAX) {
        fds_full(fdp(0));
        return neg(-24); // -EMFILE
    }

    proc64_fd_t* f = fdp(fd);
    f->kind = FD64_FILE;
    f->node = node;
    ramfs64_ref_node(node);
    f->pos = (flags & O_APPEND) != 0 ? ramfs64_size(node) : 0;
    f->rx = -1;
    f->tx = -1;
    f->sock = -1;
    f->nonblock = (flags & O_NONBLOCK) != 0 ? 1 : 0;
    f->cloexec = (flags & O_CLOEXEC) != 0 ? 1 : 0;
    f->used = 1;
    return u64(fd);
}

// st_dev and st_ino: ld.so identifies a loaded object by the pair, so
// the node index is the inode number.
unsafe void fill_ids(u8* st, c_int node) {
    wr64(st, 0, 1);                               // st_dev
    wr64(st, 8, bitcast::<u64>(i64(node)) +% 1);  // st_ino
    wr64(st, 16, 1);                              // st_nlink
}

// The st_mode of a node: the type bits are the kernel's, the permission
// bits what the file was created with; a symlink is 0777.
unsafe u32 node_mode(c_int node) {
    if (ramfs64_is_dir(node) != 0) return 0o040000 | ramfs64_mode(node);
    if (ramfs64_is_link(node) != 0) return 0o120777;
    if (ramfs64_device(node) == RAMFS64_DEV_SOCK) return 0o140000 | ramfs64_mode(node);
    return 0o100000 | ramfs64_mode(node);
}

// struct stat, x86-64: 0 st_dev, 8 st_ino, 16 st_nlink, 24 st_mode,
// 48 st_size, 56 st_blksize.
unsafe u64 do_stat(const c_char* path, c_void* out, bool follow) {
    c_int node = follow ? ramfs64_lookup(path) : ramfs64_lookup_nofollow(path);
    u8* st = ptr_cast::<u8*>(out);

    if (node < 0) return neg(-2); // -ENOENT
    for (usize i = 0; i < 144; i++) st[i] = 0;
    fill_ids(st, node);
    wr32(st, 24, node_mode(node));
    wr64(st, 48, ramfs64_size(node));
    wr64(st, 56, 4096);
    return 0;
}

// readlink(path, buf, bufsiz): /proc/self/exe is synthesised; anything
// else is a real symlink. Not NUL-terminated, as Linux.
unsafe u64 do_readlink(const c_char* given, c_char* buf, u64 size) {
    c_char[PROC64_PATH_MAX] path = uninit;
    proc64_t* me = proc64_current();
    const c_char* target = null;

    if (buf == null) return neg(-14); // -EFAULT

    if (kstrcmp(given, c"/proc/self/exe") == 0) {
        if (me == null || me->exe_path[0] == 0) return neg(-2);
        target = &me->exe_path[0];
    } else {
        i64 e = abs_path(given, &mut path[0]);
        if (e != 0) return neg(e);

        c_int node = ramfs64_lookup_nofollow(&path[0]);
        if (node < 0) return neg(-2); // -ENOENT

        target = ramfs64_readlink(node);
        // Not a symlink: -EINVAL.
        if (target == null) return neg(-22);
    }

    u64 n = u64(kstrlen(target));
    if (n > size) n = size;
    kmemcpy(ptr_cast::<c_void*>(buf), ptr_cast::<const c_void*>(target), usize(n));
    return n;
}

static u64 forks = 0;
static u64 execs = 0;
static u64 vforks = 0;
static u64 pipes_made = 0;
static u64 socketpairs_made = 0;
static u64 sockets_made = 0;
static u64 sendmsgs = 0;
static u64 recvmsgs = 0;
static u64 fds_passed = 0;
static u64 renames = 0;
static u64 shared_maps = 0;

// The process a layer started, as opposed to anything it spawned.
static c_int leader_pid = -1;
// The last leader, which the deadline report still needs.
static c_int report_pid = -1;

// A wall-clock bound on a run, in timer ticks, or 0.
static u64 run_deadline = 0;
static c_int run_expired = 0;
static c_int leader_exited = 0;

static u64 last_fork_frames = 0;
// --- syscall64.c lines 1560-1790: fork and the resumable frame ---

// Wakes a parent suspended in vfork. Called from execve and from exit.
unsafe void vfork_release(proc64_t* child) {
    if (child == null || child->vfork_parent == 0) return;
    child->vfork_parent = 0;
    sched64_wake(vfork_key(child->pid), SCHED64_MAX_TASKS);
}

// fork, and the two shapes of clone that are really fork. `child_stack`
// is 0 for a plain fork; `vfork` suspends the caller until the child
// execs or exits (the address space is copied copy-on-write, not shared).
unsafe u64 do_fork_common(const syscall64_args_t* args, u64 child_stack, bool vfork) {
    registers64_t child = uninit;
    // What the fork itself cost, in frames.
    u64 free_before = pmm64_free_frames();

    c_int child_pid = proc64_fork_from(proc64_current_pid());
    // The child starts with the parent's handlers.
    if (child_pid > 0) signal64_fork(proc64_current_pid(), child_pid);
    if (child_pid < 0) return neg(-11); // -EAGAIN
    proc64_t* cp = proc64_get(child_pid);

    if (vmspace64_create(&mut cp->space) == 0) {
        proc64_exit(child_pid, 0);
        proc64_reap_child_pid(proc64_current_pid(), child_pid, null);
        return neg(-12); // -ENOMEM
    }
    // Shared copy-on-write, not copied.
    if (vmspace64_clone_cow(vmspace64_current_phys(), &mut cp->space) == 0) {
        vmspace64_destroy(&mut cp->space);
        proc64_exit(child_pid, 0);
        proc64_reap_child_pid(proc64_current_pid(), child_pid, null);
        return neg(-12);
    }

    // The child resumes where the parent is about to, with 0 in rax.
    frame_from_args(args, 0, &mut child);

    // A clone that supplied a stack runs the child there.
    if (child_stack != 0) child.rsp = child_stack;

    // The child inherits the parent's thread pointer: glibc reads fs:0x10
    // right after clone returns.
    c_int slot = sched64_add_frame_for(&child, &cp->space, read_msr(IA32_FS_BASE), child_pid);
    if (slot < 0) {
        vmspace64_destroy(&mut cp->space);
        return neg(-11);
    }
    wait_slot_reset(slot);
    // A fork's only thread is a copy of the calling one, alternate signal
    // stack and all.
    signal64_task_inherit_altstack(slot, sched64_current());

    // The tid words glibc's fork asks for. The child's is written through
    // the child's page tables, breaking the copy-on-write share.
    u64 cflags = args->nr == SYS64_CLONE ? args->a1 : 0;
    u32 ctid = bitcast::<u32>(slot + 1);
    if ((cflags & CLONE_CHILD_SETTID) != 0) vmspace64_write_u32(&mut cp->space, args->a4, ctid);
    if ((cflags & CLONE_PARENT_SETTID) != 0 && user_range_ok(args->a3, 4))
        volatile_store::<u32>(ptr_from_addr::<u32>(usize(args->a3)), ctid);
    if ((cflags & CLONE_CHILD_CLEARTID) != 0) clear_child_tid[usize(slot)] = args->a4;

    forks = forks +% 1;
    u64 now = pmm64_free_frames();
    last_fork_frames = free_before > now ? free_before - now : 0;

    if (vfork) {
        registers64_t cur = uninit;
        registers64_t next = uninit;
        vmspace64_t next_space = uninit;
        u64 next_fs = 0;

        cp->vfork_parent = proc64_current_pid();
        vforks = vforks +% 1;

        // Parked on the child's key until it execs or exits. Not
        // restarted: woken, the parent carries on with the child's pid in
        // rax - which is also what the block's third argument is.
        u64 cpid = u64(child_pid);
        frame_from_args(args, cpid, &mut cur);
        if (sched64_block_current(&cur, vfork_key(child_pid), cpid, &mut next, &mut next_space, &mut next_fs) != 0)
            switch_to(&mut next, &next_space, next_fs);
    }

    return u64(child_pid);
}

unsafe u64 do_fork(const syscall64_args_t* args) { return do_fork_common(args, 0, false); }

extern "C" u64 syscall64_forks() { unsafe { return forks; } }
extern "C" u64 syscall64_execs() { unsafe { return execs; } }
extern "C" u64 syscall64_vforks() { unsafe { return vforks; } }
extern "C" u64 syscall64_pipes() { unsafe { return pipes_made; } }
extern "C" u64 syscall64_socketpairs() { unsafe { return socketpairs_made; } }
extern "C" u64 syscall64_sockets() { unsafe { return sockets_made; } }
extern "C" u64 syscall64_sendmsgs() { unsafe { return sendmsgs; } }
extern "C" u64 syscall64_recvmsgs() { unsafe { return recvmsgs; } }
extern "C" u64 syscall64_fds_passed() { unsafe { return fds_passed; } }
extern "C" u64 syscall64_renames() { unsafe { return renames; } }
extern "C" u64 syscall64_shared_maps() { unsafe { return shared_maps; } }
extern "C" u64 syscall64_last_fork_frames() { unsafe { return last_fork_frames; } }

// The calling thread's complete user state, as a frame it could be
// resumed from, with `rax` set to what the syscall will return.
unsafe void frame_from_args(const syscall64_args_t* args, u64 rax, registers64_t* out) {
    out->rax = rax;
    out->rbx = args->rbx;
    out->rcx = 0; // SYSCALL destroyed it on the way in
    out->rdx = args->a3;
    out->rsi = args->a2;
    out->rdi = args->a1;
    out->rbp = args->rbp;
    out->r8 = args->a5;
    out->r9 = args->a6;
    out->r10 = args->a4;
    out->r11 = 0;
    out->r12 = args->r12;
    out->r13 = args->r13;
    out->r14 = args->r14;
    out->r15 = args->r15;
    out->int_no = 0;
    out->err_code = 0;
    out->rip = args->ret_rip;
    out->cs = 0x23;
    out->rflags = args->ret_rflags | 0x200;
    out->rsp = saved_user_rsp;
    out->ss = 0x1B;
}

extern "C" u64 syscall64_thread_exits() { unsafe { return thread_exits; } }

// Used when the kernel ends a program itself, so the status a test reads
// is the one the kernel decided on.
extern "C" void syscall64_set_exit_code(u64 code) { unsafe { exit_code = code; } }

// Threads that actually slept, and wakeups that actually woke one.
static u64 futex_timed = 0;
static u64 futex_shared = 0;
static u64 futex_waits = 0;
static u64 futex_wakes = 0;
// --- syscall64.c lines 1790-2330: futex trace, leader, signals, dispatch ---

// The last futex calls, for the deadline report: for a thread asleep in
// futex, the waits and wakes on its own word, by whom.
constexpr u32 FTRACE_N = 4096;
struct ftrace_t {
    u64 tick;
    u64 addr;
    u32 val;
    i16 pid;
    i16 slot;
    c_char op; // 'W' blocked, 'A' -EAGAIN, 'K' wake
    i16 n;
}
static ftrace_t[usize(FTRACE_N)] ftrace = {};
static u32 ftrace_next = 0;

unsafe void ftrace_note(c_char op, u64 address, u32 val, c_int n) {
    ftrace_t* e = &mut ftrace[usize(ftrace_next % FTRACE_N)];
    ftrace_next = ftrace_next +% 1;
    e->tick = clock64_ticks();
    e->addr = address;
    e->val = val;
    e->pid = truncate::<i16>(proc64_current_pid());
    e->slot = truncate::<i16>(sched64_current());
    e->op = op;
    e->n = truncate::<i16>(n);
}

unsafe void putdec_i64(i64 v) { serial64_putdec(bitcast::<u64>(v)); }

extern "C" void syscall64_report_futex_waits() {
    unsafe {
        for (c_int t = 0; t < SCHED64_MAX_TASKS; t++) {
            u64 key = sched64_blocked_on(t);
            c_int pid = sched64_blocked_pid(t);
            c_int shown = 0;
            if (key == 0 || key >= 0x1000000000000000) continue;
            serial64_puts(c"NOVARIS64: [futex] slot ");
            putdec_i(t);
            serial64_puts(c" pid ");
            putdec_i(pid);
            serial64_puts(c" asleep on ");
            serial64_puthex(key);
            serial64_puts(c", latest calls on that word:\n");
            for (u32 k = 1; k <= FTRACE_N && k <= ftrace_next && shown < 8; k++) {
                const ftrace_t* e = &ftrace[usize((ftrace_next - k) % FTRACE_N)];
                if (e->addr != key || i32(e->pid) != pid) continue;
                shown++;
                serial64_puts(c"NOVARIS64: [futex]   tick ");
                serial64_putdec(e->tick);
                serial64_puts(c" slot ");
                putdec_i64(i64(e->slot));
                serial64_putc(c_char(32));
                serial64_putc(e->op);
                serial64_puts(c" val ");
                serial64_putdec(u64(e->val));
                serial64_puts(c" n ");
                putdec_i64(i64(e->n));
                serial64_putc(NL);
            }
            if (shown == 0) serial64_puts(c"NOVARIS64: [futex]   (none in the last 4096)\n");
        }
    }
}

// File-backed mappings made.
static u64 file_maps = 0;

extern "C" u64 syscall64_file_maps() { unsafe { return file_maps; } }
extern "C" u64 syscall64_futex_waits() { unsafe { return futex_waits; } }
extern "C" u64 syscall64_futex_timed() { unsafe { return futex_timed; } }
extern "C" u64 syscall64_futex_shared() { unsafe { return futex_shared; } }
extern "C" u64 syscall64_futex_wakes() { unsafe { return futex_wakes; } }
extern "C" u64 syscall64_unimplemented() { unsafe { return last_unimpl; } }
extern "C" u64 syscall64_unimplemented_count() { unsafe { return unimpl_count; } }

// Off by default: it prints on every call.
static c_int trace = 0;
extern "C" void syscall64_set_trace(c_int on) { unsafe { trace = on; } }

// Which process a layer is actually waiting for. Only arming clears the
// verdict: the layer disarms before it reports.
extern "C" void syscall64_set_leader(c_int pid) {
    unsafe {
        leader_pid = pid;
        if (pid >= 0) report_pid = pid;
        if (pid >= 0) leader_exited = 0;
    }
}

// Ends a run after `ticks` whether or not anything has finished; 0
// disables it. Only an armed watchdog clears the verdict.
extern "C" void syscall64_set_run_ticks(u64 ticks) {
    unsafe {
        run_deadline = ticks != 0 ? clock64_ticks() + ticks : 0;
        if (ticks != 0) run_expired = 0;
    }
}

extern "C" c_int syscall64_run_expired() { unsafe { return run_expired; } }
extern "C" c_int syscall64_leader_exited() { unsafe { return leader_exited; } }

// --- the KUSER_SHARED_DATA canary ---

// The physical address of KUSER_SHARED_DATA.SystemCall, read through the
// direct map.
static u64 usd_byte_phys = 0;
static u8 usd_last = 0;

unsafe u8 usd_read() { return volatile_load::<u8>(ptr_cast::<const u8*>(phys64_to_virt(usd_byte_phys))); }

extern "C" void syscall64_watch_usd(u64 frame0) {
    unsafe {
        usd_byte_phys = frame0 + 0x308;
        usd_last = usd_read();
    }
}

// Says whether the byte changed, and reports the change once.
unsafe void usd_check(const c_char* when, const syscall64_args_t* args) {
    if (usd_byte_phys == 0) return;
    u8 now = usd_read();
    if (now == usd_last) return;
    serial64_puts(c"NOVARIS64: [usd ");
    serial64_puts(when);
    serial64_puts(c"] ");
    serial64_putdec(u64(usd_last));
    serial64_puts(c" -> ");
    serial64_putdec(u64(now));
    serial64_puts(c" pid ");
    putdec_i(proc64_current_pid());
    serial64_puts(c" syscall ");
    serial64_putdec(args->nr);
    serial64_puts(c" rip=");
    serial64_puthex(args->ret_rip);
    serial64_putc(NL);
    usd_last = now;
}

// The run's leader has ended: its threads leave the scheduler here, or
// the next layer would resume them.
unsafe void leader_leaves_scheduler() { sched64_remove_pid(proc64_current_pid()); }

static u64 oom_kills = 0;

// Takes whatever the calling thread has pending and does not block, and
// acts on it with `cur` as the interrupted frame: ignored ones dropped,
// the first one with a handler entered (no return), a default one that
// ends the process ends it.
unsafe void deliver_pending(registers64_t* cur) {
    c_int me = proc64_current_pid();
    if (me < 0) return;
    while (true) {
        c_int sig = signal64_take_pending_task(sched64_current());
        if (sig <= 0) sig = signal64_take_pending(me);
        if (sig <= 0) return;
        c_int disp = signal64_disposition(me, sig);

        if (disp == SIG64_DISP_IGNORE) continue;

        if (disp == SIG64_DISP_HANDLER) {
            c_int code = 0;
            c_int from = 0;
            signal64_last_taken(&mut code, &mut from);
            if (signal64_deliver_from(sig, cur, code, from) != 0) sched64_resume(cur);
            // A handler but no frame: treated as uncaught.
        }

        die_by_signal(sig);
        return;
    }
}

unsafe void die_by_signal(c_int sig) {
    exit_code = 128 + u64(sig);
    vfork_release(proc64_current());
    close_all_files();
    // Recorded as a death rather than an exit, for WIFSIGNALED.
    proc64_t* me = proc64_current();
    c_int parent = me != null ? me->parent : 0;

    proc64_exit_signalled(proc64_current_pid(), sig);
    if (leader_pid >= 0 && proc64_current_pid() == leader_pid) {
        leader_exited = 1;
        leader_leaves_scheduler();
        enter_user_mode64_abort();
    }
    // The parent may be parked in wait4 for exactly this.
    if (parent != 0) sched64_wake(proc_wait_key(parent), SCHED64_MAX_TASKS);

    // Every thread of the process: a signal's default action ends the
    // process, address space included.
    registers64_t next = uninit;
    vmspace64_t ns = uninit;
    u64 nfs = 0;
    if (sched64_exit_process(proc64_current_pid(), &mut next, &mut ns, &mut nfs) != 0) {
        vmspace64_t dying = { vmspace64_current_phys() };
        vmspace64_switch(&ns);
        write_msr(IA32_FS_BASE, nfs);
        if (sched64_space_in_use(dying.pml4_phys) == 0) {
            u64 before = pmm64_free_frames();
            vmspace64_destroy(&mut dying);
            reclaim_report(c"signal", before);
        }
        sched64_resume(&next);
    }
}

// A fault ring 3 did not handle, in a run of several processes: a process
// other than the leader dies of the signal and the rest carry on. Returns
// 0 when that does not apply.
extern "C" c_int syscall64_fault_kill(c_int sig, u64 rip, u64 address) {
    unsafe {
        c_int me = proc64_current_pid();

        if (leader_pid < 0 || me < 0 || me == leader_pid) return 0;

        serial64_puts(c"NOVARIS64: [fatal signal ");
        putdec_i(sig);
        serial64_puts(c" pid ");
        putdec_i(me);
        serial64_puts(c"] rip=");
        serial64_puthex(rip);
        serial64_puts(c" addr=");
        serial64_puthex(address);
        serial64_putc(NL);

        die_by_signal(sig);
        // Nothing else to run. Ending the run is all that is left.
        enter_user_mode64_abort();
    }
}

// The out-of-memory kill: SIGKILL to the process that asked.
extern "C" void syscall64_oom_kill(u64 address) {
    unsafe {
        proc64_t* me = proc64_current();

        serial64_puts(c"NOVARIS64: [oom-kill] pid ");
        putdec_i(proc64_current_pid());
        serial64_puts(c" ");
        serial64_puts(me != null ? &me->comm[0] : c"?");
        serial64_puts(c" at ");
        serial64_puthex(address);
        serial64_puts(c", free=");
        serial64_putdec(pmm64_free_frames());
        serial64_puts(c"/");
        serial64_putdec(pmm64_total_frames());
        serial64_putc(NL);
        oom_kills = oom_kills +% 1;
        die_by_signal(SIG64_KILLSIG);
        enter_user_mode64_abort();
    }
}

extern "C" u64 syscall64_oom_kills() { unsafe { return oom_kills; } }

// Every system call comes through here first, from the per-CPU entry
// stubs, and takes the kernel lock for its whole length. The user's rsp
// is in the frame above the arguments (slot 16).
extern "C" u64 syscall64_dispatch(syscall64_args_t* args) {
    unsafe {
        u64 nr = args->nr;
        u64* user_rsp_slot = &mut ptr_cast::<u64*>(args)[16];

        smp64_enter();
        saved_user_rsp = *user_rsp_slot;
        u64 r = syscall64_dispatch_locked(args);
        *user_rsp_slot = saved_user_rsp;

        // The calls that do not come back to ring 3 keep the lock.
        if (nr == SYS64_EXIT || nr == SYS64_EXIT_GROUP || nr == WIN32_64_EXIT) {
            if (smp64_this() != 0) smp64_ap_idle();
            return r;
        }
        smp64_exit();
        return r;
    }
}

unsafe bool signals_waiting(c_int me) {
    return signal64_has_pending_task(sched64_current()) != 0 || signal64_has_pending(me) != 0;
}

unsafe u64 syscall64_dispatch_locked(syscall64_args_t* args) {
    usd_check(c"before", args);
    u64 r = syscall64_dispatch_inner(args);
    usd_check(c"after", args);

    // Anything kill(2) left for this process, taken on the way out - the
    // thread's set before the process's. Skipped for a process that has
    // just exited.
    c_int me = proc64_current_pid();
    proc64_t* p = proc64_current();

    if (me >= 0 && p != null && p->exited == 0 && signals_waiting(me)) {
        // rax = r: the signal interrupted the return, not the call.
        registers64_t cur = uninit;
        frame_from_args(args, r, &mut cur);
        deliver_pending(&mut cur);
    }

    // A call that replaced the mask and is ending with no handler gives it
    // back here, then delivers what the old mask allows.
    if (me >= 0 && p != null && p->exited == 0 && signal64_pop_mask() != 0 && signals_waiting(me)) {
        registers64_t cur = uninit;
        frame_from_args(args, r, &mut cur);
        deliver_pending(&mut cur);
    }

    return r;
}

// Where each process's modules are, for reading stacks at the deadline.
constexpr c_int MODS_MAX = 8192;
struct mod_t {
    u64 va;
    u64 size;
    c_int pid;
    c_char[76] path;
}
static mod_t[usize(MODS_MAX)] mods = {};
static c_int nmods = 0;

unsafe mod_t* mod_at(c_int i) { return &mut mods[usize(i)]; }

unsafe void mods_forget(c_int pid) {
    for (c_int i = 0; i < nmods; i++) {
        if (mod_at(i)->pid == pid) mod_at(i)->pid = -1;
    }
}

bool is_err(u64 r) { return bitcast::<i64>(r) < 0 && bitcast::<i64>(r) > -4096; }

unsafe void note_module(const syscall64_args_t* a, u64 r) {
    c_int node = 0;
    u64 va = 0;

    if (is_err(r)) return;
    if (a->nr == SYS64_MMAP && (a->a4 & MAP_ANONYMOUS) == 0 && a->a6 == 0) {
        i64 fd = bitcast::<i64>(a->a5);
        if (fd < 3 || fd >= i64(FD_MAX)) return;
        proc64_fd_t* f = fdp(c_int(fd));
        if (f->used == 0 || f->kind != FD64_FILE) return;
        node = f->node;
        va = r;
    } else if (a->nr == SYS64_PREAD64 && a->a4 == 0 && r >= 64 && (a->a2 & (PAGE64_SIZE - 1)) == 0) {
        if (a->a1 < 3 || a->a1 >= u64(FD_MAX) || fdu(a->a1)->used == 0) return;
        node = fdu(a->a1)->node;
        va = a->a2;
    } else {
        return;
    }
    if (nmods >= MODS_MAX) {
        // Full: squeeze out what execve and exit have orphaned.
        c_int j = 0;
        for (c_int i = 0; i < nmods; i++) {
            if (mod_at(i)->pid >= 0 && proc64_get(mod_at(i)->pid) != null) {
                *mod_at(j) = *mod_at(i);
                j++;
            }
        }
        nmods = j;
        if (nmods >= MODS_MAX) return;
    }
    mod_t* m = mod_at(nmods);
    m->va = va;
    m->size = ramfs64_size(node);
    m->pid = proc64_current_pid();
    if (ramfs64_path(node, &mut m->path[0], 76) < 0) m->path[0] = 0;
    nmods++;
}

unsafe c_int module_of(c_int pid, u64 v) {
    for (c_int i = nmods - 1; i >= 0; i--) {
        mod_t* m = mod_at(i);
        if (m->pid == pid && v >= m->va && v < m->va +% m->size) return i;
    }
    return -1;
}

unsafe bool peek_u64(vmspace64_t* vs, u64 va, u64* out) {
    if ((va & 7) != 0) return false;
    u64 f = vmspace64_user_frame(vs, va, 0);
    if (f == 0) return false;
    const u8* page = ptr_cast::<const u8*>(phys64_to_virt(f));
    *out = *ptr_cast::<const u64*>(&page[usize(va & (PAGE64_SIZE - 1))]);
    return true;
}
// --- syscall64.c lines 2330-2654: stack reports, tracing, user_range_ok ---

// Each thread of `which`: where it is waiting, its stacks' return
// addresses that fall in a module, and the modules those were in.
static u8[usize(MODS_MAX)] used_mod = {};

unsafe void report_stacks_of(c_int which) {
    for (c_int i = 0; i < nmods; i++) used_mod[usize(i)] = 0;
    for (c_int t = 0; t < SCHED64_MAX_TASKS; t++) {
        c_int pid = 0;
        c_int hits = 0;
        u64 wait = 0;
        u64 gs = 0;
        u64 rsp = 0;
        u64 fp = 0;
        u64 rip = 0;
        u64 ursp = 0;
        u64 id = 0;
        vmspace64_t vs = uninit;

        if (sched64_task_peek(t, &mut pid, &mut wait, &mut gs, &mut rsp, &mut vs) == 0) continue;
        if (pid != which) continue;
        serial64_puts(c"NOVARIS64: [stack] slot ");
        serial64_putdec(bitcast::<u64>(i64(t)));
        serial64_puts(c" pid ");
        serial64_putdec(bitcast::<u64>(i64(pid)));
        serial64_puts(c" on ");
        serial64_puthex(wait);
        serial64_puts(c" teb ");
        serial64_puthex(gs);
        if (gs != 0 && peek_u64(&mut vs, gs + 0x378, &mut fp) && fp != 0 &&
            peek_u64(&mut vs, fp + 0x70, &mut rip) && peek_u64(&mut vs, fp + 0x88, &mut ursp)) {
            c_int m = module_of(pid, rip);
            peek_u64(&mut vs, fp + 0xb0, &mut id);
            serial64_puts(c" syscall ");
            serial64_puthex(id & 0xffffffff);
            serial64_puts(c" from ");
            serial64_puthex(rip);
            if (m >= 0) used_mod[usize(m)] = 1;
        }
        serial64_putc(NL);
        // The Windows stack above the call, then the Unix one.
        for (c_int pass = 0; pass < 2; pass++) {
            u64 base = pass != 0 ? rsp : ursp;
            hits = 0;
            if (base == 0) continue;
            u64 start = base & ~u64(7);
            for (u64 a = start; a < start + 0x4000 && hits < 32; a += 8) {
                u64 v = 0;
                if (!peek_u64(&mut vs, a, &mut v)) break;
                c_int m = module_of(pid, v);
                if (m < 0) continue;
                used_mod[usize(m)] = 1;
                serial64_puts(pass != 0 ? c"NOVARIS64: [stack]   u " : c"NOVARIS64: [stack]   w ");
                serial64_puthex(v);
                serial64_putc(NL);
                hits++;
            }
        }
    }
    for (c_int i = 0; i < nmods; i++) {
        if (used_mod[usize(i)] == 0) continue;
        serial64_puts(c"NOVARIS64: [stack] pid ");
        serial64_putdec(bitcast::<u64>(i64(which)));
        serial64_puts(c" m ");
        serial64_puthex(mod_at(i)->va);
        serial64_putc(c_char(32));
        serial64_puts(&mod_at(i)->path[0]);
        serial64_putc(NL);
    }
}

static u8[usize(PROC64_MAX)] stacks_done = {};

// The leader, and every other process with a thread asleep in futex.
extern "C" void syscall64_report_leader_stacks() {
    unsafe {
        for (c_int i = 0; i < PROC64_MAX; i++) stacks_done[usize(i)] = 0;
        if (report_pid >= 0) {
            report_stacks_of(report_pid);
            if (proc64_slot_of(report_pid) >= 0) stacks_done[usize(proc64_slot_of(report_pid))] = 1;
        }
        for (c_int t = 0; t < SCHED64_MAX_TASKS; t++) {
            u64 key = sched64_blocked_on(t);
            c_int pid = sched64_blocked_pid(t);
            if (key == 0 || key >= 0x1000000000000000) continue;
            c_int slot = proc64_slot_of(pid);
            if (slot < 0 || stacks_done[usize(slot)] != 0) continue;
            stacks_done[usize(slot)] = 1;
            report_stacks_of(pid);
        }
    }
}

// One process traced, by name, while a measured run is going. Build with
// -DTRACE64_COMM='"winedevice.exe"'; empty (the default) traces nothing.
@config constexpr const c_char* TRACE64_COMM = c"";

unsafe bool trace_this_process() {
    if (TRACE64_COMM[0] == 0) return false;
    proc64_t* p = proc64_current();
    return leader_pid >= 0 && p != null && kstrcmp(&p->comm[0], TRACE64_COMM) == 0;
}

// An experiment's shortcut (make chrome-net): a run whose connection has
// carried nothing for this many seconds is stuck. 0 (the default) is off.
@config constexpr u64 CHROME64_STALL_SECS = 0;
static u64 stall_next_check = 0;

unsafe void trace_path(const syscall64_args_t* args) {
    u64 nr = args->nr;
    if (nr == SYS64_OPEN || nr == SYS64_ACCESS || nr == SYS64_STAT || nr == SYS64_UNLINK ||
        nr == SYS64_LSTAT || nr == SYS64_CHDIR || nr == SYS64_MKDIR || nr == SYS64_RMDIR ||
        nr == SYS64_READLINK || nr == SYS64_EXECVE) {
        serial64_puts(c" \"");
        serial64_puts(ptr_from_addr::<const c_char>(usize(args->a1)));
        serial64_puts(c"\"");
    } else if (nr == SYS64_OPENAT || nr == SYS64_NEWFSTATAT || nr == SYS64_READLINKAT ||
               nr == SYS64_UNLINKAT || nr == SYS64_MKDIRAT) {
        serial64_puts(c" \"");
        serial64_puts(ptr_from_addr::<const c_char>(usize(args->a2)));
        serial64_puts(c"\"");
    }

    // execve prints its arguments too: every Wine process execs the same
    // loader, and argv[1] says which program it is.
    if (nr == SYS64_EXECVE && args->a2 != 0) {
        const u64* av = ptr_from_addr::<const u64>(usize(args->a2));
        for (usize i = 0; i < 4 && av[i] != 0; i++) {
            serial64_puts(i != 0 ? c" " : c" [");
            serial64_puts(ptr_from_addr::<const c_char>(usize(av[i])));
        }
        if (av[0] != 0) serial64_puts(c"]");
    }
}

unsafe u64 syscall64_dispatch_inner(syscall64_args_t* args) {
    if (CHROME64_STALL_SECS != 0) {
        u64 now = clock64_ticks();
        if (run_deadline != 0 && now >= stall_next_check) {
            stall_next_check = now + CLOCK64_HZ;
            if (inet64_stalled(CHROME64_STALL_SECS * CLOCK64_HZ) != 0) run_deadline = 1;
        }
    }

    // On the bootstrap CPU only: the way out goes back to kernel_main, on
    // that CPU's stack.
    if (run_deadline != 0 && clock64_ticks() > run_deadline && smp64_this() == 0) {
        run_expired = 1;
        run_deadline = 0;
        serial64_puts(c"\nNOVARIS64: *** the run reached its time limit\n");
        sched64_dump_blocked();
        enter_user_mode64_abort();
    }

    if (trace == 0 && !trace_this_process()) {
        u64 r = dispatch(args);
        note_module(args, r);
        return r;
    }

    // A call being restarted is not a new call: its first entry was traced
    // and the line is finished by whatever the call eventually returns.
    if (wait_started() && args->nr == wait_call[usize(wait_slot())]) return dispatch(args);

    serial64_puts(c"NOVARIS64: [call pid ");
    serial64_putdec(bitcast::<u64>(i64(proc64_current_pid())));
    serial64_puts(c"] ");
    serial64_putdec(args->nr);
    trace_path(args);

    serial64_puts(c"(");
    serial64_puthex(args->a1);
    serial64_puts(c", ");
    serial64_puthex(args->a2);
    serial64_puts(c", ");
    serial64_puthex(args->a3);
    if (args->nr == SYS64_MMAP) {
        serial64_puts(c" flags=");
        serial64_puthex(args->a4);
        serial64_puts(c" fd=");
        serial64_putdec(args->a5);
        serial64_puts(c" off=");
        serial64_puthex(args->a6);
    }
    serial64_puts(c")");
    u64 r = dispatch(args);
    serial64_puts(c" = ");
    serial64_puthex(r);
    serial64_putc(NL);
    return r;
}

// How much of an argument list execve will carry; over either limit is
// -E2BIG, as on Linux, never a silent truncation.
constexpr c_int EXECVE_MAX_ARGS = 128;
constexpr c_int EXECVE_ARG_MAX = 512;

// Is a user pointer safe to read or write for `len` bytes? A page-table
// walk rather than a range check: the address only means something in
// the current space.
unsafe bool user_range_ok(u64 address, u64 len) {
    u64 phys = 0;

    if (address == 0 || len == 0) return false;
    // Nothing user space owns lives in the kernel half, which is where a
    // stray errno used as a pointer lands.
    if (address >= 0x0000800000000000) return false;
    if (address +% len < address) return false;
    // A page not there yet may be anonymous memory never touched: back
    // it now.
    pmm64_take_user_oom();
    for (u64 p = address & ~u64(0xFFF); p < address + len; p += 0x1000) {
        if (paging64_translate(p, &mut phys) != 0 && uspace64_fault(p, 0) == 0) {
            // No memory to put behind a good pointer: the OOM killer, not
            // an EFAULT the caller would retry.
            if (pmm64_take_user_oom() != 0) syscall64_oom_kill(address);
            return false;
        }
    }
    return true;
}

// How much an address-space teardown actually gave back.
unsafe void reclaim_report(const c_char* why, u64 before) {
    u64 after = pmm64_free_frames();
    serial64_puts(c"NOVARIS64: [reclaim ");
    serial64_puts(why);
    serial64_puts(c"] pid ");
    serial64_putdec(bitcast::<u64>(i64(proc64_current_pid())));
    serial64_puts(c" gave back ");
    serial64_putdec(after > before ? after - before : 0);
    serial64_puts(c" frames, free=");
    serial64_putdec(after);
    serial64_putc(NL);
}
// --- syscall64.c lines 2654-3088: execve, per-call cycles, poll ---

constexpr c_int ELF64_OK = 0;
constexpr c_int PAGING64_OK = 0;
constexpr u64 PAGE64_PRESENT = 1;
constexpr u64 PAGE64_WRITE = 2;
constexpr u64 PAGE64_USER = 4;
constexpr u64 USPACE64_MMAP_BASE = 0x0000100000000000;

struct elf64_info_t {
    u64 entry;
    u64 phdr_va;
    u64 phent;
    u64 phnum;
    u64 brk_start;
    u64 base;
    c_int is_dyn;
    c_int has_interp;
}

// Copied into the kernel while the old space still exists.
static c_char[usize(PROC64_PATH_MAX)] kpath = {};
static c_char[usize(EXECVE_ARG_MAX)][usize(EXECVE_MAX_ARGS)] kargv_store = {};
static c_char[usize(EXECVE_ARG_MAX)][usize(EXECVE_MAX_ARGS)] kenvp_store = {};
static const c_char*[usize(EXECVE_MAX_ARGS) + 1] kargv = {};
static const c_char*[usize(EXECVE_MAX_ARGS) + 1] kenvp = {};
static c_char[usize(PROC64_PATH_MAX)] kinterp = {};

constexpr u64 STACK_TOP = 0x00007FFFFFFF0000;
constexpr u64 STACK_PAGES = 64;
constexpr u64 EXE_BIAS = 0x0000555555554000;
constexpr u64 INTERP_BASE = 0x00007FFFF7000000;

// Copies a NULL-terminated list into `store`/`out`; -E2BIG when it does
// not fit, refused rather than trimmed.
unsafe c_int copy_strv(const u64* v, c_char[usize(EXECVE_ARG_MAX)]* store, const c_char** out) {
    c_int n = 0;
    while (v != null && v[usize(n)] != 0) {
        const c_char* s = ptr_from_addr::<const c_char>(usize(v[usize(n)]));
        if (n >= EXECVE_MAX_ARGS) return -1;
        if (kstrlen(s) >= usize(EXECVE_ARG_MAX)) return -1;
        kstrlcpy(&mut store[usize(n)][0], s, usize(EXECVE_ARG_MAX));
        out[usize(n)] = &store[usize(n)][0];
        n++;
    }
    out[usize(n)] = null;
    return n;
}

unsafe u64 do_execve(const c_char* path, const u64* argv, const u64* envp, const syscall64_args_t* args) {
    proc64_t* p = proc64_current();
    u64 exe_bias = 0;
    u64 interp_base = 0;
    vmspace64_t fresh = uninit;
    elf64_info_t info = uninit;
    elf64_info_t interp = uninit;

    if (p == null) return neg(-1);

    // Made absolute against the working directory, so execve("./x") works
    // and /proc/self/exe still means something after a chdir.
    if (abs_path(path, &mut kpath[0]) != 0) return neg(-2);
    if (copy_strv(argv, &mut kargv_store[0], &mut kargv[0]) < 0) return neg(-7); // -E2BIG
    if (copy_strv(envp, &mut kenvp_store[0], &mut kenvp[0]) < 0) return neg(-7);

    // Looked up before anything is torn down: a missing program is an
    // ordinary -ENOENT rather than a dead process.
    c_int node = ramfs64_lookup(&kpath[0]);
    if (node < 0) return neg(-2);
    const c_void* image = ramfs64_data(node);
    u64 len = ramfs64_size(node);
    if (image == null || len == 0) return neg(-8); // -ENOEXEC

    if (vmspace64_create(&mut fresh) == 0) return neg(-12);

    // A PIE that names an interpreter asks to be placed somewhere; e_type
    // is read from the header because the bias is chosen before the load.
    {
        const u8* hdr = ptr_cast::<const u8*>(image);
        u16 e_type = u16(hdr[16]) | (u16(hdr[17]) << 8);
        exe_bias = e_type == 3 ? EXE_BIAS : 0;
    }

    if (elf64_load_at(image, len, &mut fresh, exe_bias, &mut info) != ELF64_OK) {
        vmspace64_destroy(&mut fresh);
        return neg(-8);
    }

    if (info.has_interp != 0) {
        if (elf64_interp(image, len, &mut kinterp[0], u64(PROC64_PATH_MAX)) == 0) {
            vmspace64_destroy(&mut fresh);
            return neg(-8);
        }
        c_int inode = ramfs64_lookup(&kinterp[0]);
        if (inode < 0) {
            // -ENOENT against the program, as Linux reports it.
            vmspace64_destroy(&mut fresh);
            return neg(-2);
        }
        const c_void* iimage = ramfs64_data(inode);
        u64 ilen = ramfs64_size(inode);
        if (iimage == null || ilen == 0 ||
            elf64_load_at(iimage, ilen, &mut fresh, INTERP_BASE, &mut interp) != ELF64_OK) {
            vmspace64_destroy(&mut fresh);
            return neg(-8);
        }
        interp_base = INTERP_BASE;
    }

    for (u64 i = 0; i < STACK_PAGES; i++) {
        u64 f = pmm64_alloc_frame();
        if (f == 0 || vmspace64_map(&mut fresh, STACK_TOP - (i + 1) * PAGE64_SIZE, f,
                                    PAGE64_PRESENT | PAGE64_WRITE | PAGE64_USER) != PAGING64_OK) {
            vmspace64_destroy(&mut fresh);
            return neg(-12);
        }
    }

    // Past this line the old process is being replaced, and there is
    // nothing left to return an error to. Caught signals go back to their
    // defaults; close-on-exec descriptors are closed.
    signal64_exec();
    for (c_int fd = 0; fd < FD_MAX; fd++) {
        if (fdp(fd)->used != 0 && fdp(fd)->cloexec != 0) fd_release(fd);
    }

    vmspace64_t old_space = p->space;
    p->space = fresh;
    proc64_set_current(p->pid);

    // A parent suspended in vfork is waiting for exactly this moment.
    vfork_release(p);
    p->brk_base = info.brk_start;
    p->brk_current = info.brk_start;
    p->mmap_next = USPACE64_MMAP_BASE;
    p->nresv = 0;
    {
        c_int t = sched64_current();
        if (t >= 0 && t < SCHED64_MAX_TASKS) clear_child_tid[usize(t)] = 0;
    }
    kstrlcpy(&mut p->exe_path[0], &kpath[0], usize(PROC64_PATH_MAX));

    mods_forget(proc64_current_pid());

    // In a run of several processes, what each one became.
    if (leader_pid >= 0) {
        c_int total = 0;
        serial64_puts(c"NOVARIS64: [exec] pid ");
        serial64_putdec(bitcast::<u64>(i64(proc64_current_pid())));
        serial64_puts(c":");
        for (usize i = 0; kargv[i] != null && total < 300; i++) {
            serial64_putc(c_char(32));
            const c_char* c = kargv[i];
            for (usize k = 0; c[k] != 0 && total < 300; k++) {
                serial64_putc(c[k]);
                total++;
            }
        }
        serial64_putc(NL);
    }

    // And the name, which execve resets to the new program's basename.
    {
        usize base = 0;
        for (usize k = 0; kpath[k] != 0; k++) {
            if (kpath[k] == SLASH) base = k + 1;
        }
        kstrlcpy(&mut p->comm[0], &kpath[base], 16);
    }

    u64 rsp = uspace64_build_stack(&mut fresh, STACK_TOP, STACK_PAGES, &mut kargv[0], &info, interp_base, &mut kenvp[0]);

    registers64_t entry = {};
    // Into the interpreter when there is one: ld.so relocates the
    // program and calls its entry point itself.
    entry.rip = interp_base != 0 ? interp.entry : info.entry;
    entry.rsp = rsp;
    entry.cs = 0x23;
    entry.ss = 0x1B;
    entry.rflags = 0x202;

    sched64_set_current_space(&fresh);
    execs = execs +% 1;
    vmspace64_switch(&fresh);
    // The image that was replaced, after the switch: the old tables cannot
    // be walked while they are the tables being used to walk. A vfork
    // parent may still stand in it.
    if (sched64_space_in_use(old_space.pml4_phys) == 0) {
        u64 before = pmm64_free_frames();
        vmspace64_destroy(&mut old_space);
        reclaim_report(c"exec", before);
    }
    sched64_resume(&entry);
}

// What each syscall number costs the kernel in TSC cycles.
static u64[512] cycles_by_nr = {};
static u64 calls_reset_tsc = 0;
static u64[3] faults_at_reset = {};

extern "C" {
    void kmain64_fault_stats(u64* faults, u64* cow, u64* segv);
    void kmain64_segv_reset();
    void kmain64_segv_report();
    static u64 pf_cycles_total;     // volatile in C
    static u64 pf_count_total;      // volatile in C
    static u64 sched64_idle_cycles; // volatile in C
}

// mmap is several operations behind one number; its cycles are split by
// which one a call was.
constexpr c_int MAPK_RESERVE = 0;
constexpr c_int MAPK_ANON = 1;
constexpr c_int MAPK_DEVICE = 2;
constexpr c_int MAPK_SHARED = 3;
constexpr c_int MAPK_FILE_COW = 4;
constexpr c_int MAPK_FILE_COPY = 5;
constexpr c_int MAPK_UNMAP = 6;
constexpr c_int MAPK_N = 7;
static const c_char*[usize(MAPK_N)] mapk_name = {
    c"reserve", c"anon", c"device", c"shared", c"file-cow", c"file-copy", c"munmap"
};
static c_int mmap_kind = 0;
static u64[usize(MAPK_N)] mapk_cycles = {};
static u64[usize(MAPK_N)] mapk_calls = {};
static u64[usize(MAPK_N)] mapk_pages = {};

unsafe u64 tsc64() {
    u32 lo;
    u32 hi;
    asm volatile ("rdtsc" : "=a"(lo), "=d"(hi));
    return (u64(hi) << 32) | u64(lo);
}

static c_int inet_call_lines = 0;

unsafe u64 dispatch(syscall64_args_t* args) {
    u64 nr = args->nr;
    u64 t0 = tsc64();
    // For make chrome-net: every call on a TCP socket to another machine,
    // by whom and with what result, for the first few hundred.
    bool watched = CHROME64_STALL_SECS != 0 && fd_is_inet(args->a1) && inet64_watched(fdu(args->a1)->sock) != 0;
    mmap_kind = -1;
    u64 r = dispatch_body(args);
    if (watched) {
        if (inet_call_lines < 400) {
            serial64_puts(c"NOVARIS64: [inet-call] pid ");
            serial64_putdec(bitcast::<u64>(i64(proc64_current_pid())));
            serial64_puts(c" nr ");
            serial64_putdec(nr);
            serial64_puts(c" fd ");
            serial64_putdec(args->a1);
            serial64_puts(c" a2 ");
            serial64_puthex(args->a2);
            serial64_puts(c" a3 ");
            serial64_puthex(args->a3);
            serial64_puts(c" -> ");
            serial64_puthex(r);
            serial64_putc(NL);
        }
        inet_call_lines++;
    }
    if (nr < 512) cycles_by_nr[usize(nr)] = cycles_by_nr[usize(nr)] +% (tsc64() - t0);
    if ((nr == SYS64_MMAP || nr == SYS64_MUNMAP) && mmap_kind >= 0) {
        usize k = usize(nr == SYS64_MUNMAP ? MAPK_UNMAP : mmap_kind);
        mapk_cycles[k] = mapk_cycles[k] +% (tsc64() - t0);
        mapk_calls[k] = mapk_calls[k] +% 1;
        mapk_pages[k] = mapk_pages[k] +% ((args->a2 + PAGE64_SIZE - 1) / PAGE64_SIZE);
    }
    return r;
}

// poll(2)'s body, shared with ppoll(2). A parked call is re-issued from
// the start when it wakes and finds its deadline in the wait bookkeeping.
struct pollfd64 {
    c_int fd;
    i16 events;
    i16 revents;
}

constexpr u64 POLL64_ERR = 0x008;

unsafe u64 stream_events(c_int fd) {
    u64 got = 0;
    c_int rx = fdp(fd)->rx;
    c_int tx = fdp(fd)->tx;
    if (rx >= 0 && (pipe64_available(rx) > 0 || pipe64_writers(rx) == 0)) got |= POLL64_IN;
    if (tx >= 0 && pipe64_space(tx) > 0) got |= POLL64_OUT;
    if (tx >= 0 && pipe64_readers(tx) == 0) got |= POLL64_HUP;
    return got;
}

unsafe u64 do_poll(const syscall64_args_t* args, u64 nr, pollfd64* pfds, u64 n, i64 timeout) {
    u64 ready = 0;
    bool polled_net = false;

    if (n > u64(FD_MAX) * 2) return neg(-22); // -EINVAL

    for (u64 i = 0; i < n; i++) {
        pollfd64* pf = &mut pfds[usize(i)];
        c_int fd = pf->fd;
        u64 want = u64(bitcast::<u16>(pf->events));
        u64 got = 0;

        pf->revents = 0;
        if (fd < 0) continue;
        if (fd >= FD_MAX || fdp(fd)->used == 0) {
            pf->revents = i16(POLL64_NVAL);
            ready++;
            continue;
        }

        proc64_fd_t* f = fdp(fd);
        if (f->kind == FD64_INET) {
            c_int s = f->sock;
            // The stack is polled once for this whole call.
            if (!polled_net) {
                inet64_poll();
                polled_net = true;
            }
            inet_fd_attach(fd);
            if (inet64_type(s) == INET64_DGRAM) {
                if (inet64_dgram_ready(s) != 0) got |= POLL64_IN;
                got |= POLL64_OUT;
            } else if (inet64_is_listening(s) != 0) {
                if (inet64_accept_ready(s) != 0) got |= POLL64_IN;
            } else if (fd_is_stream(fd)) {
                got |= stream_events(fd);
            } else if (inet64_connecting(s) == 0) {
                // Never connected, or a connect that failed: writable and
                // hung up, and an error.
                got |= POLL64_OUT | POLL64_HUP | POLL64_ERR;
            }
            inet64_note_poll(s, proc64_current_pid(), c_int((want & POLL64_OUT) != 0),
                             c_int((want & got & POLL64_OUT) != 0));
        } else if (f->kind == FD64_SIGNALFD) {
            if (signal64_pending_in_set(f->sigmask) != 0) got |= POLL64_IN;
        } else if (f->kind == FD64_NETLINK) {
            if ((f->pos & NL_PENDING) != 0) got |= POLL64_IN;
            got |= POLL64_OUT;
        } else if (f->kind == FD64_SOCKET && f->sock >= 0 && sock64_state(f->sock) == SOCK64_LISTENING) {
            // Readable when somebody is waiting to be accepted.
            if (sock64_pending(f->sock) != 0) got |= POLL64_IN;
        } else if (fd_is_stream(fd)) {
            got |= stream_events(fd);
        } else {
            // A file is always ready, which is what Linux says too.
            got |= POLL64_IN | POLL64_OUT;
        }

        got &= (want | POLL64_HUP | POLL64_NVAL | POLL64_ERR) & 0xFFFF;
        if (got != 0) {
            pf->revents = bitcast::<i16>(truncate::<u16>(got));
            ready++;
        }
    }

    if (ready != 0) {
        wait_done();
        return ready;
    }
    if (timeout == 0) return 0;

    if (wait_started()) {
        if (wait_expired()) {
            wait_done();
            return 0;
        }
        return wait_restart(args, nr, wait_deadline[usize(wait_slot())]);
    }
    return wait_restart(args, nr, timeout < 0 ? 0 : clock64_ticks() + bitcast::<u64>(timeout));
}
// --- syscall64.c lines 3083-3468: dispatch_body, part A ---
//
// C's dispatch_body is one 3,900-line switch. Here it is split into
// handler functions over ranges of its cases, tried in order: each one's
// `default` says "not mine" through `handled`, and the last one has C's
// real default (-ENOSYS). Every C case ends in a return, so no case falls
// out of the switch into shared code.

unsafe u64 mmap_shared(u64 a1, u64 a2, u64 a3, u64 flags, u64 off, c_int node) {
    u64 nframes = 0;
    u64 skip = off / PAGE64_SIZE;

    const u64* frames = ramfs64_frames(node, off + a2, &mut nframes);
    if (frames == null) return neg(-12); // -ENOMEM
    if (nframes <= skip) return neg(-22); // past the end
    frames = &frames[usize(skip)];
    nframes -= skip;

    u64 want = (a2 + PAGE64_SIZE - 1) / PAGE64_SIZE;
    if (nframes > want) nframes = want;
    shared_maps = shared_maps +% 1;
    mmap_kind = MAPK_SHARED;
    if (a1 == 0x7ffe0000 && nframes != 0) {
        pmm64_watch_frame(frames[0]);
        syscall64_watch_usd(frames[0]);
    }
    c_int fixed = c_int((flags & MAP_FIXED) != 0);
    if (trace != 0) {
        u64 res_dbg = uspace64_map_frames(a1, fixed, frames, nframes, a3);
        serial64_puts(c"NOVARIS64: [shmap node ");
        putdec_i(node);
        serial64_puts(c" frame0 ");
        serial64_puthex(nframes != 0 ? frames[0] : 0);
        serial64_puts(c" -> ");
        serial64_puthex(res_dbg);
        if (bitcast::<i64>(res_dbg) > 0 && nframes != 0 && user_range_ok(res_dbg + 0x308, 1)) {
            serial64_puts(c" byte308=");
            serial64_putdec(u64(volatile_load::<u8>(ptr_from_addr::<const u8>(usize(res_dbg + 0x308)))));
        }
        if (bitcast::<i64>(res_dbg) > 0 && nframes != 0 && user_range_ok(res_dbg, 8)) {
            serial64_puts(c" head=");
            serial64_puthex(volatile_load::<u64>(ptr_from_addr::<const u64>(usize(res_dbg))));
        }
        serial64_putc(NL);
        return res_dbg;
    }
    return uspace64_map_frames(a1, fixed, frames, nframes, a3);
}

unsafe u64 sys_mmap(const syscall64_args_t* args, u64 a1, u64 a2, u64 a3) {
    u64 flags = args->a4;
    u64 off = args->a6;
    i64 fd = bitcast::<i64>(args->a5);

    if ((flags & MAP_ANONYMOUS) != 0) {
        mmap_kind = a3 == 0 ? MAPK_RESERVE : MAPK_ANON;
        return uspace64_mmap(a1, a2, a3, flags);
    }

    if (fd < 3 || fd >= i64(FD_MAX) || fdp(c_int(fd))->used == 0) return neg(-9);
    if ((off & (PAGE64_SIZE - 1)) != 0) return neg(-22); // -EINVAL
    c_int node = fdp(c_int(fd))->node;
    mmap_kind = MAPK_DEVICE;

    if (ramfs64_device(node) == RAMFS64_DEV_FB) {
        u64 span = fb64_bytes();
        if (fb64_ready() == 0) return neg(-19); // -ENODEV
        if (off >= span) return neg(-22);
        if (a2 > span - off) return neg(-22);
        return uspace64_map_phys(a2, fb64_phys() + off, a3);
    }

    if (ramfs64_device(node) == RAMFS64_DEV_WM) {
        u64 n = 0;
        u64 bytes = 0;
        c_int win = c_int(truncate::<i32>(bitcast::<i64>(fdp(c_int(fd))->pos))) - 1;

        const u64* frames = wmdev64_frames(win, &mut n, &mut bytes);
        if (frames == null) return neg(-9); // -EBADF
        if (off != 0) return neg(-22);
        if (a2 == 0 || a2 > bytes) return neg(-22);
        n = (a2 + PAGE64_SIZE - 1) / PAGE64_SIZE;
        return uspace64_map_frames(a1, c_int((flags & MAP_FIXED) != 0), frames, n, a3);
    }

    if ((flags & MAP_SHARED) != 0) return mmap_shared(a1, a2, a3, flags, off, node);

    // A private file mapping shares the file's frames copy-on-write when
    // the file has them for the whole range.
    {
        u64 nframes = 0;
        u64 first = off / PAGE64_SIZE;
        const u64* frames = ramfs64_frames(node, off + a2, &mut nframes);
        u64 want = (a2 + PAGE64_SIZE - 1) / PAGE64_SIZE;

        if (frames != null && nframes >= first + want) {
            u64 r = uspace64_map_frames_cow(a1, c_int((flags & MAP_FIXED) != 0), &frames[usize(first)], want, a3);
            if (bitcast::<i64>(r) > 0) {
                mmap_kind = MAPK_FILE_COW;
                file_maps = file_maps +% 1;
                return r;
            }
        }
    }

    // Otherwise a copy: anonymous memory with the file read into it.
    mmap_kind = MAPK_FILE_COPY;
    u64 mapped = uspace64_mmap(a1, a2, PROT_READ | PROT_WRITE, flags | MAP_ANONYMOUS);
    if (bitcast::<i64>(mapped) < 0) return mapped;

    {
        u64 avail = ramfs64_size(node);
        u64 want = a2;
        if (off < avail) {
            if (off + want > avail) want = avail - off;
            ramfs64_read(node, off, ptr_from_addr::<c_void>(usize(mapped)), want);
        }
    }

    if ((a3 & PROT_WRITE) == 0) uspace64_protect(mapped, a2, a3);

    if (trace != 0) {
        serial64_puts(c"NOVARIS64: [privmap node ");
        putdec_i(node);
        serial64_puts(c" len ");
        serial64_puthex(a2);
        serial64_puts(c" size ");
        serial64_puthex(ramfs64_size(node));
        serial64_puts(c" prot ");
        serial64_puthex(a3);
        serial64_puts(c" -> ");
        serial64_puthex(mapped);
        serial64_putc(NL);
    }

    file_maps = file_maps +% 1;
    return mapped;
}

unsafe u64 body_a(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_WRITE:
        if (a1 < u64(FD_MAX) && fdu(a1)->used != 0 && fd_is_stream(c_int(a1))) {
            iovec64_t one = { ptr_from_addr::<c_void>(usize(a2)), a3 };
            return bitcast::<u64>(stream_write(args, nr, c_int(a1), &one, 1));
        }
        return bitcast::<u64>(fd_write_bytes(a1, ptr_from_addr::<const u8>(usize(a2)), a3));

    // writev(fd, iov, iovcnt): any descriptor, not just stdout - the
    // wineserver replies with writev when a reply carries extra data.
    case SYS64_WRITEV: {
        const iovec64_t* iov = ptr_from_addr::<const iovec64_t>(usize(a2));
        i64 total = 0;

        if (iov == null && a3 != 0) return neg(-14); // -EFAULT
        if (a1 < u64(FD_MAX) && fdu(a1)->used != 0 && fd_is_stream(c_int(a1)))
            return bitcast::<u64>(stream_write(args, nr, c_int(a1), iov, a3));
        for (u64 i = 0; i < a3; i++) {
            const iovec64_t* v = &iov[usize(i)];
            if (v->iov_len == 0) continue;
            i64 w = fd_write_bytes(a1, ptr_cast::<const u8*>(v->iov_base), v->iov_len);
            if (w < 0) return total != 0 ? bitcast::<u64>(total) : bitcast::<u64>(w);
            total += w;
            if (bitcast::<u64>(w) < v->iov_len) break; // a short write
        }
        return bitcast::<u64>(total);
    }

    case SYS64_READV: {
        const iovec64_t* iov = ptr_from_addr::<const iovec64_t>(usize(a2));
        i64 total = 0;

        if (iov == null && a3 != 0) return neg(-14);
        for (u64 i = 0; i < a3; i++) {
            const iovec64_t* v = &iov[usize(i)];
            if (v->iov_len == 0) continue;
            i64 r = fd_read_bytes(args, nr, a1, v->iov_base, v->iov_len);
            if (r < 0) return total != 0 ? bitcast::<u64>(total) : bitcast::<u64>(r);
            total += r;
            if (r == 0) break; // end of file
            if (bitcast::<u64>(r) < v->iov_len) break;
        }
        return bitcast::<u64>(total);
    }

    case SYS64_BRK:
        return uspace64_brk(a1);

    case SYS64_MMAP:
        return sys_mmap(args, a1, a2, a3);

    case SYS64_MUNMAP:
        mmap_kind = MAPK_UNMAP;
        return uspace64_munmap(a1, a2);

    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 3469-4023: dispatch_body, part B ---

constexpr u32 WMIO64_CREATE = 0x5701;
constexpr u32 WMIO64_DAMAGE = 0x5702;
constexpr u32 WMIO64_POLL = 0x5703;
constexpr u32 WMIO64_GETSIZE = 0x5704;
constexpr u32 WMIO64_TITLE = 0x5705;
constexpr u32 WMIO64_SCREEN = 0x5706;
constexpr u32 WMIO64_GETINFO = 0x5707;
constexpr u64 FBIOGET_VSCREENINFO = 0x4600;
constexpr u64 FBIOGET_FSCREENINFO = 0x4602;

// wm64's request structs pass straight through to wmdev64, which owns
// their layout; here they are opaque pointers (same ABI).
extern "C" {
    c_int wmdev64_create(const c_void* req);
    c_int wmdev64_screen(c_void* out);
    c_int wmdev64_getinfo(c_int win, c_void* out);
    c_int wmdev64_getsize(c_int win, c_void* out);
    c_int wmdev64_title(c_int win, const c_char* title);
    c_int wmdev64_damage(c_int win, const c_void* r);
    c_int wmdev64_poll(c_int win, c_void* out);
}

// prctl options already reported as unimplemented, said once each.
static c_int[8] prctl_said = {};
static c_int prctl_nsaid = 0;

unsafe u64 sys_prctl(u64 a1, u64 a2) {
    proc64_t* p = proc64_current();

    switch (a1 & 0xFFFFFFFF) {
    case PRCTL64_SET_NAME: {
        c_char[usize(PRCTL64_COMM_LEN)] tmp = {};
        if (a2 == 0) return neg(-14); // -EFAULT
        if (p == null) return neg(-22);
        kstrlcpy(&mut tmp[0], ptr_from_addr::<const c_char>(usize(a2)), usize(PRCTL64_COMM_LEN));
        kstrlcpy(&mut p->comm[0], &tmp[0], 16);
        return 0;
    }
    case PRCTL64_GET_NAME:
        if (a2 == 0) return neg(-14);
        if (p == null) return neg(-22);
        kmemset(ptr_from_addr::<c_void>(usize(a2)), 0, usize(PRCTL64_COMM_LEN));
        kstrlcpy(ptr_from_addr::<c_char>(usize(a2)), &p->comm[0], usize(PRCTL64_COMM_LEN));
        return 0;
    default: {
        c_int opt = c_int(truncate::<i32>(bitcast::<i64>(a1)));
        bool already = false;
        for (c_int i = 0; i < prctl_nsaid; i++) {
            if (prctl_said[usize(i)] == opt) {
                already = true;
                break;
            }
        }
        if (!already && prctl_nsaid < 8) {
            prctl_said[usize(prctl_nsaid)] = opt;
            prctl_nsaid++;
            serial64_puts(c"NOVARIS64: [prctl] option ");
            serial64_putdec(a1 & 0xFFFFFFFF);
            serial64_puts(c" is not implemented - EINVAL\n");
        }
        return neg(-22); // -EINVAL
    }
    }
}

unsafe u64 sys_clone(syscall64_args_t* args, u64 a1, u64 a2, u64 a3) {
    if ((a1 & CLONE_VM) == 0) return do_fork(args);
    if ((a1 & CLONE_VFORK) != 0) return do_fork_common(args, a2, true);
    if (a2 == 0) return neg(-22); // -EINVAL

    const vmspace64_t* space = sched64_current_space();
    if (space == null) return neg(-38);

    registers64_t child = {};
    child.rax = 0; // how the child knows it is the child
    child.rbx = args->rbx;
    child.rcx = 0;
    child.rdx = a3;
    child.rsi = a2;
    child.rdi = a1;
    child.rbp = args->rbp;
    child.r8 = args->a5;
    child.r9 = args->a6;
    child.r10 = args->a4;
    child.r11 = 0;
    child.r12 = args->r12;
    child.r13 = args->r13;
    child.r14 = args->r14;
    child.r15 = args->r15;
    child.int_no = 0;
    child.err_code = 0;
    child.rip = args->ret_rip; // just after its `syscall`
    child.cs = 0x23;
    child.rflags = args->ret_rflags | 0x200; // IF, or it never yields
    child.rsp = a2;
    child.ss = 0x1B;

    c_int tid = sched64_add_frame(&child, space, (a1 & CLONE_SETTLS) != 0 ? args->a5 : 0);
    if (tid < 0) return neg(-11); // -EAGAIN
    wait_slot_reset(tid);

    // The three tid words; a thread shares its parent's memory, so "in
    // the child" and "in the parent" are the same store.
    u32 tid1 = bitcast::<u32>(i32(tid + 1));
    if ((a1 & CLONE_PARENT_SETTID) != 0 && user_range_ok(a3, 4))
        volatile_store::<u32>(ptr_from_addr::<u32>(usize(a3)), tid1);
    if ((a1 & CLONE_CHILD_SETTID) != 0 && user_range_ok(args->a4, 4))
        volatile_store::<u32>(ptr_from_addr::<u32>(usize(args->a4)), tid1);
    if ((a1 & CLONE_CHILD_CLEARTID) != 0) clear_child_tid[usize(tid)] = args->a4;

    // The parent gets the child's tid; the child gets 0 above.
    return bitcast::<u64>(i64(tid)) +% 1;
}

unsafe u64 sys_wait4(syscall64_args_t* args, u64 a1, u64 a2, u64 a3) {
    c_int want = c_int(truncate::<i32>(bitcast::<i64>(a1)));
    c_int options = c_int(truncate::<i32>(bitcast::<i64>(a3)));
    c_int status = 0;

    if (want < -1) return neg(-10); // -ECHILD
    if (want == 0) want = -1;

    c_int reaped = proc64_reap_child_pid(proc64_current_pid(), want, &mut status);
    if (reaped >= 0) {
        c_int tsig = proc64_reaped_signal();
        if (a2 != 0) *ptr_from_addr::<c_int>(usize(a2)) = tsig != 0 ? (tsig & 0x7F) : ((status & 0xFF) << 8);
        return bitcast::<u64>(i64(reaped));
    }

    if (proc64_has_child(proc64_current_pid(), want) == 0) return neg(-10);
    if ((u64(bitcast::<u32>(i32(options))) & WAIT64_NOHANG) != 0) return 0;
    if (signal_interrupts_wait()) return neg(-4); // -EINTR

    registers64_t cur = uninit;
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;
    frame_from_args(args, SYS64_WAIT4, &mut cur);
    cur.rip = args->ret_rip - 2;

    if (sched64_block_current(&cur, proc_wait_key(proc64_current_pid()), SYS64_WAIT4, &mut next, &mut next_space,
                              &mut next_fs) == 0)
        return neg(-10);

    vmspace64_switch(&next_space);
    write_msr(IA32_FS_BASE, next_fs);
    sched64_resume(&next);
}

unsafe u64 sys_ioctl_wm(u64 a1, u64 a2, u64 a3) {
    c_int win = c_int(truncate::<i32>(bitcast::<i64>(fdu(a1)->pos))) - 1;

    if (a3 == 0) return neg(-14);
    if (!user_range_ok(a3, 4)) return neg(-14);
    c_void* arg = ptr_from_addr::<c_void>(usize(a3));

    switch (truncate::<u32>(a2)) {
    case WMIO64_SCREEN:
        return bitcast::<u64>(i64(wmdev64_screen(arg)));
    case WMIO64_CREATE: {
        if (win >= 0) return neg(-22);
        c_int r = wmdev64_create(arg);
        if (r < 0) return bitcast::<u64>(i64(r));
        fdu(a1)->pos = bitcast::<u64>(i64(r + 1));
        return 0;
    }
    case WMIO64_GETINFO:
        return bitcast::<u64>(i64(wmdev64_getinfo(win, arg)));
    case WMIO64_GETSIZE:
        return bitcast::<u64>(i64(wmdev64_getsize(win, arg)));
    case WMIO64_TITLE:
        return bitcast::<u64>(i64(wmdev64_title(win, ptr_cast::<const c_char*>(arg))));
    case WMIO64_DAMAGE:
        return bitcast::<u64>(i64(wmdev64_damage(win, arg)));
    case WMIO64_POLL:
        return bitcast::<u64>(i64(wmdev64_poll(win, arg)));
    default:
        return neg(-25);
    }
}

// SIOCGIFCONF's struct ifconf.
struct ifconf64_t {
    i32 len;
    i32 pad;
    u64 buf;
}

unsafe u64 sys_ioctl(u64 a1, u64 a2, u64 a3) {
    // The interface ioctls (SIOCGIFCONF, SIOCGIF*, SIOCGIWNAME) on a socket.
    if (fd_is_inet(a1) && ((a2 & 0xFF00) == 0x8900 || a2 == 0x8B01)) {
        if (a2 == 0x8912) {
            ifconf64_t* ic = ptr_from_addr::<ifconf64_t>(usize(a3));
            if (a3 == 0 || !user_range_ok(a3, 16)) return neg(-14);
            if (ic->buf == 0) {
                ic->len = 40 * (inet64_card_up() != 0 ? 2 : 1);
                return 0;
            }
            if (ic->len < 0 || !user_range_ok(ic->buf, u64(bitcast::<u32>(ic->len)))) return neg(-14);
            ic->len = i32(inet64_ifconf(ptr_from_addr::<u8>(usize(ic->buf)), c_int(ic->len)));
            return 0;
        }
        if (a3 == 0 || !user_range_ok(a3, 40)) return neg(-14);
        return bitcast::<u64>(i64(inet64_ifreq(a2, ptr_from_addr::<u8>(usize(a3)))));
    }
    // FIONREAD and FIONBIO on a socket.
    if (fd_is_inet(a1) && (a2 == 0x541B || a2 == 0x5421)) {
        if (a3 == 0 || !user_range_ok(a3, 4)) return neg(-14);
        c_int* v = ptr_from_addr::<c_int>(usize(a3));
        if (a2 == 0x5421) {
            fdu(a1)->nonblock = c_int(*v != 0);
            return 0;
        }
        if (inet64_type(fdu(a1)->sock) == INET64_DGRAM)
            *v = inet64_dgram_ready(fdu(a1)->sock) != 0 ? 1472 : 0;
        else
            *v = fdu(a1)->rx >= 0 ? c_int(truncate::<i32>(bitcast::<i64>(pipe64_available(fdu(a1)->rx)))) : 0;
        return 0;
    }

    if (a1 >= 3 && a1 < u64(FD_MAX) && fdu(a1)->used != 0 && ramfs64_device(fdu(a1)->node) == RAMFS64_DEV_WM)
        return sys_ioctl_wm(a1, a2, a3);

    if ((a2 == FBIOGET_VSCREENINFO || a2 == FBIOGET_FSCREENINFO) && a1 >= 3 && a1 < u64(FD_MAX) &&
        fdu(a1)->used != 0 && ramfs64_device(fdu(a1)->node) == RAMFS64_DEV_FB) {
        u8* out = ptr_from_addr::<u8>(usize(a3));

        if (fb64_ready() == 0) return neg(-19);
        if (out == null) return neg(-14);

        if (a2 == FBIOGET_VSCREENINFO) {
            for (usize i = 0; i < 160; i++) out[i] = 0;
            wr32(out, 0, fb64_width());
            wr32(out, 4, fb64_height());
            wr32(out, 8, fb64_width());
            wr32(out, 12, fb64_height());
            wr32(out, 24, fb64_bpp());
            // red, green, blue bitfields: 8 bits each at 16, 8, 0
            wr32(out, 32, 16);
            wr32(out, 36, 8);
            wr32(out, 44, 8);
            wr32(out, 48, 8);
            wr32(out, 56, 0);
            wr32(out, 60, 8);
            return 0;
        }

        for (usize i = 0; i < 80; i++) out[i] = 0;
        const c_char* id = c"novarisfb";
        for (usize i = 0; id[i] != 0; i++) out[i] = bitcast::<u8>(id[i]);
        wr64(out, 16, fb64_phys());
        wr32(out, 24, truncate::<u32>(fb64_bytes()));
        wr32(out, 28, 0);
        wr32(out, 36, 2);
        wr32(out, 48, fb64_pitch());
        return 0;
    }

    return neg(-25); // -ENOTTY
}

unsafe u64 sys_fstat(u64 a1, u64 a2) {
    u8* st = ptr_from_addr::<u8>(usize(a2));
    for (usize i = 0; i < 144; i++) st[i] = 0;

    if (fd_is_inet(a1)) {
        wr32(st, 24, 0o140777);
        wr64(st, 56, 4096);
        return 0;
    }
    if (a1 >= 3) {
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        c_int node = fdu(a1)->node;
        fill_ids(st, node);
        wr32(st, 24, ramfs64_is_dir(node) != 0 ? 0o040755 : 0o100644);
        wr64(st, 48, ramfs64_size(node));
        wr64(st, 56, 4096);
        return 0;
    }
    // The console: a character device.
    wr32(st, 24, 0o020620);
    wr64(st, 56, 1024);
    return 0;
}

static u64 random_seed = 0x2545F4914F6CDD1D;

unsafe u64 body_b(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_MPROTECT:
        if ((a1 & (PAGE64_SIZE - 1)) != 0) return neg(-22); // -EINVAL
        uspace64_protect(a1, a2, a3);
        return 0;

    case SYS64_PRCTL:
        return sys_prctl(a1, a2);

    case SYS64_ARCH_PRCTL:
        switch (a1) {
        case 0x1002: // ARCH_SET_FS
            write_msr(0xC0000100, a2);
            return 0;
        case 0x1001: // ARCH_SET_GS
            write_msr(0xC0000101, a2);
            return 0;
        case 0x1003, 0x1004: // ARCH_GET_FS, ARCH_GET_GS
            if (a2 == 0) return neg(-14);
            return 0;
        default:
            return neg(-22);
        }

    case SYS64_CLONE:
        return sys_clone(args, a1, a2, a3);

    case SYS64_FORK:
        return do_fork(args);

    case SYS64_EXECVE:
        return do_execve(ptr_from_addr::<const c_char>(usize(a1)), ptr_from_addr::<const u64>(usize(a2)),
                         ptr_from_addr::<const u64>(usize(a3)), args);

    case SYS64_WAIT4:
        return sys_wait4(args, a1, a2, a3);

    case SYS64_GETPID:
        return bitcast::<u64>(i64(proc64_current_pid()));

    case SYS64_GETPPID: {
        proc64_t* p = proc64_current();
        return p != null ? bitcast::<u64>(i64(p->parent)) : 0;
    }

    case SYS64_GETUID, SYS64_GETEUID, SYS64_GETGID, SYS64_GETEGID:
        return 0;

    case SYS64_GETTID:
        return bitcast::<u64>(i64(sched64_current())) +% 1;

    case SYS64_SET_TID_ADDRESS: {
        c_int t = sched64_current();
        if (t >= 0 && t < SCHED64_MAX_TASKS) clear_child_tid[usize(t)] = a1;
        return bitcast::<u64>(i64(t)) +% 1;
    }

    case SYS64_SET_ROBUST_LIST:
        return 0;

    case SYS64_IOCTL:
        return sys_ioctl(a1, a2, a3);

    case SYS64_FSTAT:
        return sys_fstat(a1, a2);

    case SYS64_GETRANDOM: {
        u8* buf = ptr_from_addr::<u8>(usize(a1));
        for (u64 i = 0; i < a2; i++) {
            random_seed ^= random_seed << 13;
            random_seed ^= random_seed >> 7;
            random_seed ^= random_seed << 17;
            buf[usize(i)] = truncate::<u8>(random_seed);
        }
        return a2;
    }

    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 4024-4275: dispatch_body, part C (futex, signals) ---

// signal64's structs pass straight through; opaque here (same ABI).
extern "C" {
    c_int signal64_sigaltstack(const c_void* ss, c_void* oss, u64 user_rsp);
    c_int signal64_sigaction(c_int sig, const c_void* act, c_void* old);
}

struct timespec64_t {
    u64 sec;
    u64 nsec;
}

constexpr u64 NS_PER_SEC = 1000000000;

unsafe u64 futex_wait(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, u32 bits, bool absolute) {
    registers64_t cur = uninit;
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;
    u32 expect = truncate::<u32>(a3);

    if (args->a4 != 0) futex_timed = futex_timed +% 1;
    if ((a2 & FUTEX_PRIVATE_FLAG) == 0) futex_shared = futex_shared +% 1;

    // A timed wait that is being restarted: woken, timed out, or still
    // waiting.
    if (wait_started() && wait_call[usize(wait_slot())] == nr) {
        if (volatile_load::<u32>(ptr_from_addr::<const u32>(usize(a1))) != expect) {
            wait_done();
            return 0;
        }
        if (wait_expired()) {
            wait_done();
            return neg(-110);
        }
        return wait_restart(args, nr, wait_deadline[usize(wait_slot())]);
    }

    if (volatile_load::<u32>(ptr_from_addr::<const u32>(usize(a1))) != expect) {
        ftrace_note(c_char(65), a1, expect, 0); // 'A'
        return neg(-11);
    }
    ftrace_note(c_char(87), a1, expect, args->a4 != 0 ? 1 : 0); // 'W'

    if (args->a4 != 0) {
        const timespec64_t* ts = ptr_from_addr::<const timespec64_t>(usize(args->a4));
        u64 want = 0;

        if (!user_range_ok(args->a4, u64(sizeof(timespec64_t)))) return neg(-14);
        if (absolute) {
            u64 ns_s = 0;
            u64 ns_n = 0;
            clock64_read((a2 & FUTEX_CLOCK_REALTIME) != 0 ? 0 : 1, &mut ns_s, &mut ns_n);
            u64 at = ts->sec *% NS_PER_SEC +% ts->nsec;
            u64 now = ns_s *% NS_PER_SEC +% ns_n;
            want = at > now ? (at - now) / (NS_PER_SEC / CLOCK64_HZ) : 0;
        } else {
            want = ts->sec *% CLOCK64_HZ +% ts->nsec / (NS_PER_SEC / CLOCK64_HZ);
        }

        futex_waits = futex_waits +% 1;
        if (signal_interrupts_wait()) return neg(-4);
        frame_from_args(args, 0, &mut cur);
        sched64_signal_restart(nr);
        u64 until = clock64_ticks() + (want != 0 ? want : 1);
        if (sched64_block_until_ex(&cur, a1, 0, neg(-110), until, bits, &mut next, &mut next_space,
                                   &mut next_fs) != 0) {
            vmspace64_switch(&next_space);
            write_msr(IA32_FS_BASE, next_fs);
            sched64_resume(&next);
        }
        return wait_restart(args, nr, clock64_ticks() + (want != 0 ? want : 1));
    }

    if (signal_interrupts_wait()) return neg(-4);

    futex_waits = futex_waits +% 1;
    frame_from_args(args, 0, &mut cur);
    sched64_signal_restart(nr);
    if (sched64_block_until_ex(&cur, a1, 0, 0, 0, bits, &mut next, &mut next_space, &mut next_fs) == 0)
        return neg(-35);

    vmspace64_switch(&next_space);
    write_msr(IA32_FS_BASE, next_fs);
    sched64_resume(&next);
}

unsafe u64 sys_futex(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    u64 op = (a2 & 0xFFFFFFFF) & ~(FUTEX_PRIVATE_FLAG | FUTEX_CLOCK_REALTIME);
    bool absolute = false;

    // The bitset forms: a wait whose timeout is absolute, and the mask
    // that decides which waiters a wake reaches.
    u32 bits = 0xFFFFFFFF;
    if (op == FUTEX_WAIT_BITSET || op == FUTEX_WAKE_BITSET) {
        bits = truncate::<u32>(args->a6);
        if (bits == 0) return neg(-22);
    }
    if (op == FUTEX_WAIT_BITSET) {
        op = FUTEX_WAIT;
        absolute = true;
    }
    if (op == FUTEX_WAKE_BITSET) op = FUTEX_WAKE;

    if (op == FUTEX_WAIT) return futex_wait(args, nr, a1, a2, a3, bits, absolute);

    if (op == FUTEX_WAKE) {
        c_int n = sched64_wake_futex(a1, c_int(bitcast::<i32>(truncate::<u32>(a3))), bits,
                                     (a2 & FUTEX_PRIVATE_FLAG) != 0 ? proc64_current_pid() : -1);
        futex_wakes = futex_wakes +% bitcast::<u64>(i64(n));
        ftrace_note(c_char(75), a1, user_range_ok(a1, 4) ? volatile_load::<u32>(ptr_from_addr::<const u32>(usize(a1))) : 0,
                    n); // 'K'
        return bitcast::<u64>(i64(n));
    }

    return neg(-38);
}

unsafe u64 body_c(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_FUTEX:
        return sys_futex(args, nr, a1, a2, a3);

    case SYS64_RT_SIGACTION:
        return bitcast::<u64>(i64(signal64_sigaction(c_int(truncate::<i32>(bitcast::<i64>(a1))),
                                                     ptr_from_addr::<const c_void>(usize(a2)),
                                                     ptr_from_addr::<c_void>(usize(a3)))));

    case SYS64_SIGALTSTACK:
        return bitcast::<u64>(i64(signal64_sigaltstack(ptr_from_addr::<const c_void>(usize(a1)),
                                                       ptr_from_addr::<c_void>(usize(a2)), saved_user_rsp)));

    case SYS64_RT_SIGRETURN: {
        registers64_t resumed = uninit;
        signal64_sigreturn(saved_user_rsp, &mut resumed);
        // What arrived while the handler ran, against the mask it restored.
        deliver_pending(&mut resumed);
        sched64_resume(&resumed);
    }

    case SYS64_RT_SIGPROCMASK: {
        u64 set = 0;
        u64 old = 0;

        if (a2 != 0 && !user_range_ok(a2, 8)) return neg(-14);
        if (a3 != 0 && !user_range_ok(a3, 8)) return neg(-14);
        if (a2 != 0) set = *ptr_from_addr::<const u64>(usize(a2));
        c_int rc = signal64_sigprocmask(c_int(truncate::<i32>(bitcast::<i64>(a1))), a2 != 0 ? &set : null,
                                        a3 != 0 ? &mut old : null, args->a4);
        if (rc != 0) return bitcast::<u64>(i64(rc));
        if (a3 != 0) *ptr_from_addr::<u64>(usize(a3)) = old;
        return 0;
    }

    case SYS64_RT_SIGPENDING:
        if (a2 != 8) return neg(-22);
        if (!user_range_ok(a1, 8)) return neg(-14);
        *ptr_from_addr::<u64>(usize(a1)) = signal64_sigpending();
        return 0;

    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 4276-4795: dispatch_body, part D (paths, sockets) ---

c_int as_int(u64 v) { return c_int(truncate::<i32>(bitcast::<i64>(v))); }
u64 from_int(c_int v) { return bitcast::<u64>(i64(v)); }
c_int flag(u64 v, u64 bit) { return c_int((v & bit) != 0); }

// A descriptor that is a socket of `kind` with no pipes yet.
unsafe void fd_set_socket(c_int fd, c_int kind, c_int sock, u64 flags) {
    proc64_fd_t* f = fdp(fd);
    f->kind = kind;
    f->node = -1;
    f->pos = 0;
    f->rx = -1;
    f->tx = -1;
    f->sock = sock;
    f->sigmask = 0;
    f->nonblock = flag(flags, O_NONBLOCK);
    f->cloexec = flag(flags, O_CLOEXEC);
    f->used = 1;
}

unsafe u64 sys_chdir(u64 a1) {
    c_char[usize(PROC64_PATH_MAX)] path = {};
    proc64_t* me = proc64_current();

    if (me == null) return neg(-2);
    i64 e = abs_path(ptr_from_addr::<const c_char>(usize(a1)), &mut path[0]);
    if (e != 0) return bitcast::<u64>(e);

    c_int node = ramfs64_lookup(&path[0]);
    if (node < 0) return neg(-2);
    if (ramfs64_is_dir(node) == 0) return neg(-20);
    // Stored canonical, symlinks resolved, as getcwd reports it.
    if (ramfs64_path(node, &mut me->cwd[0], u64(PROC64_PATH_MAX)) < 0) return neg(-36);
    return 0;
}

unsafe u64 sys_symlink(const c_char* target, const c_char* linkpath) {
    c_char[usize(PROC64_PATH_MAX)] path = {};
    i64 e = abs_path(linkpath, &mut path[0]);
    if (e != 0) return bitcast::<u64>(e);
    e = i64(ramfs64_symlink(&path[0], target));
    return e < 0 ? bitcast::<u64>(e) : 0;
}

unsafe u64 sys_pipe2(u64 a1, u64 a2) {
    c_int* out = ptr_from_addr::<c_int>(usize(a1));
    if (out == null) return neg(-14);

    c_int p = pipe64_create();
    if (p < 0) return neg(-23);

    c_int rd = fd_alloc(3);
    if (rd < 0) {
        pipe64_unref(p, 0, 0);
        return neg(-24);
    }
    fd_init_pipe(rd, p, -1, flag(a2, O_NONBLOCK), flag(a2, O_CLOEXEC));

    c_int wr = fd_alloc(3);
    if (wr < 0) {
        fd_release(rd);
        return neg(-24);
    }
    fd_init_pipe(wr, -1, p, flag(a2, O_NONBLOCK), flag(a2, O_CLOEXEC));

    out[0] = rd;
    out[1] = wr;
    pipes_made = pipes_made +% 1;
    return 0;
}

unsafe u64 sys_socket(u64 a1, u64 a2, u64 a3) {
    if (a1 == u64(AF_NETLINK_)) {
        // NETLINK_ROUTE over SOCK_RAW or SOCK_DGRAM.
        if ((a2 & 0xFF) != 3 && (a2 & 0xFF) != 2) return neg(-94);
        if (a3 != 0) return neg(-93);
        c_int fd = fd_alloc(3);
        if (fd < 0) return neg(-24);
        fd_set_socket(fd, FD64_NETLINK, -1, a2);
        return from_int(fd);
    }
    if (a1 == 2) { // AF_INET
        c_int type = c_int(a2 & 0xFF);
        if (type != 1 && type != 2) return neg(-94);
        if (a3 != 0 && !(type == 1 && a3 == 6) && !(type == 2 && a3 == 17)) return neg(-93);
        c_int s = inet64_socket(type == 1 ? INET64_STREAM : INET64_DGRAM);
        if (s < 0) return from_int(s);
        c_int fd = fd_alloc(3);
        if (fd < 0) {
            inet64_unref(s);
            return neg(-24);
        }
        fd_set_socket(fd, FD64_INET, s, a2);
        return from_int(fd);
    }
    if (a1 != AF_UNIX_) return neg(-97);
    if ((a2 & 0xFF) != SOCK_STREAM_) return neg(-94);

    c_int s = sock64_create();
    if (s < 0) return neg(-23);
    c_int fd = fd_alloc(3);
    if (fd < 0) {
        sock64_destroy(s);
        return neg(-24);
    }
    fd_adopt_pipe(fd, -1, -1, s, flag(a2, O_NONBLOCK), flag(a2, O_CLOEXEC));
    sockets_made = sockets_made +% 1;
    return from_int(fd);
}

unsafe u64 sys_bind(u64 a1, u64 a2, u64 a3) {
    const sockaddr_un64_t* sa = ptr_from_addr::<const sockaddr_un64_t>(usize(a2));
    c_char[usize(PROC64_PATH_MAX)] path = {};

    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET) {
        u32 ip = 0;
        u16 port = 0;
        i64 e2 = inet_addr_in(a2, a3, &mut ip, &mut port);
        if (e2 != 0) return bitcast::<u64>(e2);
        return from_int(inet64_bind(f->sock, ip, port));
    }
    if (f->kind == FD64_NETLINK) {
        // struct sockaddr_nl: the groups word is what is kept.
        if (sa == null || a3 < 12 || !user_range_ok(a2, 12)) return neg(-22);
        f->sigmask = u64(*ptr_from_addr::<const u32>(usize(a2 + 8)));
        return 0;
    }
    if (f->kind != FD64_SOCKET || f->sock < 0) return neg(-88);
    if (sa == null || u64(sa->sun_family) != AF_UNIX_) return neg(-22);

    i64 e = abs_path(&sa->sun_path[0], &mut path[0]);
    if (e != 0) return bitcast::<u64>(e);

    // A name already there - a file, or a socket nobody unlinked.
    if (ramfs64_lookup_nofollow(&path[0]) >= 0) return neg(-98);

    c_int node = ramfs64_create(&path[0], 0);
    if (node < 0) return neg(-28);
    ramfs64_set_device(node, RAMFS64_DEV_SOCK);
    ramfs64_set_mode(node, 0o755);

    return from_int(sock64_bind(f->sock, node));
}

unsafe void put_ip(u32 ip) {
    for (c_int b = 3; b >= 0; b--) {
        serial64_putdec(u64((ip >> u32(b * 8)) & 0xFF));
        if (b != 0) serial64_putc(DOT);
    }
}

unsafe u64 sys_connect(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    const sockaddr_un64_t* sa = ptr_from_addr::<const sockaddr_un64_t>(usize(a2));
    c_char[usize(PROC64_PATH_MAX)] path = {};
    c_int rx = -1;
    c_int tx = -1;

    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET) {
        u32 ip = 0;
        u16 port = 0;
        c_int was = inet64_connecting(f->sock);
        i64 e2 = inet_addr_in(a2, a3, &mut ip, &mut port);
        if (e2 != 0) return bitcast::<u64>(e2);
        c_int rc = inet64_connect(f->sock, ip, port);
        // Every connection a program opens to the outside, once.
        if (was == 0) {
            serial64_puts(c"NOVARIS64: [inet] pid ");
            serial64_putdec(from_int(proc64_current_pid()));
            serial64_puts(inet64_type(f->sock) == INET64_DGRAM ? c" udp connect " : c" tcp connect ");
            put_ip(ip);
            serial64_putc(c_char(58)); // ':'
            serial64_putdec(u64(port));
            serial64_puts(rc == 0 ? c" ok\n" : rc == -115 ? c" started\n" : c" failed\n");
        }
        // A nonblocking stream connect is reported in progress even when
        // loopback finished it at once, as Linux does.
        if (rc == 0 && was == 0 && f->nonblock != 0 && inet64_type(f->sock) == INET64_STREAM) {
            inet_fd_sync(as_int(a1));
            return neg(-115);
        }
        if (rc == -115) {
            if (f->nonblock != 0) return neg(was != 0 ? -114 : -115);
            return inet_block(args, nr);
        }
        if (rc == 0) inet_fd_sync(as_int(a1));
        return from_int(rc);
    }
    if (f->kind != FD64_SOCKET || f->sock < 0) return neg(-88);
    if (sa == null || u64(sa->sun_family) != AF_UNIX_) return neg(-22);

    i64 e = abs_path(&sa->sun_path[0], &mut path[0]);
    if (e != 0) return bitcast::<u64>(e);

    c_int node = ramfs64_lookup_nofollow(&path[0]);
    if (node < 0) return neg(-2);
    if (ramfs64_device(node) != RAMFS64_DEV_SOCK) return neg(-111);

    c_int listener = sock64_listener_for_node(node);
    if (listener < 0) return neg(-111);

    c_int rc = sock64_connect(f->sock, listener, &mut rx, &mut tx);
    if (rc != 0) return from_int(rc);

    f->rx = rx;
    f->tx = tx;
    // A server parked in accept on this listener.
    sched64_wake(sock64_wait_key(listener), SCHED64_MAX_TASKS);
    return 0;
}

unsafe u64 sys_accept(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    c_int rx = -1;
    c_int tx = -1;

    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    u64 flags = nr == SYS64_ACCEPT4 ? u64(bitcast::<u32>(truncate::<i32>(bitcast::<i64>(args->a4)))) : 0;
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET) {
        c_int ns = inet64_accept(f->sock);
        u32 ip = 0;
        u16 port = 0;
        if (ns == -11) {
            if (f->nonblock != 0) return neg(-11);
            return inet_block(args, nr);
        }
        if (ns < 0) return from_int(ns);
        c_int nfd = fd_alloc(3);
        if (nfd < 0) {
            inet64_unref(ns);
            return neg(-24);
        }
        fd_set_socket(nfd, FD64_INET, ns, flags);
        inet_fd_sync(nfd);
        inet64_peer(ns, &mut ip, &mut port);
        if (a2 != 0 && a3 != 0) {
            i64 e2 = inet_addr_out(a2, a3, ip, port);
            if (e2 != 0) return bitcast::<u64>(e2);
        }
        return from_int(nfd);
    }
    if (f->kind != FD64_SOCKET || f->sock < 0) return neg(-88);

    c_int rc = sock64_accept(f->sock, &mut rx, &mut tx);

    if (rc == -11) {
        if (f->nonblock != 0) return neg(-11);
        if (signal_interrupts_wait()) return neg(-4);
        registers64_t cur = uninit;
        registers64_t next = uninit;
        vmspace64_t next_space = uninit;
        u64 next_fs = 0;
        frame_from_args(args, nr, &mut cur);
        cur.rip = args->ret_rip - 2;
        if (sched64_block_current(&cur, sock64_wait_key(f->sock), nr, &mut next, &mut next_space, &mut next_fs) == 0)
            return neg(-11);
        vmspace64_switch(&next_space);
        write_msr(IA32_FS_BASE, next_fs);
        sched64_resume(&next);
    }
    if (rc != 0) return from_int(rc);

    c_int nfd = fd_alloc(3);
    if (nfd < 0) {
        // Out of descriptors: the connection is dropped, both ends.
        pipe64_unref(rx, 1, 0);
        pipe64_unref(tx, 0, 1);
        return neg(-24);
    }
    fd_adopt_pipe(nfd, rx, tx, -1, flag(flags, O_NONBLOCK), flag(flags, O_CLOEXEC));
    fdp(nfd)->kind = FD64_SOCKET;
    // The peer address of a unix socket is unnamed: only the family.
    if (a3 != 0) *ptr_from_addr::<u32>(usize(a3)) = 2;
    return from_int(nfd);
}

unsafe u64 sys_sendto(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET && inet64_type(f->sock) == INET64_DGRAM) {
        u32 ip = 0;
        u16 port = 0;
        if (args->a5 != 0) {
            i64 e2 = inet_addr_in(args->a5, args->a6, &mut ip, &mut port);
            if (e2 != 0) return bitcast::<u64>(e2);
        }
        if (a3 != 0 && !user_range_ok(a2, a3)) return neg(-14);
        return bitcast::<u64>(inet64_sendto(f->sock, ptr_from_addr::<const c_void>(usize(a2)), a3, ip, port));
    }
    if (f->kind == FD64_INET && !fd_is_stream(as_int(a1))) return neg(-107);
    if (f->kind == FD64_NETLINK) return bitcast::<u64>(nl_send(as_int(a1), ptr_from_addr::<const c_void>(usize(a2)), a3));
    if (fd_is_stream(as_int(a1))) {
        iovec64_t one = { ptr_from_addr::<c_void>(usize(a2)), a3 };
        if ((args->a4 & 0x40) != 0) // MSG_DONTWAIT
            return bitcast::<u64>(do_pipe_write(as_int(a1), ptr_from_addr::<const c_void>(usize(a2)), a3));
        return bitcast::<u64>(stream_write(args, nr, as_int(a1), &one, 1));
    }
    return neg(-88);
}

unsafe u64 sys_recvfrom(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    u32 nlen = 0;
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET && inet64_type(f->sock) == INET64_DGRAM) {
        u32 ip = 0;
        u16 port = 0;
        if (a3 != 0 && !user_range_ok(a2, a3)) return neg(-14);
        i64 rr = inet_dgram_read(args, nr, as_int(a1), ptr_from_addr::<c_void>(usize(a2)), a3, (args->a4 & 0x40) != 0,
                                 &mut ip, &mut port);
        if (rr >= 0 && args->a5 != 0) {
            i64 e2 = inet_addr_out(args->a5, args->a6, ip, port);
            if (e2 != 0) return bitcast::<u64>(e2);
        }
        return bitcast::<u64>(rr);
    }
    if (f->kind == FD64_INET && !fd_is_stream(as_int(a1))) return neg(-107);
    if (f->kind != FD64_NETLINK) {
        if (!fd_is_stream(as_int(a1))) return neg(-88);
        if (args->a6 != 0 && user_range_ok(args->a6, 4)) *ptr_from_addr::<u32>(usize(args->a6)) = 0;
        // MSG_DONTWAIT for this call only; MSG_PEEK leaves the bytes.
        c_int saved = f->nonblock;
        if ((args->a4 & 0x40) != 0) f->nonblock = 1;
        i64 rr = do_pipe_read_ex(args, nr, as_int(a1), ptr_from_addr::<c_void>(usize(a2)), a3, (args->a4 & 0x2) != 0);
        f->nonblock = saved;
        return bitcast::<u64>(rr);
    }
    if (args->a6 != 0) {
        if (!user_range_ok(args->a6, 4)) return neg(-14);
        nlen = *ptr_from_addr::<const u32>(usize(args->a6));
    }
    i64 r = nl_recv(args, nr, as_int(a1), ptr_from_addr::<c_void>(usize(a2)), a3, args->a4,
                    ptr_from_addr::<c_void>(usize(args->a5)), args->a6 != 0 ? &mut nlen : null, null);
    if (r >= 0 && args->a6 != 0) *ptr_from_addr::<u32>(usize(args->a6)) = nlen;
    return bitcast::<u64>(r);
}

unsafe u64 body_d(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_OPEN: {
        c_char[usize(PROC64_PATH_MAX)] path = {};
        i64 e = abs_path(ptr_from_addr::<const c_char>(usize(a1)), &mut path[0]);
        if (e != 0) return bitcast::<u64>(e);
        return do_open(&path[0], a2, truncate::<u32>(a3));
    }

    case SYS64_OPENAT: {
        // Only AT_FDCWD, or an absolute path, which ignores the fd.
        c_char[usize(PROC64_PATH_MAX)] path = {};
        const c_char* given = ptr_from_addr::<const c_char>(usize(a2));
        if (i64(as_int(a1)) != AT_FDCWD_ && given != null && given[0] != SLASH) return neg(-9);
        i64 e = abs_path(given, &mut path[0]);
        if (e != 0) return bitcast::<u64>(e);
        return do_open(&path[0], a3, truncate::<u32>(args->a4));
    }

    case SYS64_CHDIR:
        return sys_chdir(a1);

    case SYS64_FCHDIR: {
        proc64_t* me = proc64_current();
        if (me == null) return neg(-2);
        if (a1 < 3 || a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        if (ramfs64_is_dir(fdu(a1)->node) == 0) return neg(-20);
        if (ramfs64_path(fdu(a1)->node, &mut me->cwd[0], u64(PROC64_PATH_MAX)) < 0) return neg(-36);
        return 0;
    }

    case SYS64_GETCWD: {
        proc64_t* me = proc64_current();
        c_char* buf = ptr_from_addr::<c_char>(usize(a1));
        if (me == null || buf == null) return neg(-14);
        usize n = kstrlen(&me->cwd[0]) + 1;
        if (a2 < u64(n)) return neg(-34);
        kmemcpy(ptr_cast::<c_void*>(buf), ptr_cast::<const c_void*>(&me->cwd[0]), n);
        return u64(n);
    }

    case SYS64_SYMLINK:
        return sys_symlink(ptr_from_addr::<const c_char>(usize(a1)), ptr_from_addr::<const c_char>(usize(a2)));

    case SYS64_SYMLINKAT: {
        const c_char* lp = ptr_from_addr::<const c_char>(usize(a3));
        if (i64(as_int(a2)) != AT_FDCWD_ && lp[0] != SLASH) return neg(-9);
        return sys_symlink(ptr_from_addr::<const c_char>(usize(a1)), lp);
    }

    case SYS64_CLOSE:
        if (a1 < 3 || a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        fd_release(as_int(a1));
        return 0;

    case SYS64_PIPE2:
        return sys_pipe2(a1, a2);

    case SYS64_SOCKET:
        return sys_socket(a1, a2, a3);

    case SYS64_BIND:
        return sys_bind(a1, a2, a3);

    case SYS64_LISTEN:
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        if (fdu(a1)->kind == FD64_INET) return from_int(inet64_listen(fdu(a1)->sock));
        if (fdu(a1)->kind != FD64_SOCKET || fdu(a1)->sock < 0) return neg(-88);
        return from_int(sock64_listen(fdu(a1)->sock, as_int(a2)));

    case SYS64_CONNECT:
        return sys_connect(args, nr, a1, a2, a3);

    case SYS64_ACCEPT, SYS64_ACCEPT4:
        return sys_accept(args, nr, a1, a2, a3);

    case SYS64_SENDTO:
        return sys_sendto(args, nr, a1, a2, a3);

    case SYS64_RECVFROM:
        return sys_recvfrom(args, nr, a1, a2, a3);

    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 4797-5242: dispatch_body, part E (messages) ---

// include/pipe64.h: a descriptor in flight over SCM_RIGHTS.
struct fdpass64_t {
    c_int kind;
    c_int node;
    u64 pos;
    c_int rx;
    c_int tx;
    c_int sock;
    c_int nonblock;
}

extern "C" {
    c_int pipe64_send_fds(c_int p, const fdpass64_t* fdin, c_int n);
    c_int pipe64_recv_fds(c_int p, fdpass64_t* out, c_int max);
}

u64 cmsg64_align(u64 n) { return (n + 7) & ~u64(7); }
constexpr u64 CMSG_HDR = (u64(sizeof(cmsghdr64_t)) + 7) & ~u64(7);

unsafe void sendmsg_why(u64 a1, const c_char* why) {
    if (trace == 0) return;
    serial64_puts(c"\nNOVARIS64: [sendmsg] fd ");
    serial64_putdec(a1);
    serial64_puts(why);
}

// Drops the references a batch of carried descriptors holds.
unsafe void fdpass_drop(const fdpass64_t* d, bool file_aware) {
    if (file_aware && d->kind == FD64_FILE) {
        ramfs64_unref_node(d->node);
    } else {
        pipe64_unref(d->rx, 1, 0);
        pipe64_unref(d->tx, 0, 1);
    }
    if (d->kind == FD64_INET) inet64_unref(d->sock);
}

unsafe u64 sys_sendmsg(u64 a1, u64 a2) {
    const msghdr64_t* msg = ptr_from_addr::<const msghdr64_t>(usize(a2));
    fdpass64_t[8] carried = uninit;
    c_int ncarried = 0;
    i64 total = 0;

    if (a1 < u64(FD_MAX) && fdu(a1)->used != 0 && fdu(a1)->kind == FD64_NETLINK) {
        if (msg == null || !user_range_ok(a2, u64(sizeof(msghdr64_t))) || msg->msg_iovlen == 0) return neg(-22);
        return bitcast::<u64>(nl_send(as_int(a1), msg->msg_iov[0].iov_base, msg->msg_iov[0].iov_len));
    }
    if (fd_is_inet(a1) && inet64_type(fdu(a1)->sock) == INET64_DGRAM) {
        if (msg == null || !user_range_ok(a2, u64(sizeof(msghdr64_t)))) return neg(-14);
        return bitcast::<u64>(inet_sendmsg_dgram(as_int(a1), msg));
    }

    // Each refusal says why when tracing: the wineserver treats a failed
    // sendmsg as a dead client.
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) {
        sendmsg_why(a1, c" is not open\n");
        return neg(-9);
    }
    proc64_fd_t* f = fdu(a1);
    if (!fd_is_stream(as_int(a1))) {
        if (trace != 0) {
            serial64_puts(c"\nNOVARIS64: [sendmsg] fd ");
            serial64_putdec(a1);
            serial64_puts(c" kind ");
            serial64_putdec(from_int(f->kind));
            serial64_puts(c" is not a stream\n");
        }
        return neg(-88);
    }
    if (msg == null) return neg(-14);
    if (f->tx < 0) {
        if (trace != 0) {
            serial64_puts(c"\nNOVARIS64: [sendmsg] fd ");
            serial64_putdec(a1);
            serial64_puts(c" has no write end (rx ");
            serial64_putdec(from_int(f->rx));
            serial64_puts(c")\n");
        }
        return neg(-9);
    }

    // SCM_RIGHTS: each descriptor named is captured and referenced here,
    // so it outlives the sender closing it.
    if (msg->msg_control != null && msg->msg_controllen >= u64(sizeof(cmsghdr64_t))) {
        const u8* base = ptr_cast::<const u8*>(msg->msg_control);
        u64 off = 0;

        while (off + u64(sizeof(cmsghdr64_t)) <= msg->msg_controllen) {
            const cmsghdr64_t* c = ptr_cast::<const cmsghdr64_t*>(&base[usize(off)]);
            if (c->cmsg_len < u64(sizeof(cmsghdr64_t))) break;
            if (u64(bitcast::<u32>(c->cmsg_level)) == SOL_SOCKET_ && u64(bitcast::<u32>(c->cmsg_type)) == SCM_RIGHTS_) {
                const c_int* sent = ptr_cast::<const c_int*>(&base[usize(off + CMSG_HDR)]);
                u64 bytes = c->cmsg_len - CMSG_HDR;
                c_int n = c_int(bytes / 4);

                if (n > 8) return neg(-22);
                for (c_int k = 0; k < n; k++) {
                    c_int sfd = sent[usize(k)];
                    if (sfd < 0 || sfd >= FD_MAX || fdp(sfd)->used == 0) {
                        if (trace != 0) {
                            serial64_puts(c"\nNOVARIS64: [sendmsg] fd ");
                            serial64_putdec(a1);
                            serial64_puts(c" cannot carry fd ");
                            serial64_putdec(from_int(sfd));
                            serial64_puts(c": not open\n");
                        }
                        return neg(-9);
                    }
                    proc64_fd_t* sf = fdp(sfd);
                    // A listening unix socket cannot travel.
                    if (sf->kind == FD64_SOCKET && sf->sock >= 0) return neg(-22);
                    fdpass64_t* d = &mut carried[usize(ncarried)];
                    d->kind = sf->kind;
                    d->node = sf->node;
                    d->pos = sf->pos;
                    d->rx = sf->rx;
                    d->tx = sf->tx;
                    d->sock = sf->kind == FD64_INET ? sf->sock : -1;
                    d->nonblock = sf->nonblock;
                    if (sf->kind == FD64_INET) inet64_ref(sf->sock);
                    if (sf->kind == FD64_FILE) {
                        ramfs64_ref_node(sf->node);
                        if (sf->node >= 0 && ramfs64_device(sf->node) == RAMFS64_DEV_WM && sf->pos != 0)
                            wmdev64_ref(c_int(truncate::<i32>(bitcast::<i64>(sf->pos))) - 1);
                    } else {
                        pipe64_ref(sf->rx, 1, 0);
                        pipe64_ref(sf->tx, 0, 1);
                    }
                    ncarried++;
                }
            }
            if (c->cmsg_len == 0) break;
            off += cmsg64_align(c->cmsg_len);
        }
    }

    if (ncarried != 0 && pipe64_send_fds(f->tx, &carried[0], ncarried) == 0) {
        // The pipe's in-flight queue is full: the references taken above
        // go back, and the sender hears -EAGAIN rather than losing them.
        for (c_int k = 0; k < ncarried; k++) fdpass_drop(&carried[usize(k)], true);
        serial64_puts(c"NOVARIS64: [fdpass] queue full on fd ");
        serial64_putdec(a1);
        serial64_puts(c", ");
        serial64_putdec(from_int(ncarried));
        serial64_puts(c" descriptors refused\n");
        return neg(-11);
    }

    for (u64 i = 0; i < msg->msg_iovlen; i++) {
        const iovec64_t* v = &msg->msg_iov[usize(i)];
        if (v->iov_len == 0) continue;
        i64 w = do_pipe_write(as_int(a1), v->iov_base, v->iov_len);
        if (w < 0) return bitcast::<u64>(w);
        total += w;
        if (bitcast::<u64>(w) < v->iov_len) break;
    }
    sendmsgs = sendmsgs +% 1;
    return bitcast::<u64>(total);
}

struct mmsg64_t {
    msghdr64_t hdr;
    u32 len;
    u32 pad;
}

unsafe u64 sys_sendmmsg(u64 a1, u64 a2, u64 a3_in) {
    mmsg64_t* v = ptr_from_addr::<mmsg64_t>(usize(a2));
    u64 a3 = a3_in;
    u64 sent = 0;
    if (!fd_is_inet(a1) || inet64_type(fdu(a1)->sock) != INET64_DGRAM) return neg(-38);
    if (a3 > 1024) a3 = 1024;
    if (a3 != 0 && !user_range_ok(a2, a3 * u64(sizeof(mmsg64_t)))) return neg(-14);
    for (u64 i = 0; i < a3; i++) {
        i64 w = inet_sendmsg_dgram(as_int(a1), &v[usize(i)].hdr);
        if (w < 0) return sent != 0 ? sent : bitcast::<u64>(w);
        v[usize(i)].len = truncate::<u32>(bitcast::<u64>(w));
        sent++;
    }
    return sent;
}

static u8[1472] recvmsg_dg = {};

unsafe u64 recvmsg_dgram(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    msghdr64_t* msg = ptr_from_addr::<msghdr64_t>(usize(a2));
    u32 ip = 0;
    u16 port = 0;
    if (msg == null || !user_range_ok(a2, u64(sizeof(msghdr64_t)))) return neg(-14);
    i64 rr = inet_dgram_read(args, nr, as_int(a1), ptr_cast::<c_void*>(&mut recvmsg_dg[0]), 1472, (a3 & 0x40) != 0,
                             &mut ip, &mut port);
    if (rr < 0) return bitcast::<u64>(rr);
    i64 left = rr;
    for (u64 i = 0; i < msg->msg_iovlen && left > 0; i++) {
        iovec64_t* v = &mut msg->msg_iov[usize(i)];
        u64 take = v->iov_len;
        if (take > bitcast::<u64>(left)) take = bitcast::<u64>(left);
        if (take != 0 && !user_range_ok(u64(addr(v->iov_base)), take)) return neg(-14);
        kmemcpy(v->iov_base, ptr_cast::<const c_void*>(&recvmsg_dg[usize(rr - left)]), usize(take));
        left -= bitcast::<i64>(take);
    }
    if (msg->msg_name != null) {
        u32 nl = msg->msg_namelen;
        inet_addr_out(u64(addr(msg->msg_name)), u64(addr(&nl)), ip, port);
        msg->msg_namelen = nl;
    }
    msg->msg_controllen = 0;
    msg->msg_flags = left > 0 ? 0x20 : 0; // MSG_TRUNC
    return bitcast::<u64>(rr - left);
}

unsafe u64 sys_recvmsg(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    msghdr64_t* msg = ptr_from_addr::<msghdr64_t>(usize(a2));
    fdpass64_t[8] got = uninit;
    c_int installed = 0;
    i64 total = 0;

    if (fd_is_inet(a1) && inet64_type(fdu(a1)->sock) == INET64_DGRAM) return recvmsg_dgram(args, nr, a1, a2, a3);
    if (fd_is_inet(a1) && !fd_is_stream(as_int(a1))) return neg(-107);

    if (a1 < u64(FD_MAX) && fdu(a1)->used != 0 && fdu(a1)->kind == FD64_NETLINK) {
        u32 mflags = 0;
        if (msg == null || !user_range_ok(a2, u64(sizeof(msghdr64_t))) || msg->msg_iovlen == 0) return neg(-22);
        u32 nlen = msg->msg_name != null ? msg->msg_namelen : 0;
        i64 r = nl_recv(args, nr, as_int(a1), msg->msg_iov[0].iov_base, msg->msg_iov[0].iov_len, a3, msg->msg_name,
                        &mut nlen, &mut mflags);
        if (r < 0) return bitcast::<u64>(r);
        msg->msg_namelen = nlen;
        msg->msg_flags = bitcast::<i32>(mflags);
        msg->msg_controllen = 0;
        return bitcast::<u64>(r);
    }

    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    if (!fd_is_stream(as_int(a1))) return neg(-88);
    if (msg == null) return neg(-14);
    proc64_fd_t* f = fdu(a1);
    if (f->rx < 0) return neg(-9);

    // MSG_DONTWAIT for this call only; MSG_PEEK reads one buffer's worth.
    {
        c_int saved = f->nonblock;
        bool peek = (a3 & 0x2) != 0;
        if ((a3 & 0x40) != 0) f->nonblock = 1;
        for (u64 i = 0; i < msg->msg_iovlen; i++) {
            const iovec64_t* v = &msg->msg_iov[usize(i)];
            if (v->iov_len == 0) continue;
            i64 r = do_pipe_read_ex(args, nr, as_int(a1), v->iov_base, v->iov_len, peek);
            if (r < 0) {
                f->nonblock = saved;
                return bitcast::<u64>(r);
            }
            total += r;
            if (r == 0 || peek) break;
            if (bitcast::<u64>(r) < v->iov_len) break;
        }
        f->nonblock = saved;
    }

    msg->msg_flags = 0;
    msg->msg_namelen = 0;

    c_int ngot = pipe64_recv_fds(f->rx, &mut got[0], 8);

    // Two mismatches worth saying out loud: bytes that came with room for
    // a descriptor and none, and descriptors nobody asked for.
    if (ngot == 0 && total > 0 && msg->msg_control != null && msg->msg_controllen >= u64(sizeof(cmsghdr64_t))) {
        serial64_puts(c"NOVARIS64: [fdrecv] pid ");
        serial64_putdec(from_int(proc64_current_pid()));
        serial64_puts(c" fd ");
        serial64_putdec(a1);
        serial64_puts(c": ");
        serial64_putdec(bitcast::<u64>(total));
        serial64_puts(c" bytes, no descriptor\n");
    }
    if (ngot > 0 && msg->msg_control == null) {
        serial64_puts(c"NOVARIS64: [fdrecv] pid ");
        serial64_putdec(from_int(proc64_current_pid()));
        serial64_puts(c" fd ");
        serial64_putdec(a1);
        serial64_puts(c": ");
        serial64_putdec(from_int(ngot));
        serial64_puts(c" descriptors dropped, receiver asked for none\n");
    }
    if (ngot > 0 && msg->msg_control != null) {
        u8* base = ptr_cast::<u8*>(msg->msg_control);
        cmsghdr64_t* c = ptr_cast::<cmsghdr64_t*>(base);
        c_int* out = ptr_cast::<c_int*>(&mut base[usize(CMSG_HDR)]);
        u64 need = CMSG_HDR + from_int(ngot) * 4;

        if (msg->msg_controllen < need) {
            // No room: the descriptors are closed, and MSG_CTRUNC says so.
            for (c_int k = 0; k < ngot; k++) fdpass_drop(&got[usize(k)], false);
            msg->msg_flags = i32(MSG_CTRUNC_);
            msg->msg_controllen = 0;
        } else {
            for (c_int k = 0; k < ngot; k++) {
                fdpass64_t* g = &mut got[usize(k)];
                c_int nfd = fd_alloc(3);
                if (nfd < 0) {
                    fdpass_drop(g, false);
                    msg->msg_flags = i32(MSG_CTRUNC_);
                    continue;
                }
                proc64_fd_t* nf = fdp(nfd);
                nf->kind = g->kind;
                nf->node = g->node;
                nf->pos = g->pos;
                nf->rx = g->rx;
                nf->tx = g->tx;
                nf->sock = g->kind == FD64_INET ? g->sock : -1;
                if (CHROME64_STALL_SECS != 0 && g->kind == FD64_INET && inet64_watched(g->sock) != 0) {
                    serial64_puts(c"NOVARIS64: [inet-pass] pid ");
                    serial64_putdec(from_int(proc64_current_pid()));
                    serial64_puts(c" received sock ");
                    serial64_putdec(from_int(g->sock));
                    serial64_puts(c" as fd ");
                    serial64_putdec(from_int(nfd));
                    serial64_puts(g->rx >= 0 ? c" with its pipes\n" : c" without pipes\n");
                }
                nf->nonblock = g->nonblock;
                nf->cloexec = flag(a3, MSG_CMSG_CLOEXEC_);
                nf->used = 1;
                out[usize(installed)] = nfd;
                installed++;
            }
            c->cmsg_len = CMSG_HDR + from_int(installed) * 4;
            c->cmsg_level = i32(SOL_SOCKET_);
            c->cmsg_type = i32(SCM_RIGHTS_);
            msg->msg_controllen = installed != 0 ? c->cmsg_len : 0;
        }
    } else {
        msg->msg_controllen = 0;
    }

    recvmsgs = recvmsgs +% 1;
    fds_passed = fds_passed +% from_int(installed);
    return bitcast::<u64>(total);
}

unsafe u64 sys_shutdown(u64 a1, u64 a2) {
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET) return from_int(inet64_shutdown(f->sock, as_int(a2)));
    if (!fd_is_stream(as_int(a1))) return neg(-88);

    c_int rx = f->rx;
    c_int tx = f->tx;
    if (a2 == 0 || a2 == 2) {
        if (rx >= 0) {
            pipe64_unref(rx, 1, 0);
            f->rx = -1;
            sched64_wake(pipe_wait_key(rx), SCHED64_MAX_TASKS);
        }
    }
    if (a2 == 1 || a2 == 2) {
        if (tx >= 0) {
            pipe64_unref(tx, 0, 1);
            f->tx = -1;
            sched64_wake(pipe_wait_key(tx), SCHED64_MAX_TASKS);
        }
    }
    return 0;
}

unsafe u64 sys_getsockopt(syscall64_args_t* args, u64 a1, u64 a2, u64 a3) {
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    if (fdu(a1)->kind == FD64_INET && args->a4 != 0 && args->a5 != 0) {
        c_int v = 0;
        c_int s2 = fdu(a1)->sock;
        if (!user_range_ok(args->a4, 4) || !user_range_ok(args->a5, 4)) return neg(-14);
        if (a2 == 1) { // SOL_SOCKET
            if (a3 == 4) v = inet64_take_error(s2);    // SO_ERROR
            if (a3 == 3) v = inet64_type(s2);          // SO_TYPE
            if (a3 == 39) v = 2;                       // SO_DOMAIN
            if (a3 == 30) v = inet64_is_listening(s2); // SO_ACCEPTCONN
            if (a3 == 7 || a3 == 8) v = 65536;         // SO_SNDBUF, SO_RCVBUF
        }
        *ptr_from_addr::<c_int>(usize(args->a4)) = v;
        *ptr_from_addr::<u32>(usize(args->a5)) = 4;
        return 0;
    }
    if (args->a4 != 0 && args->a5 != 0) {
        *ptr_from_addr::<c_int>(usize(args->a4)) = 0;
        *ptr_from_addr::<u32>(usize(args->a5)) = 4;
    }
    return 0;
}

unsafe u64 sys_getpeername(u64 a1, u64 a2, u64 a3) {
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    if (fdu(a1)->kind == FD64_INET) {
        u32 ip = 0;
        u16 port = 0;
        c_int e2 = inet64_peer(fdu(a1)->sock, &mut ip, &mut port);
        if (e2 != 0) return from_int(e2);
        return bitcast::<u64>(inet_addr_out(a2, a3, ip, port));
    }
    if (fdu(a1)->kind != FD64_SOCKET) return neg(-88);
    if (!fd_is_stream(as_int(a1))) return neg(-107);
    if (a2 != 0 && a3 != 0 && user_range_ok(a2, 2) && user_range_ok(a3, 4)) {
        *ptr_from_addr::<u16>(usize(a2)) = truncate::<u16>(AF_UNIX_);
        *ptr_from_addr::<u32>(usize(a3)) = 2;
    }
    return 0;
}

unsafe u64 body_e(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_SENDMSG:
        return sys_sendmsg(a1, a2);
    case SYS64_SENDMMSG:
        return sys_sendmmsg(a1, a2, a3);
    case SYS64_RECVMSG:
        return sys_recvmsg(args, nr, a1, a2, a3);
    case SYS64_SHUTDOWN:
        return sys_shutdown(a1, a2);
    case SYS64_SETSOCKOPT:
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        return 0;
    case SYS64_GETSOCKOPT:
        return sys_getsockopt(args, a1, a2, a3);
    case SYS64_GETPEERNAME:
        return sys_getpeername(a1, a2, a3);
    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 5244-5803: dispatch_body, part F ---

constexpr c_int SIG64_STOP = 19;

unsafe u64 sys_getsockname(u64 a1, u64 a2, u64 a3) {
    sockaddr_un64_t* sa = ptr_from_addr::<sockaddr_un64_t>(usize(a2));
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    proc64_fd_t* f = fdu(a1);
    if (f->kind == FD64_INET) {
        u32 ip = 0;
        u16 port = 0;
        c_int e2 = inet64_local(f->sock, &mut ip, &mut port);
        if (e2 != 0) return from_int(e2);
        return bitcast::<u64>(inet_addr_out(a2, a3, ip, port));
    }
    if (f->kind == FD64_NETLINK) {
        u8* nl = ptr_from_addr::<u8>(usize(a2));
        if (a2 == 0 || a3 == 0 || !user_range_ok(a2, 12) || !user_range_ok(a3, 4)) return neg(-14);
        for (usize i = 0; i < 12; i++) nl[i] = 0;
        wr16(nl, 0, AF_NETLINK_);
        wr32(nl, 4, bitcast::<u32>(i32(proc64_current_pid())));
        wr32(nl, 8, truncate::<u32>(f->sigmask));
        *ptr_from_addr::<u32>(usize(a3)) = 12;
        return 0;
    }
    if (f->kind != FD64_SOCKET) return neg(-88);
    if (sa == null) return neg(-14);
    sa->sun_family = truncate::<u16>(AF_UNIX_);
    sa->sun_path[0] = 0;
    if (a3 != 0) *ptr_from_addr::<u32>(usize(a3)) = 2;
    return 0;
}

unsafe u64 sys_rename(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    c_char[usize(PROC64_PATH_MAX)] oldp = {};
    c_char[usize(PROC64_PATH_MAX)] newp = {};
    const c_char* o = ptr_from_addr::<const c_char>(usize(nr == SYS64_RENAME ? a1 : a2));
    const c_char* n = ptr_from_addr::<const c_char>(usize(nr == SYS64_RENAME ? a2 : args->a4));

    if (nr == SYS64_RENAMEAT) {
        // Only AT_FDCWD, or absolute paths, which ignore the fds.
        if (i64(as_int(a1)) != AT_FDCWD_ && o != null && o[0] != SLASH) return neg(-9);
        if (i64(as_int(a3)) != AT_FDCWD_ && n != null && n[0] != SLASH) return neg(-9);
    }
    i64 e = abs_path(o, &mut oldp[0]);
    if (e != 0) return bitcast::<u64>(e);
    e = abs_path(n, &mut newp[0]);
    if (e != 0) return bitcast::<u64>(e);
    renames = renames +% 1;
    return from_int(ramfs64_rename(&oldp[0], &newp[0]));
}

unsafe u64 path_node(u64 a1, c_int* node) {
    c_char[usize(PROC64_PATH_MAX)] path = {};
    i64 e = abs_path(ptr_from_addr::<const c_char>(usize(a1)), &mut path[0]);
    if (e != 0) return bitcast::<u64>(e);
    *node = ramfs64_lookup(&path[0]);
    if (*node < 0) return neg(-2);
    return 0;
}

unsafe u64 sys_nanosleep(syscall64_args_t* args, u64 nr, u64 a1, u64 a2) {
    bool abstime = false;
    u64 reqp = nr == SYS64_NANOSLEEP ? a1 : args->a3;
    const timespec64_t* req = ptr_from_addr::<const timespec64_t>(usize(reqp));
    u64 want = 0;

    if (nr == SYS64_CLOCK_NANOSLEEP) {
        if (clock64_kind(a1) == CLOCK64_KIND_NONE) return neg(-22);
        // The CPU-time clocks cannot be slept on: -EOPNOTSUPP, as Linux.
        if (a1 == 2 || a1 == 3) return neg(-95);
        abstime = (a2 & 1) != 0; // TIMER_ABSTIME
    }

    if (!user_range_ok(reqp, u64(sizeof(timespec64_t)))) return neg(-14);

    // Re-issued on wake: either the time has come or it has not.
    if (wait_started()) {
        if (!wait_expired()) return wait_restart(args, nr, wait_deadline[usize(wait_slot())]);
        wait_done();
        return 0;
    }

    if (req == null) return neg(-14);
    if (abstime) {
        u64 ns = 0;
        u64 ss = 0;
        clock64_read(a1, &mut ss, &mut ns);
        if (req->sec < ss || (req->sec == ss && req->nsec <= ns)) return 0;

        u64 dsec = req->sec - ss;
        i64 dns = bitcast::<i64>(req->nsec) - bitcast::<i64>(ns);
        if (dns < 0) {
            dns += 1000000000;
            dsec--;
        }
        want = dsec *% CLOCK64_HZ +% bitcast::<u64>(dns) / (NS_PER_SEC / CLOCK64_HZ);
    } else {
        want = req->sec *% CLOCK64_HZ +% req->nsec / (NS_PER_SEC / CLOCK64_HZ);
    }
    if (want == 0) return 0;
    return wait_restart(args, nr, clock64_ticks() + want);
}

struct stimespec64_t {
    i64 sec;
    i64 nsec;
}

unsafe u64 sys_ppoll(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    i64 timeout = -1;
    bool waited = wait_started();
    u64 deadline = waited ? wait_deadline[usize(wait_slot())] : 0;
    i64 hz = i64(CLOCK64_HZ);
    i64 ns_tick = 1000000000 / hz;

    if (a3 != 0) {
        const stimespec64_t* ts = ptr_from_addr::<const stimespec64_t>(usize(a3));
        if (!user_range_ok(a3, u64(sizeof(stimespec64_t)))) return neg(-14);
        if (ts->sec < 0 || ts->nsec < 0 || ts->nsec >= 1000000000) return neg(-22);
        // Rounded up to whole ticks: a timeout never ends early.
        timeout = ts->sec *% hz +% (ts->nsec + ns_tick - 1) / ns_tick;
    }
    if (args->a4 != 0) {
        if (args->a5 != 8) return neg(-22);
        if (!user_range_ok(args->a4, 8)) return neg(-14);
        signal64_push_mask(*ptr_from_addr::<const u64>(usize(args->a4)));
    }

    u64 r = do_poll(args, nr, ptr_from_addr::<pollfd64>(usize(a1)), a2, timeout);
    // -EINTR keeps the temporary mask for the handler's frame.
    if (r != neg(-4)) signal64_pop_mask();

    if (a3 != 0 && waited && deadline != 0) {
        stimespec64_t* ts = ptr_from_addr::<stimespec64_t>(usize(a3));
        u64 now = clock64_ticks();
        u64 left = deadline > now ? deadline - now : 0;
        ts->sec = bitcast::<i64>(left / CLOCK64_HZ);
        ts->nsec = bitcast::<i64>(left % CLOCK64_HZ) * ns_tick;
    }
    return r;
}

struct iov64_t {
    u64 base;
    u64 len;
}

unsafe u64 sys_process_vm(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    const iov64_t* liov = ptr_from_addr::<const iov64_t>(usize(a2));
    const iov64_t* riov = ptr_from_addr::<const iov64_t>(usize(args->a4));
    u64 lcnt = a3;
    u64 rcnt = args->a5;
    u64 done = 0;
    u64 li = 0;
    u64 ri = 0;
    u64 loff = 0;
    u64 roff = 0;
    c_int writing = c_int(nr == SYS64_PROCESS_VM_WRITEV);
    c_int pid = as_int(a1);

    if (args->a6 != 0) return neg(-22);
    if (lcnt > 1024 || rcnt > 1024) return neg(-22);
    if ((lcnt != 0 && !user_range_ok(a2, lcnt * u64(sizeof(iov64_t)))) ||
        (rcnt != 0 && !user_range_ok(args->a4, rcnt * u64(sizeof(iov64_t)))))
        return neg(-14);
    proc64_t* target = proc64_get(pid);
    if (target == null || target->used == 0 || target->exited != 0) return neg(-3);
    for (u64 k = 0; k < lcnt; k++) {
        if (liov[usize(k)].len != 0 && !user_range_ok(liov[usize(k)].base, liov[usize(k)].len)) return neg(-14);
    }

    // A page of the other process at a time, through the direct map.
    while (li < lcnt && ri < rcnt) {
        u64 lleft = liov[usize(li)].len - loff;
        u64 rleft = riov[usize(ri)].len - roff;

        if (lleft == 0) {
            li++;
            loff = 0;
            continue;
        }
        if (rleft == 0) {
            ri++;
            roff = 0;
            continue;
        }

        u64 rva = riov[usize(ri)].base + roff;
        u64 in_page = PAGE64_SIZE - (rva & (PAGE64_SIZE - 1));
        u64 n = lleft < rleft ? lleft : rleft;
        if (n > in_page) n = in_page;

        u64 frame = vmspace64_user_frame(&mut target->space, rva, writing);
        if (frame == 0 && uspace64_back_in(pid, rva, writing) != 0)
            frame = vmspace64_user_frame(&mut target->space, rva, writing);
        if (frame == 0) break;

        u8* local = ptr_from_addr::<u8>(usize(liov[usize(li)].base + loff));
        u8* remote = &mut ptr_cast::<u8*>(phys64_to_virt(frame))[usize(rva & (PAGE64_SIZE - 1))];
        if (writing != 0)
            kmemcpy(ptr_cast::<c_void*>(remote), ptr_cast::<const c_void*>(local), usize(n));
        else
            kmemcpy(ptr_cast::<c_void*>(local), ptr_cast::<const c_void*>(remote), usize(n));
        done += n;
        loff += n;
        roff += n;
    }
    if (done == 0 && li < lcnt && ri < rcnt) return neg(-14);
    return done;
}

unsafe u64 sys_signalfd(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    c_int fd = as_int(a1);
    u64 flags = nr == SYS64_SIGNALFD4 ? args->a4 : 0;

    if (a3 != 8) return neg(-22);
    if ((flags & ~(O_NONBLOCK | O_CLOEXEC)) != 0) return neg(-22);
    if (!user_range_ok(a2, 8)) return neg(-14);
    // SIGKILL and SIGSTOP are dropped from it, as Linux drops them.
    u64 mask = *ptr_from_addr::<const u64>(usize(a2)) &
               ~((u64(1) << u64(SIG64_KILLSIG - 1)) | (u64(1) << u64(SIG64_STOP - 1)));

    if (fd != -1) {
        if (fd < 0 || fd >= FD_MAX || fdp(fd)->used == 0) return neg(-9);
        if (fdp(fd)->kind != FD64_SIGNALFD) return neg(-22);
        fdp(fd)->sigmask = mask;
        return from_int(fd);
    }

    fd = fd_alloc(3);
    if (fd < 0) return neg(-24);
    fd_set_socket(fd, FD64_SIGNALFD, -1, flags);
    fdp(fd)->sigmask = mask;
    return from_int(fd);
}

unsafe u64 body_f(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_GETSOCKNAME:
        return sys_getsockname(a1, a2, a3);

    case SYS64_CHMOD: {
        c_int node = 0;
        u64 e = path_node(a1, &mut node);
        if (e != 0) return e;
        ramfs64_set_mode(node, truncate::<u32>(a2));
        return 0;
    }

    case SYS64_FCHMOD:
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        if (fdu(a1)->kind != FD64_FILE) return neg(-9);
        ramfs64_set_mode(fdu(a1)->node, truncate::<u32>(a2));
        return 0;

    case SYS64_SETSID:
        return from_int(proc64_current_pid());

    case SYS64_UMASK:
        return 0;

    case SYS64_RENAME, SYS64_RENAMEAT:
        return sys_rename(args, nr, a1, a2, a3);

    case SYS64_FTRUNCATE:
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        if (fdu(a1)->kind != FD64_FILE) return neg(-22);
        return from_int(ramfs64_resize(fdu(a1)->node, a2));

    case SYS64_TRUNCATE: {
        c_int node = 0;
        u64 e = path_node(a1, &mut node);
        if (e != 0) return e;
        return from_int(ramfs64_resize(node, a2));
    }

    case SYS64_CLOCK_GETTIME: {
        timespec64_t* ts = ptr_from_addr::<timespec64_t>(usize(a2));
        if (clock64_kind(a1) == CLOCK64_KIND_NONE) return neg(-22);
        if (ts == null) return neg(-14);
        clock64_read(a1, &mut ts->sec, &mut ts->nsec);
        return 0;
    }

    case SYS64_GETTIMEOFDAY: {
        timespec64_t* tv = ptr_from_addr::<timespec64_t>(usize(a1)); // sec, usec
        if (tv != null) {
            u64 s = 0;
            u64 ns = 0;
            clock64_realtime(&mut s, &mut ns);
            tv->sec = s;
            tv->nsec = ns / 1000;
        }
        return 0;
    }

    case SYS64_TIME: {
        u64 sec = 0;
        u64 ns = 0;
        clock64_realtime(&mut sec, &mut ns);
        if (a1 != 0) *ptr_from_addr::<u64>(usize(a1)) = sec;
        return sec;
    }

    case SYS64_CLOCK_GETRES: {
        timespec64_t* ts = ptr_from_addr::<timespec64_t>(usize(a2));
        if (clock64_kind(a1) == CLOCK64_KIND_NONE) return neg(-22);
        if (ts != null) {
            ts->sec = 0;
            ts->nsec = NS_PER_SEC / CLOCK64_HZ;
        }
        return 0;
    }

    case SYS64_NANOSLEEP, SYS64_CLOCK_NANOSLEEP:
        return sys_nanosleep(args, nr, a1, a2);

    case SYS64_POLL:
        return do_poll(args, nr, ptr_from_addr::<pollfd64>(usize(a1)), a2, i64(as_int(a3)));

    case SYS64_PPOLL:
        return sys_ppoll(args, nr, a1, a2, a3);

    case SYS64_MSYNC:
        if ((a1 & (PAGE64_SIZE - 1)) != 0) return neg(-22);
        return 0;

    case SYS64_MADVISE:
        if ((a1 & (PAGE64_SIZE - 1)) != 0) return neg(-22);
        if (a3 == 4 || a3 == 8) uspace64_discard(a1, a2); // DONTNEED, FREE
        return 0;

    case SYS64_GETCPU:
        if (a1 != 0) {
            if (!user_range_ok(a1, 4)) return neg(-14);
            *ptr_from_addr::<u32>(usize(a1)) = 0;
        }
        if (a2 != 0) {
            if (!user_range_ok(a2, 4)) return neg(-14);
            *ptr_from_addr::<u32>(usize(a2)) = 0;
        }
        return 0;

    case SYS64_FSYNC, SYS64_FDATASYNC:
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        return 0;

    case SYS64_TIMES: {
        u64 t = clock64_ticks() *% 100 / CLOCK64_HZ;
        if (a1 != 0) {
            if (!user_range_ok(a1, 32)) return neg(-14);
            u64* tms = ptr_from_addr::<u64>(usize(a1));
            tms[0] = t;
            tms[1] = 0;
            tms[2] = 0;
            tms[3] = 0;
        }
        return t;
    }

    case SYS64_PROCESS_VM_READV, SYS64_PROCESS_VM_WRITEV:
        return sys_process_vm(args, nr, a1, a2, a3);

    case SYS64_SIGNALFD, SYS64_SIGNALFD4:
        return sys_signalfd(args, nr, a1, a2, a3);

    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 5804-6398: dispatch_body, part G ---

constexpr u64 RAMFS64_NAME_MAX = 256;

// A timeout in ticks from a user timespec, rounded up; -1 for none.
unsafe u64 user_timeout(u64 tsp, i64* timeout) {
    if (tsp == 0) return 0;
    const stimespec64_t* ts = ptr_from_addr::<const stimespec64_t>(usize(tsp));
    if (!user_range_ok(tsp, u64(sizeof(stimespec64_t)))) return neg(-14);
    if (ts->sec < 0 || ts->nsec < 0 || ts->nsec >= 1000000000) return neg(-22);
    i64 ns_tick = 1000000000 / i64(CLOCK64_HZ);
    *timeout = ts->sec *% i64(CLOCK64_HZ) +% (ts->nsec + ns_tick - 1) / ns_tick;
    return 0;
}

// pselect6 is poll underneath: the three bitmaps become pollfds.
static pollfd64[usize(FD_MAX)] sel = {};

unsafe u64* bitmap_word(u64 set, u64 w) { return ptr_from_addr::<u64>(usize(set + w)); }

unsafe u64 sys_pselect6(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    c_int nfds = as_int(a1);
    u64 rd = a2;
    u64 wr = a3;
    u64 ex = args->a4;
    u64 tsp = args->a5;
    u64 smarg = args->a6;
    u64 count = 0;
    u64 n = 0;
    i64 timeout = -1;
    bool waited = wait_started();

    u64 deadline = waited ? wait_deadline[usize(wait_slot())] : 0;
    if (nfds < 0 || nfds > 1024) return neg(-22);
    u64 setbytes = from_int((nfds + 63) / 64) * 8;
    if ((rd != 0 && setbytes != 0 && !user_range_ok(rd, setbytes)) ||
        (wr != 0 && setbytes != 0 && !user_range_ok(wr, setbytes)) ||
        (ex != 0 && setbytes != 0 && !user_range_ok(ex, setbytes)))
        return neg(-14);

    u64 e = user_timeout(tsp, &mut timeout);
    if (e != 0) return e;

    for (c_int fd = 0; fd < nfds; fd++) {
        u64 bit = u64(1) << from_int(fd % 64);
        u64 w = from_int(fd / 64) * 8;
        u64 ev = 0;
        if (rd != 0 && (*bitmap_word(rd, w) & bit) != 0) ev |= POLL64_IN;
        if (wr != 0 && (*bitmap_word(wr, w) & bit) != 0) ev |= POLL64_OUT;
        if (ex != 0 && (*bitmap_word(ex, w) & bit) != 0) ev |= 0x002; // POLLPRI
        if (ev == 0) continue;
        if (fd >= FD_MAX || fdp(fd)->used == 0) return neg(-9);
        sel[usize(n)].fd = fd;
        sel[usize(n)].events = i16(ev);
        sel[usize(n)].revents = 0;
        n++;
    }

    // The sigmask argument is a {sigset_t*, size} pair.
    if (smarg != 0) {
        if (!user_range_ok(smarg, 16)) return neg(-14);
        u64 ss = *ptr_from_addr::<const u64>(usize(smarg));
        u64 len = *ptr_from_addr::<const u64>(usize(smarg + 8));
        if (ss != 0) {
            if (len != 8) return neg(-22);
            if (!user_range_ok(ss, 8)) return neg(-14);
            signal64_push_mask(*ptr_from_addr::<const u64>(usize(ss)));
        }
    }

    u64 r = do_poll(args, nr, &mut sel[0], n, timeout);

    if (tsp != 0 && waited && deadline != 0) {
        stimespec64_t* ts = ptr_from_addr::<stimespec64_t>(usize(tsp));
        u64 now = clock64_ticks();
        u64 left = deadline > now ? deadline - now : 0;
        ts->sec = bitcast::<i64>(left / CLOCK64_HZ);
        ts->nsec = bitcast::<i64>(left % CLOCK64_HZ) * (1000000000 / i64(CLOCK64_HZ));
    }
    if (bitcast::<i64>(r) < 0) {
        if (r != neg(-4)) signal64_pop_mask();
        return r;
    }
    signal64_pop_mask();

    for (u64 w = 0; w < setbytes; w += 8) {
        if (rd != 0) *bitmap_word(rd, w) = 0;
        if (wr != 0) *bitmap_word(wr, w) = 0;
        if (ex != 0) *bitmap_word(ex, w) = 0;
    }
    for (u64 i = 0; i < n; i++) {
        c_int fd = sel[usize(i)].fd;
        u64 bit = u64(1) << from_int(fd % 64);
        u64 w = from_int(fd / 64) * 8;
        u64 got = u64(bitcast::<u16>(sel[usize(i)].revents));
        u64 want = u64(bitcast::<u16>(sel[usize(i)].events));
        if ((want & POLL64_IN) != 0 && (got & (POLL64_IN | POLL64_HUP)) != 0) {
            *bitmap_word(rd, w) |= bit;
            count++;
        }
        if ((want & POLL64_OUT) != 0 && (got & (POLL64_OUT | POLL64_HUP)) != 0) {
            *bitmap_word(wr, w) |= bit;
            count++;
        }
    }
    return count;
}

unsafe u64 sys_rt_sigtimedwait(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    i64 timeout = -1;
    c_int to_thread = 0;
    c_int sender = 0;

    if (args->a4 != 8) return neg(-22);
    if (!user_range_ok(a1, 8)) return neg(-14);
    if (a2 != 0 && !user_range_ok(a2, 128)) return neg(-14);
    u64 uset = *ptr_from_addr::<const u64>(usize(a1));
    u64 e = user_timeout(a3, &mut timeout);
    if (e != 0) return e;

    c_int sig = signal64_take_in_set(uset, &mut to_thread, &mut sender);
    if (sig != 0) {
        wait_done();
        if (a2 != 0) {
            // siginfo_t: signo, code (SI_TKILL for a thread's), pid, uid.
            u8* info = ptr_from_addr::<u8>(usize(a2));
            for (usize i = 0; i < 128; i++) info[i] = 0;
            wri32(info, 0, i32(sig));
            wri32(info, 8, to_thread != 0 ? -6 : 0);
            wri32(info, 16, i32(sender));
            wr32(info, 20, 0);
        }
        return from_int(sig);
    }

    if (timeout == 0) return neg(-11);
    if (wait_started()) {
        if (wait_expired()) {
            wait_done();
            return neg(-11);
        }
        return wait_restart(args, nr, wait_deadline[usize(wait_slot())]);
    }
    return wait_restart(args, nr, timeout < 0 ? 0 : clock64_ticks() + bitcast::<u64>(timeout));
}

unsafe u64 sys_socketpair(syscall64_args_t* args, u64 a1, u64 a2) {
    c_int* sv = ptr_from_addr::<c_int>(usize(args->a4));
    c_int type = c_int(a2 & 0xFF);

    if (a1 != 1) return neg(-97);
    if (type != 1) return neg(-94);
    if (sv == null) return neg(-14);

    c_int p = pipe64_create();
    if (p < 0) return neg(-23);
    c_int q = pipe64_create();
    if (q < 0) {
        pipe64_unref(p, 0, 0);
        return neg(-23);
    }

    c_int s0 = fd_alloc(3);
    if (s0 < 0) {
        pipe64_unref(p, 0, 0);
        pipe64_unref(q, 0, 0);
        return neg(-24);
    }
    fd_init_pipe(s0, p, q, flag(a2, O_NONBLOCK), flag(a2, O_CLOEXEC));

    c_int s1 = fd_alloc(3);
    if (s1 < 0) {
        fd_release(s0);
        pipe64_unref(q, 0, 0);
        return neg(-24);
    }
    fd_init_pipe(s1, q, p, flag(a2, O_NONBLOCK), flag(a2, O_CLOEXEC));

    sv[0] = s0;
    sv[1] = s1;
    socketpairs_made = socketpairs_made +% 1;
    return 0;
}

unsafe u64 sys_fcntl(u64 a1, u64 a2, u64 a3) {
    if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    switch (a2) {
    case F_GETFD:
        return fdu(a1)->cloexec != 0 ? FD_CLOEXEC : 0;
    case F_SETFD:
        fdu(a1)->cloexec = flag(a3, FD_CLOEXEC);
        return 0;
    case F_GETFL:
        return O_RDWR | (fdu(a1)->nonblock != 0 ? O_NONBLOCK : 0);
    case F_SETFL:
        fdu(a1)->nonblock = flag(a3, O_NONBLOCK);
        return 0;
    case F_DUPFD, F_DUPFD_CLOEXEC: {
        c_int nfd = fd_alloc(as_int(a3));
        if (nfd < 0) return neg(-24);
        *fdp(nfd) = *fdu(a1);
        fdp(nfd)->cloexec = c_int(a2 == F_DUPFD_CLOEXEC);
        fd_take_ref(nfd);
        return from_int(nfd);
    }
    case F_GETLK, F_SETLK, F_SETLKW:
        return 0;
    default:
        return neg(-22);
    }
}

unsafe u64 sys_statfs(u64 nr, u64 a1, u64 a2) {
    if (nr == SYS64_STATFS) {
        c_char[usize(PROC64_PATH_MAX)] path = {};
        i64 e = abs_path(ptr_from_addr::<const c_char>(usize(a1)), &mut path[0]);
        if (e != 0) return bitcast::<u64>(e);
        if (ramfs64_lookup(&path[0]) < 0) return neg(-2);
    } else {
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    }
    u8* out = ptr_from_addr::<u8>(usize(a2));

    if (out == null || !user_range_ok(a2, 120)) return neg(-14);

    u64 total = pmm64_total_frames();
    u64 free_frames = pmm64_free_frames();

    for (usize i = 0; i < 120; i++) out[i] = 0;
    wr64(out, 0, 0x01021994); // TMPFS_MAGIC
    wr64(out, 8, PAGE64_SIZE);
    wr64(out, 16, total);
    wr64(out, 24, free_frames);
    wr64(out, 32, free_frames);
    wr64(out, 40, ramfs64_count());
    wr64(out, 48, free_frames);
    wr64(out, 64, RAMFS64_NAME_MAX - 1);
    wr64(out, 72, PAGE64_SIZE);
    return 0;
}

unsafe u64 sys_kill(syscall64_args_t* args, u64 a1, u64 a2) {
    c_int pid = as_int(a1);
    c_int sig = as_int(a2);

    if (sig < 0 || sig >= 64) return neg(-22);
    // Process groups and broadcast are not there.
    if (pid <= 0) return neg(-38);

    proc64_t* target = proc64_get(pid);
    if (target == null || target->used == 0 || target->exited != 0) return neg(-3);

    // Signal 0 only asks whether the process exists.
    if (sig == 0) return 0;

    // To itself while it blocks the signal: pending, for later.
    if (pid == proc64_current_pid() && (signal64_blocked(sched64_current()) & (u64(1) << from_int(sig))) != 0) {
        c_int rc = signal64_raise(pid, sig);
        if (rc == 0) sched64_wake_pid(pid);
        return from_int(rc);
    }

    if (pid == proc64_current_pid()) {
        registers64_t cur = uninit;
        frame_from_args(args, 0, &mut cur);
        if (signal64_deliver_from(sig, &mut cur, 0, pid) != 0) sched64_resume(&cur);
        if (signal64_disposition(pid, sig) == SIG64_DISP_IGNORE) return 0;
        die_by_signal(sig);
        return 0;
    }

    c_int rc = signal64_raise(pid, sig);
    if (rc == 0) sched64_wake_pid(pid);
    return from_int(rc);
}

unsafe u64 sys_tkill(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3) {
    bool tg = nr == SYS64_TGKILL;
    c_int tgid = tg ? as_int(a1) : -1;
    c_int tid = tg ? as_int(a2) : as_int(a1);
    c_int sig = tg ? as_int(a3) : as_int(a2);

    if (sig < 0 || sig >= 64) return neg(-22);
    if (tid <= 0) return neg(-22);
    if (tg && tgid <= 0) return neg(-22);

    // A tid is a scheduler slot plus one.
    c_int slot = tid - 1;
    c_int tpid = sched64_task_pid(slot);
    if (tpid < 0) return neg(-3);
    if (tg && tpid != tgid) return neg(-3);

    if (sig == 0) return 0;

    if (slot == sched64_current() && (signal64_blocked(slot) & (u64(1) << from_int(sig))) != 0)
        return from_int(signal64_raise_task(slot, sig));

    if (slot == sched64_current()) {
        // To itself: delivered now, on the way out of this call.
        registers64_t cur = uninit;
        frame_from_args(args, 0, &mut cur);
        if (signal64_deliver_from(sig, &mut cur, -6, tpid) != 0) sched64_resume(&cur);
        if (signal64_disposition(tpid, sig) == SIG64_DISP_IGNORE) return 0;
        die_by_signal(sig);
        return 0;
    }

    // Another thread: pending on it, and woken if it sleeps.
    c_int rc = signal64_raise_task(slot, sig);
    if (rc == 0) sched64_wake_tid(slot);
    return from_int(rc);
}

unsafe u64 body_g(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    switch (nr) {
    case SYS64_PSELECT6:
        return sys_pselect6(args, nr, a1, a2, a3);

    case SYS64_RT_SIGTIMEDWAIT:
        return sys_rt_sigtimedwait(args, nr, a1, a2, a3);

    case SYS64_RT_SIGSUSPEND:
        if (a2 != 8) return neg(-22);
        if (!user_range_ok(a1, 8)) return neg(-14);
        signal64_push_mask(*ptr_from_addr::<const u64>(usize(a1)));
        // Parked with no deadline; a signal ends it with -EINTR.
        return wait_restart(args, nr, 0);

    case SYS64_SOCKETPAIR:
        return sys_socketpair(args, a1, a2);

    case SYS64_FCNTL:
        return sys_fcntl(a1, a2, a3);

    case SYS64_DUP: {
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        c_int nfd = fd_alloc(3);
        if (nfd < 0) return neg(-24);
        *fdp(nfd) = *fdu(a1);
        fdp(nfd)->cloexec = 0;
        fd_take_ref(nfd);
        return from_int(nfd);
    }

    case SYS64_DUP2, SYS64_DUP3:
        if (a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        if (a2 >= u64(FD_MAX)) return neg(-9);
        if (a1 == a2) return nr == SYS64_DUP3 ? neg(-22) : a2;
        fd_release(as_int(a2));
        *fdu(a2) = *fdu(a1);
        fdu(a2)->cloexec = c_int(nr == SYS64_DUP3 && (a3 & O_CLOEXEC) != 0);
        fd_take_ref(as_int(a2));
        return a2;

    case SYS64_LSEEK: {
        u64 base = 0;
        if (a1 < 3 || a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        switch (a3) {
        case SEEK_SET_:
            base = 0;
            break;
        case SEEK_CUR_:
            base = fdu(a1)->pos;
            break;
        case SEEK_END_:
            base = ramfs64_size(fdu(a1)->node);
            break;
        default:
            return neg(-22);
        }
        fdu(a1)->pos = base +% a2;
        return fdu(a1)->pos;
    }

    case SYS64_READLINK:
        return do_readlink(ptr_from_addr::<const c_char>(usize(a1)), ptr_from_addr::<c_char>(usize(a2)), a3);

    case SYS64_READLINKAT: {
        const c_char* p = ptr_from_addr::<const c_char>(usize(a2));
        if (i64(as_int(a1)) != AT_FDCWD_ && p[0] != SLASH) return neg(-9);
        return do_readlink(p, ptr_from_addr::<c_char>(usize(a3)), args->a4);
    }

    case SYS64_STATFS, SYS64_FSTATFS:
        return sys_statfs(nr, a1, a2);

    case SYS64_SETXATTR, SYS64_LSETXATTR, SYS64_FSETXATTR:
        return neg(-95); // -EOPNOTSUPP

    case SYS64_REMOVEXATTR, SYS64_LREMOVEXATTR, SYS64_FREMOVEXATTR:
        return neg(-61); // -ENODATA

    case SYS64_KILL:
        return sys_kill(args, a1, a2);

    case SYS64_TKILL, SYS64_TGKILL:
        return sys_tkill(args, nr, a1, a2, a3);

    case SYS64_SCHED_YIELD: {
        registers64_t cur = uninit;
        registers64_t next = uninit;
        vmspace64_t next_space = uninit;
        u64 next_fs = 0;

        frame_from_args(args, 0, &mut cur);
        if (sched64_yield_current(&cur, &mut next, &mut next_space, &mut next_fs) != 0) {
            vmspace64_switch(&next_space);
            write_msr(IA32_FS_BASE, next_fs);
            sched64_resume(&next);
        }
        return 0;
    }

    default:
        *handled = false;
        return 0;
    }
}
// --- syscall64.c lines 6399-6968: dispatch_body, parts H and I ---

static const c_char*[6] uname_fields = {
    c"Linux", c"novaris", c"6.1.0", c"#1 SMP NovarisOS", c"x86_64", c"(none)"
};

unsafe u64 zero_out(u64 a, u64 n) {
    u8* out = ptr_from_addr::<u8>(usize(a));
    if (out == null || !user_range_ok(a, n)) return neg(-14);
    for (u64 i = 0; i < n; i++) out[usize(i)] = 0;
    return 0;
}

unsafe u64 sys_sysinfo(u64 a1) {
    u64 e = zero_out(a1, 112);
    if (e != 0) return e;
    u8* out = ptr_from_addr::<u8>(usize(a1));
    // Uptime: the monotonic clock's seconds.
    u64 sec = 0;
    u64 nsec = 0;
    clock64_now(&mut sec, &mut nsec);
    wr64(out, 0, sec);
    wr64(out, 32, pmm64_total_frames());
    wr64(out, 40, pmm64_free_frames());
    wr16(out, 80, truncate::<u16>(bitcast::<u32>(i32(proc64_count()))));
    wr32(out, 104, truncate::<u32>(PAGE64_SIZE)); // mem_unit
    return 0;
}

unsafe u64 sys_prlimit64(syscall64_args_t* args, u64 a2) {
    u64* old = ptr_from_addr::<u64>(usize(args->a4));
    u64 lim = 0;

    switch (as_int(a2)) {
    case 7: // RLIMIT_NOFILE
        lim = u64(PROC64_FD_MAX);
        break;
    case 6: // RLIMIT_NPROC
        lim = from_int(PROC64_MAX);
        break;
    case 3: // RLIMIT_STACK
        lim = 64 * PAGE64_SIZE;
        break;
    default:
        lim = ~u64(0);
        break;
    }
    if (old != null) {
        if (!user_range_ok(args->a4, 16)) return neg(-14);
        old[0] = lim;
        old[1] = lim;
    }
    // A new limit is accepted and not enforced.
    return 0;
}

// The path argument made absolute, or the error.
unsafe u64 path_arg(u64 a, c_char* out) {
    i64 e = abs_path(ptr_from_addr::<const c_char>(usize(a)), out);
    return bitcast::<u64>(e);
}

// The *at calls take AT_FDCWD or an absolute path, which ignores the fd.
unsafe bool at_ok(u64 dirfd, u64 p) {
    return i64(as_int(dirfd)) == AT_FDCWD_ || ptr_from_addr::<const c_char>(usize(p))[0] == SLASH;
}

unsafe u64 sys_getdents64(u64 a1, u64 a2, u64 a3) {
    u8* out = ptr_from_addr::<u8>(usize(a2));
    u64 written = 0;

    if (a1 < 3 || a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
    c_int dir = fdu(a1)->node;
    if (ramfs64_is_dir(dir) == 0) return neg(-20);

    // The position is an index: 0 is ".", 1 is "..", then the children.
    while (true) {
        u64 index = fdu(a1)->pos;
        const c_char* name = null;
        u64 ino = 0;
        u8 type = 0;
        c_int child = 0;

        if (index == 0) {
            name = c".";
            ino = from_int(dir) + 1;
            type = 4;
        } else if (index == 1) {
            c_int up = ramfs64_parent(dir);
            name = c"..";
            ino = from_int(up < 0 ? dir : up) + 1;
            type = 4;
        } else if (ramfs64_child(dir, index - 2, &mut child) != 0) {
            name = ramfs64_name(child);
            ino = from_int(child) + 1;
            type = ramfs64_is_dir(child) != 0 ? 4 : 8;
        } else {
            break;
        }

        u64 namelen = u64(kstrlen(name));
        // d_ino, d_off, d_reclen, d_type, the name and its NUL, to 8.
        u64 reclen = (8 + 8 + 2 + 1 + namelen + 1 + 7) & ~u64(7);
        if (written + reclen > a3) break;

        u8* rec = &mut out[usize(written)];
        wr64(rec, 0, ino);
        wr64(rec, 8, index + 1);
        wr16(rec, 16, truncate::<u16>(reclen));
        rec[18] = type;
        kmemcpy(ptr_cast::<c_void*>(&mut rec[19]), ptr_cast::<const c_void*>(name), usize(namelen));
        rec[usize(19 + namelen)] = 0;

        written += reclen;
        fdu(a1)->pos = fdu(a1)->pos +% 1;
    }
    return written;
}

unsafe u64 body_h(syscall64_args_t* args, u64 nr, u64 a1, u64 a2, u64 a3, bool* handled) {
    c_char[usize(PROC64_PATH_MAX)] path = uninit;

    switch (nr) {
    case SYS64_UNAME: {
        c_char* out = ptr_from_addr::<c_char>(usize(a1));
        u64 e = zero_out(a1, 390);
        if (e != 0) return e;
        for (usize k = 0; k < 6; k++) kstrlcpy(&mut out[k * 65], uname_fields[k], 65);
        return 0;
    }

    case SYS64_GETRUSAGE:
        return zero_out(a2, 144);

    case SYS64_SETPRIORITY:
        return 0;

    case SYS64_SYSINFO:
        return sys_sysinfo(a1);

    case SYS64_SCHED_GETAFFINITY: {
        u8* out = ptr_from_addr::<u8>(usize(a3));
        u64 len = a2 < 8 ? a2 : 8;
        if (out == null || !user_range_ok(a3, len)) return neg(-14);
        if (a2 < 8) return neg(-22);
        for (usize i = 0; i < 8; i++) out[i] = 0;
        out[0] = 1; // CPU 0
        return 8;
    }

    case SYS64_SCHED_SETAFFINITY:
        return 0;

    case SYS64_PRLIMIT64:
        return sys_prlimit64(args, a2);

    case SYS64_GETXATTR, SYS64_LGETXATTR, SYS64_FGETXATTR:
        return neg(-61); // -ENODATA

    case SYS64_UTIMENSAT:
        return 0;

    case SYS64_FACCESSAT, SYS64_FACCESSAT2: {
        if (as_int(a1) != -100) return neg(-22);
        u64 e = path_arg(a2, &mut path[0]);
        if (e != 0) return e;
        return ramfs64_lookup(&path[0]) >= 0 ? 0 : neg(-2);
    }

    case SYS64_ACCESS: {
        u64 e = path_arg(a1, &mut path[0]);
        if (e != 0) return e;
        return ramfs64_lookup(&path[0]) >= 0 ? 0 : neg(-2);
    }

    case SYS64_STAT, SYS64_LSTAT: {
        u64 e = path_arg(a1, &mut path[0]);
        if (e != 0) return e;
        return do_stat(&path[0], ptr_from_addr::<c_void>(usize(a2)), nr == SYS64_STAT);
    }

    case SYS64_NEWFSTATAT: {
        if (!at_ok(a1, a2)) return neg(-9);
        u64 e = path_arg(a2, &mut path[0]);
        if (e != 0) return e;
        return do_stat(&path[0], ptr_from_addr::<c_void>(usize(a3)), (args->a4 & AT_SYMLINK_NOFOLLOW_) == 0);
    }

    case SYS64_PREAD64:
        if (a1 < 3 || a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        return bitcast::<u64>(ramfs64_read(fdu(a1)->node, args->a4, ptr_from_addr::<c_void>(usize(a2)), a3));

    case SYS64_PWRITE64:
        if (a1 < 3 || a1 >= u64(FD_MAX) || fdu(a1)->used == 0) return neg(-9);
        return bitcast::<u64>(ramfs64_write(fdu(a1)->node, args->a4, ptr_from_addr::<const c_void>(usize(a2)), a3));

    case SYS64_GETDENTS64:
        return sys_getdents64(a1, a2, a3);

    case SYS64_RMDIR: {
        u64 e = path_arg(a1, &mut path[0]);
        if (e != 0) return e;
        return from_int(ramfs64_rmdir(&path[0]));
    }

    case SYS64_MKDIR: {
        u64 e = path_arg(a1, &mut path[0]);
        if (e != 0) return e;
        return do_mkdir(&path[0], truncate::<u32>(a2));
    }

    case SYS64_MKDIRAT: {
        if (!at_ok(a1, a2)) return neg(-9);
        u64 e = path_arg(a2, &mut path[0]);
        if (e != 0) return e;
        return do_mkdir(&path[0], truncate::<u32>(a3));
    }

    case SYS64_UNLINK: {
        u64 e = path_arg(a1, &mut path[0]);
        if (e != 0) return e;
        return from_int(ramfs64_unlink(&path[0]));
    }

    case SYS64_UNLINKAT: {
        if (!at_ok(a1, a2)) return neg(-9);
        u64 e = path_arg(a2, &mut path[0]);
        if (e != 0) return e;
        return from_int((a3 & AT_REMOVEDIR_) != 0 ? ramfs64_rmdir(&path[0]) : ramfs64_unlink(&path[0]));
    }

    default:
        *handled = false;
        return 0;
    }
}

unsafe u64 sys_exit(u64 a1) {
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;

    thread_exits = thread_exits +% 1;
    // CLONE_CHILD_CLEARTID: zero the word and wake one waiter - this is
    // how pthread_join learns the thread is gone.
    {
        c_int t = sched64_current();
        if (t >= 0 && t < SCHED64_MAX_TASKS && clear_child_tid[usize(t)] != 0) {
            u64 w = clear_child_tid[usize(t)];
            clear_child_tid[usize(t)] = 0;
            if (user_range_ok(w, 4)) {
                volatile_store::<u32>(ptr_from_addr::<u32>(usize(w)), 0);
                futex_wakes = futex_wakes +% from_int(sched64_wake_futex(w, 1, 0xFFFFFFFF, proc64_current_pid()));
            }
        }
    }

    // The last thread of a process takes the process with it.
    if (sched64_pid_tasks(proc64_current_pid()) <= 1) {
        proc64_t* me = proc64_current();
        c_int parent = me != null ? me->parent : 0;

        exit_code = a1;
        vfork_release(me);
        close_all_files();
        proc64_exit(proc64_current_pid(), as_int(a1));
        if (leader_pid >= 0 && proc64_current_pid() == leader_pid) {
            leader_exited = 1;
            leader_leaves_scheduler();
            enter_user_mode64_abort();
        }
        if (parent != 0) sched64_wake(proc_wait_key(parent), SCHED64_MAX_TASKS);
    }

    if (sched64_exit_current(&mut next, &mut next_space, &mut next_fs) != 0) {
        vmspace64_switch(&next_space);
        write_msr(IA32_FS_BASE, next_fs);
        sched64_resume(&next);
    }

    // Nothing else to run: the layer's own run is over.
    exit_code = a1;
    return a1;
}

unsafe u64 sys_exit_group(u64 a1) {
    registers64_t next = uninit;
    vmspace64_t next_space = uninit;
    u64 next_fs = 0;

    exit_code = a1;
    if (leader_pid >= 0) {
        serial64_puts(c"NOVARIS64: [exit] pid ");
        serial64_putdec(from_int(proc64_current_pid()));
        serial64_puts(c" status ");
        serial64_putdec(a1 & 0xFF);
        serial64_putc(NL);
    }
    {
        proc64_t* me = proc64_current();
        c_int parent = me != null ? me->parent : 0;

        vfork_release(me);
        close_all_files();
        proc64_exit(proc64_current_pid(), as_int(a1));
        if (leader_pid >= 0 && proc64_current_pid() == leader_pid) {
            exit_code = a1;
            leader_exited = 1;
            leader_leaves_scheduler();
            enter_user_mode64_abort();
        }
        if (parent != 0) sched64_wake(proc_wait_key(parent), SCHED64_MAX_TASKS);
    }

    // Every thread of the process goes, and the address space with them
    // once nothing else stands in it.
    if (sched64_exit_process(proc64_current_pid(), &mut next, &mut next_space, &mut next_fs) != 0) {
        vmspace64_t dying = { vmspace64_current_phys() };
        vmspace64_switch(&next_space);
        write_msr(IA32_FS_BASE, next_fs);
        if (sched64_space_in_use(dying.pml4_phys) == 0) {
            u64 before = pmm64_free_frames();
            vmspace64_destroy(&mut dying);
            reclaim_report(c"exit", before);
        }
        sched64_resume(&next);
    }
    return a1;
}

// An unimplemented call, said out loud, with where it came from: a Wine
// PE stub's real `syscall` arrives here with a Windows number.
unsafe u64 sys_enosys(syscall64_args_t* args, u64 nr) {
    unimpl_count = unimpl_count +% 1;
    last_unimpl = nr;
    serial64_puts(c"NOVARIS64: [enosys pid ");
    serial64_putdec(from_int(proc64_current_pid()));
    serial64_puts(c"] syscall ");
    serial64_putdec(nr);
    serial64_puts(c" from rip=");
    serial64_puthex(args->ret_rip);
    // From PE code: the KUSER_SHARED_DATA.SystemCall byte its stub tested,
    // and which frame that read landed on.
    if (args->ret_rip >= 0x00006F0000000000 && args->ret_rip < 0x0000700000000000 && user_range_ok(0x7ffe0308, 1)) {
        serial64_puts(c" SystemCall=");
        serial64_putdec(u64(volatile_load::<u8>(ptr_from_addr::<const u8>(usize(0x7ffe0308)))));
        u64 phys = 0;
        if (paging64_translate(0x7ffe0308, &mut phys) == PAGING64_OK) {
            serial64_puts(c" phys=");
            serial64_puthex(phys);
            serial64_puts(c" viaphys=");
            serial64_putdec(u64(volatile_load::<u8>(ptr_cast::<const u8*>(phys64_to_virt(phys)))));
        } else {
            serial64_puts(c" phys=untranslatable");
        }
    }
    serial64_putc(NL);
    // -ENOSYS rather than -1: programs check for it.
    return neg(-38);
}

unsafe u64 body_i(syscall64_args_t* args, u64 nr, u64 a1) {
    switch (nr) {
    case SYS64_READ:
        return bitcast::<u64>(fd_read_bytes(args, nr, a1, ptr_from_addr::<c_void>(usize(args->a2)), args->a3));
    case SYS64_ECHO:
        last_arg = a1;
        return a1 +% 0x1111;
    case SYS64_EXIT:
        return sys_exit(a1);
    case SYS64_EXIT_GROUP:
        return sys_exit_group(a1);
    default:
        return sys_enosys(args, nr);
    }
}

unsafe u64 dispatch_body(syscall64_args_t* args) {
    u64 nr = args->nr;
    u64 a1 = args->a1;
    u64 a2 = args->a2;
    u64 a3 = args->a3;

    call_count = call_count +% 1;
    {
        c_int sl = proc64_current_slot();
        if (sl >= 0 && sl < PROC64_MAX) {
            calls_by_slot[usize(sl)] = calls_by_slot[usize(sl)] +% 1;
            pid_of_slot[usize(sl)] = proc64_current_pid();
        }
        if (nr < 512) calls_by_nr[usize(nr)] = calls_by_nr[usize(nr)] +% 1;
    }

    // A Win32 import, arriving through one of pe64.c's thunks.
    if (nr >= WIN32_64_BASE && nr <= WIN32_64_EXIT) {
        if (nr == WIN32_64_EXIT) {
            exit_code = a1;
            return a1;
        }
        return win32_64_call(nr, a1, a2, a3, args->a4);
    }

    // An inet descriptor catches up with its socket before anything is
    // asked of it.
    if (fd_is_inet(a1)) inet_fd_sync(as_int(a1));

    bool handled = true;
    u64 r = body_a(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_b(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_c(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_d(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_e(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_f(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_g(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    handled = true;
    r = body_h(args, nr, a1, a2, a3, &mut handled);
    if (handled) return r;
    return body_i(args, nr, a1);
}
// --- syscall64.c lines 6969-7223: counters and the end-of-run reports ---

constexpr c_int PIPE64_MAX = 2048;

extern "C" u64 syscall64_count() { unsafe { return call_count; } }

extern "C" void syscall64_reset_calls() {
    unsafe {
        for (usize i = 0; i < usize(PROC64_MAX); i++) {
            calls_by_slot[i] = 0;
            pid_of_slot[i] = 0;
        }
        for (usize i = 0; i < 512; i++) {
            calls_by_nr[i] = 0;
            cycles_by_nr[i] = 0;
        }
        for (usize i = 0; i < usize(MAPK_N); i++) {
            mapk_cycles[i] = 0;
            mapk_calls[i] = 0;
            mapk_pages[i] = 0;
        }
        calls_reset_tsc = tsc64();
        volatile_store::<u64>(&mut pf_cycles_total, 0);
        volatile_store::<u64>(&mut pf_count_total, 0);
        volatile_store::<u64>(&mut sched64_idle_cycles, 0);
        kmain64_fault_stats(&mut faults_at_reset[0], &mut faults_at_reset[1], &mut faults_at_reset[2]);
        kmain64_segv_reset();
    }
}

// Who is asleep on a pipe, and whether there is data for them: data
// there with its reader asleep is a missed wakeup.
extern "C" void syscall64_report_pipe_waits() {
    unsafe {
        bool said = false;

        for (c_int i = 0; i < SCHED64_MAX_TASKS; i++) {
            u64 key = sched64_blocked_on(i);
            if (key == 0) continue;
            if ((key & 0xF000000000000000) != 0x3000000000000000) continue;
            u64 pk = key - 0x3000000000000000;
            if (pk >= u64(PIPE64_MAX)) continue;
            c_int p = c_int(pk);

            if (!said) {
                serial64_puts(c"NOVARIS64: [pipewait] who is waiting on what\n");
                said = true;
            }
            serial64_puts(c"NOVARIS64: [pipewait] pid ");
            serial64_putdec(from_int(sched64_blocked_pid(i)));
            serial64_puts(c" on pipe ");
            serial64_putdec(from_int(p));
            serial64_puts(c": ");
            serial64_putdec(pipe64_available(p));
            serial64_puts(c" ready, ");
            serial64_putdec(from_int(pipe64_writers(p)));
            serial64_puts(c" writers, ");
            serial64_putdec(from_int(pipe64_readers(p)));
            serial64_puts(c" readers");
            if (pipe64_available(p) > 0) serial64_puts(c"   <- DATA IS THERE AND IT IS ASLEEP");
            serial64_putc(NL);
        }
    }
}

// Pipes holding bytes nobody has taken, and whether anyone waits on them.
extern "C" void syscall64_report_unread_pipes() {
    unsafe {
        bool said = false;

        for (c_int p = 0; p < PIPE64_MAX; p++) {
            u64 avail = pipe64_available(p);
            bool waiter = false;

            if (avail == 0) continue;
            for (c_int i = 0; i < SCHED64_MAX_TASKS; i++) {
                if (sched64_blocked_on(i) == pipe_wait_key(p)) {
                    waiter = true;
                    break;
                }
            }
            if (!said) {
                serial64_puts(c"NOVARIS64: [unread] pipes holding bytes nobody has taken\n");
                said = true;
            }
            serial64_puts(c"NOVARIS64: [unread] pipe ");
            serial64_putdec(from_int(p));
            serial64_puts(c": ");
            serial64_putdec(avail);
            serial64_puts(c" bytes, ");
            serial64_putdec(from_int(pipe64_writers(p)));
            serial64_puts(c" writers, ");
            serial64_putdec(from_int(pipe64_readers(p)));
            serial64_puts(c" readers");
            serial64_puts(waiter ? c"   <- a thread is parked on it" : c"   <- NOBODY IS WAITING FOR IT");
            serial64_putc(NL);
        }
        if (!said) serial64_puts(c"NOVARIS64: [unread] every pipe in the system is empty\n");
    }
}

static c_int[512] busiest_taken = {};
static c_int[512] costliest_took = {};

u64 pct(u64 part, u64 whole) { return whole != 0 ? part *% 100 / whole : 0; }

unsafe void report_cycles(u64 elapsed) {
    u64 in_sys = 0;
    for (usize i = 0; i < 512; i++) in_sys = in_sys +% cycles_by_nr[i];
    u64 pf_cycles = volatile_load::<u64>(&pf_cycles_total);
    u64 pf_count = volatile_load::<u64>(&pf_count_total);
    u64 idle = volatile_load::<u64>(&sched64_idle_cycles);

    serial64_puts(c"NOVARIS64: [cycles] ");
    serial64_putdec(elapsed / 1000000);
    serial64_puts(c"M elapsed, ");
    serial64_putdec(in_sys / 1000000);
    serial64_puts(c"M in syscalls (");
    serial64_putdec(pct(in_sys, elapsed));
    serial64_puts(c"%), ");
    serial64_putdec(pf_cycles / 1000000);
    serial64_puts(c"M in ");
    serial64_putdec(pf_count);
    serial64_puts(c" page faults (");
    serial64_putdec(pct(pf_cycles, elapsed));
    serial64_puts(c"%, ");
    serial64_putdec(pf_count != 0 ? pf_cycles / pf_count : 0);
    serial64_puts(c" each), ");
    serial64_putdec(idle / 1000000);
    serial64_puts(c"M idle (");
    serial64_putdec(pct(idle, elapsed));
    serial64_puts(c"%); costliest:");
    for (usize i = 0; i < 512; i++) costliest_took[i] = 0;
    for (c_int k = 0; k < 6; k++) {
        c_int best = -1;
        u64 bestc = 0;
        for (c_int i = 0; i < 512; i++) {
            if (costliest_took[usize(i)] != 0 || cycles_by_nr[usize(i)] <= bestc) continue;
            bestc = cycles_by_nr[usize(i)];
            best = i;
        }
        if (best < 0) break;
        costliest_took[usize(best)] = 1;
        u64 n = calls_by_nr[usize(best)];
        serial64_puts(c" ");
        serial64_putdec(from_int(best));
        serial64_puts(c":");
        serial64_putdec(n);
        serial64_puts(c":");
        serial64_putdec(n != 0 ? bestc / n : 0);
        serial64_puts(c"(");
        serial64_putdec(pct(bestc, elapsed));
        serial64_puts(c"%)");
    }
    serial64_puts(c"\n");

    {
        u64 f = 0;
        u64 c = 0;
        u64 g = 0;
        kmain64_fault_stats(&mut f, &mut c, &mut g);
        serial64_puts(c"NOVARIS64: [faults] ");
        serial64_putdec(u64(truncate::<u32>(f) -% truncate::<u32>(faults_at_reset[0])));
        serial64_puts(c" page faults, ");
        serial64_putdec(c -% faults_at_reset[1]);
        serial64_puts(c" copy-on-write, ");
        serial64_putdec(g -% faults_at_reset[2]);
        serial64_puts(c" SIGSEGV; calls >= 5000:");
        for (c_int i = 0; i < 512; i++) {
            if (calls_by_nr[usize(i)] < 5000) continue;
            serial64_puts(c" ");
            serial64_putdec(from_int(i));
            serial64_puts(c"x");
            serial64_putdec(calls_by_nr[usize(i)]);
        }
        serial64_puts(c"\n");
        kmain64_segv_report();
    }

    serial64_puts(c"NOVARIS64: [maps] resv-peak ");
    serial64_putdec(uspace64_resv_peak());
    serial64_puts(c" spilled ");
    serial64_putdec(uspace64_resv_spilled());
    serial64_puts(c" first-touch ");
    serial64_putdec(uspace64_lazy_faults());
    for (usize k = 0; k < usize(MAPK_N); k++) {
        if (mapk_calls[k] == 0) continue;
        serial64_puts(c" ");
        serial64_puts(mapk_name[k]);
        serial64_puts(c":");
        serial64_putdec(mapk_calls[k]);
        serial64_puts(c":");
        serial64_putdec(mapk_pages[k]);
        serial64_puts(c":");
        serial64_putdec(mapk_pages[k] != 0 ? mapk_cycles[k] / mapk_pages[k] : 0);
        serial64_puts(c"(");
        serial64_putdec(pct(mapk_cycles[k], elapsed));
        serial64_puts(c"%)");
    }
    serial64_puts(c"\n");
}

// Who made the calls and which ones: the end-of-run profile.
extern "C" void syscall64_report_calls() {
    unsafe {
        u64 total = 0;

        for (usize i = 0; i < usize(PROC64_MAX); i++) total = total +% calls_by_slot[i];
        if (total == 0) return;

        serial64_puts(c"NOVARIS64: [calls] ");
        serial64_putdec(total);
        serial64_puts(c" total, by pid:");
        for (usize i = 0; i < usize(PROC64_MAX); i++) {
            if (calls_by_slot[i] == 0) continue;
            serial64_puts(c" ");
            serial64_putdec(from_int(pid_of_slot[i]));
            serial64_puts(c"=");
            serial64_putdec(calls_by_slot[i]);
            serial64_puts(c"(");
            serial64_putdec(calls_by_slot[i] *% 100 / total);
            serial64_puts(c"%)");
        }
        serial64_puts(c"\n");

        serial64_puts(c"NOVARIS64: [calls] busiest syscalls:");
        for (c_int k = 0; k < 5; k++) {
            c_int best = -1;
            u64 bestn = 0;
            if (k == 0) {
                for (usize i = 0; i < 512; i++) busiest_taken[i] = 0;
            }
            for (c_int i = 0; i < 512; i++) {
                if (busiest_taken[usize(i)] != 0 || calls_by_nr[usize(i)] <= bestn) continue;
                bestn = calls_by_nr[usize(i)];
                best = i;
            }
            if (best < 0) break;
            busiest_taken[usize(best)] = 1;
            serial64_puts(c" ");
            serial64_putdec(from_int(best));
            serial64_puts(c"x");
            serial64_putdec(bestn);
        }
        serial64_puts(c"\n");

        report_cycles(tsc64() - calls_reset_tsc);
    }
}

extern "C" u64 syscall64_last_arg() { unsafe { return last_arg; } }
extern "C" u64 syscall64_exit_code() { unsafe { return exit_code; } }
extern "C" {
    @noreturn void enter_user_mode64_abort(); // syscall64.s
    @noreturn void sched64_resume(const registers64_t* regs);
    @noreturn void smp64_ap_idle();
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    c_int elf64_interp(const c_void* image, u64 size, c_char* buf, u64 n);
    c_int elf64_load_at(const c_void* image, u64 size, vmspace64_t* space, u64 bias, elf64_info_t* out);
    c_int fb64_ready();
    c_int inet64_accept(c_int s);
    c_int inet64_accept_ready(c_int s);
    c_int inet64_bind(c_int s, u32 ip, u16 port);
    c_int inet64_card_up();
    c_int inet64_connect(c_int s, u32 ip, u16 port);
    c_int inet64_connecting(c_int s);
    c_int inet64_dgram_ready(c_int s);
    c_int inet64_ifconf(u8* buf, c_int len);
    c_int inet64_ifreq(u64 cmd, u8* ifr);
    c_int inet64_is_listening(c_int s);
    c_int inet64_listen(c_int s);
    c_int inet64_local(c_int s, u32* ip, u16* port);
    c_int inet64_peer(c_int s, u32* ip, u16* port);
    c_int inet64_proc_dev(c_char* out);
    c_int inet64_proc_route(c_char* out);
    c_int inet64_rx(c_int s);
    c_int inet64_shutdown(c_int s, c_int how);
    c_int inet64_socket(c_int type);
    c_int inet64_stalled(u64 ticks);
    c_int inet64_take_error(c_int s);
    c_int inet64_tx(c_int s);
    c_int inet64_type(c_int s);
    c_int inet64_watched(c_int s);
    c_int kstrcmp(const c_char* a, const c_char* b);
    c_int paging64_translate(u64 virt, u64* phys_out);
    c_int pipe64_create();
    c_int pipe64_inflight(c_int p);
    c_int pipe64_readers(c_int p);
    c_int pipe64_writers(c_int p);
    c_int pmm64_take_user_oom();
    c_int proc64_current_pid();
    c_int proc64_current_slot();
    c_int proc64_fork_from(c_int pid);
    c_int proc64_has_child(c_int pid, c_int want);
    c_int proc64_reap_child_pid(c_int parent, c_int want, c_int* status);
    c_int proc64_reaped_signal();
    c_int proc64_slot_of(c_int pid);
    c_int ramfs64_child(c_int dir, u64 index, c_int* out_node);
    c_int ramfs64_create(const c_char* path, c_int is_dir);
    c_int ramfs64_device(c_int node);
    c_int ramfs64_is_dir(c_int node);
    c_int ramfs64_is_link(c_int node);
    c_int ramfs64_lookup(const c_char* path);
    c_int ramfs64_lookup_nofollow(const c_char* path);
    c_int ramfs64_mkdirp(const c_char* path);
    c_int ramfs64_parent(c_int node);
    c_int ramfs64_path(c_int node, c_char* out, u64 size);
    c_int ramfs64_rename(const c_char* oldpath, const c_char* newpath);
    c_int ramfs64_resize(c_int node, u64 len);
    c_int ramfs64_rmdir(const c_char* path);
    c_int ramfs64_set_device(c_int node, c_int device);
    c_int ramfs64_symlink(const c_char* path, const c_char* target);
    c_int ramfs64_truncate(c_int node);
    c_int ramfs64_unlink(const c_char* path);
    c_int sched64_add_frame(const registers64_t* regs, const vmspace64_t* space, u64 fs_base);
    c_int sched64_add_frame_for(const registers64_t* regs, const vmspace64_t* space, u64 fs_base, c_int pid);
    c_int sched64_block_current(const registers64_t* regs, u64 addr, u64 wake_rax, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base);
    c_int sched64_block_until(const registers64_t* regs, u64 addr, u64 wake_rax, u64 deadline, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base);
    c_int sched64_block_until_ex(const registers64_t* regs, u64 addr, u64 wake_rax, u64 timeout_rax, u64 deadline, u32 bits, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base);
    c_int sched64_blocked_pid(c_int i);
    c_int sched64_current();
    c_int sched64_exit_current(registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base);
    c_int sched64_exit_process(c_int pid, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base);
    c_int sched64_pid_tasks(c_int pid);
    c_int sched64_remove_pid(c_int pid);
    c_int sched64_space_in_use(u64 pml4_phys);
    c_int sched64_task_peek(c_int i, c_int* pid, u64* wait, u64* gs, u64* rsp, vmspace64_t* space);
    c_int sched64_task_pid(c_int tid);
    c_int sched64_wake(u64 addr, c_int max);
    c_int sched64_wake_futex(u64 addr, c_int max, u32 bits, c_int pid);
    c_int sched64_wake_pid(c_int pid);
    c_int sched64_wake_tid(c_int tid);
    c_int sched64_yield_current(const registers64_t* regs, registers64_t* out_regs, vmspace64_t* out_space, u64* out_fs_base);
    c_int signal64_deliver_from(c_int sig, registers64_t* r, c_int code, c_int pid);
    c_int signal64_disposition(c_int pid, c_int sig);
    c_int signal64_has_pending(c_int pid);
    c_int signal64_has_pending_task(c_int tid);
    c_int signal64_pending_in_set(u64 user_set);
    c_int signal64_pop_mask();
    c_int signal64_raise(c_int pid, c_int sig);
    c_int signal64_raise_task(c_int tid, c_int sig);
    c_int signal64_sigprocmask(c_int how, const u64* set, u64* oldset, u64 setsize);
    c_int signal64_sigreturn(u64 user_rsp, registers64_t* out);
    c_int signal64_take_in_set(u64 user_set, c_int* to_thread, c_int* sender);
    c_int signal64_take_pending(c_int pid);
    c_int signal64_take_pending_task(c_int tid);
    c_int smp64_this();
    c_int sock64_accept(c_int s, c_int* out_rx, c_int* out_tx);
    c_int sock64_bind(c_int s, c_int node);
    c_int sock64_connect(c_int s, c_int listener, c_int* out_rx, c_int* out_tx);
    c_int sock64_create();
    c_int sock64_listen(c_int s, c_int backlog);
    c_int sock64_listener_for_node(c_int node);
    c_int sock64_pending(c_int s);
    c_int sock64_state(c_int s);
    c_int uspace64_back_in(c_int pid, u64 va, c_int write);
    c_int uspace64_fault(u64 va, c_int write);
    c_int vmspace64_clone_cow(u64 src_pml4, vmspace64_t* dst);
    c_int vmspace64_create(vmspace64_t* vs);
    c_int vmspace64_map(vmspace64_t* vs, u64 virt, u64 phys, u64 flags);
    c_int vmspace64_write_u32(vmspace64_t* vs, u64 va, u32 value);
    const c_char* ramfs64_name(c_int node);
    const c_char* ramfs64_readlink(c_int node);
    const c_void* ramfs64_data(c_int node);
    const u64* ramfs64_frames(c_int node, u64 bytes, u64* out_n);
    const u64* wmdev64_frames(c_int win, u64* nframes, u64* bytes);
    const u8* inet64_mac();
    const vmspace64_t* sched64_current_space();
    i64 inet64_recvfrom(c_int s, c_void* buf, u64 n, c_int peek, u32* ip, u16* port);
    i64 inet64_sendto(c_int s, const c_void* buf, u64 n, u32 ip, u16 port);
    i64 pipe64_peek(c_int p, c_void* buf, u64 n);
    i64 pipe64_read(c_int p, c_void* buf, u64 n);
    i64 pipe64_write(c_int p, const c_void* buf, u64 n);
    i64 ramfs64_read(c_int node, u64 offset, c_void* buf, u64 len);
    i64 ramfs64_write(c_int node, u64 offset, const c_void* buf, u64 len);
    proc64_t* proc64_current();
    proc64_t* proc64_get(c_int pid);
    static const u64 syscall64_entry_table; // syscall64.s: one per CPU
    static u64 saved_user_rsp; // syscall64.s
    u32 fb64_bpp();
    u32 fb64_height();
    u32 fb64_pitch();
    u32 fb64_width();
    u32 inet64_ip();
    u32 inet64_netmask();
    u32 ramfs64_mode(c_int node);
    u32 uspace64_resv_peak();
    u64 clock64_ticks();
    u64 fb64_bytes();
    u64 fb64_phys();
    u64 input64_read(c_int device, c_void* buf, u64 len);
    u64 pipe64_available(c_int p);
    u64 pipe64_space(c_int p);
    u64 pmm64_alloc_frame();
    u64 pmm64_free_frames();
    u64 pmm64_total_frames();
    u64 proc64_count();
    u64 ramfs64_count();
    u64 ramfs64_size(c_int node);
    u64 sched64_blocked_on(c_int i);
    u64 signal64_blocked(c_int tid);
    u64 signal64_pending_set(c_int pid);
    u64 signal64_pending_set_task(c_int tid);
    u64 signal64_sigpending();
    u64 sock64_wait_key(c_int s);
    u64 uspace64_brk(u64 addr);
    u64 uspace64_build_stack(vmspace64_t* space, u64 stack_top, u64 stack_pages, const c_char** argv, const elf64_info_t* elf, u64 interp_base, const c_char** envp);
    u64 uspace64_lazy_faults();
    u64 uspace64_map_frames(u64 addr, c_int fixed, const u64* frames, u64 n, u64 prot);
    u64 uspace64_map_frames_cow(u64 addr, c_int fixed, const u64* frames, u64 n, u64 prot);
    u64 uspace64_map_phys(u64 length, u64 phys, u64 prot);
    u64 uspace64_mmap(u64 addr, u64 length, u64 prot, u64 flags);
    u64 uspace64_munmap(u64 addr, u64 length);
    u64 uspace64_resv_spilled();
    u64 vmspace64_current_phys();
    u64 vmspace64_user_frame(vmspace64_t* vs, u64 va, c_int write);
    u64 win32_64_call(u64 number, u64 a1, u64 a2, u64 a3, u64 a4);
    usize kstrlen(const c_char* s);
    void clock64_now(u64* sec, u64* nsec);
    void clock64_realtime(u64* sec, u64* nsec);
    void inet64_note_poll(c_int s, c_int pid, c_int want_out, c_int gave_out);
    void inet64_poll();
    void inet64_ref(c_int s);
    void inet64_unref(c_int s);
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    void pipe64_ref(c_int p, c_int reader, c_int writer);
    void pipe64_unref(c_int p, c_int reader, c_int writer);
    void pmm64_watch_frame(u64 phys);
    void proc64_exit(c_int pid, c_int status);
    void proc64_exit_signalled(c_int pid, c_int sig);
    void proc64_set_current(c_int pid);
    void ramfs64_ref_node(c_int node);
    void ramfs64_set_mode(c_int node, u32 mode);
    void ramfs64_unref_node(c_int node);
    void sched64_dump_blocked();
    void sched64_set_current_space(const vmspace64_t* space);
    void sched64_signal_restart(u64 nr);
    void serial64_putc(c_char c);
    void serial64_putdec(u64 v);
    void serial64_puthex(u64 v);
    void serial64_puts(const c_char* s);
    void signal64_exec();
    void signal64_fork(c_int parent_pid, c_int child_pid);
    void signal64_last_taken(c_int* code, c_int* pid);
    void signal64_push_mask(u64 user_set);
    void signal64_task_inherit_altstack(c_int tid, c_int from_tid);
    void signal64_task_start(c_int tid, c_int from_tid);
    void smp64_enter();
    void smp64_exit();
    void sock64_destroy(c_int s);
    void syscall64_entry(); // syscall64.s
    void uspace64_discard(u64 addr, u64 length);
    void uspace64_protect(u64 addr, u64 length, u64 prot);
    void vmspace64_destroy(vmspace64_t* vs);
    void vmspace64_switch(const vmspace64_t* vs);
    void wmdev64_close(c_int win);
    void wmdev64_ref(c_int win);
}
