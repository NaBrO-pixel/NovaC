// core.ffi (D-045, D-090): C interoperability. The C types (`c_int`,
// `c_char`, `c_long`, `c_void`, ...) are predeclared in every module and
// can also be written `ffi.c_int` after `import core.ffi;`. This module adds
// conversions between C strings and `str`.
@mode(controlled) module core.ffi;

// The bytes of the NUL-terminated string at s, without the NUL.
// The caller guarantees that s points to one.
public unsafe usize strlen(const c_char* s) {
    usize n = 0;
    while (s[n] != c_char(0)) { n++; }
    return n;
}

// The NUL-terminated string at s as a str, without the NUL. The caller
// guarantees that s points to one that lives, unchanged, for as long as
// the result is used (argv entries and string literals do).
public unsafe str<'static> to_str(const c_char* s) {
    return slice_from_raw(ptr_cast::<const u8*>(s), strlen(s));
}

// s with a NUL after it in buf, for a C function taking a `const c_char*`;
// none when buf is too small or s contains a NUL. The result points into buf.
public optional<const c_char*> to_cstr(str s, slice<u8> buf) {
    if (s.len + 1 > buf.len) { return none; }
    for (usize i = 0; i < s.len; i++) {
        if (s[i] == 0) { return none; }
        buf[i] = s[i];
    }
    buf[s.len] = 0;
    return some(ptr_cast::<const c_char*>(buf.as_ptr()));
}
