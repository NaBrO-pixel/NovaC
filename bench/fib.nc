// Recursive Fibonacci: call overhead and checked additions.
module fib;
import std.io;
@config constexpr u32 N = 39;
u64 fib(u32 n) {
    if (n < 2) return u64(n);
    return fib(n - 1) + fib(n - 2);
}
int main(void) {
    io.println("{}", fib(N));
    return 0;
}
