// kstring.nc - NovarisOS kernel/kstring.c ported to NovaC: the kernel's
// string and memory routines. The same symbols and behaviour as the C
// file (include/kstring.h); every other kernel file calls these.
//
// Port notes:
// - The C file selects movsq or movsl with `#if defined(__x86_64__)`;
//   this port is for the amd64 kernel only (D-048), so it uses movsq.
// - kstr_to_int's `v * 10 + d` overflows silently in C (undefined
//   behaviour there); here it wraps explicitly with `*%` and `+%`.
@mode(kernel) module kstring;

// A machine word at a time, then the tail (see the C file for why).
extern "C" void kmemcpy(c_void* dst, const c_void* src, usize n) {
    c_void* d = dst;
    const c_void* s = src;
    usize words = n / 8;
    usize rest = n % 8;
    unsafe {
        asm volatile ("cld; rep movsq" : "+D"(d), "+S"(s), "+c"(words) : : "memory");
        asm volatile ("rep movsb" : "+D"(d), "+S"(s), "+c"(rest) : : "memory");
    }
}

extern "C" void kmemmove(c_void* dst, const c_void* src, usize n) {
    unsafe {
        u8* d = ptr_cast::<u8*>(dst);
        const u8* s = ptr_cast::<const u8*>(src);
        if (addr(d) == addr(s) || n == 0) return;
        if (addr(d) < addr(s)) {
            for (usize i = 0; i < n; i++) d[i] = s[i];
        } else {
            for (usize i = n; i > 0; i--) d[i - 1] = s[i - 1];
        }
    }
}

// A word at a time, like kmemcpy: this zeroes every fresh page.
extern "C" void kmemset(c_void* dst, u8 value, usize n) {
    u64 pattern = u64(value) * (~u64(0) / 0xFF);
    c_void* d = dst;
    usize words = n / 8;
    usize rest = n % 8;
    unsafe {
        asm volatile ("cld; rep stosq" : "+D"(d), "+c"(words) : "a"(pattern) : "memory");
        asm volatile ("rep stosb" : "+D"(d), "+c"(rest) : "a"(pattern) : "memory");
    }
}

extern "C" c_int kmemcmp(const c_void* a, const c_void* b, usize n) {
    unsafe {
        const u8* x = ptr_cast::<const u8*>(a);
        const u8* y = ptr_cast::<const u8*>(b);
        for (usize i = 0; i < n; i++) {
            if (x[i] != y[i]) return c_int(x[i]) - c_int(y[i]);
        }
    }
    return 0;
}

extern "C" c_void* kmemchr(const c_void* s, u8 c, usize n) {
    unsafe {
        const u8* p = ptr_cast::<const u8*>(s);
        for (usize i = 0; i < n; i++) {
            if (p[i] == c) return ptr_cast_mut::<c_void*>(p + i);
        }
    }
    return null;
}

extern "C" usize kstrlen(const c_char* s) {
    usize n = 0;
    unsafe { while (s[n] != 0) n++; }
    return n;
}

extern "C" usize kstrnlen(const c_char* s, usize max) {
    usize n = 0;
    unsafe { while (n < max && s[n] != 0) n++; }
    return n;
}

c_int byte(c_char c) { return c_int(bitcast::<u8>(c)); }

extern "C" c_int kstrcmp(const c_char* a, const c_char* b) {
    unsafe {
        while (*a != 0 && *a == *b) {
            a = a + 1;
            b = b + 1;
        }
        return byte(*a) - byte(*b);
    }
}

extern "C" c_int kstrncmp(const c_char* a, const c_char* b, usize n) {
    unsafe {
        for (usize i = 0; i < n; i++) {
            if (a[i] != b[i]) return byte(a[i]) - byte(b[i]);
            if (a[i] == 0) return 0;
        }
    }
    return 0;
}

c_char lower(c_char c) { return c >= 65 && c <= 90 ? c + 32 : c; } // 'A'..'Z'

extern "C" c_int kstrncasecmp(const c_char* a, const c_char* b, usize n) {
    unsafe {
        for (usize i = 0; i < n; i++) {
            c_char ca = lower(a[i]);
            c_char cb = lower(b[i]);
            if (ca != cb) return byte(ca) - byte(cb);
            if (ca == 0) return 0;
        }
    }
    return 0;
}

extern "C" c_int kstricmp(const c_char* a, const c_char* b) {
    unsafe {
        while (*a != 0 && lower(*a) == lower(*b)) {
            a = a + 1;
            b = b + 1;
        }
        return byte(lower(*a)) - byte(lower(*b));
    }
}

extern "C" c_char* kstrcpy(c_char* dst, const c_char* src) {
    unsafe {
        usize i = 0;
        while (true) {
            dst[i] = src[i];
            if (src[i] == 0) break;
            i++;
        }
    }
    return dst;
}

// Bounded copy that always NUL-terminates.
extern "C" c_char* kstrlcpy(c_char* dst, const c_char* src, usize size) {
    if (size == 0) return dst;
    unsafe {
        usize i = 0;
        while (i + 1 < size && src[i] != 0) {
            dst[i] = src[i];
            i++;
        }
        dst[i] = 0;
    }
    return dst;
}

extern "C" c_char* kstrcat(c_char* dst, const c_char* src) {
    unsafe { kstrcpy(dst + kstrlen(dst), src); }
    return dst;
}

extern "C" c_char* kstrchr(const c_char* s, c_char c) {
    unsafe {
        while (true) {
            if (*s == c) return ptr_cast_mut::<c_char*>(s);
            if (*s == 0) return null;
            s = s + 1;
        }
    }
}

extern "C" c_char* kstrrchr(const c_char* s, c_char c) {
    const c_char* found = null;
    unsafe {
        while (true) {
            if (*s == c) found = s;
            if (*s == 0) return ptr_cast_mut::<c_char*>(found);
            s = s + 1;
        }
    }
}

extern "C" c_char* kstrstr(const c_char* haystack, const c_char* needle) {
    unsafe {
        if (*needle == 0) return ptr_cast_mut::<c_char*>(haystack);
        while (*haystack != 0) {
            const c_char* h = haystack;
            const c_char* n = needle;
            while (*h != 0 && *n != 0 && *h == *n) {
                h = h + 1;
                n = n + 1;
            }
            if (*n == 0) return ptr_cast_mut::<c_char*>(haystack);
            haystack = haystack + 1;
        }
    }
    return null;
}

extern "C" c_int kstr_ends_with_ci(const c_char* s, const c_char* suffix) {
    usize ls = kstrlen(s);
    usize lx = kstrlen(suffix);
    if (lx > ls) return 0;
    unsafe { return kstricmp(s + (ls - lx), suffix) == 0 ? 1 : 0; }
}

extern "C" u32 ku32_to_dec(u32 value, c_char* out) {
    c_char[12] tmp = {};
    usize i = 0;
    if (value == 0) {
        tmp[i] = 48; // '0'
        i++;
    }
    while (value > 0) {
        tmp[i] = c_char(48 + value % 10);
        i++;
        value /= 10;
    }
    unsafe {
        for (usize j = 0; j < i; j++) out[j] = tmp[i - 1 - j];
        out[i] = 0;
    }
    return u32(i);
}

extern "C" u32 ku32_to_hex(u32 value, c_char* out, c_int uppercase, c_int width) {
    const c_char* digits = uppercase != 0 ? c"0123456789ABCDEF" : c"0123456789abcdef";
    c_char[9] tmp = {};
    usize i = 0;
    if (value == 0) {
        tmp[i] = 48;
        i++;
    }
    unsafe {
        while (value > 0) {
            tmp[i] = digits[usize(value & 0xF)];
            i++;
            value >>= 4;
        }
        usize pad = width > c_int(i) ? usize(width) - i : 0;
        usize n = 0;
        for (usize j = 0; j < pad; j++) {
            out[n] = 48;
            n++;
        }
        for (usize j = 0; j < i; j++) {
            out[n] = tmp[i - 1 - j];
            n++;
        }
        out[n] = 0;
        return u32(n);
    }
}

// DIV divides EDX:EAX by a 32-bit operand; with hi < divisor the quotient
// fits, so it cannot raise #DE.
extern "C" u32 kdiv_hi_lo(u32 hi, u32 lo, u32 divisor, u32* remainder) {
    u32 quotient = 0;
    u32 rem = 0;
    unsafe {
        asm ("divl %4" : "=a"(quotient), "=d"(rem) : "a"(lo), "d"(hi), "rm"(divisor));
        if (remainder != null) *remainder = rem;
    }
    return quotient;
}

extern "C" u64 kdiv64(u64 value, u32 divisor, u32* remainder) {
    u32 rem = 0;
    // Two chained steps: the high half's remainder is the low step's high word.
    u32 q_hi = kdiv_hi_lo(0, truncate::<u32>(value >> 32), divisor, &mut rem);
    u32 q_lo = kdiv_hi_lo(rem, truncate::<u32>(value), divisor, &mut rem);
    unsafe { if (remainder != null) *remainder = rem; }
    return (u64(q_hi) << 32) | u64(q_lo);
}

extern "C" i32 kstr_to_int(const c_char* s) {
    unsafe {
        while (*s == 32 || *s == 9) s = s + 1; // ' ', '\t'
        bool neg = false;
        if (*s == 45) { // '-'
            neg = true;
            s = s + 1;
        } else if (*s == 43) { // '+'
            s = s + 1;
        }
        i32 v = 0;
        while (*s >= 48 && *s <= 57) {
            v = v *% 10 +% i32(*s - 48);
            s = s + 1;
        }
        return neg ? 0 -% v : v;
    }
}
