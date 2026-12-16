// x.as_ref() borrows x's payload (D-089): the borrow is checked like `&x`.
@mode(controlled) module fmt_more_borrow;
import std.io;

optional<i32> make() { return 3; }
const i32& keep<'a>(const optional<i32>&'a o) { return (*o).as_ref().unwrap(); }
const i32& local(const i32& z) {
    optional<i32> a = 5;
    return a.as_ref().unwrap();                              // ERROR E5021
}
void f() {
    optional<i32> a = 5;
    auto r = a.as_ref();
    a = none;                                                // ERROR E5011
    if (r is some(x)) { io.println("{}", x); }
    auto q = make().as_ref();                                // ERROR E5020
    if (q is some(y)) { io.println("{}", y); }
    result<i32, str> res = ok(1);
    auto rr = res.as_ref();
    res = err("e");                                          // ERROR E5011
    if (rr is ok(v)) { io.println("{}", v); }
}
int main(void) { f(); return 0; }
