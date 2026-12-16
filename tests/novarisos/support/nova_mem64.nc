// nova_mem64.nc - memcpy, memmove, memset and memcmp for the NovarisOS
// kernel. LLVM requires these four to exist even in freestanding code: it
// may turn an aggregate copy or a zero fill into a call to one (as GCC
// may). The C kernel defines none of them, so the NovaC objects bring
// their own. String instructions, not loops, so that the optimiser cannot
// turn a body back into a call to itself; the kernel runs with the
// direction flag clear, as the System V ABI requires at every call.
@mode(kernel) module nova_mem64;

extern "C" c_void* memcpy(c_void* dst, const c_void* src, usize n) {
    unsafe {
        u64 d = u64(addr(dst));
        u64 s = u64(addr(src));
        u64 c = u64(n);
        asm volatile ("rep movsb" : "+D"(d), "+S"(s), "+c"(c) : : "memory");
    }
    return dst;
}

extern "C" c_void* memmove(c_void* dst, const c_void* src, usize n) {
    unsafe {
        u64 d = u64(addr(dst));
        u64 s = u64(addr(src));
        u64 c = u64(n);
        if (c == 0 || d == s) return dst;
        if (d < s || d >= s + c) {
            asm volatile ("rep movsb" : "+D"(d), "+S"(s), "+c"(c) : : "memory");
        } else {
            // Overlapping with the destination above: copy from the end.
            d = d + c - 1;
            s = s + c - 1;
            asm volatile ("std; rep movsb; cld" : "+D"(d), "+S"(s), "+c"(c) : : "memory", "cc");
        }
    }
    return dst;
}

extern "C" c_void* memset(c_void* dst, c_int value, usize n) {
    unsafe {
        u64 d = u64(addr(dst));
        u64 c = u64(n);
        u8 v = truncate::<u8>(bitcast::<u32>(value));
        asm volatile ("rep stosb" : "+D"(d), "+c"(c) : "a"(v) : "memory");
    }
    return dst;
}

extern "C" c_int memcmp(const c_void* a, const c_void* b, usize n) {
    unsafe {
        const u8* p = ptr_cast::<const u8*>(a);
        const u8* q = ptr_cast::<const u8*>(b);
        for (usize i = 0; i < n; i++) {
            if (p[i] != q[i]) return c_int(p[i]) - c_int(q[i]);
        }
    }
    return 0;
}
