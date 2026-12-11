// @interrupt on RISC-V (F-603): `supervisor` or `machine`; no parameters.
// ARGS: --target=riscv64-linux-gnu
@mode(kernel) module irbad;
@interrupt(supervisor) void ok() { }
@interrupt(user) void bad_level() { }                        // ERROR E3041
@interrupt(machine, supervisor) void two() { }               // ERROR E3041
@interrupt void args(u64 cause) { }                          // ERROR E7041
@interrupt u64 result() { return 0; }                        // ERROR E7041
int main(void) { return 0; }
