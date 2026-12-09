// Generic functions, interfaces and bounds (D-061): inference and explicit
// type arguments, instances over primitives, structs and types with
// destructors, generic bodies calling generic functions and bound methods,
// optional<T>, slice<T>, T*, recursion, constexpr generics and defer.
@mode(controlled) module generics;

extern "C" c_int printf(const c_char* fmt, ...);

interface Shape {
    i64 area(const Self& self);
    void grow(Self& self, i64 by);
}
interface Named { i32 tag(const Self& self); }

struct Sq { i64 side; }
struct Rect { i64 w; i64 h; }
impl Shape for Sq {
    i64 area(const Self& self) { return self->side * self->side; }
    void grow(Self& self, i64 by) { self->side += by; }
}
impl Shape for Rect {
    i64 area(const Self& self) { return self->w * self->h; }
    void grow(Self& self, i64 by) {
        self->w += by;
        self->h += by;
    }
}
impl Named for Rect { i32 tag(const Self& self) { return 7; } }

static i32 DROPS = 0;
struct Res { i32 id; }
impl Res {
    void drop(Self& self) { unsafe { DROPS += self->id; } }
}

T id<T>(T x) { return x; }
T pick<T>(bool first, T a, T b) { return first ? a : b; }
void swap<T: Copy>(T& a, T& b) {
    T t = *a;
    *a = *b;
    *b = t;
}
i64 grown_area<S: Shape>(S s, i64 by) {
    s.grow(by);
    return s.area();
}
i64 both<S: Shape + Named + Copy>(S s) { return grown_area(s, 0) + grown_area::<S>(s, 1) + i64(s.tag()); }
optional<T> first_some<T>(optional<T> a, optional<T> b) { return a.is_some() ? a : b; }
usize count_if_big<T: Shape>(slice<const T> xs, i64 min) {
    usize n = 0;
    for (usize i = 0; i < xs.len; i++)
        if (xs[i].area() >= min) n++;
    return n;
}
T deref_or<T: Copy>(const T* p, T d) {
    if (p == null) return d;
    unsafe { return *p; }
}
u64 depth<T>(T x, u32 n) { return n == 0 ? 0 : 1 + depth(x, n - 1); }
constexpr usize scaled<T: Copy>(T unit, usize n) { return n * 3; }
// Statements of every kind, copied for each instance.
i32 walk<T: Copy>(optional<T> v, i32 k) {
    i32 acc = 0;
    for (i32 i = 0; i < k; i++) {
        switch (i) {
        case 0: acc += 1; break;
        case 1: acc += 2; fallthrough;
        default: acc += 10;
        }
    }
    if (v is some(x)) {
        T y = x;
        acc += 100;
    }
    Sq s = {.side = i64(k)};
    i32[2] arr = {acc, k};
    do { acc++; } while (false);
    while (acc < 0) acc = 0;
    return acc + arr[1] + i32(s.side);
}
T keep<T>(T x, i32 marker) {
    defer unsafe { DROPS += marker; }
    return x;
}

int main(void) {
    i32 a = id(5);
    u8 b = id::<u8>(200);
    f64 c = pick(false, 1.5, 2.5);
    i64 x = 3, y = 4;
    swap(&mut x, &mut y);
    unsafe { printf(c"%d %d %.1f %lld %lld\n", a, c_int(b), c, x, y); }  // STDOUT: 5 200 2.5 4 3

    Sq s = {.side = 3};
    Rect r = {.w = 2, .h = 5};
    i64 g1 = grown_area(s, 1), g2 = grown_area(r, 1);
    unsafe { printf(c"%lld %lld %lld %lld\n", g1, g2, s.side, both(r)); }  // STDOUT: 16 18 3 35

    optional<i32> n = none;
    optional<i32> f = first_some(n, some(9));
    unsafe { printf(c"%d %d %d\n", f.unwrap(), walk(some(1.5), 3), walk::<u8>(none, 0)); }  // STDOUT: 9 130 1

    Sq[3] sqs = {{1}, {4}, {2}};
    usize big = count_if_big(&sqs, 4);
    i32 v = 42;
    i32 got = deref_or(&v, 0) + deref_or::<i32>(null, 1);
    u64 d = depth(s, 10);
    i32[scaled(1, 3)] nine;
    usize sc_rt = scaled(x, usize(a));
    unsafe { printf(c"%zu %d %llu %zu %zu\n", big, got, d, sizeof(nine) / sizeof(i32), sc_rt); }  // STDOUT: 2 43 10 9 15

    {
        Res r1 = id(Res{100});
        Res r2 = pick(true, Res{1}, Res{20});
        Res r3 = keep(Res{1000}, 5);
    }
    unsafe { printf(c"%d\n", DROPS); }  // STDOUT: 1126
    return 0;
}
