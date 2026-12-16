// A freestanding program (F-600, D-068): no C library, no start files.
// `_start` is a @naked stub that aligns the stack and calls `bare_main`;
// memcpy and memset, which LLVM may call for aggregate copies, are the
// program's own (NOVAC_ABI.md §9); the panic handler is its own too. It
// makes Linux system calls itself, so qemu-user (or x86-64 Linux) runs it.
@mode(kernel) module bare;

@cfg(target.arch == "x86_64") @naked @export("_start") extern "C" void start() {
    asm("xorl %%ebp, %%ebp\n andq $-16, %%rsp\n call bare_main\n ud2");
}
@cfg(target.arch == "aarch64") @naked @export("_start") extern "C" void start() {
    asm("mov x29, xzr\n bl bare_main\n brk #0");
}
@cfg(target.arch == "riscv64") @naked @export("_start") extern "C" void start() {
    asm(".option push\n .option norelax\n la gp, __global_pointer$\n .option pop\n call bare_main\n unimp");
}

// syscall(n, a, buf, len): exit uses n and a, write all four.
@cfg(target.arch == "x86_64") unsafe i64 syscall(i64 n, i64 a, const u8* buf, i64 len) {
    i64 r = n;
    asm volatile("syscall" : "+a"(r) : "D"(a), "S"(buf), "d"(len) : "rcx", "r11", "memory");
    return r;
}
@cfg(target.arch == "aarch64") unsafe i64 syscall(i64 n, i64 a, const u8* buf, i64 len) {
    i64 r = a;
    asm volatile("svc #0" : "+{x0}"(r) : "{x8}"(n), "{x1}"(buf), "{x2}"(len) : "memory");
    return r;
}
@cfg(target.arch == "riscv64") unsafe i64 syscall(i64 n, i64 a, const u8* buf, i64 len) {
    i64 r = a;
    asm volatile("ecall" : "+{a0}"(r) : "{a7}"(n), "{a1}"(buf), "{a2}"(len) : "memory");
    return r;
}
@cfg(target.arch == "x86_64") constexpr i64 SYS_WRITE = 1;
@cfg(target.arch == "x86_64") constexpr i64 SYS_EXIT = 60;
@cfg(target.arch != "x86_64") constexpr i64 SYS_WRITE = 64;
@cfg(target.arch != "x86_64") constexpr i64 SYS_EXIT = 93;

@export("memcpy") extern "C" c_void* memcpy(c_void* d, const c_void* s, usize n) {
    unsafe {
        u8* dp = ptr_cast::<u8*>(d);
        const u8* sp = ptr_cast::<const u8*>(s);
        for (usize i = 0; i < n; i++) dp[i] = sp[i];
    }
    return d;
}
@export("memset") extern "C" c_void* memset(c_void* d, c_int v, usize n) {
    unsafe {
        u8* dp = ptr_cast::<u8*>(d);
        for (usize i = 0; i < n; i++) dp[i] = truncate::<u8>(v);
    }
    return d;
}

@noreturn void exit(i64 code) {
    unsafe { syscall(SYS_EXIT, code, null, 0); }
    while (true) { }
}
@panic_handler void on_panic(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) {
    exit(101);
}

// -DPANIC=true divides by zero: the program's panic handler exits with 101.
@config constexpr bool PANIC = false;
static i64 zero = 0;

struct Point { i64 x; i64 y; i64 z; i64 w; i64[8] v; }
static u8[16] text = {102, 114, 101, 101, 115, 116, 97, 110, 100, 105, 110, 103, 32, 111, 107, 10};

i64 sum(Point p) { i64 t = p.x + p.y + p.z + p.w; for (usize i = 0; i < 8; i++) t += p.v[i]; return t; }

@export("bare_main") extern "C" void bare_main() {
    Point a = {1, 2, 3, 4, {5, 6, 7, 8, 9, 10, 11, 12}};
    Point b = a;          // an aggregate copy: memcpy or inline moves
    b.v[7] = 0;
    unsafe { syscall(SYS_WRITE, 1, &text[0], 16); }
    i64 d = 1;
    if (PANIC) unsafe { d = zero; }
    exit((sum(a) - sum(b)) / d); // 12
}
