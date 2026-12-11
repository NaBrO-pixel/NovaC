// @section places a function or static in a named section; @used keeps an
// unreferenced one through the linker's and optimiser's dead-code removal,
// e.g. a boot header or an entry table (NOVAC_SPEC.md §9, F-608).
@mode(controlled) module sec;
@section(".boot.header") @used static u32[3] header = {464367618, 0, 3830599678};
@section(".data.tables") static u64 table = 7;
@used static i32 keep = 1;
@section(".text.entry") @export("sec_entry") extern "C" void entry() {}
@section(".text.hot") @used i32 helper() { unsafe { return i32(table); } }
// CHECK: @_NC3secM6header = internal global [3 x i32] [i32 464367618, i32 0, i32 -464367618], section ".boot.header", align 4
// CHECK: @_NC3secM5table = internal global i64 7, section ".data.tables", align 8
// CHECK: @_NC3secM4keep = internal global i32 1, align 4
// CHECK: @llvm.used = appending global [3 x ptr] [ptr @_NC3secM6helper, ptr @_NC3secM6header, ptr @_NC3secM4keep], section "llvm.metadata"
// CHECK: define void @sec_entry()
// CHECK: section ".text.entry" {
// CHECK: define internal i32 @_NC3secM6helper()
// CHECK: section ".text.hot" {
