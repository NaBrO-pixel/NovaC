// A function's @overflow(trap) overrides the module's @overflow(wrap).
@mode(controlled) @overflow(wrap) module panic_overflow_trap;
i32 wraps(i32 a) { return a + 1; }
@overflow(trap) i32 traps(i32 a) { return a + 1; } // PANIC: integer overflow in '+'
int main(void) {
    i32 w = wraps(2147483647);
    return traps(w - 1);                           // w - 1 wraps to the maximum
}
