// A call of a @noreturn function ends a path: no return value is needed
// after it.
// EXIT: 3
@mode(controlled) module nrr;
@noreturn extern "C" void exit(c_int code);
@noreturn void quit(c_int code) { unsafe { exit(code); } }
i32 pick(i32 x) {
    if (x > 0) return x;
    quit(3);
}
i32 main() { return pick(-1); }
