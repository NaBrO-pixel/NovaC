// Explicit lifetimes and references in structs (Phase 5b, D-055): a
// function names which parameters its result borrows from, and a struct
// with lifetime parameters can hold references.
@mode(controlled) module lifetimes;
extern "C" c_int printf(const c_char* fmt, ...);

// The result borrows from `a` only, so `b` may be anything.
const i32&'a first<'a>(const i32&'a a, const i32& b) { return a; }
// Both may be returned: the result borrows from both.
const i32&'a larger<'a>(const i32&'a a, const i32&'a b) {
    if (*a > *b) { return a; }
    return b;
}

struct View<'a> {
    const i32&'a p;
    i32 scale;
}
impl<'a> View<'a> {
    i32 get(const Self& self) { return *self->p * self->scale; }
    const i32&'a target(const Self& self) { return self->p; }
}
View<'a> view_of<'a>(const i32&'a x, i32 scale) { return View{ .p = x, .scale = scale }; }
// Elision: the one parameter holding references.
const i32& inner(View v) { return v.p; }

struct Pair<'a, 'b> {
    i32&'a left;
    const i32&'b right;
}
void add_into<'a, 'b>(Pair<'a, 'b> pr) { *pr.left = *pr.left + *pr.right; }

static const i32 K = 40;
const i32&'static forty() { return &K; }

int main(void) {
    i32 x = 1;
    i32 y = 2;
    const i32& r;
    {
        i32 tmp = 100;
        r = first(&x, &tmp);     // OK: r does not borrow tmp
    }
    i32 a = *r;
    const i32& big = larger(&x, &y);
    i32 b = *big;
    View v = view_of(&y, 3);
    i32 c = v.get();
    const i32& t = v.target();
    i32 d = *t + *inner(v);
    x = 10;                      // OK: nothing still borrows x
    i32 sum = 5;
    {
        Pair p = Pair{ .left = &mut sum, .right = &x };
        add_into(p);
    }
    i32 e = *forty();
    unsafe { printf(c"%d %d %d %d %d %d\n", a, b, c, d, sum, e); }
    return 0;
}
// STDOUT: 1 2 6 4 15 40
