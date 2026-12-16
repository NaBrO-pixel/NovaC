// `defer` (D-034): the statement runs when its block is left, on every
// path, last deferred first, interleaved with destructors.
@mode(controlled) module defers;
extern "C" c_int printf(const c_char* fmt, ...);

void say(i32 n) { unsafe { printf(c"%d,", n); } }

struct Noisy { i32 id; }
impl Noisy { void drop(Self& self) { say(100 + self->id); } }

i32 early(bool stop) {
    defer say(1);
    if (stop) { return 10; }      // runs say(1)
    defer say(2);
    return 20;                    // runs say(2), then say(1)
}

void loops() {
    for (i32 i = 0; i < 3; i++) {
        defer say(30 + i);
        if (i == 1) { continue; }  // the defer still runs
        if (i == 2) { break; }
        say(40);
    }
}

i32 order() {
    Noisy a = Noisy{ .id = 1 };
    defer say(50);
    Noisy b = Noisy{ .id = 2 };
    defer { say(51); say(52); }
    return 0;                     // 51 52, drop b (102), 50, drop a (101)
}

// The returned value is read before deferred statements run.
i32 value_first() {
    i32 x = 5;
    defer x = 99;
    return x;
}

int main(void) {
    i32 r1 = early(true);
    say(r1);
    unsafe { printf(c"\n"); }
    i32 r2 = early(false);
    say(r2);
    unsafe { printf(c"\n"); }
    loops();
    unsafe { printf(c"\n"); }
    order();
    unsafe { printf(c"\n"); }
    say(value_first());
    {
        defer say(7);
        say(6);
    }
    unsafe { printf(c"\n"); }
    return 0;
}
// STDOUT: 1,10,
// STDOUT: 2,1,20,
// STDOUT: 40,30,31,32,
// STDOUT: 51,52,102,50,101,
// STDOUT: 5,6,7,
