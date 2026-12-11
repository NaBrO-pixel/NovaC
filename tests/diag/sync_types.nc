// core.sync's types (D-070): only `{}` (the zero state) initialises them
// outside core.sync, and only for the types themselves; their state is
// private; `panic` takes a string literal.
@mode(controlled) module sync_bad;
import core.sync.{atomic, atomic_bool, spin_lock, Ordering};
struct Holder { atomic<u32> a; u32 secret; }
static const atomic<u32> ok1 = {};
static const spin_lock ok2 = {};
static const atomic<u32> five = {5};                // ERROR E3032
void g(atomic<f32>* bad_t) { }                     // ERROR E4100
void f(const atomic<u32>& r, Holder* h) {
    u32 x = r->v;                                   // ERROR E3032
    atomic_bool b = {};
    b.store(true, release);                         // ERROR E3001
    panic(x);                                       // ERROR E4002
    panic("a", "b");                                // ERROR E4002
}
