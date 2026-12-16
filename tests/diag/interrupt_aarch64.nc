// AArch64 has no interrupt calling convention (NOVAC_ABI.md §6.1): E7040.
// ARGS: --target=aarch64-linux-gnu
@mode(kernel) module ia;
@interrupt void irq() { }                                    // ERROR E7040
int main(void) { return 0; }
