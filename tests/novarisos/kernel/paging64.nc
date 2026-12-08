// paging64.nc - NovarisOS kernel/paging64.c ported to NovaC: four-level
// paging through a PML4 that maps itself. The same symbols and behaviour
// as the C file (include/paging64.h); the derivation of the recursive
// addresses is in the C original.
//
// Port notes:
// - The C's index macros are functions; the tables are reached through
//   raw pointers built with ptr_from_addr, as the C casts integers.
// - The two loops that step through physical memory wrap as the C's do
//   (`+%`), so a request that runs to the top of the address space ends
//   the way it does in C rather than with a NovaC overflow panic.
@mode(kernel) module paging64;

// include/paging64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PAGE64_PRESENT = 1 << 0;
constexpr u64 PAGE64_WRITE = 1 << 1;
constexpr u64 PAGE64_USER = 1 << 2;
constexpr u64 PAGE64_PWT = 1 << 3;
constexpr u64 PAGE64_PCD = 1 << 4;
constexpr u64 PAGE64_HUGE = 1 << 7;
constexpr c_int PAGING64_OK = 0;
constexpr c_int PAGING64_NOMEM = -1;       // no frame for an intermediate table
constexpr c_int PAGING64_HUGE_IN_WAY = -2; // a 2MB/1GB page already covers it
constexpr c_int PAGING64_NOT_MAPPED = -3;
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;

extern "C" u64 pmm64_alloc_frame();

constexpr u64 REC = 510;
constexpr u64 SIGN_EXT = 0xFFFF000000000000;
constexpr u64 ADDR_MASK = 0x000FFFFFFFFFF000; // physical address bits of a PTE
constexpr u64 HUGE_SIZE = 0x200000;

u64 pml4_idx(u64 v) { return (v >> 39) & 0x1FF; }
u64 pdpt_idx(u64 v) { return (v >> 30) & 0x1FF; }
u64 pd_idx(u64 v) { return (v >> 21) & 0x1FF; }
u64 pt_idx(u64 v) { return (v >> 12) & 0x1FF; }

static u64 tables_allocated = 0;
static u64 physmap_bytes = 0;

unsafe u64* table_at(u64 a) { return ptr_from_addr::<u64>(usize(a)); }
unsafe u64* pml4_addr() { return table_at(SIGN_EXT | (REC << 39) | (REC << 30) | (REC << 21) | (REC << 12)); }
unsafe u64* pdpt_addr(u64 v) {
    return table_at(SIGN_EXT | (REC << 39) | (REC << 30) | (REC << 21) | (pml4_idx(v) << 12));
}
unsafe u64* pd_addr(u64 v) {
    return table_at(SIGN_EXT | (REC << 39) | (REC << 30) | (pml4_idx(v) << 21) | (pdpt_idx(v) << 12));
}
unsafe u64* pt_addr(u64 v) {
    return table_at(SIGN_EXT | (REC << 39) | (pml4_idx(v) << 30) | (pdpt_idx(v) << 21) | (pd_idx(v) << 12));
}

unsafe void invlpg(u64 v) { asm volatile ("invlpg (%0)" : : "r"(v) : "memory"); }
unsafe u64 read_cr3() {
    u64 v = 0;
    asm volatile ("mov %%cr3, %0" : "=r"(v));
    return v;
}
unsafe void write_cr3(u64 v) { asm volatile ("mov %0, %%cr3" : : "r"(v) : "memory"); }

unsafe void zero_table(u64* table) {
    for (usize i = 0; i < 512; i++) table[i] = 0;
}

extern "C" void paging64_init() {
    unsafe {
        // boot64.s left CR3 at a PML4 inside the kernel image, reachable
        // through the KERNEL_VMA window.
        u64 pml4_phys = read_cr3() & ADDR_MASK;
        u64* boot_pml4 = table_at(0xFFFFFFFF80000000 + pml4_phys);
        boot_pml4[usize(REC)] = pml4_phys | PAGE64_PRESENT | PAGE64_WRITE;
        // The self-reference changes what a span of addresses means.
        write_cr3(pml4_phys);
        tables_allocated = 0;
    }
}

// Make entry[idx] of a table point at a present next level, creating it
// if need be. `child` is the new table's recursive address, where it is
// zeroed from once the parent entry exists.
unsafe c_int ensure_table(u64* table, u64 idx, u64* child, u64 flags) {
    usize i = usize(idx);
    if ((table[i] & PAGE64_PRESENT) != 0) {
        // Widen the intermediate entry: the hardware ANDs permissions
        // down the whole walk.
        table[i] |= flags & (PAGE64_WRITE | PAGE64_USER);
        return PAGING64_OK;
    }
    u64 frame = pmm64_alloc_frame();
    if (frame == 0) return PAGING64_NOMEM;
    table[i] = frame | PAGE64_PRESENT | PAGE64_WRITE | (flags & PAGE64_USER);
    invlpg(u64(addr(child)));
    zero_table(child);
    tables_allocated++;
    return PAGING64_OK;
}

extern "C" c_int paging64_map(u64 virt, u64 phys, u64 flags) {
    unsafe {
        u64* pml4 = pml4_addr();
        u64* pdpt = pdpt_addr(virt);
        u64* pd = pd_addr(virt);
        u64* pt = pt_addr(virt);
        virt &= ~(PAGE64_SIZE - 1);
        phys &= ~(PAGE64_SIZE - 1);

        c_int rc = ensure_table(pml4, pml4_idx(virt), pdpt, flags);
        if (rc != PAGING64_OK) return rc;
        // A 1GB page here: no PD to descend into, and splitting is not done.
        if ((pdpt[usize(pdpt_idx(virt))] & PAGE64_HUGE) != 0) return PAGING64_HUGE_IN_WAY;
        rc = ensure_table(pdpt, pdpt_idx(virt), pd, flags);
        if (rc != PAGING64_OK) return rc;
        // Same for the 2MB pages boot64.s built the higher half out of.
        if ((pd[usize(pd_idx(virt))] & PAGE64_HUGE) != 0) return PAGING64_HUGE_IN_WAY;
        rc = ensure_table(pd, pd_idx(virt), pt, flags);
        if (rc != PAGING64_OK) return rc;
        pt[usize(pt_idx(virt))] = phys | flags | PAGE64_PRESENT;
        invlpg(virt);
    }
    return PAGING64_OK;
}

extern "C" c_int paging64_unmap(u64 virt) {
    unsafe {
        u64* pml4 = pml4_addr();
        u64* pdpt = pdpt_addr(virt);
        u64* pd = pd_addr(virt);
        u64* pt = pt_addr(virt);
        virt &= ~(PAGE64_SIZE - 1);
        if ((pml4[usize(pml4_idx(virt))] & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        if ((pdpt[usize(pdpt_idx(virt))] & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        if ((pdpt[usize(pdpt_idx(virt))] & PAGE64_HUGE) != 0) return PAGING64_HUGE_IN_WAY;
        if ((pd[usize(pd_idx(virt))] & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        if ((pd[usize(pd_idx(virt))] & PAGE64_HUGE) != 0) return PAGING64_HUGE_IN_WAY;
        if ((pt[usize(pt_idx(virt))] & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        pt[usize(pt_idx(virt))] = 0;
        invlpg(virt);
        // The intermediate tables are deliberately left in place.
    }
    return PAGING64_OK;
}

extern "C" c_int paging64_translate(u64 virt, u64* phys_out) {
    unsafe {
        u64* pml4 = pml4_addr();
        u64* pdpt = pdpt_addr(virt);
        u64* pd = pd_addr(virt);
        u64* pt = pt_addr(virt);
        if ((pml4[usize(pml4_idx(virt))] & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        u64 e = pdpt[usize(pdpt_idx(virt))];
        if ((e & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        if ((e & PAGE64_HUGE) != 0) { // 1GB page
            *phys_out = (e & ADDR_MASK & ~u64(0x3FFFFFFF)) | (virt & 0x3FFFFFFF);
            return PAGING64_OK;
        }
        e = pd[usize(pd_idx(virt))];
        if ((e & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        if ((e & PAGE64_HUGE) != 0) { // 2MB page
            *phys_out = (e & ADDR_MASK & ~u64(0x1FFFFF)) | (virt & 0x1FFFFF);
            return PAGING64_OK;
        }
        e = pt[usize(pt_idx(virt))];
        if ((e & PAGE64_PRESENT) == 0) return PAGING64_NOT_MAPPED;
        *phys_out = (e & ADDR_MASK) | (virt & (PAGE64_SIZE - 1));
    }
    return PAGING64_OK;
}

extern "C" c_int paging64_map_huge(u64 virt, u64 phys, u64 flags) {
    unsafe {
        u64* pml4 = pml4_addr();
        u64* pdpt = pdpt_addr(virt);
        u64* pd = pd_addr(virt);
        virt &= ~(HUGE_SIZE - 1);
        phys &= ~(HUGE_SIZE - 1);
        c_int rc = ensure_table(pml4, pml4_idx(virt), pdpt, flags);
        if (rc != PAGING64_OK) return rc;
        if ((pdpt[usize(pdpt_idx(virt))] & PAGE64_HUGE) != 0) return PAGING64_HUGE_IN_WAY;
        rc = ensure_table(pdpt, pdpt_idx(virt), pd, flags);
        if (rc != PAGING64_OK) return rc;
        // PS in a PD entry: 2MB of memory, no level below it.
        pd[usize(pd_idx(virt))] = phys | flags | PAGE64_PRESENT | PAGE64_HUGE;
        invlpg(virt);
    }
    return PAGING64_OK;
}

extern "C" u64 paging64_physmap_bytes() { unsafe { return physmap_bytes; } }

extern "C" c_int paging64_physmap_init(u64 bytes) {
    // Rounded up: mapping past the end of RAM is harmless.
    bytes = (bytes +% (HUGE_SIZE - 1)) & ~(HUGE_SIZE - 1);
    unsafe {
        u64 covered = 0;
        while (covered < bytes) {
            if (paging64_map_huge(PHYSMAP64_BASE +% covered, covered, PAGE64_PRESENT | PAGE64_WRITE) != PAGING64_OK) {
                physmap_bytes = covered;
                return 0;
            }
            covered +%= HUGE_SIZE;
        }
        physmap_bytes = bytes;
    }
    return 1;
}

// Device memory, which the direct map does not cover: mapped uncacheable.
extern "C" c_int paging64_map_mmio(u64 virt, u64 phys, u64 bytes) {
    u64 end = phys +% bytes;
    // A 2MB page cannot start midway through one.
    if (((virt | phys) & (HUGE_SIZE - 1)) != 0) return PAGING64_NOT_MAPPED;
    u64 off = 0;
    while (phys +% off < end) {
        c_int rc = paging64_map_huge(virt +% off, phys +% off, PAGE64_PRESENT | PAGE64_WRITE | PAGE64_PCD | PAGE64_PWT);
        if (rc != PAGING64_OK) return rc;
        off +%= HUGE_SIZE;
    }
    return PAGING64_OK;
}

extern "C" u64* paging64_pml4() { unsafe { return pml4_addr(); } }
extern "C" u64 paging64_tables_allocated() { unsafe { return tables_allocated; } }
