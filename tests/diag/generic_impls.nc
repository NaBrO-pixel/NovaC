// Generic impl blocks (D-065, D-081): a parameter missing from the target, a type argument
// without the impl's bound, private and missing methods, and errors in a
// generic method's body reported once (not again per instance).
module generic_impls;

struct Box<T> { T v; }
struct Two<A, B> { A a; B b; }
struct Plain { i32 x; }
interface Show { i32 show(const Self& self); }

impl<T: Copy> Box<T> {
    T get(const Self& self) { return self->v; }
    T bad(const Self& self) { return self->missing; }      // ERROR E4084
    U conv<U>(const Self& self) { return self->v; }         // ERROR E4001
}
impl<T> Show for Box<T> { i32 show(const Self& self) { return 1; } }  // valid since D-081
impl<A, B> Two<B, A> { void f(const Self& self) {} }         // valid since D-081
impl<A> Two<A, i32> { void g(const Self& self) {} }          // valid since D-081
impl<T> Plain { void h(const Self& self) {} }                // ERROR E4104
impl<T> Box<T> { T get(const Self& self) { return self->v; } }  // ERROR E3002

struct Res { i32 id; }
impl Res { void drop(Self& self) {} }

void use(void) {
    Box<i32> a = {1};
    i32 x = a.get() + a.bad();
    Box<Res> r = {Res{1}};
    r.get();                                                // ERROR E4100
    a.nothing();                                            // ERROR E4084
    Box::<i32>.missing();                                   // ERROR E4084
}
int main(void) { return 0; }
