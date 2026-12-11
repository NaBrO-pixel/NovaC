// core.sync's methods take the ordering as a value; with a constant one,
// the switch over it folds away at -O2, leaving one atomic instruction
// (D-070).
// ARGS: -O2
@mode(controlled) module sync_fold;
import core.sync.{atomic, Ordering};
public u64 bump(const atomic<u64>& c) { return c->fetch_add(1, Ordering.relaxed); }
public u32 get(const atomic<u32>& c) { return c->load(Ordering.acquire); }
public bool cas(const atomic<u32>& c) { return c->compare_exchange(1, 2, Ordering.acq_rel, Ordering.acquire) is ok; }
// CHECK: define i64 @_NC9sync_foldM4bump(
// CHECK: atomicrmw add ptr %0, i64 1 monotonic, align 8
// CHECK-NOT: switch
// CHECK: define i32 @_NC9sync_foldM3get(
// CHECK: load atomic i32, ptr %0 acquire, align 4
// CHECK: define i1 @_NC9sync_foldM3cas(
// CHECK: cmpxchg ptr %0, i32 1, i32 2 acq_rel acquire, align 4
