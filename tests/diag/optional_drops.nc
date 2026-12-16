// optional and result of values with destructors (D-086): taking the
// payload consumes the whole optional; a field cannot be moved from.
@mode(controlled) module optional_drops_diag;
struct R { i32 id; }
impl R { void drop(Self& self) {} }
struct H { optional<R> slot; }

int main(void) {
    optional<R> a = some(R{1});
    if (a is some(r)) {}
    bool x = a.is_some();                                    // ERROR E5001
    H h = {some(R{2})};
    if (h.slot is some(s)) {}                                // ERROR E5002
    optional<R> c = some(R{3});
    R u = c.unwrap();
    R v = c.unwrap();                                        // ERROR E5001
    result<R, R> e = err(R{4});
    R w = e.unwrap_err();
    if (e is ok(y)) {}                                       // ERROR E5001
    return 0;
}
