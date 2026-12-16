// Explicit lifetimes and references in structs (D-055): the borrow checker.
@mode(controlled) module lifetimes_flow;
struct View<'a> { const i32&'a p; }

// The result names only 'a: returning b is E5024.
const i32&'a wrong<'a, 'b>(const i32&'a a, const i32&'b b) {
    return b;                                                   // ERROR E5024
}
View<'a> wrap_wrong<'a, 'b>(const i32&'a a, const i32&'b b) {
    return View{ .p = b };                                      // ERROR E5024
}
// A struct holding a reference keeps what it borrows borrowed.
i32 held() {
    i32 x = 1;
    View v = View{ .p = &x };
    x = 2;                                                      // ERROR E5011
    return *v.p;
}
// ...and the borrowed value must outlive it.
i32 outlived() {
    View v;
    {
        i32 x = 1;
        v = View{ .p = &x };                                    // ERROR E5020
    }
    return *v.p;
}
// Returning a struct that borrows a local.
View<'a> escape<'a>(const i32&'a keep) {
    i32 x = 1;
    return View{ .p = &x };                                     // ERROR E5021
}
// A call's result borrows what its lifetime says.
const i32&'a pass<'a>(const i32&'a a, const i32& b) { return a; }
i32 through_call() {
    i32 x = 1;
    i32 y = 2;
    const i32& r = pass(&x, &y);
    y = 3;                                                      // OK: r does not borrow y
    x = 4;                                                      // ERROR E5011
    return *r;
}
// Storing a borrowed local through a reference.
void store(View& out) {
    i32 x = 1;
    out->p = &x;                                                // ERROR E5025
}
