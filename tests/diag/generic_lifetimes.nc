// Lifetime parameters on generic types (D-077): negative tests.
@mode(controlled) module glts_diag;

struct Cell<T> { T v; }
struct Guard<'a, T> { Cell<T>&'a c; }
struct NoLts<T> { Guard<T> g; }                         // ERROR E5023
struct Arity<'a, T> { Guard<'a, 'a, T> g; }             // ERROR E4096
struct Order<'a, T> { Guard<T, 'a> g; }                 // ERROR E4101
struct Undeclared<T> { Guard<'b, T> g; }                // ERROR E3044
void args(Guard<'a, i32> g) { }                         // ERROR E3044
struct TwoT<'a, 'a, T> { T x; }                         // ERROR E3002
// A type argument holding a reference: valid since D-082.
struct Outer<'a> { Cell<Guard<'a, i32>> c; }
// A generic impl names its lifetime parameters as its target does.
impl<'a, T> Guard<'b, T> { void f(const Self& self) {} }  // ERROR E3044
