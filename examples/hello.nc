// The brief's first example in NovaC (NOVAC_SPEC.md §13.1): `std.io`
// formatting is checked at compile time, so a wrong placeholder count or
// an argument that cannot be printed is a compile error, not a crash.
//
//   ncc examples/hello.nc -o hello && ./hello
module hello;
import std.io;

int main(void) {
    int a = 10;
    int b = 20;
    int result = a + b;            // panics on overflow instead of UB
    io.println("Result: {}", result);
    return 0;
}
