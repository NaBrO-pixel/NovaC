// core.sync (F-700, D-070): atomic types and a spin lock, with the C++11
// memory model as LLVM implements it (NOVAC_MEMORY_MODEL.md §8). No OS
// dependency: usable from kernels and freestanding programs.
//
//     import core.sync.{atomic, Ordering};
//     static const atomic<u64> hits = {};
//     hits.fetch_add(1, Ordering.relaxed);
//     u64 n = hits.load(Ordering.acquire);
//
// atomic<T>, atomic_bool and atomic_ptr<T> are interior-mutable: their
// methods take `const Self&`, so a value shared between threads (a `const`
// static, or a `const` reference) can be modified through them, and a
// `const` static of these types is placed in writable memory (D-070).
// Fences are the builtins `fence(ord)` and `compiler_fence(ord)`.
//
// Orderings are values of `Ordering`. One that does not suit the operation
// (a `release` load, an `acquire` store, a `release` failure ordering)
// panics; with a constant ordering the switch folds away at -O1 and above.
// The builtins underneath (`atomic_load::<T>(p, acquire)`, ...) reject such
// orderings at compile time (E4050).
//
// Every type here has alignment equal to its size, as atomic access needs.
// 1-, 2-, 4- and 8-byte operations are lock-free on all version-1 targets
// (RISC-V: the A extension, part of RV64GC).
@mode(controlled) module core.sync;
import core.arch;

public enum Ordering : u8 { relaxed, acquire, release, acq_rel, seq_cst }

// An integer accessed only atomically. `= {}` initialises it to zero.
public struct atomic<T: Integer> {
    T v;
}

impl<T: Integer> atomic<T> {
    // The value, for an owner with exclusive access: no other thread can
    // be accessing it, so no atomic operation is needed.
    public T get(const Self& self) { return self->v; }
    // Sets the value through exclusive access (no atomic operation).
    public void set(Self& self, T v) { self->v = v; }
    // The value, read atomically. `o`: relaxed, acquire or seq_cst.
    public T load(const Self& self, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            switch (o) {
            case Ordering.relaxed: return atomic_load::<T>(p, relaxed);
            case Ordering.acquire: return atomic_load::<T>(p, acquire);
            case Ordering.seq_cst: return atomic_load::<T>(p, seq_cst);
            default: panic("atomic load: `release` and `acq_rel` are not load orderings");
            }
        }
    }
    // Writes `v` atomically. `o`: relaxed, release or seq_cst.
    public void store(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: atomic_store::<T>(p, x, relaxed); return;
            case Ordering.release: atomic_store::<T>(p, x, release); return;
            case Ordering.seq_cst: atomic_store::<T>(p, x, seq_cst); return;
            default: panic("atomic store: `acquire` and `acq_rel` are not store orderings");
            }
        }
    }
    // Writes `v` and returns the previous value. Any ordering.
    public T swap(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_swap::<T>(p, x, relaxed);
            case Ordering.acquire: return atomic_swap::<T>(p, x, acquire);
            case Ordering.release: return atomic_swap::<T>(p, x, release);
            case Ordering.acq_rel: return atomic_swap::<T>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_swap::<T>(p, x, seq_cst);
            }
        }
    }
    // Adds `v` (wrapping) and returns the previous value. Any ordering.
    public T fetch_add(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_add::<T>(p, x, relaxed);
            case Ordering.acquire: return atomic_fetch_add::<T>(p, x, acquire);
            case Ordering.release: return atomic_fetch_add::<T>(p, x, release);
            case Ordering.acq_rel: return atomic_fetch_add::<T>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_fetch_add::<T>(p, x, seq_cst);
            }
        }
    }
    // Subtracts `v` (wrapping) and returns the previous value. Any ordering.
    public T fetch_sub(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_sub::<T>(p, x, relaxed);
            case Ordering.acquire: return atomic_fetch_sub::<T>(p, x, acquire);
            case Ordering.release: return atomic_fetch_sub::<T>(p, x, release);
            case Ordering.acq_rel: return atomic_fetch_sub::<T>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_fetch_sub::<T>(p, x, seq_cst);
            }
        }
    }
    // Bitwise-ands `v` in and returns the previous value. Any ordering.
    public T fetch_and(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_and::<T>(p, x, relaxed);
            case Ordering.acquire: return atomic_fetch_and::<T>(p, x, acquire);
            case Ordering.release: return atomic_fetch_and::<T>(p, x, release);
            case Ordering.acq_rel: return atomic_fetch_and::<T>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_fetch_and::<T>(p, x, seq_cst);
            }
        }
    }
    // Bitwise-ors `v` in and returns the previous value. Any ordering.
    public T fetch_or(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_or::<T>(p, x, relaxed);
            case Ordering.acquire: return atomic_fetch_or::<T>(p, x, acquire);
            case Ordering.release: return atomic_fetch_or::<T>(p, x, release);
            case Ordering.acq_rel: return atomic_fetch_or::<T>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_fetch_or::<T>(p, x, seq_cst);
            }
        }
    }
    // Bitwise-xors `v` in and returns the previous value. Any ordering.
    public T fetch_xor(const Self& self, T v, Ordering o) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_xor::<T>(p, x, relaxed);
            case Ordering.acquire: return atomic_fetch_xor::<T>(p, x, acquire);
            case Ordering.release: return atomic_fetch_xor::<T>(p, x, release);
            case Ordering.acq_rel: return atomic_fetch_xor::<T>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_fetch_xor::<T>(p, x, seq_cst);
            }
        }
    }
    // If the value is `expected`, writes `desired`: ok(the previous value), else err(the current
    // value). `failure` (relaxed, acquire or seq_cst) orders the read when nothing is written.
    public result<T, T> compare_exchange(const Self& self, T expected, T desired, Ordering success, Ordering failure) {
        unsafe {
        T* p = ptr_cast_mut::<T*>(&self->v);
            T e = expected;
            T d = desired;
            T old = e;
            switch (success) {
            case Ordering.relaxed:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T>(p, e, d, relaxed, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T>(p, e, d, relaxed, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T>(p, e, d, relaxed, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.acquire:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T>(p, e, d, acquire, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T>(p, e, d, acquire, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T>(p, e, d, acquire, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.release:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T>(p, e, d, release, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T>(p, e, d, release, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T>(p, e, d, release, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.acq_rel:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T>(p, e, d, acq_rel, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T>(p, e, d, acq_rel, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T>(p, e, d, acq_rel, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.seq_cst:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T>(p, e, d, seq_cst, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T>(p, e, d, seq_cst, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T>(p, e, d, seq_cst, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            }
            if (old == e) { return ok(old); }
            return err(old);
        }
    }
}

// A bool accessed only atomically, stored as a u8 (0 or 1).
public struct atomic_bool {
    u8 v;
}

impl atomic_bool {
    // The value, read atomically. `o`: relaxed, acquire or seq_cst.
    public bool load(const Self& self, Ordering o) {
        unsafe {
        u8* p = ptr_cast_mut::<u8*>(&self->v);
            switch (o) {
            case Ordering.relaxed: return atomic_load::<u8>(p, relaxed) != 0;
            case Ordering.acquire: return atomic_load::<u8>(p, acquire) != 0;
            case Ordering.seq_cst: return atomic_load::<u8>(p, seq_cst) != 0;
            default: panic("atomic load: `release` and `acq_rel` are not load orderings");
            }
        }
    }
    // Writes `v` atomically. `o`: relaxed, release or seq_cst.
    public void store(const Self& self, bool v, Ordering o) {
        unsafe {
        u8* p = ptr_cast_mut::<u8*>(&self->v);
            u8 x = (v ? u8(1) : u8(0));
            switch (o) {
            case Ordering.relaxed: atomic_store::<u8>(p, x, relaxed); return;
            case Ordering.release: atomic_store::<u8>(p, x, release); return;
            case Ordering.seq_cst: atomic_store::<u8>(p, x, seq_cst); return;
            default: panic("atomic store: `acquire` and `acq_rel` are not store orderings");
            }
        }
    }
    // Writes `v` and returns the previous value. Any ordering.
    public bool swap(const Self& self, bool v, Ordering o) {
        unsafe {
        u8* p = ptr_cast_mut::<u8*>(&self->v);
            u8 x = (v ? u8(1) : u8(0));
            switch (o) {
            case Ordering.relaxed: return atomic_swap::<u8>(p, x, relaxed) != 0;
            case Ordering.acquire: return atomic_swap::<u8>(p, x, acquire) != 0;
            case Ordering.release: return atomic_swap::<u8>(p, x, release) != 0;
            case Ordering.acq_rel: return atomic_swap::<u8>(p, x, acq_rel) != 0;
            case Ordering.seq_cst: return atomic_swap::<u8>(p, x, seq_cst) != 0;
            }
        }
    }
    // If the value is `expected`, writes `desired`: ok(the previous value), else err(the current
    // value). `failure` (relaxed, acquire or seq_cst) orders the read when nothing is written.
    public result<bool, bool> compare_exchange(const Self& self, bool expected, bool desired, Ordering success, Ordering failure) {
        unsafe {
        u8* p = ptr_cast_mut::<u8*>(&self->v);
            u8 e = (expected ? u8(1) : u8(0));
            u8 d = (desired ? u8(1) : u8(0));
            u8 old = e;
            switch (success) {
            case Ordering.relaxed:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<u8>(p, e, d, relaxed, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<u8>(p, e, d, relaxed, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<u8>(p, e, d, relaxed, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.acquire:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<u8>(p, e, d, acquire, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<u8>(p, e, d, acquire, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<u8>(p, e, d, acquire, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.release:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<u8>(p, e, d, release, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<u8>(p, e, d, release, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<u8>(p, e, d, release, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.acq_rel:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<u8>(p, e, d, acq_rel, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<u8>(p, e, d, acq_rel, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<u8>(p, e, d, acq_rel, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.seq_cst:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<u8>(p, e, d, seq_cst, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<u8>(p, e, d, seq_cst, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<u8>(p, e, d, seq_cst, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            }
            if (old == e) { return ok(old != 0); }
            return err(old != 0);
        }
    }
    // Ands `v` in and returns the previous value. Any ordering.
    public bool fetch_and(const Self& self, bool v, Ordering o) {
        unsafe {
        u8* p = ptr_cast_mut::<u8*>(&self->v);
            u8 x = v ? u8(1) : u8(0);
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_and::<u8>(p, x, relaxed) != 0;
            case Ordering.acquire: return atomic_fetch_and::<u8>(p, x, acquire) != 0;
            case Ordering.release: return atomic_fetch_and::<u8>(p, x, release) != 0;
            case Ordering.acq_rel: return atomic_fetch_and::<u8>(p, x, acq_rel) != 0;
            case Ordering.seq_cst: return atomic_fetch_and::<u8>(p, x, seq_cst) != 0;
            }
        }
    }
    // Ors `v` in and returns the previous value. Any ordering.
    public bool fetch_or(const Self& self, bool v, Ordering o) {
        unsafe {
        u8* p = ptr_cast_mut::<u8*>(&self->v);
            u8 x = v ? u8(1) : u8(0);
            switch (o) {
            case Ordering.relaxed: return atomic_fetch_or::<u8>(p, x, relaxed) != 0;
            case Ordering.acquire: return atomic_fetch_or::<u8>(p, x, acquire) != 0;
            case Ordering.release: return atomic_fetch_or::<u8>(p, x, release) != 0;
            case Ordering.acq_rel: return atomic_fetch_or::<u8>(p, x, acq_rel) != 0;
            case Ordering.seq_cst: return atomic_fetch_or::<u8>(p, x, seq_cst) != 0;
            }
        }
    }
}

// A raw pointer accessed only atomically. `= {}` initialises it to null.
// Send and Sync although it holds a raw pointer: every access is atomic.
@unsafe_impl(Send, Sync)
public struct atomic_ptr<T> {
    T* v;
}

impl<T> atomic_ptr<T> {
    // The value, read atomically. `o`: relaxed, acquire or seq_cst.
    public T* load(const Self& self, Ordering o) {
        unsafe {
        T** p = ptr_cast_mut::<T**>(&self->v);
            switch (o) {
            case Ordering.relaxed: return atomic_load::<T*>(p, relaxed);
            case Ordering.acquire: return atomic_load::<T*>(p, acquire);
            case Ordering.seq_cst: return atomic_load::<T*>(p, seq_cst);
            default: panic("atomic load: `release` and `acq_rel` are not load orderings");
            }
        }
    }
    // Writes `v` atomically. `o`: relaxed, release or seq_cst.
    public void store(const Self& self, T* v, Ordering o) {
        unsafe {
        T** p = ptr_cast_mut::<T**>(&self->v);
            T* x = v;
            switch (o) {
            case Ordering.relaxed: atomic_store::<T*>(p, x, relaxed); return;
            case Ordering.release: atomic_store::<T*>(p, x, release); return;
            case Ordering.seq_cst: atomic_store::<T*>(p, x, seq_cst); return;
            default: panic("atomic store: `acquire` and `acq_rel` are not store orderings");
            }
        }
    }
    // Writes `v` and returns the previous value. Any ordering.
    public T* swap(const Self& self, T* v, Ordering o) {
        unsafe {
        T** p = ptr_cast_mut::<T**>(&self->v);
            T* x = v;
            switch (o) {
            case Ordering.relaxed: return atomic_swap::<T*>(p, x, relaxed);
            case Ordering.acquire: return atomic_swap::<T*>(p, x, acquire);
            case Ordering.release: return atomic_swap::<T*>(p, x, release);
            case Ordering.acq_rel: return atomic_swap::<T*>(p, x, acq_rel);
            case Ordering.seq_cst: return atomic_swap::<T*>(p, x, seq_cst);
            }
        }
    }
    // If the value is `expected`, writes `desired`: ok(the previous value), else err(the current
    // value). `failure` (relaxed, acquire or seq_cst) orders the read when nothing is written.
    public result<T*, T*> compare_exchange(const Self& self, T* expected, T* desired, Ordering success, Ordering failure) {
        unsafe {
        T** p = ptr_cast_mut::<T**>(&self->v);
            T* e = expected;
            T* d = desired;
            T* old = e;
            switch (success) {
            case Ordering.relaxed:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T*>(p, e, d, relaxed, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T*>(p, e, d, relaxed, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T*>(p, e, d, relaxed, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.acquire:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T*>(p, e, d, acquire, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T*>(p, e, d, acquire, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T*>(p, e, d, acquire, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.release:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T*>(p, e, d, release, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T*>(p, e, d, release, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T*>(p, e, d, release, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.acq_rel:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T*>(p, e, d, acq_rel, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T*>(p, e, d, acq_rel, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T*>(p, e, d, acq_rel, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            case Ordering.seq_cst:
                switch (failure) {
                case Ordering.relaxed: old = atomic_cas::<T*>(p, e, d, seq_cst, relaxed); break;
                case Ordering.acquire: old = atomic_cas::<T*>(p, e, d, seq_cst, acquire); break;
                case Ordering.seq_cst: old = atomic_cas::<T*>(p, e, d, seq_cst, seq_cst); break;
                default: panic("compare_exchange: `release` and `acq_rel` are not failure orderings");
                }
                break;
            }
            if (old == e) { return ok(old); }
            return err(old);
        }
    }
}

// A test-and-test-and-set spin lock guarding no data: callers keep the
// data it protects elsewhere. lock() acquires, unlock() releases; both
// spin with a CPU hint. spin_mutex<T>, owning its data behind a guard, needs
// lifetime parameters on generic types (planned).
public struct spin_lock {
    u8 held;
}

impl spin_lock {
    // Acquires the lock, spinning until it is free.
    public void lock(const Self& self) {
        unsafe {
            u8* p = ptr_cast_mut::<u8*>(&self->held);
            for (;;) {
                if (atomic_swap::<u8>(p, 1, acquire) == 0) { return; }
                while (atomic_load::<u8>(p, relaxed) != 0) { arch.spin_hint(); }
            }
        }
    }
    // Acquires the lock if it is free; whether it did.
    public bool try_lock(const Self& self) {
        unsafe {
            u8* p = ptr_cast_mut::<u8*>(&self->held);
            return atomic_load::<u8>(p, relaxed) == 0 && atomic_swap::<u8>(p, 1, acquire) == 0;
        }
    }
    // Releases the lock. Calling it without holding the lock releases
    // another holder's lock: a logic error, not undefined behaviour.
    public void unlock(const Self& self) {
        unsafe { atomic_store::<u8>(ptr_cast_mut::<u8*>(&self->held), 0, release); }
    }
    // Whether some thread holds the lock (a relaxed snapshot).
    public bool is_locked(const Self& self) {
        unsafe { return atomic_load::<u8>(&self->held, relaxed) != 0; }
    }
}

// A spin lock owning the data it protects (D-078), for kernels and
// freestanding code: lock() spins, and the guard it returns reaches the
// data and unlocks when dropped. `T` must be `Send`; the lock is then
// `Sync`. `= {}` zeroes the data, so `static const spin_mutex<u64> ticks
// = {};` works; `spin_mutex::<T>.init(v)` starts from v. Not Copy.
// Interrupt-safe locking (masking interrupts while holding it) is the
// kernel's to build around it (NOVAC_MEMORY_MODEL.md §8.4).
@unsafe_impl(Sync)
@nocopy
public struct spin_mutex<T: Send> {
    spin_lock lk;
    T data;
}

impl<T: Send> spin_mutex<T> {
    public Self init(T data) { return Self{.data = data}; }
    // Acquires the lock, spinning until it is free.
    public spin_guard<T> lock(const Self& self) {
        self->lk.lock();
        return spin_guard<T>{.m = self};
    }
    // Whether some holder has the lock (a relaxed snapshot).
    public bool is_locked(const Self& self) { return self->lk.is_locked(); }
    // The data, through exclusive access to the lock itself.
    public T& get_mut(Self& self) { return &mut self->data; }
}

// Proof that its holder locked a spin_mutex<T>. Not Copy: it unlocks once.
public struct spin_guard<'a, T: Send> {
    const spin_mutex<T>&'a m;
}

impl<'a, T: Send> spin_guard<'a, T> {
    // The protected data, for as long as the guard is borrowed.
    public T& get(Self& self) {
        unsafe { return &mut *ptr_cast_mut::<T*>(&self->m->data); }
    }
    // The protected data, read-only.
    public const T& peek(const Self& self) { return &self->m->data; }
    public void drop(Self& self) { self->m->lk.unlock(); }
}
