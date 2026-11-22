// Method calls take the receiver's address; references are dereferenced
// through `.*` projections.
module counter;
struct C { i32 n; }
impl C {
    void add(Self& self, const i32& k) { self->n += *k; }
    i32 get(const Self& self) { return self->n; }
}
i32 run(C c) {
    i32 one = 1;
    c.add(&one);
    return c.get();
}
