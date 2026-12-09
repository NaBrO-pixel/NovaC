// References as locals and results, checked by the non-lexical borrow
// checker (NOVAC_MEMORY_MODEL.md §4, D-054): a borrow ends at the last use
// of the reference, not at the end of its scope.
@mode(controlled) module borrows;
extern "C" c_int printf(const c_char* fmt, ...);
struct V { i32[4] d; i32 n; }
impl V {
    i32 len(const Self& self) { return self->n; }
    void push(Self& self, i32 x) { self->d[usize(self->n)] = x; self->n = self->n + 1; }
    i32& at(Self& self, i32 i) { return &mut self->d[usize(i)]; }
    const i32& first(const Self& self) { return &self->d[0]; }
}
const i32& pick(const V& v) { return &v->d[1]; }
static i32 G = 5;
int main(void) {
    i32 x = 1;
    const i32& r = &x;
    i32 y = *r;            // last use of r
    x = 2;                 // OK: r is dead
    i32& m = &mut x;
    *m = 3;
    i32 z = x;             // OK: m is dead
    V v = {};
    v.push(v.len());       // two-phase
    v.push(7);
    i32& e = v.at(1);
    *e = 9;
    const i32& f = v.first();
    const i32& g = pick(&v);
    i32 s = *f + *g;
    v.push(1);             // f, g dead
    const i32& h = &x;
    h = &y;                // rebinding
    x = 10;                // OK: h now borrows y
    i32 t = *h;
    i32& q = &mut x;
    i32& q2 = q;           // reborrow
    *q2 = 11;
    *q = 12;               // q2 dead
    unsafe { printf(c"%d %d %d %d %d %d\n", y, z, s, t, x, v.n); }
    return 0;
}

// EXIT: 0
// STDOUT: 1 3 9 1 12 3
