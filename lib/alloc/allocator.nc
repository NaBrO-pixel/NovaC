// alloc.allocator (F-507, D-021, D-087): the interface the heap containers
// of `alloc` are parameterised by. `alloc` never assumes a heap exists: a
// hosted program passes std.heap.Heap, a kernel its own page or slab
// allocator, a test or an early boot stage a Bump over a static buffer.
@mode(controlled) module alloc.allocator;

// size bytes aligned to align (a power of two); null when out of memory.
// free gets back exactly the size and align that alloc was given.
public interface Allocator {
    u8* alloc(Self& self, usize size, usize align);
    void free(Self& self, u8* p, usize size, usize align);
}

// Hands out a fixed region front to back and never reuses memory: free
// does nothing. Made over memory the caller owns for as long as the Bump
// and what it allocated are used.
public struct Bump { u8* base; usize cap; usize used; }

impl Bump {
    // The caller guarantees that [base, base + cap) is writable memory
    // that outlives the Bump and everything allocated from it.
    public unsafe Self over(u8* base, usize cap) { return Self{base, cap, 0}; }
    // A Bump with no memory: every allocation fails.
    public Self empty() { return Self{null, 0, 0}; }
    public usize used(const Self& self) { return self->used; }
}

impl Allocator for Bump {
    u8* alloc(Self& self, usize size, usize align) {
        usize start = addr(self->base) + self->used;
        usize aligned = (start + align - 1) & ~(align - 1);
        usize skip = aligned - start;
        if (skip > self->cap - self->used || size > self->cap - self->used - skip) { return null; }
        self->used += skip + size;
        unsafe { return self->base + (self->used - size); }
    }
    void free(Self& self, u8* p, usize size, usize align) {}
}
