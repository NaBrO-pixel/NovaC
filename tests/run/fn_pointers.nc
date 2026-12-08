// Function pointers (D-049): NovaC and C conventions, as parameters, locals,
// statics and struct fields; a C library callback (qsort).
@mode(controlled) module fp;
struct Pair { i64 a; i64 b; i64 c; }
i32 add1(i32 x) { return x + 1; }
i32 dbl(i32 x) { return x * 2; }
Pair mk(i64 v) { Pair p = {v, v + 1, v + 2}; return p; }
extern "C" c_int cmp(const c_void* x, const c_void* y) {
    unsafe {
        c_int a = *ptr_cast::<const c_int*>(x);
        c_int b = *ptr_cast::<const c_int*>(y);
        if (a < b) return -1;
        if (a > b) return 1;
        return 0;
    }
}
extern "C" void qsort(c_void* base, usize n, usize size, @callconv(c) c_int fn(const c_void*, const c_void*) f);
i32 apply(i32 fn(i32) f, i32 x) { return f(x); }
static i32 fn(i32) G = dbl;
static const i32 fn(i32) K = add1;
struct Ops { i32 fn(i32) op; i64 bias; }
static const Ops[2] OPS = {{add1, 10}, {dbl, 20}};
i32 via(const Ops& o, i32 x) { return o->op(x) + i32(o->bias); }
i32 fn(i32) pick(bool d) { if (d) return dbl; return add1; }
i32 main() {
    i32 fn(i32) f = add1;
    if (f(1) != 2) return 1;
    f = dbl;
    if (apply(f, 5) != 10) return 2;
    if (apply(add1, 5) != 6) return 3;
    unsafe { if (G(4) != 8) return 4; }
    Pair fn(i64) m = mk;
    Pair p = m(7);
    if (p.c != 9) return 5;
    if (K(1) != 2 || OPS[1].op(3) != 6 || OPS[0].op(3) != 4) return 8;
    if (pick(true)(10) != 20) return 9;
    Ops o = {add1, 0};
    o.op = dbl;
    if (o.op(2) != 4) return 10;
    if (via(&o, 3) != 6) return 11;
    c_int[4] xs = {4, 1, 3, 2};
    @callconv(c) c_int fn(const c_void*, const c_void*) c = cmp;
    unsafe {
        qsort(ptr_cast::<c_void*>(&mut xs), 4, 4, cmp);
        if (c(ptr_cast::<const c_void*>(&xs[0]), ptr_cast::<const c_void*>(&xs[1])) != -1) return 7;
    }
    if (xs[0] != 1 || xs[3] != 4) return 6;
    // A C callback held as c_void*, which may be null (D-049).
    c_void* raw = null;
    if (raw != null) return 12;
    raw = ptr_cast::<c_void*>(cmp);
    unsafe {
        @callconv(c) c_int fn(const c_void*, const c_void*) back = ptr_cast::<@callconv(c) c_int fn(const c_void*, const c_void*)>(raw);
        if (back(ptr_cast::<const c_void*>(&xs[3]), ptr_cast::<const c_void*>(&xs[0])) != 1) return 13;
    }
    return 0;
}
