// i128/u128 are LLVM i128, aligned to 16 (D-076); signed checked
// multiplication goes through llvm.umul.with.overflow on the magnitudes,
// not llvm.smul.with.overflow.i128 (whose __muloti4 libgcc lacks).
module int128_cg;
public struct S { public u8 tag; public u128 v; }
public i128 mul(i128 a, i128 b) { return a * b; }
public u128 umul(u128 a, u128 b) { return a * b; }
public u128 big() { return 340282366920938463463374607431768211455; }
public u8 tag_of(S s) { return s.tag; }
// CHECK: define i128 @_NC9int128_cgM3mul(i128 %0, i128 %1)
// CHECK: llvm.umul.with.overflow.i128
// CHECK-NOT: smul.with.overflow
// CHECK: define i128 @_NC9int128_cgM4umul(i128 %0, i128 %1)
// CHECK: llvm.umul.with.overflow.i128
// CHECK: define i128 @_NC9int128_cgM3big()
// CHECK: ret i128 -1
