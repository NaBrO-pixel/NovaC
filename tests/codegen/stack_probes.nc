// -fstack-probes (F-804, NOVAC_ABI.md §9.3): inline probing of large frames.
// ARGS: -fstack-probes
module sp;
i32 f(i32 x) { return x; }
// CHECK: define internal i32 @_NC2spM1f(i32 %0) #2
// CHECK: attributes #2 = { nounwind "probe-stack"="inline-asm" }
