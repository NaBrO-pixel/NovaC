// std.sync (F-702, D-072): blocking synchronisation for hosted Linux
// targets, on futex system calls. Kernel code uses core.sync instead
// (NOVAC_MEMORY_MODEL.md §8.4).
//
//     import std.sync.{mutex, mutex_guard};
//     static const mutex<u64> total = {};
//     { mutex_guard<u64> g = total.lock(); *g.get() += 1; }  // unlocks here
//
// mutex<T> owns the data it protects; a guard reaches it and unlocks when
// dropped (D-078). raw_mutex and condvar guard no data. All of them are
// interior-mutable (they hold core.sync atomics), `Sync`, and valid when
// zero, so `= {}` initialises them. rwlock and once are planned.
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
// not recursive: locking it twice from one thread deadlocks. mutex<T> is
// the one to use for data; this one is for protocols of the caller's own.
public struct raw_mutex {
    atomic<u32> state;
}

impl raw_mutex {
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
    public void wait(const Self& self, const raw_mutex& m) {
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

// A lock owning the data it protects (D-078): the data is reached only
// through the guard that lock() returns, and the guard's destructor
// unlocks. `T` must be `Send`, as whichever thread holds the lock reaches
// the data; the mutex is then `Sync`. `= {}` zeroes the data too. It is
// not Copy: a copy would duplicate the data, and the lock state with it.
@unsafe_impl(Sync)
@nocopy
public struct mutex<T: Send> {
    raw_mutex raw;
    T data;
}

impl<T: Send> mutex<T> {
    // An unlocked mutex owning `data`: `mutex::<Job>.init(j)`. (`= {}`
    // makes one with zeroed data, where the caller could zero a T itself.)
    public Self init(T data) { return Self{.data = data}; }
    // Acquires the lock, sleeping while another thread holds it. The guard
    // borrows the mutex and unlocks it when dropped.
    public mutex_guard<T> lock(const Self& self) {
        self->raw.lock();
        return mutex_guard<T>{.m = self};
    }
    // The data, through exclusive access to the mutex itself: nothing else
    // can reach it, so no locking is needed.
    public T& get_mut(Self& self) { return &mut self->data; }
}

// Proof that its holder locked a mutex<T>. Not Copy: it unlocks once.
public struct mutex_guard<'a, T: Send> {
    const mutex<T>&'a m;
}

impl<'a, T: Send> mutex_guard<'a, T> {
    // The protected data, for as long as the guard is borrowed.
    public T& get(Self& self) {
        unsafe { return &mut *ptr_cast_mut::<T*>(&self->m->data); }
    }
    // The protected data, read-only.
    public const T& peek(const Self& self) { return &self->m->data; }
    public void drop(Self& self) { self->m->raw.unlock(); }
}

// Unlocks g's mutex, sleeps until cv is notified, and relocks it; g stays
// valid. Wake-ups may be spurious, so wait in a loop that re-tests the
// condition.
public void wait<'a, T: Send>(const condvar& cv, mutex_guard<'a, T>& g) {
    cv->wait(&g->m->raw);
}
