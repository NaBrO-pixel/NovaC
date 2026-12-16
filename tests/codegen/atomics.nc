// The atomic builtins (F-700, D-070) map to LLVM atomics with the given
// orderings, naturally aligned; fences become `fence` and
// `fence syncscope("singlethread")`.
@mode(controlled) module atom;
u64 ops(u64* p, i32* q, u8** r, u8* s) {
    unsafe {
        u64 a = atomic_load::<u64>(p, acquire);
        atomic_store::<u64>(p, a, release);
        u64 b = atomic_fetch_add::<u64>(p, 1, relaxed);
        i32 c = atomic_fetch_sub::<i32>(q, 2, acq_rel);
        i32 d = atomic_fetch_and::<i32>(q, 3, seq_cst);
        i32 e = atomic_fetch_or::<i32>(q, 4, relaxed);
        i32 f = atomic_fetch_xor::<i32>(q, 5, relaxed);
        u8* g = atomic_swap::<u8*>(r, s, seq_cst);
        u64 h = atomic_cas::<u64>(p, 1, 2, acq_rel, acquire);
        fence(seq_cst);
        compiler_fence(acquire);
        return a + b + h;
    }
}
// CHECK: = load atomic i64, ptr
// CHECK: acquire, align 8
// CHECK: store atomic i64
// CHECK: release, align 8
// CHECK: = atomicrmw add ptr
// CHECK: i64 1 monotonic, align 8
// CHECK: = atomicrmw sub ptr
// CHECK: i32 2 acq_rel, align 4
// CHECK: = atomicrmw and ptr
// CHECK: i32 3 seq_cst, align 4
// CHECK: = atomicrmw or ptr
// CHECK: = atomicrmw xor ptr
// CHECK: = atomicrmw xchg ptr
// CHECK: seq_cst, align 8
// CHECK: = cmpxchg ptr
// CHECK: i64 1, i64 2 acq_rel acquire, align 8
// CHECK: fence seq_cst
// CHECK: fence syncscope("singlethread") acquire
