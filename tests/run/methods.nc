// Methods with every receiver kind, associated functions, Self, methods on
// enums, temporaries, fields and array elements, calls through `->` and
// raw pointers, and reference parameters (reborrowed and coerced).
@mode(controlled) module methods;

struct Counter { i32 n; i32 step; }
struct Pair { Counter a; Counter b; }
enum Dir : u8 { Up, Down }

impl Counter {
    Self make(i32 step) { return Self{0, step}; }
    void tick(Self& self) { self->n += self->step; }
    void tick_twice(Self& self) { self->tick(); self->tick(); }   // reborrow of *self
    i32 get(const Self& self) { return self->n; }
    i32 sum_with(Self self, Counter other) { return self.n + other.n; }
}

impl Dir {
    Dir flip(Self self) { return self == Dir.Up ? Dir.Down : Dir.Up; }
    i32 sign(const Self& self) { return *self == Dir.Up ? 1 : -1; }
}

void add_to(i32& target, const i32& amount) { *target += *amount; }
i32 peek(const Counter& c) { return c->get(); }       // a shared reborrow
i32 widen(const i32& r) { const i32* p = r; unsafe { return *p; } }   // reference to raw pointer

int main(void) {
    Counter c = Counter.make(3);
    c.tick();
    c.tick_twice();
    if (c.get() != 9 || peek(&c) != 9) return 1;
    if (Counter.make(5).get() != 0) return 2;                // a method on a temporary
    Pair p = {Counter.make(1), Counter.make(10)};
    p.a.tick();
    p.b.tick();
    if (p.a.get() + p.b.get() != 11) return 3;
    Counter[3] cs = {Counter.make(1), Counter.make(2), Counter.make(3)};
    for (usize i = 0; i < 3; i++) cs[i].tick_twice();
    if (cs[0].get() + cs[1].get() + cs[2].get() != 12) return 4;
    if (c.sum_with(p.b) != 19) return 5;
    Dir d = Dir.Up;
    if (d.flip().sign() != -1 || d.sign() != 1) return 6;
    i32 total = 1;
    i32 five = 5;
    add_to(&mut total, &five);
    add_to(&mut total, &p.a.n);                              // a field
    if (total != 7 || widen(&total) != 7) return 7;
    Counter* raw = &mut c;
    unsafe { raw->tick(); }
    if (c.get() != 12) return 8;
    const Counter fixed = Counter.make(2);
    if (fixed.get() != 0) return 9;                          // `const Self&` on an immutable place
    return 0;
}
