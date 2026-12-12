// Constant generic parameters (D-083): `constexpr usize N` on functions,
// generic types and impls; given as literals, `(expr)`, constants or bool
// literals, or inferred from an array's length; the same instance however
// the value is written; across modules.
@mode(controlled) module const_generics;
import std.io;
import mods.fixed.ring;

struct Buf<T, constexpr usize N> { T[N] items; usize used; }
impl<T: Copy, constexpr usize N> Buf<T, N> {
    usize cap(const Self& self) { return N; }
    void push(Self& self, T v) {
        if (self->used < N) {
            self->items[self->used] = v;
            self->used++;
        }
    }
    T at(const Self& self, usize i) { return self->items[i]; }
    // A method with a constant parameter of its own (D-080).
    usize scaled<constexpr usize K>(const Self& self) { return N * K; }
}
interface Sized { usize size(const Self& self); }
impl<T, constexpr usize N> Sized for Buf<T, N> { usize size(const Self& self) { return N; } }
usize total<S: Sized>(const S& s) { return s->size(); }

usize len<T, constexpr usize N>(const T[N]& a) { return N; }
i32 sum<constexpr usize N>(const i32[N]& a) {
    i32 s = 0;
    for (usize i = 0; i < N; i++) { s += (*a)[i]; }
    return s;
}
i32 times<constexpr i32 K>(i32 x) { return x * K; }
bool flag<constexpr bool B>() { return B; }
constexpr usize SIZE = 3;
// A generic body passing its own constant parameter on.
usize twice<constexpr usize N>() { return times_u::<N>(2); }
usize times_u<constexpr usize K>(usize x) { return x * K; }
u8 first_or<constexpr usize N>(const u8[N]& a, u8 d) { u8[N] copy = *a; return N > 0 ? copy[0] : d; }

int main(void) {
    i32[4] a = {1, 2, 3, 4};
    u8[2] b = {7, 8};
    io.println("{} {} {} {}", len(&a), len(&b), times::<3>(5), times::<(-2)>(5));  // STDOUT: 4 2 15 -10
    io.println("{} {} {}", sum(&a), flag::<true>(), twice::<7>());               // STDOUT: 10 true 14
    Buf<i32, SIZE> buf = {};
    buf.push(5);
    buf.push(6);
    Buf<i32, (1 + 2)> same = buf;  // one instance, however 3 is written
    Buf<u8, 2> small = {};
    io.println("{} {} {} {}", buf.cap(), same.at(1), small.cap(), buf.scaled::<4>());  // STDOUT: 3 6 2 12
    io.println("{} {} {}", total(&buf), total(&small), first_or(&b, 0));  // STDOUT: 3 2 7
    ring.Ring<i64, ring.DEFAULT> r = {};
    r.put(10);
    r.put(20);
    r.put(30);
    r.put(40);
    io.println("{} {} {}", r.get(0), r.cap(), ring.count(&a));  // STDOUT: 40 3 4
    return 0;
}
