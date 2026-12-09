// Destructors and drop elaboration (NOVAC_MEMORY_MODEL.md §3.3, D-053):
// scope ends in reverse declaration order, moves that end ownership,
// conditional moves (drop flags), reassignment, temporaries, fields after
// the destructor, arrays in index order, parameters, early return, break
// and continue.
@mode(controlled) module drops;

extern "C" c_int printf(const c_char* fmt, ...);

struct Noisy { i32 id; }
impl Noisy {
    Self make(i32 id) { return Self{id}; }
    i32 get(const Self& self) { return self->id; }
    void drop(Self& self) { unsafe { printf(c"drop %d\n", self->id); } }
}

struct Pair { Noisy a; i32 tag; Noisy b; }
impl Pair {
    void drop(Self& self) { unsafe { printf(c"drop pair %d\n", self->tag); } }
}

struct Bag { Noisy[3] items; }                  // no destructor of its own

@nocopy struct Token { i32 v; }                 // moves, but has nothing to drop

void say(const c_char* s) { unsafe { printf(c"%s\n", s); } }
void consume(Noisy n) { say(c"consume"); }      // n is dropped when consume returns
Noisy pass(Noisy n) { return n; }               // moved through: not dropped here
i32 take_token(Token t) { return t.v; }

Noisy early(bool b) {
    Noisy x = Noisy.make(40);
    Noisy y = Noisy.make(41);
    if (b) return x;                            // y dropped, x returned
    return y;                                   // x dropped, y returned
}

int main(void) {
    {
        Noisy a = Noisy.make(1);
        Noisy b = Noisy.make(2);
        say(c"scope");
    }                                           // drop 2, drop 1
    {
        Noisy a = Noisy.make(3);
        consume(a);                             // dropped inside consume
        say(c"after consume");
    }
    {
        Noisy a = Noisy.make(4);
        a = Noisy.make(5);                      // drop 4 before the assignment
        say(c"reassigned");
    }                                           // drop 5
    for (i32 i = 0; i < 2; i++) {
        Noisy c = Noisy.make(10 + i);
        if (i == 0) consume(c);                 // a drop flag decides the end of scope
        say(c"loop");
    }
    {
        i32 v = Noisy.make(6).get();            // the temporary dies with its statement
        unsafe { printf(c"got %d\n", v); }
    }
    {
        Pair p = Pair{Noisy.make(7), 99, Noisy.make(8)};
        say(c"pair");
    }                                           // drop pair 99, drop 7, drop 8
    {
        Bag g = Bag{{Noisy.make(20), Noisy.make(21), Noisy.make(22)}};
    }                                           // drop 20, 21, 22
    {
        Noisy r = pass(Noisy.make(30));
        say(c"passed");
    }                                           // drop 30, once
    {
        Noisy e = early(true);
        Noisy f = early(false);
        say(c"early");
    }                                           // drop 41 (f), drop 40 (e)
    for (i32 i = 0; i < 3; i++) {
        Noisy n = Noisy.make(50 + i);
        if (i == 0) continue;                   // drop 50
        if (i == 2) break;                      // drop 52
        say(c"body");
    }                                           // drop 51 at the end of the body
    Token t = Token{9};
    i32 tv = take_token(t);
    unsafe { printf(c"token %d\n", tv); }
    say(c"end");
    return 0;
}

// EXIT: 0
// STDOUT: scope
// STDOUT: drop 2
// STDOUT: drop 1
// STDOUT: consume
// STDOUT: drop 3
// STDOUT: after consume
// STDOUT: drop 4
// STDOUT: reassigned
// STDOUT: drop 5
// STDOUT: consume
// STDOUT: drop 10
// STDOUT: loop
// STDOUT: loop
// STDOUT: drop 11
// STDOUT: drop 6
// STDOUT: got 6
// STDOUT: pair
// STDOUT: drop pair 99
// STDOUT: drop 7
// STDOUT: drop 8
// STDOUT: drop 20
// STDOUT: drop 21
// STDOUT: drop 22
// STDOUT: passed
// STDOUT: drop 30
// STDOUT: drop 41
// STDOUT: drop 40
// STDOUT: early
// STDOUT: drop 41
// STDOUT: drop 40
// STDOUT: drop 50
// STDOUT: body
// STDOUT: drop 51
// STDOUT: drop 52
// STDOUT: token 9
// STDOUT: end
