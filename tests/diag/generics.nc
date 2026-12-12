// Generic functions, interfaces and bounds (D-061): definition checks,
// inference, bounds, interface conformance and what is not implemented yet.
module generics;

interface Ord { bool less(const Self& self, const Self& other); }
interface Named { i32 name(const Self& self); }
interface Bad1 { i32 noself(i32 x); }                    // ERROR E4104
interface Bad2 { i32 body(const Self& self) { return 0; } } // ERROR E9001
interface Bad3<T> { void f(const Self& self); }          // ERROR E9001
interface Dup { void f(const Self& self); void f(const Self& self); } // ERROR E3002

struct P { i32 x; }
struct Q { i32 x; }
struct R { i32 x; }
struct D { i32 x; }
impl D { void drop(Self& self) { } }
impl Ord for P { bool less(const Self& self, const Self& other) { return self->x < other->x; } }
impl Ord for Q { bool less(const Self& self, i32 other) { return true; } }   // ERROR E4102
impl Named for Q { i32 nom(const Self& self) { return 0; } }                 // ERROR E4102
// ERROR@-1 E4102
impl Copy for R { }                                     // ERROR E4104
impl P for Q { }                                        // ERROR E4104

T min<T: Ord>(T a, T b) { return b.less(&a) ? b : a; }
T add<T>(T a, T b) { return a + b; }                    // ERROR E4011
i32 call<T>(T a) { return a.name(); }                   // ERROR E4084
T make<T>(void) { return make::<T>(); }
void cp<T: Copy>(T a) { }
i32 deep<T>(T x, T* p) { return deep::<T*>(p, null); }   // ERROR E4103
void bad_bound<T: P>(T a) { }                           // ERROR E4104
void unknown_bound<T: Nope>(T a) { }                    // ERROR E3001
void dup_param<T, T>(T a) { }                           // ERROR E3002
extern "C" void c_generic<T>(T a) { }                   // ERROR E4104
void const_param<constexpr usize N>() { }               // valid since D-083
struct Box<constexpr usize N> { i32 v; }                 // valid since D-083
impl P {
    void method<T>(const Self& self, T x) { }           // valid since D-080
}

int main(void) {
    P p = min(P{1}, P{2});
    Q q = min(Q{1}, Q{2});                              // ERROR E4100
    i32 i = min(1, 2);                                  // ERROR E4100
    make();                                             // ERROR E4101
    min::<P, P>(p, p);                                  // ERROR E4101
    cp(D{1});                                           // ERROR E4100
    auto f = min;                                       // ERROR E4104
    deep(1, null);
    i32 r = 1;
    make::<str>();                                      // valid since D-082
    make::<void>();                                     // ERROR E4104
    add(1.5, 2.5);
    i32 nn = add::<i32>(1, 2, 3);                       // ERROR E4002
    p.less::<i32>(&p);                                  // ERROR E4101
    return 0;
}
