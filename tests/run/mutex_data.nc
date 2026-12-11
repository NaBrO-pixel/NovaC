// std.sync.mutex<T> (D-078): data owned by the lock, reached through a
// guard that unlocks when dropped. Four threads add to a counter; a
// producer hands values to a consumer through a one-slot buffer, waiting
// on a condvar with the guard; a struct with a destructor as the data.
@mode(controlled) module mutex_data;
import std.thread;
import std.sync.{mutex, mutex_guard, condvar, wait};
import std.io;

static const mutex<u64> total = {};

struct Job { u32 id; u64 times; }

void add(Job j) {
    for (u64 i = 0; i < j.times; i++) {
        mutex_guard<u64> g = total.lock();
        *g.get() += u64(j.id);
    }   // g unlocks here, every iteration
}

struct Slot { i64 value; bool full; }
static const mutex<Slot> slot = {};
static const condvar changed = {};
static const mutex<i64> consumed = {};

void produce(i64 n) {
    for (i64 v = 1; v <= n; v++) {
        mutex_guard<Slot> g = slot.lock();
        while (g.peek()->full) { wait(&changed, &mut g); }
        Slot& s = g.get();
        s->value = v;
        s->full = true;
        changed.notify_all();
    }
}

void consume(i64 n) {
    for (i64 k = 0; k < n; k++) {
        i64 v = 0;
        {
            mutex_guard<Slot> g = slot.lock();
            while (!g.peek()->full) { wait(&changed, &mut g); }
            Slot& s = g.get();
            v = s->value;
            s->full = false;
            changed.notify_all();
        }
        mutex_guard<i64> c = consumed.lock();
        *c.get() += v;
    }
}

struct Noisy { i32 n; }
impl Noisy { void drop(Self& self) { io.println("drop {}", self->n); } }

i32 bump(const mutex<i32>& m) {
    mutex_guard<i32> g = m->lock();
    *g.get() += 1;
    return *g.peek();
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
    {
        mutex_guard<u64> g = total.lock();
        io.println("{}", *g.peek());
    }

    thread.thread p = thread.spawn(produce, i64(1000));
    thread.thread q = thread.spawn(consume, i64(1000));
    thread.join(p);
    thread.join(q);
    mutex_guard<i64> g = consumed.lock();
    io.println("{}", *g.peek());

    // A local mutex: lock, relock after the guard is gone, exclusive access.
    mutex<i32> m = {};
    io.println("{} {}", bump(&m), bump(&m));
    *m.get_mut() = 40;
    io.println("{}", bump(&m));

    mutex<Noisy> n = mutex::<Noisy>.init(Noisy{.n = 7});
    {
        mutex_guard<Noisy> h = n.lock();
        h.get()->n = 8;
    }
    io.println("end");
    return 0;
}
// STDOUT: 200000
// STDOUT: 500500
// STDOUT: 1 2
// STDOUT: 41
// STDOUT: end
// STDOUT: drop 8
