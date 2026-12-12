// std.heap (F-507, D-087): the C library's heap as an alloc Allocator, for
// hosted targets.
//
//     import alloc.vec.{Vec};
//     import std.heap.{Heap};
//     Vec<str, Heap> names = Vec::<str, Heap>.with(Heap.new());
@mode(controlled) module std.heap;
import alloc.allocator.{Allocator};

extern "C" c_void* malloc(usize n);
extern "C" c_void* aligned_alloc(usize align, usize n);
extern "C" void free(c_void* p);

// malloc's memory is aligned for every fundamental type (16 bytes on the
// supported targets); stricter alignments use aligned_alloc.
public struct Heap { u8 unused; }
impl Heap { public Self new() { return Self{0}; } }

impl Allocator for Heap {
    u8* alloc(Self& self, usize size, usize align) {
        usize n = size == 0 ? 1 : size;
        unsafe {
            if (align <= 16) { return ptr_cast::<u8*>(malloc(n)); }
            return ptr_cast::<u8*>(aligned_alloc(align, (n + align - 1) & ~(align - 1)));
        }
    }
    void free(Self& self, u8* p, usize size, usize align) {
        unsafe { free(ptr_cast::<c_void*>(p)); }
    }
}
