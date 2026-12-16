// Until the borrow checker, references live for one call, and the
// arguments of a call must not conflict (NOVAC_MEMORY_MODEL.md §4.1).
struct V { i32 n; i32[4] items; }
impl V {
    i32 len(const Self& self) { return self->n; }
    void push(Self& self, i32 x) { self->n += x; }
    void put(Self& self, const i32& x) { self->n += *x; }
}
void both(i32& a, i32& b) { }
void mixed(const i32& a, i32& b) { }
void val_then(i32& a, i32 b) { }
void two_shared(const i32& a, const i32& b) { }
void fields(i32& a, i32& b) { }
void f(V v, i32 x, i32& r) {
    both(&mut x, &mut x);                               // ERROR E5012
    mixed(&x, &mut x);                                  // ERROR E5011
    val_then(&mut x, x);                                // ERROR E5012
    val_then(&mut v.n, v.len());                        // ERROR E5012
    two_shared(&x, &x);
    fields(&mut v.n, &mut v.items[0]);                  // disjoint fields
    fields(&mut v.items[0], &mut v.items[1]);           // ERROR E5012
    both(r, r);                                         // ERROR E5012
    both(r, &mut x);
    v.push(v.len());                                    // two-phase: the receiver is activated after the arguments
    v.put(&v.n);                                        // ERROR E5012
    v.put(&x);
}
