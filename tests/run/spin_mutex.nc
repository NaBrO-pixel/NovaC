// core.sync.spin_mutex<T> (D-078): four threads add to a struct behind
// a spin lock through its guard; init() with a starting value; exclusive
// access without locking; the guard unlocking at the end of each scope.
@mode(controlled) module spin_mutex_run;
import core.sync.{spin_mutex, spin_guard};
import std.thread;
import std.io;

struct Stats { u64 sum; u32 calls; }
static const spin_mutex<Stats> stats = {};

void work(u32 id) {
    for (u32 i = 0; i < 50000; i++) {
        spin_guard<Stats> g = stats.lock();
        Stats& s = g.get();
        s->sum += u64(id);
        s->calls += 1;
    }
}

int main(void) {
    thread.thread a = thread.spawn(work, u32(1));
    thread.thread b = thread.spawn(work, u32(2));
    thread.thread c = thread.spawn(work, u32(3));
    thread.thread d = thread.spawn(work, u32(4));
    thread.join(a);
    thread.join(b);
    thread.join(c);
    thread.join(d);
    {
        spin_guard<Stats> g = stats.lock();
        io.println("{} {} {}", g.peek()->sum, g.peek()->calls, stats.is_locked());
    }
    io.println("{}", stats.is_locked());

    spin_mutex<i64> local = spin_mutex::<i64>.init(-5);
    *local.get_mut() *= 2;
    {
        spin_guard<i64> g = local.lock();
        *g.get() += 1;
    }
    spin_guard<i64> g = local.lock();
    io.println("{}", *g.peek());
    return 0;
}
// STDOUT: 500000 200000 true
// STDOUT: false
// STDOUT: -9
