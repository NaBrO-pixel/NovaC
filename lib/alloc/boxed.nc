// alloc.boxed (F-507, D-087): one value in memory from an Allocator, owned.
//
//     Box<Node, Heap> b = Box::<Node, Heap>.new(Heap.new(), Node{...});
//     b.get_mut()->next = ...;
//     Node n = b.into_inner();
@mode(controlled) module alloc.boxed;
import alloc.allocator.{Allocator};

public struct Box<T, A: Allocator> { T* p; A a; }

impl<T, A: Allocator> Box<T, A> {
    // v, moved into memory from a. Out of memory panics.
    public Self new(A a, T v) {
        Self b = {null, a};
        if (sizeof(T) == 0) {
            unsafe { b.p = ptr_from_addr::<T>(alignof(T)); }
        } else {
            u8* raw = b.a.alloc(sizeof(T), alignof(T));
            if (addr(raw) == 0) { panic("Box: out of memory"); }
            unsafe { b.p = ptr_cast::<T*>(raw); }
        }
        unsafe { ptr_write::<T>(b.p, v); }
        return b;
    }

    public const T& get(const Self& self) { unsafe { return &*self->p; } }
    public T& get_mut(Self& self) { unsafe { return &mut *self->p; } }

    // The value, moved out; the memory is freed.
    public T into_inner(Self self) {
        unsafe {
            T v = ptr_read::<T>(self.p);
            self.release();
            return v;
        }
    }

    void release(Self& self) {
        if (addr(self->p) != 0 && sizeof(T) > 0) {
            unsafe { self->a.free(ptr_cast::<u8*>(self->p), sizeof(T), alignof(T)); }
        }
        self->p = null;
    }

    void drop(Self& self) {
        if (addr(self->p) == 0) { return; }
        unsafe { T dead = ptr_read::<T>(self->p); }
        self->release();
    }
}
