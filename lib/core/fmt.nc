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
public constexpr u8 USER = 8; // a value whose type implements Display (D-085), or an optional or result (D-089)
public constexpr u8 POINTER = 9; // a raw pointer's address in u, written 0x and hexadecimal (D-089)

// Arg.align (D-085): how a value shorter than Arg.width is padded with
// Arg.fill. DEFAULT is RIGHT for numbers and LEFT for the rest; ZERO pads
// a number with zeros after its sign.
public constexpr u8 DEFAULT = 0;
public constexpr u8 LEFT = 1;
public constexpr u8 RIGHT = 2;
public constexpr u8 CENTER = 3;
public constexpr u8 ZERO = 4;

// The most digits after a float's point (D-089).
public constexpr usize MAX_PRECISION = 18;

// One literal piece of a format string and the argument after it. Width
// and precision come before the value, so that `{:*}` and `{:.*}`
// arguments are evaluated before it, in the order they are written.
public struct Arg<'a> {
    public str<'a> lit;
    public u8 kind;
    public u8 radix;  // 10, 16 or 2 for integers
    public bool upper; // hexadecimal digits A-F
    public usize width;  // 0: no padding
    public u8 align;
    public u8 fill;   // an ASCII byte; 0 means ' '
    public bool has_prec; // FLOAT: prec digits after the point, else 6
    public usize prec;
    public i64 i;
    public u64 u;
    public i128 wi; // SIGNED128
    public u128 wu; // UNSIGNED128
    public f64 f;
    public bool b;
    public str<'a> s;
    public const u8* obj;                       // USER: the value
    public optional<void fn(const u8*, Out*)> show; // USER: show::<T>
}

// At most 16 arguments: 17 pieces, the last without an argument.
public constexpr usize MAX_ARGS = 16;
public struct Args<'a> {
    public Arg<'a>[17] pieces;
    public usize n;
}

public interface Write { void write_str(Self& self, str s); }

// Any Write sink behind one type, for Display implementations (D-085).
public struct Out { u8* sink; void fn(u8*, str) put; }
impl Write for Out {
    void write_str(Self& self, str s) { self->put(self->sink, s); }
}
void put_to<W: Write>(u8* sink, str s) {
    unsafe {
        W& w = &mut *ptr_cast_mut::<W*>(sink);
        w->write_str(s);
    }
}

// How a user type formats with `{}` (D-085):
//     impl fmt.Display for Point {
//         void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "({}, {})", self->x, self->y); }
//     }
public interface Display { void fmt(const Self& self, Out& out); }

// Called through Arg.show for a USER argument of type T.
public void show<T: Display>(const u8* obj, Out* o) {
    unsafe {
        const T& v = &*ptr_cast::<const T*>(obj);
        v->fmt(&mut *o);
    }
}

// Called through Arg.show for an optional or a result (D-089): `none`,
// `some(v)`, `ok(v)`, `err(e)`.
public void show_opt<T: Format>(const u8* obj, Out* o) {
    unsafe {
        const optional<T>& v = &*ptr_cast::<const optional<T>*>(obj);
        Out& out = &mut *o;
        if ((*v).as_ref() is some(x)) { put(out, "some({})", x); } else { out->write_str("none"); }
    }
}

public void show_res<T: Format, E: Format>(const u8* obj, Out* o) {
    unsafe {
        const result<T, E>& v = &*ptr_cast::<const result<T, E>*>(obj);
        Out& out = &mut *o;
        auto r = (*v).as_ref();
        if (r is ok(x)) { put(out, "ok({})", x); }
        if (r is err(e)) { put(out, "err({})", e); }
    }
}

// Formatted output into any Write sink (D-090): `fmt.write_to(&mut s, "{}", x)`.
@format public void write_to<W: Write>(W& w, Args args) { write(w, &args); }

// Formatted output into an Out, for Display implementations.
@format public void put(Out& o, Args args) { write(o, &args); }

bool negative(const Arg& p) {
    return (p->kind == SIGNED && p->i < 0) || (p->kind == SIGNED128 && p->wi < 0) || (p->kind == FLOAT && p->f < 0.0);
}

bool numeric(const Arg& p) { return p->kind == SIGNED || p->kind == UNSIGNED || p->kind == SIGNED128 || p->kind == UNSIGNED128 || p->kind == FLOAT || p->kind == POINTER; }

// What comes before the digits: a sign or 0x.
void write_prefix<W: Write>(W& w, const Arg& p) {
    if (negative(p)) { w->write_str("-"); }
    if (p->kind == POINTER) { w->write_str("0x"); }
}

// The value without its sign.
void write_magnitude<W: Write>(W& w, const Arg& p) {
    if (p->kind == SIGNED) {
        if (p->i < 0) {
            u64 m = u64(-(p->i + 1)) + 1; // |i64 min| fits in u64
            write_u64(w, m, p->radix, p->upper);
        } else {
            write_u64(w, u64(p->i), p->radix, p->upper);
        }
    } else if (p->kind == UNSIGNED) {
        write_u64(w, p->u, p->radix, p->upper);
    } else if (p->kind == POINTER) {
        write_u64(w, p->u, 16, false);
    } else if (p->kind == SIGNED128) {
        if (p->wi < 0) {
            write_u128(w, u128(-(p->wi + 1)) + 1, p->radix, p->upper);
        } else {
            write_u128(w, u128(p->wi), p->radix, p->upper);
        }
    } else if (p->kind == UNSIGNED128) {
        write_u128(w, p->wu, p->radix, p->upper);
    } else if (p->kind == FLOAT) {
        usize prec = p->has_prec ? p->prec : 6;
        write_f64_prec(w, p->f < 0.0 ? -p->f : p->f, prec);
    } else if (p->kind == BOOL) {
        w->write_str(p->b ? "true" : "false");
    } else if (p->kind == STR) {
        w->write_str(p->s);
    } else if (p->kind == USER) {
        W* wp = w;
        u8* sink = null;
        unsafe { sink = ptr_cast_mut::<u8*>(wp); }
        Out o = {sink, put_to::<W>};
        Out* op = &mut o;
        if (p->show is some(f)) { f(p->obj, op); }
    }
}

void write_value<W: Write>(W& w, const Arg& p) {
    write_prefix(w, p);
    write_magnitude(w, p);
}

void pad<W: Write>(W& w, u8 fill, usize n) {
    u8[1] one = {fill == 0 ? 32 : fill};
    for (usize i = 0; i < n; i++) { w->write_str(&one); }
}

// One argument, padded to its width.
void write_arg<W: Write>(W& w, const Arg& p) {
    if (p->width == 0) {
        write_value(w, p);
        return;
    }
    Counter c = {0};
    write_value(&mut c, p);
    usize width = p->width;
    usize gap = c.n < width ? width - c.n : 0;
    u8 align = p->align;
    if (align == DEFAULT) { align = numeric(p) ? RIGHT : LEFT; }
    if (align == ZERO && !numeric(p)) { align = RIGHT; }
    if (align == ZERO) {
        write_prefix(w, p);
        pad(w, 48, gap);
        write_magnitude(w, p);
    } else if (align == LEFT) {
        write_value(w, p);
        pad(w, p->fill, gap);
    } else if (align == RIGHT) {
        pad(w, p->fill, gap);
        write_value(w, p);
    } else {
        pad(w, p->fill, gap / 2);
        write_value(w, p);
        pad(w, p->fill, gap - gap / 2);
    }
}

public void write<W: Write>(W& w, const Args& a) {
    for (usize k = 0; k < a->n; k++) {
        const Arg& p = &a->pieces[k];
        if (p->lit.len > 0) { w->write_str(p->lit); }
        if (p->kind != NONE) { write_arg(w, p); }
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
public void write_f64<W: Write>(W& w, f64 v) { write_f64_prec(w, v, 6); }

// Fixed notation with prec decimals (at most MAX_PRECISION; none and no
// point for 0), rounded to nearest; nan and inf by name (D-089).
public void write_f64_prec<W: Write>(W& w, f64 v, usize prec) {
    if (v != v) { w->write_str("nan"); return; }
    if (v < 0.0) { w->write_str("-"); v = -v; }
    if (v >= 18446744073709551615.0) { w->write_str("inf"); return; }
    if (prec > MAX_PRECISION) { prec = MAX_PRECISION; }
    u64 scale = 1;
    for (usize k = 0; k < prec; k++) { scale = scale * 10; }
    u64 whole = u64(v);
    f64 frac = v - f64(whole);
    u64 part = u64(frac * f64(scale) + 0.5);
    if (part >= scale) { whole = whole + 1; part = part - scale; }
    write_u64(w, whole, 10, false);
    if (prec == 0) { return; }
    w->write_str(".");
    u8[18] digits = {};
    for (usize k = 0; k < prec; k++) {
        digits[prec - 1 - k] = u8(part % 10) + 48;
        part = part / 10;
    }
    str all = &digits;
    w->write_str(all.sub(0, prec));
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
