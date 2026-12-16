// Operator interfaces (D-084): core.ops implementations give a struct its
// operators; bounds give them to type parameters, which the numeric types
// and `T: Integer` satisfy natively; generic impls; operands that are
// temporaries; a type from another module.
@mode(controlled) module operators;
import std.io;
import core.ops;
import mods.num.money;

struct V { i32 x; i32 y; }
impl ops.Add for V { V add(const Self& self, const Self& o) { return V{self->x + o->x, self->y + o->y}; } }
impl ops.Sub for V { V sub(const Self& self, const Self& o) { return V{self->x - o->x, self->y - o->y}; } }
impl ops.Mul for V { V mul(const Self& self, const Self& o) { return V{self->x * o->x, self->y * o->y}; } }
impl ops.Div for V { V div(const Self& self, const Self& o) { return V{self->x / o->x, self->y / o->y}; } }
impl ops.Rem for V { V rem(const Self& self, const Self& o) { return V{self->x % o->x, self->y % o->y}; } }
impl ops.Neg for V { V neg(const Self& self) { return V{-self->x, -self->y}; } }
impl ops.Eq for V { bool eq(const Self& self, const Self& o) { return self->x == o->x && self->y == o->y; } }
impl ops.Ord for V { i32 cmp(const Self& self, const Self& o) { return self->x < o->x ? -1 : self->x > o->x ? 1 : 0; } }
V mk(i32 x) { return V{x, x}; }

struct P<T> { T a; T b; }
impl<T: ops.Add> ops.Add for P<T> { P<T> add(const Self& self, const Self& o) { return P<T>{self->a + o->a, self->b + o->b}; } }
impl<T: ops.Eq> ops.Eq for P<T> { bool eq(const Self& self, const Self& o) { return self->a == o->a && self->b == o->b; } }

T sum3<T: ops.Add>(T a, T b, T c) { return a + b + c; }
bool between<T: ops.Ord>(T lo, T x, T hi) { return lo <= x && x < hi; }
bool same<T: ops.Eq>(T a, T b) { return a == b; }
T mix<T: Integer>(T a, T b) {
    T s = a + b;
    s += a;
    s = s * b - 1;
    s <<= 1;
    return (s ^ a) % 100 + (s & 3) / 2;
}
T clamp_max<T: ops.Ord>(T x, T hi) { return x > hi ? hi : x; }

int main(void) {
    V a = {1, 2};
    V b = {10, 20};
    V c = a + b - mk(1);
    V d = -c;
    io.println("{} {} {} {}", c.x, c.y, d.x, d.y);                       // STDOUT: 10 21 -10 -21
    V m = b * mk(2) / mk(4) % mk(3);
    io.println("{} {}", m.x, m.y);                                      // STDOUT: 2 1
    a = a + a;
    io.println("{} {} {} {}", a.x, a == mk(2), a != b, a < b);          // STDOUT: 2 false true true
    io.println("{} {} {}", b <= a, b > a, b >= b);                      // STDOUT: false true true
    V s = sum3(a, b, a);
    io.println("{} {} {}", s.x, sum3(1, 2, 3), sum3(u8(1), u8(2), u8(3)));  // STDOUT: 14 6 6
    io.println("{} {} {}", between(a, b, mk(11)), between(1, 5, 4), same(a, V{2, 4}));  // STDOUT: true false true
    io.println("{} {}", mix(u32(3), u32(2)), mix(i64(5), i64(4)));      // STDOUT: 30 8
    P<i32> p = {1, 2};
    P<V> r = {a, b};
    P<V> t = r + r;
    io.println("{} {} {} {}", (p + p).b, t.b.y, p + p == P<i32>{2, 4}, same(r, r));  // STDOUT: 4 40 true true
    money.Cents w = money.cents(250) + money.cents(100);
    io.println("{} {}", w.v, clamp_max(w, money.cents(300)).v);         // STDOUT: 350 300
    return 0;
}
