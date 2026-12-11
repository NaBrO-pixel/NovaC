// Module-level asm takes one string: no `volatile`, no operands (F-606).
@mode(kernel) module masm;
asm volatile("nop");                                         // ERROR E2001
asm("nop" : : );                                             // ERROR E2001
int main(void) { return 0; }
