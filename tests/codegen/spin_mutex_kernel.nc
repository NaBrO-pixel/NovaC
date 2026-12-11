// core.sync.spin_mutex<T> (D-078) in kernel code: a `const` static of it is
// writable, lock() swaps with acquire ordering, and the guard's
// destructor releases at the end of the scope, with no OS dependency.
// ARGS: --target=x86_64-novaris-kernel -O2
@mode(kernel) module spk;
import core.sync.{spin_mutex, spin_guard};
struct Queue { u32 head; u32 tail; }
static const spin_mutex<Queue> q = {};
public u32 push() {
    spin_guard<Queue> g = q.lock();
    Queue& s = g.get();
    s->tail += 1;
    return s->tail - s->head;
}
// CHECK: @_NC3spkM1q = internal global %"struct.spin_mutex<Queue>" zeroinitializer
// CHECK: define i32 @_NC3spkM4push()
// CHECK: call void @_NC4core4syncM9spin_lock4lock(ptr @_NC3spkM1q)
// CHECK: store i32
// CHECK: call void @_NC4core4syncM9spin_lock6unlock(ptr @_NC3spkM1q)
// CHECK: ret i32
