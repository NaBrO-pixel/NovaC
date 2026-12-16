// Type arguments holding references (D-082): inferred or explicit,
// shared or exclusive, in generic functions, generic structs with
// methods, and through `Owned`, which a thread argument needs.
@mode(controlled) module generic_ref_targs;
import std.io;
import std.thread;

struct Pair<A, B> { A a; B b; }
struct Box<T> { T v; }
T id<T>(T x) { return x; }
T pick<T>(T a, T b, bool l) { return l ? a : b; }
const T& first<T, U>(const T& a, U b) { return a; }
impl<T: Copy> Box<T> { T get(const Self& self) { return self->v; } }
i32 sum<T: Owned + Copy>(T x, i32 k) { return k; }
void work(Box<i64> b) { io.println("thread {}", b.v); }

int main(void) {
    i32 x = 1;
    i32 y = 2;
    const i32& r = id(&x);
    const i32& s = pick(&x, &y, false);
    Pair<const i32&, u8> p = {&x, 3};
    Box<const i32&> b = {&y};
    i32 w = 5;
    i32& m = id::<i32&>(&mut w);
    *m = 10;
    io.println("{} {} {} {} {} {}", *r, *s, *p.a + i32(p.b), *b.get(), *first(&y, &x), w);   // STDOUT: 1 2 4 2 2 10
    i32[2] arr = {3, 4};
    optional<i32> n = none;
    io.println("{}", sum(arr, 7) + sum(n, 1));                                            // STDOUT: 8
    thread.thread t = thread.spawn(work, Box<i64>{42});                                    // STDOUT: thread 42
    thread.join(t);
    return 0;
}
