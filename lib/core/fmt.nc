// core.fmt (D-021, D-066): formatting without a heap or an OS. A call of a
// function marked @format checks its format string at compile time and
// passes the pieces as an Args value; `write` renders them into any sink
// that implements Write.
@mode(controlled) module core.fmt;

// What an argument holds (Arg.kind).
public constexpr u8 NONE = 0;
public constexpr u8 SIGNED = 1;
public constexpr u8 UNSIGNED = 2;
public constexpr u8 FLOAT = 3;
public constexpr u8 BOOL = 4;
public constexpr u8 STR = 5;
public constexpr u8 SIGNED128 = 6;
public constexpr u8 UNSIGNED128 = 7;

// One literal piece of a format string and the argument after it.
public struct Arg<'a> {
    public str<'a> lit;
    public u8 kind;
    public u8 radix;  // 10, 16 or 2 for integers
    public bool upper; // hexadecimal digits A-F
    public i64 i;
    public u64 u;
    public i128 wi; // SIGNED128
    public u128 wu; // UNSIGNED128
    public f64 f;
    public bool b;
    public str<'a> s;
}

// At most 16 arguments: 17 pieces, the last without an argument.
public constexpr usize MAX_ARGS = 16;
public struct Args<'a> {
    public Arg<'a>[17] pieces;
    public usize n;
}

public interface Write { void write_str(Self& self, str s); }

public void write<W: Write>(W& w, const Args& a) {
    for (usize k = 0; k < a->n; k++) {
        const Arg& p = &a->pieces[k];
        if (p->lit.len > 0) { w->write_str(p->lit); }
        if (p->kind == SIGNED) {
            if (p->i < 0) {
                w->write_str("-");
                u64 m = u64(-(p->i + 1)) + 1; // |i64 min| fits in u64
                write_u64(w, m, p->radix, p->upper);
            } else {
                write_u64(w, u64(p->i), p->radix, p->upper);
            }
        } else if (p->kind == UNSIGNED) {
            write_u64(w, p->u, p->radix, p->upper);
        } else if (p->kind == SIGNED128) {
            if (p->wi < 0) {
                w->write_str("-");
                write_u128(w, u128(-(p->wi + 1)) + 1, p->radix, p->upper);
            } else {
                write_u128(w, u128(p->wi), p->radix, p->upper);
            }
        } else if (p->kind == UNSIGNED128) {
            write_u128(w, p->wu, p->radix, p->upper);
        } else if (p->kind == FLOAT) {
            write_f64(w, p->f);
        } else if (p->kind == BOOL) {
            w->write_str(p->b ? "true" : "false");
        } else if (p->kind == STR) {
            w->write_str(p->s);
        }
    }
}

public void write_u64<W: Write>(W& w, u64 v, u8 radix, bool upper) {
    u8[64] buf = {};
    usize at = 64;
    u64 r = u64(radix);
    if (r < 2) { r = 10; }
    do {
        u64 d = v % r;
        at = at - 1;
        buf[at] = d < 10 ? u8(d) + 48 : u8(d - 10) + (upper ? 65 : 97);
        v = v / r;
    } while (v != 0);
    str whole = &buf;
    w->write_str(whole.sub(at, 64));
}

// 128-bit digits by long division in 32-bit limbs: only u64 division, so
// no 128-bit division routine (__udivti3) is needed, which freestanding and
// kernel links lack (D-076).
public void write_u128<W: Write>(W& w, u128 v, u8 radix, bool upper) {
    u8[128] buf = {};
    usize at = 128;
    u64 r = u64(radix);
    if (r < 2) { r = 10; }
    do {
        u128 q = 0;
        u64 rem = 0;
        for (u32 s = 128; s > 0; s = s - 32) {
            u64 cur = (rem << 32) | u64((v >> (s - 32)) & 0xffffffff);
            q = q | (u128(cur / r) << (s - 32));
            rem = cur % r;
        }
        at = at - 1;
        buf[at] = rem < 10 ? u8(rem) + 48 : u8(rem - 10) + (upper ? 65 : 97);
        v = q;
    } while (v != 0);
    str whole = &buf;
    w->write_str(whole.sub(at, 128));
}

// Fixed notation with six decimals, rounded to nearest; nan and inf by name.
public void write_f64<W: Write>(W& w, f64 v) {
    if (v != v) { w->write_str("nan"); return; }
    if (v < 0.0) { w->write_str("-"); v = -v; }
    if (v > 18446744073709551615.0) { w->write_str("inf"); return; }
    u64 whole = u64(v);
    f64 frac = v - f64(whole);
    u64 micros = u64(frac * 1000000.0 + 0.5);
    if (micros >= 1000000) { whole = whole + 1; micros = micros - 1000000; }
    write_u64(w, whole, 10, false);
    w->write_str(".");
    u8[6] digits = {};
    for (usize k = 0; k < 6; k++) {
        digits[5 - k] = u8(micros % 10) + 48;
        micros = micros / 10;
    }
    w->write_str(&digits);
}

// Formatting into a caller's buffer, for freestanding code: the bytes
// written (the output is cut at the buffer's end; `formatted_len` gives
// the length it needs). The sink holds the buffer as a raw pointer: type
// arguments holding references are planned (F-510).
struct SliceSink { u8* out; usize cap; usize len; }
impl Write for SliceSink {
    void write_str(Self& self, str s) {
        for (usize i = 0; i < s.len && self->len < self->cap; i++) {
            unsafe { self->out[self->len] = s[i]; }
            self->len = self->len + 1;
        }
    }
}

@format public usize format(slice<u8> buf, Args args) {
    SliceSink sink = {buf.as_ptr(), buf.len, 0};
    write(&mut sink, &args);
    return sink.len;
}

struct Counter { usize n; }
impl Write for Counter {
    void write_str(Self& self, str s) { self->n = self->n + s.len; }
}

@format public usize formatted_len(Args args) {
    Counter c = {0};
    write(&mut c, &args);
    return c.n;
}
