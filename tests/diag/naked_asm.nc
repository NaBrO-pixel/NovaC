// @naked functions and module-level asm (F-606): kernel modules only;
// a naked body is operand-free asm statements; @naked is not for imports,
// methods, generic or constexpr functions.
@mode(kernel) module naked_bad;
asm("nop");
@naked void ok() { asm("ret"); unsafe { asm("ud2"); } }
@naked i32 reads(i32 x) {
    i32 y = 0;                                              // ERROR E6006
    asm("mov %0, %%eax" : : "r"(x));                        // ERROR E6006
}
@naked void loops() { while (true) { } }                    // ERROR E6006
@naked(1) void args() { }                                   // ERROR E3041
@naked extern "C" void imported();                          // ERROR E3041
@naked T pick<T>(T a) { return a; }                         // ERROR E3041
@naked constexpr i32 c() { return 1; }                      // ERROR E3041
struct S { i32 v; }
impl S { @naked void m(const Self& self) { } }              // ERROR E3041
@used asm("nop");                                           // ERROR E3041
int main(void) { return 0; }
