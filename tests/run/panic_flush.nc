// The default panic handler flushes stdio before aborting, so what the
// program printed to a pipe or file before the panic is kept.
module panic_flush;
import std.io;
i32 add(i32 a, i32 b) {
    return a + b; // PANIC: integer overflow in '+'
}
int main(void) {
    io.println("printed before the panic");
    return add(2147483647, 1);
}
// STDOUT: printed before the panic
