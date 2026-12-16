// `asm` needs a `@mode(kernel)` module (E6002), even in unsafe code.
@mode(controlled) module ak;
unsafe void f() {
    asm volatile ("nop");                                    // ERROR E6002
}
