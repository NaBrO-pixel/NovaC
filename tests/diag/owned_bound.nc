// The built-in `Owned` bound (D-082): a type argument holding references
// is not Owned, so std.thread.spawn, which requires it, cannot hand a
// thread a borrow of a local that the thread might outlive.
module owned_bound;
import std.thread;

struct Holder<'a> { const i32&'a r; }
struct Box<T> { T v; }
struct Job { i32 n; }
void work(const i32& r) { }
void hold<'a>(Holder<'a> h) { }
void boxed(Box<i32> b) { }
void need<T: Owned>(T x) { }
void fwd<T: Send>(void fn(T) f, T x) { thread.spawn(f, x); }            // ERROR E4100
void fwd2<T: Send + Owned>(void fn(T) f, T x) { thread.spawn(f, x); }
void wrap<T: Owned>(T x) { need(Box<T>{x}); }
void wrap2<T>(T x) { need(Box<T>{x}); }                                  // ERROR E4100
impl Owned for Job { }                                                   // ERROR E4104

void f(void) {
    i32 v = 1;
    Holder h = {&v};
    thread.thread a = thread.spawn(work, &v);                            // ERROR E4100
    thread.thread b = thread.spawn(hold, h);                            // ERROR E4100
    thread.thread c = thread.spawn(boxed, Box<i32>{3});
    thread.join(c);
    need(&v);                                                            // ERROR E4100
    i32[2] arr = {1, 2};
    need(arr);
    optional<const i32&> o = &v;
    need(o);                                                             // ERROR E4100
    optional<i32> n = 3;
    need(n);
}
int main(void) { return 0; }
