// alloc.vec (F-507, D-087): a growable array in memory from an Allocator.
//
//     import alloc.vec.{Vec};
//     import std.heap.{Heap};
//     Vec<i32, Heap> v = Vec::<i32, Heap>.with(Heap.new());
//     v.push(1);
//     i32 first = *v.at(0);
//     if (v.pop() is some(x)) { ... }
//
// Elements are dropped when removed or when the Vec is. Out of memory
// panics. `as_slice` and `as_mut_slice` borrow the elements as a slice
// (D-090).
@mode(controlled) module alloc.vec;
import alloc.allocator.{Allocator};

public struct Vec<T, A: Allocator> { T* data; usize len; usize cap; A a; }

impl<T, A: Allocator> Vec<T, A> {
    // An empty Vec that allocates from a; nothing is allocated yet.
    public Self with(A a) { return Self{null, 0, 0, a}; }

    public usize len(const Self& self) { return self->len; }
    public bool is_empty(const Self& self) { return self->len == 0; }
    public usize capacity(const Self& self) { return self->cap; }

    // Makes room for at least n more elements.
    public void reserve(Self& self, usize n) {
        if (self->cap - self->len >= n) { return; }
        usize want = self->len + n;
        usize nc = self->cap == 0 ? 4 : self->cap * 2;
        if (nc < want) { nc = want; }
        self->grow(nc);
    }

    public void push(Self& self, T v) {
        if (self->len == self->cap) { self->reserve(1); }
        unsafe { ptr_write::<T>(self->data + self->len, v); }
        self->len += 1;
    }

    // The last element, removed; none when empty.
    public optional<T> pop(Self& self) {
        if (self->len == 0) { return none; }
        self->len -= 1;
        unsafe { return some(ptr_read::<T>(self->data + self->len)); }
    }

    // The elements as a slice, borrowing the Vec (D-090).
    public slice<const T> as_slice(const Self& self) {
        const T* p = self->first();
        unsafe { return slice_from_raw(p, self->len); }
    }
    public slice<T> as_mut_slice(Self& self) {
        T* p = self->first();
        unsafe { return slice_from_raw(p, self->len); }
    }
    // The first element's address; an aligned non-null one when nothing
    // is allocated, as a slice's pointer must be.
    T* first(const Self& self) {
        if (self->data != null) { return self->data; }
        unsafe { return ptr_from_addr::<T>(alignof(T)); }
    }

    // Element i; panics when i >= len.
    public const T& at(const Self& self, usize i) {
        if (i >= self->len) { panic("Vec.at: index out of bounds"); }
        unsafe { return &*(self->data + i); }
    }
    public T& at_mut(Self& self, usize i) {
        if (i >= self->len) { panic("Vec.at_mut: index out of bounds"); }
        unsafe { return &mut *(self->data + i); }
    }

    // Puts v at index i (0 <= i <= len), shifting the rest up.
    public void insert(Self& self, usize i, T v) {
        if (i > self->len) { panic("Vec.insert: index out of bounds"); }
        if (self->len == self->cap) { self->reserve(1); }
        unsafe {
            for (usize k = self->len; k > i; k--) { ptr_write::<T>(self->data + k, ptr_read::<T>(self->data + (k - 1))); }
            ptr_write::<T>(self->data + i, v);
        }
        self->len += 1;
    }

    // Element i, removed, shifting the rest down; panics when i >= len.
    public T remove(Self& self, usize i) {
        if (i >= self->len) { panic("Vec.remove: index out of bounds"); }
        unsafe {
            T v = ptr_read::<T>(self->data + i);
            for (usize k = i + 1; k < self->len; k++) { ptr_write::<T>(self->data + (k - 1), ptr_read::<T>(self->data + k)); }
            self->len -= 1;
            return v;
        }
    }

    // Drops every element; the memory is kept.
    public void clear(Self& self) {
        while (self->len > 0) {
            self->len -= 1;
            unsafe { T dead = ptr_read::<T>(self->data + self->len); }
        }
    }

    void grow(Self& self, usize nc) {
        if (sizeof(T) == 0) { // nothing to store: any aligned, non-null address
            unsafe { self->data = ptr_from_addr::<T>(alignof(T)); }
            self->cap = 18446744073709551615;
            return;
        }
        u8* raw = self->a.alloc(nc * sizeof(T), alignof(T));
        if (addr(raw) == 0) { panic("Vec: out of memory"); }
        unsafe {
            T* nd = ptr_cast::<T*>(raw);
            for (usize i = 0; i < self->len; i++) { ptr_write::<T>(nd + i, ptr_read::<T>(self->data + i)); }
            if (self->cap > 0) { self->a.free(ptr_cast::<u8*>(self->data), self->cap * sizeof(T), alignof(T)); }
            self->data = nd;
        }
        self->cap = nc;
    }

    void drop(Self& self) {
        self->clear();
        if (self->cap > 0 && sizeof(T) > 0) {
            unsafe { self->a.free(ptr_cast::<u8*>(self->data), self->cap * sizeof(T), alignof(T)); }
        }
    }
}
