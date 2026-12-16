// @interrupt on RISC-V (F-603, NOVAC_ABI.md §6.1): the "interrupt"
// attribute, machine level by default; the handler returns with mret/sret.
// ARGS: --target=riscv64-linux-gnu
@mode(kernel) module ir;
static u64 count = 0;
@interrupt void trap_m() { unsafe { count = count + 1; } }
@interrupt(supervisor) void trap_s() { unsafe { count = count + 2; } }
@interrupt(machine) void trap_m2() { }
// CHECK: define internal void @_NC2irM6trap_m() #2
// CHECK: define internal void @_NC2irM6trap_s() #3
// CHECK: define internal void @_NC2irM7trap_m2() #2
// CHECK: attributes #2 = { nounwind "interrupt"="machine" }
// CHECK: attributes #3 = { nounwind "interrupt"="supervisor" }
