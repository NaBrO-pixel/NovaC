// @naked and module-level asm need a @mode(kernel) module (E6002).
@mode(controlled) module naked_ctl;
asm(".globl x\nx: ret");                                    // ERROR E6002
@naked void f() { }                                         // ERROR E6002
int main(void) { return 0; }
