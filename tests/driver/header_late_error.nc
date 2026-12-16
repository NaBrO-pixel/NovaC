// Type-checks cleanly but fails the borrow checker, which runs after the
// header has been generated: --emit=c-header must print nothing.
module header_late_error;

void both(i32& a, i32& b) { }

extern "C" i32 exported(i32 x) {
    i32 y = x;
    both(&mut y, &mut y);
    return y;
}
