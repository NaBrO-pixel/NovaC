// @thread_local statics (D-092): each thread has its own instance, starting
// from the initialiser. Four threads count into their own copy; main's copy
// and a shared static are checked afterwards.
@mode(controlled) module thread_local;
import std.thread;
import core.sync.{atomic, Ordering};
import std.io;

@thread_local static u64 mine = 7;
@thread_local static u32[4] scratch = {1, 2, 3, 4};
static const atomic<u64> sum = {};

void work(u64 n) {
    unsafe {
        for (u64 i = 0; i < n; i++) mine = mine + 1;
        scratch[0] = u32(n);
        u64 got = mine + u64(scratch[0]) + u64(scratch[3]);
        sum.fetch_add(got, Ordering.relaxed);
    }
}

int main(void) {
    unsafe { mine = 1000; }
    thread.thread a = thread.spawn(work, 10);
    thread.thread b = thread.spawn(work, 20);
    thread.thread c = thread.spawn(work, 30);
    thread.thread d = thread.spawn(work, 40);
    thread.join(a);
    thread.join(b);
    thread.join(c);
    thread.join(d);
    u64 m = 0;
    u32 s0 = 0;
    unsafe { m = mine; s0 = scratch[0]; }
    // Each thread: (7 + n) + n + 4, so 4*11 + 2*100 = 244.
    io.println("{} {} {}", sum.load(Ordering.relaxed), m, s0);
    return 0;
}
// STDOUT: 244 1000 1
