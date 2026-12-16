// Generic structs and unions (D-062): instances over primitives, pointers,
// other instances and types with destructors; inference through an
// instance (`flip`); a bounded parameter; a self-referential list behind a
// pointer; methods on one concrete instance; optional instances; sizeof;
// and instances in an exported C API (the C half uses the generated header).
// C-SOURCE: generic_structs.c
// C-HEADER: generic_structs_api.h
@mode(controlled) module gstructs;
extern "C" c_int printf(const c_char* fmt, ...);
extern "C" c_int c_run(void);

struct Pair<A, B> { A first; B second; }
union Either<T> { T value; u64 raw; }
struct Node<T: Copy> { T val; Node<T>* next; }
struct Wrap<T> { Pair<T, T> both; T[2] arr; }

static i32 DROPS = 0;
struct Res { i32 id; }
impl Res { void drop(Self& self) { unsafe { DROPS += self->id; } } }

impl Pair<i32, i32> { i32 sum(const Self& self) { return self->first + self->second; } }
interface Show { i32 show(const Self& self); }
impl Show for Pair<i32, i32> { i32 show(const Self& self) { return self->first * 10 + self->second; } }
i32 shown<T: Show>(const T& v) { return v->show(); }

Pair<B, A> flip<A: Copy, B: Copy>(Pair<A, B> p) {
    Pair<B, A> r = {.first = p.second, .second = p.first};
    return r;
}
Pair<A, B> make<A, B>(A a, B b) {
    Pair<A, B> r = {.first = a, .second = b};
    return r;
}
T last<T: Copy>(const Node<T>* n, usize* count) {
    T v;
    unsafe { v = n->val; }
    unsafe {
        while (n != null) {
            v = n->val;
            *count = *count + 1;
            n = n->next;
        }
    }
    return v;
}
optional<Pair<i32, i32>> maybe(bool b) {
    if (b) return some(Pair<i32, i32>{1, 2});
    return none;
}

public extern "C" i32 pair_sum(Pair<i32, u8> p) { return p.first + i32(p.second); }
public extern "C" void pair_swap(Pair<i64, i64>* p) {
    unsafe {
        i64 t = p->first;
        p->first = p->second;
        p->second = t;
    }
}
public extern "C" Pair<u8, Pair<i16, bool>> nested(void) {
    Pair<u8, Pair<i16, bool>> n = {.first = 3, .second = {.first = -4, .second = true}};
    return n;
}

int main(void) {
    Pair<i32, u8> p = {.first = 7, .second = 2};
    Pair<u8, i32> q = flip(p);
    Pair<i32, i32> s = {3, 4};
    unsafe { printf(c"%d %d %d\n", c_int(q.first), q.second, s.sum()); }  // STDOUT: 2 7 7

    Node<i64> n3 = {.val = 30, .next = null};
    Node<i64> n2 = {.val = 20, .next = &mut n3};
    Node<i64> n1 = {.val = 10, .next = &mut n2};
    Node<f64> f1 = {.val = 1.5, .next = null};
    usize c1 = 0;
    usize c2 = 0;
    i64 l1 = last(&n1, &mut c1);
    f64 l2 = last(&f1, &mut c2);
    unsafe { printf(c"%lld %zu %.1f %zu\n", l1, c1, l2, c2); }  // STDOUT: 30 3 1.5 1

    {
        Pair<Res, i32> owned = {.first = Res{5}, .second = 1};
        Pair<i32, Res> made = make(9, Res{10});
        Pair<Res, Res> two = make(Res{100}, Res{1000});
    }
    unsafe { printf(c"%d\n", DROPS); }  // STDOUT: 1115

    Either<u8> e = {};
    e.raw = 0;
    e.value = 0xff;
    Wrap<i16> w = {.both = {1, 2}, .arr = {3, 4}};
    unsafe {
        printf(c"%llu %zu %zu %zu\n", e.raw, sizeof(Pair<i32, u8>), sizeof(Either<u8>), sizeof(Wrap<i16>));  // STDOUT: 255 8 8 8
    }
    i32 got = 0;
    if (maybe(true) is some(m)) got = m.sum();
    unsafe { printf(c"%d %d %d %d\n", got, i32(w.both.second), i32(w.arr[1]), shown(&s)); }  // STDOUT: 3 2 4 34

    c_int r = 0;
    unsafe { r = c_run(); }
    return r;
}
