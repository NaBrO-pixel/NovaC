// Inline assembly (D-028): only in a kernel-mode module (E6002), only in
// unsafe code (E6003), with well-formed operands (E6005).
@mode(kernel) module ka;
struct P { u32 a; u32 b; }
unsafe void ok(u16 port, u8 v) {
    asm volatile ("outb %0, %1" : : "a"(v), "Nd"(port));
}
void not_unsafe() {
    asm volatile ("nop");                                    // ERROR E6003
}
unsafe void bad(u32 x, P p) {
    u32 y = 0;
    asm ("mov %1, %0" : "r"(y) : "r"(x));                    // ERROR E6005
    asm ("mov %1, %0" : "=r"(p) : "r"(x));                   // ERROR E6005
    asm ("mov %1, %0" : "=r"(y) : "=r"(x));                  // ERROR E6005
    asm ("lgdt %0" : : "m"(x + 1));                          // ERROR E6005
    asm ("mov %1, %0" : "=r"(y) : "r"(p));                   // ERROR E6005
    asm ("mov %[nope], %0" : "=r"(y) : [src] "r"(x));        // ERROR E6005
    asm ("mov %2, %0" : "=r"(y) : "r"(x));                   // ERROR E6005
}
