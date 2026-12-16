// asm statements (D-028): template, outputs, inputs and clobbers, each
// part optional after the template; operands may be named.
@mode(kernel) module pa;
unsafe void f(u16 port, u8 v, u64 x) {
    asm ("nop");
    asm volatile ("outb %0, %1" : : "a"(v), "Nd"(port));
    asm volatile ("mov %%cr3, %[out]" : [out] "=r"(x) : : "memory");
    asm ("addq $1, %0" : "+r"(x) : : "cc", "memory");
    asm ("lgdt %0" : : "m"(x));
}
