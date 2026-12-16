// @overflow(wrap) does not remove the division checks (D-016).
@mode(controlled) @overflow(wrap) module panic_overflow_wrap_div;
i32 div(i32 a, i32 b) { return a / b; } // PANIC: integer overflow in '/'
int main(void) { return div(-2147483647 - 1, -1); }
