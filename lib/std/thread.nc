// std.thread (F-702, D-072): OS threads on hosted Linux targets, over the
// C library's POSIX threads.
//
//     import std.thread;
//     void work(u64 n) { ... }
//     thread.thread t = thread.spawn(work, 1000);
//     thread.join(t);
//
// spawn takes a function and one argument of a `Send` type, which moves to
// the new thread; there are no closures yet (Q-05), so shared state is
// passed in the argument (a struct of `Send` fields) or kept in `const`
// statics of `Sync` types (core.sync's atomics, std.sync's mutex). A thread
// that is never joined keeps running; its resources are released when the
// process exits. `thread` is not Copy, so a thread is joined at most once.
@mode(controlled) module std.thread;

extern "C" c_int pthread_create(u64* t, const c_void* attr, @callconv(c) c_void* fn(c_void*) f, c_void* arg);
extern "C" c_int pthread_join(u64 t, c_void** ret);
extern "C" c_int sched_yield();
extern "C" c_int usleep(u32 us);
extern "C" c_void* malloc(usize n);
extern "C" void free(c_void* p);

// A running thread, to be joined once.
@nocopy public struct thread {
    u64 id;
}

// What the new thread receives: `run` comes first so that the C entry
// point can call it without knowing T.
struct Start<T> {
    void fn(u8*) run;
    void fn(T) f;
    T arg;
}

// Moves the function and its argument out of the block, frees it, and
// calls the function.
void run<T: Send>(u8* raw) {
    unsafe {
        Start<T>* s = ptr_cast_mut::<Start<T>*>(raw);
        void fn(T) f = s->f;
        T arg = ptr_read::<T>(&s->arg);
        free(ptr_cast_mut::<c_void*>(raw));
        f(arg);
    }
}

extern "C" c_void* nova_thread_entry(c_void* p) {
    unsafe {
        void fn(u8*) r = *ptr_cast::<const void fn(u8*)*>(p);
        r(ptr_cast_mut::<u8*>(p));
    }
    return null;
}

// Starts a thread running f(arg); panics if the C library cannot (out of
// memory or threads). A fallible form returning a result waits for moves
// out of optional and result payloads of non-Copy types.
public thread spawn<T: Send + Owned>(void fn(T) f, T arg) {
    unsafe {
        Start<T>* s = ptr_cast_mut::<Start<T>*>(malloc(sizeof(Start<T>)));
        if (s == null) { panic("thread.spawn: out of memory"); }
        s->run = run::<T>;
        s->f = f;
        ptr_write::<T>(&mut s->arg, arg);
        u64 id = 0;
        if (pthread_create(&mut id, null, nova_thread_entry, ptr_cast_mut::<c_void*>(s)) != 0) {
            panic("thread.spawn: the C library could not start a thread");
        }
        thread t = {id};
        return t;
    }
}

// Waits for t to finish. Whether it could (false only if the C library
// refused, which a thread from spawn joined once does not cause).
public bool join(thread t) {
    unsafe { return pthread_join(t.id, null) == 0; }
}

// Lets another thread run.
public void yield_now() {
    unsafe { sched_yield(); }
}

// Sleeps for at least `ms` milliseconds.
public void sleep_ms(u32 ms) {
    unsafe {
        for (u32 left = ms; left > 0;) {
            u32 n = left > 1000 ? 1000 : left;
            usleep(n * 1000);
            left = left - n;
        }
    }
}
