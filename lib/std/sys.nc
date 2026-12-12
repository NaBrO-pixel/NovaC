// std.sys (D-021, D-090): the operating-system interface the rest of `std`
// is written over. On Linux and NovarisOS it binds the C library (glibc or
// LibNovaC) through extern "C"; it will bind libNova-Sys once that exists
// (Q-02). Errors are the C library's errno values, which are Linux's.
@mode(controlled) module std.sys;

extern "C" {
    c_void* malloc(usize n);
    c_void* aligned_alloc(usize align, usize n);
    void free(c_void* p);
    @noreturn void exit(c_int status);
    @noreturn void abort();
    c_int open(const c_char* path, c_int flags, ...);
    isize read(c_int fd, c_void* buf, usize n);
    isize write(c_int fd, const c_void* buf, usize n);
    c_int close(c_int fd);
    c_int unlink(const c_char* path);
    c_int clock_gettime(c_int clock, timespec* ts);
    static c_int __novac_argc;          // set by main's wrapper (NOVAC_ABI.md §7)
    static c_char** __novac_argv;
}
@cfg(target.os == "novaris") extern "C" c_int* __novac_errno_location();
@cfg(target.os != "novaris") @link_name("__errno_location") extern "C" c_int* __novac_errno_location();

struct timespec { i64 sec; i64 nsec; }

// open's flags (the same on every supported target).
public constexpr i32 O_RDONLY = 0;
public constexpr i32 O_WRONLY = 1;
public constexpr i32 O_RDWR = 2;
public constexpr i32 O_CREAT = 64;    // 0100
public constexpr i32 O_TRUNC = 512;   // 01000
public constexpr i32 O_APPEND = 1024; // 02000
public constexpr i32 O_CLOEXEC = 524288; // 02000000

// errno values used by std.
public constexpr i32 ENOENT = 2;
public constexpr i32 EINTR = 4;
public constexpr i32 EINVAL = 22;
public constexpr i32 ENAMETOOLONG = 36;

// The thread's last C library error.
public i32 errno() { unsafe { return i32(*__novac_errno_location()); } }

// size bytes aligned to align (a power of two); null when out of memory.
public u8* alloc(usize size, usize align) {
    unsafe {
        c_void* p = align <= 16 ? malloc(size) : aligned_alloc(align, (size + align - 1) & ~(align - 1));
        return ptr_cast::<u8*>(p);
    }
}
// Memory from alloc. The caller guarantees p came from it and is freed once.
public unsafe void dealloc(u8* p) { free(ptr_cast::<c_void*>(p)); }

@noreturn public void exit_process(i32 code) { unsafe { exit(c_int(code)); } }
@noreturn public void abort_process() { unsafe { abort(); } }

// A file descriptor for path (NUL-terminated), or -errno.
public unsafe i32 open_file(const c_char* path, i32 flags, u32 mode) {
    c_int fd = open(path, c_int(flags | O_CLOEXEC), mode);
    return fd < 0 ? -errno() : i32(fd);
}
// Bytes read into or written from buf, or -errno.
public i64 read_fd(i32 fd, slice<u8> buf) {
    unsafe {
        isize n = read(c_int(fd), ptr_cast::<c_void*>(buf.as_ptr()), buf.len);
        return n < 0 ? i64(-errno()) : i64(n);
    }
}
public i64 write_fd(i32 fd, slice<const u8> buf) {
    unsafe {
        isize n = write(c_int(fd), ptr_cast::<const c_void*>(buf.as_ptr()), buf.len);
        return n < 0 ? i64(-errno()) : i64(n);
    }
}
// The caller guarantees it owns fd, which is not used afterwards.
public unsafe i32 close_fd(i32 fd) { return close(c_int(fd)) < 0 ? -errno() : 0; }
public unsafe i32 unlink_file(const c_char* path) { return unlink(path) < 0 ? -errno() : 0; }

// The clock's time in nanoseconds: 0 realtime, 1 monotonic. Panics if
// the clock cannot be read.
public i64 clock_ns(i32 clock) {
    timespec ts = {0, 0};
    timespec* p = &mut ts;
    unsafe {
        if (clock_gettime(c_int(clock), p) != 0) { panic("clock_gettime failed"); }
    }
    return ts.sec * 1000000000 + ts.nsec;
}

// The program's arguments, as main's wrapper received them (none for a
// program whose `main` is `extern "C"`).
public usize arg_count() { unsafe { return __novac_argc < 0 ? 0 : usize(__novac_argc); } }
// Argument i (i < arg_count()).
public unsafe const c_char* arg_at(usize i) { return __novac_argv[i]; }
