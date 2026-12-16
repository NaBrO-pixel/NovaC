// Generic `impl I for Name<T>` blocks (D-081): an instance whose type
// argument lacks the impl's bound does not implement I.
module generic_iface_impls_diag;

interface Show { i64 show(const Self& self); }
interface Other { i64 other(const Self& self); }
struct N { i64 v; }
impl Show for N { i64 show(const Self& self) { return self->v; } }
struct Box<T> { T v; }
impl<T: Show> Show for Box<T> { i64 show(const Self& self) { return self->v.show(); } }
impl<T> Other for Box<T> { }                                    // ERROR E4102
i64 twice<T: Show>(const T& x) { return x->show() * 2; }

void use(void) {
    Box<i32> b = {1};
    i64 x = twice(&b);                                          // ERROR E4100
    i64 y = b.show();                                           // ERROR E4100
    Box<Box<i32>> bb = {b};
    i64 z = twice(&bb);                                         // ERROR E4100
}
