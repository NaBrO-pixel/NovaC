// std.sync (F-702, D-072): blocking synchronisation for hosted Linux
// targets, on futex system calls. Kernel code uses core.sync instead
// (NOVAC_MEMORY_MODEL.md §8.4).
//
//     import std.sync.{mutex, condvar};
//     static const mutex m = {};
//     m.lock();  ...  m.unlock();
//
// Both types are interior-mutable (they hold core.sync atomics), `Sync`,
// and valid when zero, so `= {}` initialises them. mutex<T>, owning the data
// it protects behind a guard, needs lifetime parameters on generic types
// (planned); rwlock and once are planned.
@mode(controlled) module std.sync;
import core.sync.{atomic, Ordering};

extern "C" c_long syscall(c_long n, ...);

@cfg(target.arch == "x86_64") constexpr c_long SYS_FUTEX = 202;
@cfg(target.arch != "x86_64") constexpr c_long SYS_FUTEX = 98; // aarch64, riscv64
constexpr c_int FUTEX_WAIT_PRIVATE = 128;
constexpr c_int FUTEX_WAKE_PRIVATE = 129;

// Sleeps while *a == expected (or until woken, or spuriously).
void futex_wait(const atomic<u32>& a, u32 expected) {
    const c_void* nil = null;
    unsafe { syscall(SYS_FUTEX, ptr_cast::<const u32*>(&*a), FUTEX_WAIT_PRIVATE, expected, nil, nil, 0); }
}

// Wakes up to n threads sleeping on a.
void futex_wake(const atomic<u32>& a, c_int n) {
    const c_void* nil = null;
    unsafe { syscall(SYS_FUTEX, ptr_cast::<const u32*>(&*a), FUTEX_WAKE_PRIVATE, n, nil, nil, 0); }
}

// A mutual-exclusion lock guarding no data (U. Drepper, "Futexes Are
// Tricky", mutex 2): 0 unlocked, 1 locked, 2 locked with sleepers. It is
// not recursive: locking it twice from one thread deadlocks.
public struct mutex {
    atomic<u32> state;
}

impl mutex {
    // Acquires the lock, sleeping while another thread holds it.
    public void lock(const Self& self) {
        u32 c = 0;
        if (self->state.compare_exchange(0, 1, Ordering.acquire, Ordering.relaxed) is err(now)) { c = now; }
        if (c == 0) { return; }
        if (c != 2) { c = self->state.swap(2, Ordering.acquire); }
        while (c != 0) {
            futex_wait(&self->state, 2);
            c = self->state.swap(2, Ordering.acquire);
        }
    }
    // Acquires the lock if it is free; whether it did.
    public bool try_lock(const Self& self) {
        return self->state.compare_exchange(0, 1, Ordering.acquire, Ordering.relaxed) is ok;
    }
    // Releases the lock, waking one sleeper if there is one. Releasing a
    // lock another thread holds is a logic error, not undefined behaviour.
    public void unlock(const Self& self) {
        if (self->state.fetch_sub(1, Ordering.release) != 1) {
            self->state.store(0, Ordering.release);
            futex_wake(&self->state, 1);
        }
    }
}

// A condition variable: wait() releases a mutex and sleeps until notified,
// then reacquires it. Wake-ups may be spurious, so wait in a loop that
// re-tests the condition.
public struct condvar {
    atomic<u32> seq;
}

impl condvar {
    // Unlocks m (which the caller holds), sleeps until a notify, relocks m.
    public void wait(const Self& self, const mutex& m) {
        u32 s = self->seq.load(Ordering.relaxed);
        m->unlock();
        futex_wait(&self->seq, s);
        m->lock();
    }
    // Wakes one waiting thread.
    public void notify_one(const Self& self) {
        self->seq.fetch_add(1, Ordering.release);
        futex_wake(&self->seq, 1);
    }
    // Wakes every waiting thread.
    public void notify_all(const Self& self) {
        self->seq.fetch_add(1, Ordering.release);
        futex_wake(&self->seq, 2147483647);
    }
}
