// core.mem (F-507, D-087): moving values in and out of places, and byte
// operations on slices. No heap, no OS: usable everywhere.
//
//     import core.mem;
//     mem.swap(&mut a, &mut b);
//     Buf old = mem.replace(&mut slot, Buf.empty());
//     mem.copy(&mut dst, src);   // dst.len >= src.len, else panic
@mode(controlled) module core.mem;

// Exchanges the values of a and b; neither is dropped.
public void swap<T>(T& a, T& b) {
    T* pa = a;
    T* pb = b;
    unsafe {
        T t = ptr_read::<T>(pa);
        ptr_write::<T>(pa, ptr_read::<T>(pb));
        ptr_write::<T>(pb, t);
    }
}

// Puts v in dst and returns the value that was there (not dropped).
public T replace<T>(T& dst, T v) {
    T* p = dst;
    unsafe {
        T old = ptr_read::<T>(p);
        ptr_write::<T>(p, v);
        return old;
    }
}

// Drops v now, rather than at the end of its scope.
public void drop<T>(T v) {}

// Copies src into the start of dst. Panics if dst is shorter.
public void copy(slice<u8> dst, slice<const u8> src) {
    if (dst.len < src.len) { panic("mem.copy: destination too short"); }
    for (usize i = 0; i < src.len; i++) { dst[i] = src[i]; }
}

// Sets every byte of dst to b.
public void fill(slice<u8> dst, u8 b) {
    for (usize i = 0; i < dst.len; i++) { dst[i] = b; }
}

// Whether a and b have the same length and bytes.
public bool equal(slice<const u8> a, slice<const u8> b) {
    if (a.len != b.len) { return false; }
    for (usize i = 0; i < a.len; i++) {
        if (a[i] != b[i]) { return false; }
    }
    return true;
}

// The smallest multiple of align (a power of two) that is >= n.
public usize align_up(usize n, usize align) {
    if (align == 0 || (align & (align - 1)) != 0) { panic("mem.align_up: alignment is not a power of two"); }
    return (n + align - 1) & ~(align - 1);
}
