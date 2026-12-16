// `c ? 1 : 2` with a run-time condition and untyped constant branches
// (D-091): the type the expression takes (from a format argument, `auto`,
// the other operand of an operator, a declaration or an optional) is the
// type of both branches.
@mode(controlled) module cond_untyped;
import std.io;

int main(void) {
    bool t = true;
    bool f = false;
    io.println("{} {} {}", t ? 64 : 32, f ? 64 : 32, f ? 1.5 : 2);
    auto a = t ? 1 : 2;
    i64 wide = f ? 1 : -5000000000;
    u8 small = 3;
    bool eq = (f ? 1 : 3) == small;
    u64 big = 1;
    u64 sum = (t ? 41 : 0) + big;
    optional<u16> o = t ? 7 : 8;
    io.println("{} {} {} {} {}", a, wide, eq, sum, o.unwrap());
    return 0;
}
// STDOUT: 64 32 2.000000
// STDOUT: 1 -5000000000 true 42 7
