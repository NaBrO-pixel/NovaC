// A `const` static of an interior-mutable type (core.sync, D-070) is in
// writable memory, unlike other `const` statics; a struct holding one by
// value is too.
@mode(controlled) module sync_static;
import core.sync.{atomic, spin_lock, Ordering};
struct Stats { atomic<u32> hits; u32 limit; }
static const atomic<u64> counter = {};
static const Stats stats = {{}, 9};
static const u64 plain = 5;
public u64 bump() { return counter.fetch_add(1, Ordering.relaxed); }
public u32 hit() { return stats.hits.load(Ordering.acquire); }
// CHECK: @_NC11sync_staticM7counter = internal global
// CHECK: @_NC11sync_staticM5stats = internal global
// CHECK: @_NC11sync_staticM5plain = internal constant
