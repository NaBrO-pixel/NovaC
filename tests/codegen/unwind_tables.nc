// -funwind-tables (F-807, D-098): every function gets uwtable(async), so
// LLVM emits exact call-frame information although NovaC never unwinds.
// ARGS: -funwind-tables
module ut;
i32 f(i32 x) { return x + 1; }
extern "C" i32 nc_ut_g(i32 x) { return f(x) * 2; }
// CHECK: define internal i32 @_NC2utM1f(i32 %0) #
// CHECK: define i32 @nc_ut_g(i32 %0) #
// CHECK: attributes #
// CHECK: nounwind uwtable
