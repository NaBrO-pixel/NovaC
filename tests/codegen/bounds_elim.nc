// Bounds-check elimination (NOVAC_MEMORY_MODEL.md §7): a constant index is
// checked at compile time (E5040) and needs no run-time check; a loop
// bounded by the length loses its check at -O2; any other index keeps it.
// ARGS: -O2
module bounds;
public i32 sum(const i32[16]& a) {
    i32 s = 0;
    for (usize i = 0; i < 16; i++) s = s +% (*a)[i];
    return s;
}
public i32 at(const i32[16]& a, usize i) { return (*a)[i]; }
public i32 third(const i32[16]& a) { return (*a)[3]; }
// CHECK: define i32 @_NC6boundsM3sum(
// CHECK-NOT: @__nova_panic
// CHECK: define i32 @_NC6boundsM2at(
// CHECK: icmp ult i64 %1, 16
// CHECK: call void @__nova_panic
// CHECK: define i32 @_NC6boundsM5third(
// CHECK-NOT: @__nova_panic
