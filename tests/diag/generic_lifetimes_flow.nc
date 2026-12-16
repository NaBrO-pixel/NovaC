// Lifetime parameters on generic types (D-077): the borrow checker sees
// through instances, their methods and generic functions.
@mode(controlled) module glts_flow;

struct Cell<T> { T v; }
struct Guard<'a, T> { Cell<T>&'a c; }
impl<'a, T> Guard<'a, T> {
    T& get(Self& self) { return &mut self->c->v; }
}
Guard<'a, T> lock<'a, T>(Cell<T>&'a c) { return Guard<'a, T>{.c = c}; }
struct View<'a, T> { const T&'a p; }
impl<'a, T> View<'a, T> {
    const T&'a item(const Self& self) { return self->p; }
}
View<'a, T> view<'a, T>(const T&'a x) { return View<'a, T>{.p = x}; }
struct Holder<'b, T> { Guard<'b, T> g; }

void exclusive(void) {
    Cell<i32> c = {.v = 1};
    Guard<i32> g = lock(&mut c);
    c.v = 3;                                            // ERROR E5012
    *g.get() = 5;
}
void nested(void) {
    Cell<i32> c = {.v = 1};
    Holder<i32> h = {.g = lock(&mut c)};
    i32 x = c.v;                                        // ERROR E5012
    *h.g.get() = x;
}
View<'a, i32> escape<'a>(const i32&'a keep) {
    i32 loc = 1;
    return view(&loc);                                  // ERROR E5021
}
const i32&'a through_method<'a>(View<'a, i32> v) {
    i32 loc = 2;
    View<i32> w = view(&loc);
    return w.item();                                    // ERROR E5021
}
i32 dangling(void) {
    i32 x0 = 0;
    const i32& r = &x0;
    {
        i32 x = 3;
        View<i32> v = view(&x);
        r = v.item();                                   // ERROR E5020
    }
    return *r;
}
int main(void) { return 0; }

// A field whose type is declared further down still makes its struct
// hold references (completed after the field was resolved).
struct Early<'b> { Late<'b> l; }
struct Late<'a> { i32&'a c; }
void forward(void) {
    i32 c = 1;
    Early e = {.l = {.c = &mut c}};
    i32 x = c;                                          // ERROR E5012
    *e.l.c = x;
}
