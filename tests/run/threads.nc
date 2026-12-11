// std.thread and std.sync (F-702, D-072): four threads add to a counter
// under a mutex, each with its own argument; then a producer hands values
// to a consumer through a one-slot buffer guarded by a mutex and condvar.
@mode(controlled) module threads;
import std.thread;
import std.sync.{raw_mutex, condvar};
import core.sync.{atomic, Ordering};
import std.io;

static const raw_mutex m = {};
static u64 counter = 0;            // guarded by m

struct Job { u32 id; u64 times; }

void add(Job j) {
    for (u64 i = 0; i < j.times; i++) {
        m.lock();
        unsafe { counter = counter + u64(j.id); }
        m.unlock();
    }
}

static const raw_mutex slot_lock = {};
static const condvar changed = {};
static i64 slot = 0;               // guarded by slot_lock; 0 is empty
static const atomic<i64> consumed = {};

void produce(i64 n) {
    for (i64 v = 1; v <= n; v++) {
        slot_lock.lock();
        unsafe {
            while (slot != 0) { changed.wait(&slot_lock); }
            slot = v;
        }
        changed.notify_all();
        slot_lock.unlock();
    }
}

void consume(i64 n) {
    for (i64 k = 0; k < n; k++) {
        slot_lock.lock();
        i64 v = 0;
        unsafe {
            while (slot == 0) { changed.wait(&slot_lock); }
            v = slot;
            slot = 0;
        }
        changed.notify_all();
        slot_lock.unlock();
        consumed.fetch_add(v, Ordering.relaxed);
    }
}

int main(void) {
    thread.thread a = thread.spawn(add, Job{1, 20000});
    thread.thread b = thread.spawn(add, Job{2, 20000});
    thread.thread c = thread.spawn(add, Job{3, 20000});
    thread.thread d = thread.spawn(add, Job{4, 20000});
    thread.join(a);
    thread.join(b);
    thread.join(c);
    thread.join(d);
    u64 total = 0;
    unsafe { total = counter; }
    thread.thread p = thread.spawn(produce, 500);
    thread.thread q = thread.spawn(consume, 500);
    thread.join(p);
    thread.join(q);
    thread.yield_now();
    thread.sleep_ms(1);
    io.println("{} {} {}", total, consumed.load(Ordering.acquire), m.try_lock());
    return 0;
}
// STDOUT: 200000 125250 true
