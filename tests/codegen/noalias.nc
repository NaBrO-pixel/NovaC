// Reference parameters carry what the borrow rules guarantee (D-074):
// `T&` is noalias, `const T&` noalias readonly, both nonnull, aligned and
// dereferenceable. A const reference to an interior-mutable type
// (core.sync, D-070) is neither noalias nor readonly.
// ARGS: -O2
module noalias;
import core.sync.{atomic, Ordering};
public struct P { public i64 x; public i64 y; }
// With b known not to alias a, *b is loaded once and the two additions merge.
public void bump(i64& a, const i64& b) {
    *a = *a + *b;
    *a = *a + *b;
}
public i64 sum(const P& p) { return p->x + p->y; }
public u64 peek(const atomic<u64>& c) { return c->load(Ordering.relaxed); }
public void reset(atomic<u64>& c) { c->store(0, Ordering.relaxed); }
// CHECK: define void @_NC7noaliasM4bump(ptr noalias nocapture nonnull align 8 dereferenceable(8) %0, ptr noalias nocapture nonnull readonly align 8 dereferenceable(8) %1)
// CHECK: load i64, ptr %1
// CHECK-NOT: load i64, ptr %1
// CHECK: store i64
// CHECK-NOT: store i64
// CHECK: define i64 @_NC7noaliasM3sum(ptr noalias nocapture nonnull readonly align 8 dereferenceable(16) %0)
// LLVM itself infers readonly for peek, from the body; noalias is ours alone.
// CHECK: define i64 @_NC7noaliasM4peek(ptr nocapture nonnull readonly align 8 dereferenceable(8) %0)
// CHECK: define void @_NC7noaliasM5reset(ptr noalias
