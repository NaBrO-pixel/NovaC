// kheap64.nc - NovarisOS kernel/kheap64.c ported to NovaC: the kernel heap,
// with an address-ordered block list for coalescing and a free list for
// searching. The same symbols, block layout and behaviour as the C file
// (include/kheap64.h); the design comments are in the C original.
@mode(kernel) module kheap64;

// include/kheap64.h
constexpr u64 KHEAP64_BASE = 0xFFFF900000000000; // PML4 slot 288
constexpr u64 KHEAP64_MAX_SIZE = 256 * 1024 * 1024;
constexpr u64 KHEAP64_INITIAL = 64 * 1024;
constexpr u64 KHEAP64_ALIGN = 16;

// include/paging64.h, include/pmm64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PAGE64_PRESENT = 1 << 0;
constexpr u64 PAGE64_WRITE = 1 << 1;
constexpr c_int PAGING64_OK = 0;
extern "C" c_int paging64_map(u64 virt, u64 phys, u64 flags);
extern "C" u64 pmm64_alloc_frame();
extern "C" void pmm64_free_frame(u64 phys);

// 32 bytes, a multiple of KHEAP64_ALIGN, so every payload is 16-aligned.
struct block {
    u64 size;     // usable bytes following this header
    block* prev;  // address order
    block* next;  // address order
    u64 used;     // a full word, to keep the header 16-aligned
}

// Overlaid on the payload of a free block only.
struct free_link {
    block* fnext;
    block* fprev;
}

constexpr u64 MIN_PAYLOAD = u64(sizeof(free_link));
constexpr u64 HEADER = u64(sizeof(block));

static block* heap_head = null;
static block* heap_tail = null;
static block* free_head = null;
static u64 heap_end = 0;
static u64 stat_steps = 0;
static u64 stat_calls = 0;
static u64 double_frees = 0;

unsafe free_link* flink(block* b) { return ptr_cast::<free_link*>(b + 1); }

u64 align_up(u64 v, u64 a) { return (v + a - 1) & ~(a - 1); }

unsafe bool adjacent(block* a, block* b) {
    return ptr_cast::<u8*>(a + 1) + usize(a->size) == ptr_cast::<u8*>(b);
}

unsafe void freelist_insert(block* b) {
    flink(b)->fprev = null;
    flink(b)->fnext = free_head;
    if (free_head != null) flink(free_head)->fprev = b;
    free_head = b;
}

unsafe void freelist_remove(block* b) {
    block* p = flink(b)->fprev;
    block* n = flink(b)->fnext;
    if (p != null) flink(p)->fnext = n;
    else free_head = n;
    if (n != null) flink(n)->fprev = p;
}

// Absorb b->next into b. Both must be free and adjacent.
unsafe void merge_next(block* b) {
    block* n = b->next;
    freelist_remove(n);
    b->size += HEADER + n->size;
    b->next = n->next;
    if (n->next != null) n->next->prev = b;
    if (n == heap_tail) heap_tail = b;
}

// Maps pages up to new_end; false if physical memory ran out partway.
unsafe bool heap_expand(u64 new_end) {
    while (heap_end < new_end) {
        u64 phys = pmm64_alloc_frame();
        if (phys == 0) return false;
        if (paging64_map(heap_end, phys, PAGE64_PRESENT | PAGE64_WRITE) != PAGING64_OK) {
            pmm64_free_frame(phys);
            return false;
        }
        heap_end += PAGE64_SIZE;
    }
    return true;
}

extern "C" void kheap64_init() {
    unsafe {
        heap_head = null;
        heap_tail = null;
        free_head = null;
        heap_end = KHEAP64_BASE;
        stat_steps = 0;
        stat_calls = 0;
        double_frees = 0;

        if (!heap_expand(KHEAP64_BASE + KHEAP64_INITIAL)) return;
        if (heap_end == KHEAP64_BASE) return;

        heap_head = ptr_from_addr::<block>(usize(KHEAP64_BASE));
        heap_head->size = (heap_end - KHEAP64_BASE) - HEADER;
        heap_head->used = 0;
        heap_head->prev = null;
        heap_head->next = null;
        heap_tail = heap_head;
        freelist_insert(heap_head);
    }
}

// Split b to hold exactly `size` bytes if the remainder can be a block.
unsafe void split(block* b, u64 size) {
    if (b->size < size + HEADER + MIN_PAYLOAD) return;
    block* rest = ptr_cast::<block*>(ptr_cast::<u8*>(b + 1) + usize(size));
    rest->size = b->size - size - HEADER;
    rest->used = 0;
    rest->prev = b;
    rest->next = b->next;
    if (b->next != null) b->next->prev = rest;
    b->next = rest;
    if (b == heap_tail) heap_tail = rest;
    b->size = size;
    freelist_insert(rest);
}

// New space at the top of the heap becomes one free block, merged with
// the previous block if that is free.
unsafe bool grow(u64 payload_needed) {
    u64 want = align_up(HEADER + payload_needed, PAGE64_SIZE);
    u64 old_end = heap_end;
    if (heap_end + want > KHEAP64_BASE + KHEAP64_MAX_SIZE) return false;
    if (!heap_expand(heap_end + want)) {
        // Partial growth is usable if it holds a header and a payload.
        if (heap_end - old_end < HEADER + MIN_PAYLOAD) return false;
    }
    block* b = ptr_from_addr::<block>(usize(old_end));
    b->size = (heap_end - old_end) - HEADER;
    b->used = 0;
    b->prev = heap_tail;
    b->next = null;
    if (heap_tail != null) heap_tail->next = b;
    else heap_head = b;
    heap_tail = b;
    freelist_insert(b);
    if (b->prev != null && b->prev->used == 0 && adjacent(b->prev, b)) merge_next(b->prev);
    return true;
}

extern "C" c_void* kmalloc64(usize size) {
    unsafe {
        if (size == 0) return null;
        u64 want = align_up(u64(size) < MIN_PAYLOAD ? MIN_PAYLOAD : u64(size), KHEAP64_ALIGN);
        bool grown = false;
        stat_calls += 1;
        while (true) {
            // The free list, and only the free list.
            block* b = free_head;
            while (b != null) {
                stat_steps += 1;
                if (b->size >= want) {
                    freelist_remove(b);
                    split(b, want);
                    b->used = 1;
                    return ptr_cast::<c_void*>(b + 1);
                }
                b = flink(b)->fnext;
            }
            if (grown) return null;
            if (!grow(want)) return null;
            grown = true;
        }
    }
}

extern "C" void kfree64(c_void* ptr) {
    unsafe {
        if (ptr == null) return;
        block* b = ptr_cast::<block*>(ptr) - 1;
        // Freeing twice is counted rather than obeyed.
        if (b->used == 0) {
            double_frees += 1;
            return;
        }
        b->used = 0;
        freelist_insert(b);
        if (b->next != null && b->next->used == 0 && adjacent(b, b->next)) merge_next(b);
        if (b->prev != null && b->prev->used == 0 && adjacent(b->prev, b)) merge_next(b->prev);
    }
}

extern "C" void kheap64_stats(u64* used, u64* total) {
    unsafe {
        u64 u = 0;
        u64 t = 0;
        block* b = heap_head;
        while (b != null) {
            t += b->size + HEADER;
            if (b->used != 0) u += b->size + HEADER;
            b = b->next;
        }
        if (used != null) *used = u;
        if (total != null) *total = t;
    }
}

extern "C" void kheap64_walk_stats(u64* steps, u64* calls) {
    unsafe {
        if (steps != null) *steps = stat_steps;
        if (calls != null) *calls = stat_calls;
    }
}

extern "C" u64 kheap64_double_frees() { unsafe { return double_frees; } }

extern "C" u64 kheap64_free_blocks() {
    unsafe {
        u64 n = 0;
        block* b = free_head;
        while (b != null) {
            n += 1;
            b = flink(b)->fnext;
        }
        return n;
    }
}
