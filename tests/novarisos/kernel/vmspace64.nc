// vmspace64.nc - NovarisOS kernel/vmspace64.c ported to NovaC: one PML4 per
// process sharing the kernel's half, copy-on-write fork, and the table of
// live spaces. The same symbols and behaviour as the C file
// (include/vmspace64.h); the design notes are in the C original.
//
// Port notes:
// - vmspace64_reclaim_unused takes its predicate as a C function pointer,
//   `@callconv(c) c_int fn(u64)` (D-049); C passes sched64_space_in_use.
// - vmspace64_next_mapped's `goto next` becomes a helper that returns how
//   far to skip (D-034: no goto).
// - The volatile write through the direct map is volatile_store.
@mode(kernel) module vmspace64;

// include/vmspace64.h
struct vmspace64_t { u64 pml4_phys; }

// include/paging64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PAGE64_PRESENT = 1 << 0;
constexpr u64 PAGE64_WRITE = 1 << 1;
constexpr u64 PAGE64_USER = 1 << 2;
constexpr u64 PAGE64_HUGE = 1 << 7;
constexpr u64 PAGE64_COW = 1 << 9;
constexpr u64 PAGE64_COW_RW = 1 << 10;
constexpr u64 PAGE64_SHARED = 1 << 11;
constexpr c_int PAGING64_OK = 0;
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;

extern "C" {
    c_int paging64_map(u64 virt, u64 phys, u64 flags);
    c_int paging64_unmap(u64 virt);
    u64* paging64_pml4();
    u64 pmm64_alloc_frame();
    u64 pmm64_alloc_high();
    u64 pmm64_alloc_user();
    void pmm64_free_frame(u64 phys);
    c_int pmm64_ref_frame(u64 phys);
    u64 pmm64_frame_owners(u64 phys);
    c_int pmm64_owns(u64 phys);
    u64 uspace64_zero_frame();
    c_void* kmalloc64(usize size);
    void kfree64(c_void* p);
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
}

constexpr u64 ADDR_MASK = 0x000FFFFFFFFFF000;
constexpr u64 REC = 510;          // must match paging64.c
constexpr usize KERNEL_HALF = 256; // first PML4 slot of the kernel
// Scratch address while a new PML4 has no self-reference yet (slot 384).
constexpr u64 SCRATCH_VA = 0xFFFFC00000001000;
constexpr u64 REC_BASE = 0xFFFF000000000000;

unsafe u64 read_cr3() {
    u64 v = 0;
    asm volatile ("mov %%cr3, %0" : "=r"(v));
    return v;
}
unsafe void write_cr3(u64 v) {
    asm volatile ("mov %0, %%cr3" : : "r"(v) : "memory");
}
unsafe void invlpg(u64 va) {
    asm volatile ("invlpg (%0)" : : "r"(va) : "memory");
}
unsafe u64* table(u64 va) { return ptr_from_addr::<u64>(usize(va)); }
unsafe u64* table_at(u64 phys) { return table(PHYSMAP64_BASE + phys); }
unsafe c_void* phys_to_virt(u64 phys) { return ptr_from_addr::<c_void>(usize(PHYSMAP64_BASE + phys)); }
bool has(u64 e, u64 flag) { return (e & flag) != 0; }

extern "C" u64 vmspace64_current_phys() { unsafe { return read_cr3() & ADDR_MASK; } }

extern "C" void vmspace64_kernel_space(vmspace64_t* vs) {
    unsafe { vs->pml4_phys = read_cr3() & ADDR_MASK; }
}

// A switch to the space already loaded leaves CR3, and the TLB, alone.
extern "C" void vmspace64_switch(const vmspace64_t* vs) {
    unsafe {
        if ((read_cr3() & ADDR_MASK) == vs->pml4_phys) return;
        write_cr3(vs->pml4_phys);
    }
}

// Every space created and not yet destroyed, by PML4 (see the C file).
constexpr c_int LIVE_MAX = 1024;
static u64[1024] live = {};
static c_int nlive = 0;
static u64 live_untracked = 0;

unsafe void live_add(u64 pml4) {
    if (nlive < LIVE_MAX) {
        live[usize(nlive)] = pml4;
        nlive += 1;
    } else {
        live_untracked += 1;
    }
}

unsafe bool live_remove(u64 pml4) {
    for (c_int i = 0; i < nlive; i++) {
        if (live[usize(i)] != pml4) continue;
        nlive -= 1;
        live[usize(i)] = live[usize(nlive)];
        return true;
    }
    return false;
}

extern "C" c_int vmspace64_live_count() { unsafe { return nlive; } }

extern "C" c_int vmspace64_create(vmspace64_t* vs) {
    unsafe {
        // Low on purpose: a PML4 is a kernel structure.
        u64 frame = pmm64_alloc_frame();
        const u64* current = paging64_pml4();
        if (frame == 0) return 0;
        if (paging64_map(SCRATCH_VA, frame, PAGE64_PRESENT | PAGE64_WRITE) != PAGING64_OK) {
            pmm64_free_frame(frame);
            return 0;
        }
        u64* fresh = table(SCRATCH_VA);
        for (usize i = 0; i < 512; i++) fresh[i] = 0;
        // The kernel half, shared: the same PDPTs as the kernel's.
        for (usize i = KERNEL_HALF; i < 512; i++) fresh[i] = current[i];
        // Its own self-reference, not the kernel's.
        fresh[usize(REC)] = frame | PAGE64_PRESENT | PAGE64_WRITE;
        paging64_unmap(SCRATCH_VA);
        vs->pml4_phys = frame;
        live_add(frame);
    }
    return 1;
}

extern "C" c_int vmspace64_map(vmspace64_t* vs, u64 virt, u64 phys, u64 flags) {
    unsafe {
        u64 saved = read_cr3();
        if ((saved & ADDR_MASK) == vs->pml4_phys) return paging64_map(virt, phys, flags);
        write_cr3(vs->pml4_phys);
        c_int rc = paging64_map(virt, phys, flags);
        write_cr3(saved);
        return rc;
    }
}

// Frees the pages and page tables of the low half of the loaded space,
// through the recursive addresses. The shared zero page is not freed.
unsafe void free_low_half_tables() {
    u64* pml4 = paging64_pml4();
    for (usize a = 0; a < KERNEL_HALF; a++) {
        u64 pml4e = pml4[a];
        if (!has(pml4e, PAGE64_PRESENT)) continue;
        u64* pdpt = table(REC_BASE | (REC << 39) | (REC << 30) | (REC << 21) | (u64(a) << 12));
        for (usize b = 0; b < 512; b++) {
            u64 pdpte = pdpt[b];
            if (!has(pdpte, PAGE64_PRESENT) || has(pdpte, PAGE64_HUGE)) continue;
            u64* pd = table(REC_BASE | (REC << 39) | (REC << 30) | (u64(a) << 21) | (u64(b) << 12));
            for (usize c = 0; c < 512; c++) {
                u64 pde = pd[c];
                if (!has(pde, PAGE64_PRESENT) || has(pde, PAGE64_HUGE)) continue;
                u64* pt = table(REC_BASE | (REC << 39) | (u64(a) << 30) | (u64(b) << 21) | (u64(c) << 12));
                for (usize d = 0; d < 512; d++) {
                    u64 pte = pt[d];
                    if (!has(pte, PAGE64_PRESENT)) continue;
                    u64 frame = pte & ADDR_MASK;
                    if (frame == uspace64_zero_frame()) continue;
                    pmm64_free_frame(frame);
                }
                pmm64_free_frame(pde & ADDR_MASK);
            }
            pmm64_free_frame(pdpte & ADDR_MASK);
        }
        pmm64_free_frame(pml4e & ADDR_MASK);
        pml4[a] = 0;
    }
}

// One page of the source, for the eager clone.
struct clone_page_t {
    u64 va;
    u64 frame;
    u64 flags;
}
constexpr u64 CLONE_MAX_PAGES = 4096;

// The PTE for va in the space rooted at pml4_phys, through the direct map,
// creating the tables above it when asked; null if absent or a huge page
// is in the way.
unsafe u64* pte_for(u64 pml4_phys, u64 va, bool create) {
    u64[4] idx = {(va >> 39) & 511, (va >> 30) & 511, (va >> 21) & 511, (va >> 12) & 511};
    u64* t = table_at(pml4_phys);
    for (usize lvl = 0; lvl < 3; lvl++) {
        u64 e = t[usize(idx[lvl])];
        if (!has(e, PAGE64_PRESENT)) {
            if (!create) return null;
            u64 fresh = pmm64_alloc_frame();
            if (fresh == 0) return null;
            u64* nt = table_at(fresh);
            for (usize i = 0; i < 512; i++) nt[i] = 0;
            // Permissive here, restrictive at the leaf.
            t[usize(idx[lvl])] = fresh | PAGE64_PRESENT | PAGE64_WRITE | PAGE64_USER;
            e = t[usize(idx[lvl])];
        }
        if (has(e, PAGE64_HUGE)) return null;
        t = table_at(e & ADDR_MASK);
    }
    return t + usize(idx[3]);
}

// A shared mapping: present, not writable, COW, remembering the write bit.
u64 share_flags(u64 pte) {
    u64 f = (pte & ~ADDR_MASK) & ~PAGE64_WRITE;
    f |= PAGE64_COW;
    if (has(pte, PAGE64_WRITE)) f |= PAGE64_COW_RW;
    return f;
}

extern "C" c_int vmspace64_clone_cow(u64 src_pml4, vmspace64_t* dst) {
    unsafe {
        u64* pml4 = table_at(src_pml4);
        for (u64 a = 0; a < u64(KERNEL_HALF); a++) {
            if (!has(pml4[usize(a)], PAGE64_PRESENT)) continue;
            if (has(pml4[usize(a)], PAGE64_HUGE)) return 0;
            u64* pdpt = table_at(pml4[usize(a)] & ADDR_MASK);
            for (u64 b = 0; b < 512; b++) {
                if (!has(pdpt[usize(b)], PAGE64_PRESENT) || has(pdpt[usize(b)], PAGE64_HUGE)) continue;
                u64* pd = table_at(pdpt[usize(b)] & ADDR_MASK);
                for (u64 c = 0; c < 512; c++) {
                    if (!has(pd[usize(c)], PAGE64_PRESENT) || has(pd[usize(c)], PAGE64_HUGE)) continue;
                    u64* pt = table_at(pd[usize(c)] & ADDR_MASK);
                    for (u64 d = 0; d < 512; d++) {
                        u64 pte = pt[usize(d)];
                        if (!has(pte, PAGE64_PRESENT)) continue;
                        // The low half is canonical as it stands.
                        u64 va = (a << 39) | (b << 30) | (c << 21) | (d << 12);
                        u64 frame = pte & ADDR_MASK;
                        u64* dpte = pte_for(dst->pml4_phys, va, true);
                        if (dpte == null) return 0;
                        // Not RAM this allocator manages (the framebuffer):
                        // handed over as it stands.
                        if (pmm64_owns(frame) == 0) {
                            *dpte = pte;
                            continue;
                        }
                        // The page every PROT_NONE reservation shares: never counted.
                        if (frame == uspace64_zero_frame()) {
                            *dpte = pte;
                            continue;
                        }
                        // A MAP_SHARED page stays shared.
                        if (has(pte, PAGE64_SHARED) && pmm64_ref_frame(frame) != 0) {
                            *dpte = pte;
                            continue;
                        }
                        if (pmm64_ref_frame(frame) != 0) {
                            u64 shared = share_flags(pte);
                            // Both sides lose the write bit.
                            pt[usize(d)] = frame | shared;
                            *dpte = frame | shared;
                        } else {
                            // The count saturated: copy.
                            u64 fresh = pmm64_alloc_high();
                            if (fresh == 0) return 0;
                            kmemcpy(phys_to_virt(fresh), phys_to_virt(frame), usize(PAGE64_SIZE));
                            *dpte = fresh | (pte & ~ADDR_MASK);
                        }
                    }
                }
            }
        }
        // The source's mappings lost their write bit: flush the TLB.
        write_cr3(read_cr3());
    }
    return 1;
}

// Destroys every live space, other than the loaded one, that in_use says
// nothing stands in. Returns how many went.
extern "C" c_int vmspace64_reclaim_unused(@callconv(c) c_int fn(u64) in_use) {
    c_int n = 0;
    unsafe {
        u64 cur = read_cr3() & ADDR_MASK;
        c_int i = 0;
        while (i < nlive) {
            vmspace64_t vs = {live[usize(i)]};
            if (vs.pml4_phys == cur || in_use(vs.pml4_phys) != 0) {
                i++;
                continue;
            }
            vmspace64_destroy(&mut vs); // removes live[i]: do not step
            n++;
        }
    }
    return n;
}

// Whether va is mapped in the loaded space (through the direct map). If
// it is not, *skip is the span of the table level where the walk stopped.
unsafe bool mapped_at(u64* pml4, u64 va, u64* skip) {
    u64 e = pml4[usize((va >> 39) & 511)];
    *skip = 1 << 39;
    if (!has(e, PAGE64_PRESENT)) return false;
    u64* t = table_at(e & ADDR_MASK);
    e = t[usize((va >> 30) & 511)];
    *skip = 1 << 30;
    if (!has(e, PAGE64_PRESENT)) return false;
    if (has(e, PAGE64_HUGE)) return true;
    t = table_at(e & ADDR_MASK);
    e = t[usize((va >> 21) & 511)];
    *skip = 1 << 21;
    if (!has(e, PAGE64_PRESENT)) return false;
    if (has(e, PAGE64_HUGE)) return true;
    t = table_at(e & ADDR_MASK);
    *skip = PAGE64_SIZE;
    return has(t[usize((va >> 12) & 511)], PAGE64_PRESENT);
}

extern "C" u64 vmspace64_next_mapped(u64 va, u64 end) {
    unsafe {
        u64* pml4 = table_at(read_cr3() & ADDR_MASK);
        va &= ~(PAGE64_SIZE - 1);
        while (va < end) {
            u64 skip = 0;
            if (mapped_at(pml4, va, &mut skip)) return va;
            // To the start of the next table's span: va is not aligned to it.
            // (Wraps past the top of the address space as the C does.)
            va = (va & ~(skip - 1)) +% skip;
            if (va == 0) return end;
        }
    }
    return end;
}

// A write to a shared page: 1 if handled, 0 if not a COW fault.
extern "C" c_int vmspace64_set_writable(u64 va, c_int writable) {
    unsafe {
        u64 pml4 = read_cr3() & ADDR_MASK;
        u64* pte = pte_for(pml4, va & ~(PAGE64_SIZE - 1), false);
        if (pte == null) return 0;
        u64 e = *pte;
        if (!has(e, PAGE64_PRESENT)) return 0;
        // The shared zero page gets a page of its own instead.
        if ((e & ADDR_MASK) == uspace64_zero_frame() && writable != 0) {
            u64 fresh = pmm64_alloc_high();
            if (fresh == 0) return 0;
            kmemset(phys_to_virt(fresh), 0, usize(PAGE64_SIZE));
            *pte = fresh | ((e & ~ADDR_MASK) & ~(PAGE64_COW | PAGE64_COW_RW)) | PAGE64_WRITE;
            invlpg(va);
            return 1;
        }
        if (has(e, PAGE64_COW)) {
            // The write bit stays clear so the next write still traps.
            if (writable != 0) e |= PAGE64_COW_RW;
            else e &= ~PAGE64_COW_RW;
            e &= ~PAGE64_WRITE;
        } else {
            if (writable != 0) e |= PAGE64_WRITE;
            else e &= ~PAGE64_WRITE;
        }
        *pte = e;
        invlpg(va);
    }
    return 1;
}

// The frame behind va in a space that need not be loaded (see the C file).
extern "C" u64 vmspace64_user_frame(vmspace64_t* vs, u64 va, c_int write) {
    unsafe {
        if (vs == null || vs->pml4_phys == 0) return 0;
        if (va >= 0x0000800000000000) return 0; // not user
        u64* pte = pte_for(vs->pml4_phys, va & ~(PAGE64_SIZE - 1), false);
        if (pte == null) return 0;
        u64 e = *pte;
        if (!has(e, PAGE64_PRESENT) || !has(e, PAGE64_USER)) return 0;
        u64 frame = e & ADDR_MASK;
        if (write == 0) return frame;
        if (frame == uspace64_zero_frame()) return 0; // a reservation
        if (has(e, PAGE64_COW)) {
            if (!has(e, PAGE64_COW_RW)) return 0; // never writable
            u64 flags = ((e & ~ADDR_MASK) & ~(PAGE64_COW | PAGE64_COW_RW)) | PAGE64_WRITE;
            if (pmm64_frame_owners(frame) > 1) {
                u64 fresh = pmm64_alloc_user();
                if (fresh == 0) return 0;
                kmemcpy(phys_to_virt(fresh), phys_to_virt(frame), usize(PAGE64_SIZE));
                pmm64_free_frame(frame); // drops this space's ownership
                frame = fresh;
            }
            *pte = frame | flags;
            if ((read_cr3() & ADDR_MASK) == vs->pml4_phys) invlpg(va);
        } else if (!has(e, PAGE64_WRITE)) {
            return 0;
        }
        return frame;
    }
}

// Puts frame at va in a space that need not be loaded, where nothing is mapped.
extern "C" c_int vmspace64_install(vmspace64_t* vs, u64 va, u64 frame, u64 flags) {
    unsafe {
        if (vs == null || vs->pml4_phys == 0 || va >= 0x0000800000000000) return 0;
        u64* pte = pte_for(vs->pml4_phys, va & ~(PAGE64_SIZE - 1), true);
        if (pte == null || has(*pte, PAGE64_PRESENT)) return 0;
        *pte = (frame & ADDR_MASK) | flags | PAGE64_PRESENT;
    }
    return 1;
}

extern "C" c_int vmspace64_write_u32(vmspace64_t* vs, u64 va, u32 value) {
    if ((va & 3) != 0) return 0;
    u64 frame = vmspace64_user_frame(vs, va, 1);
    if (frame == 0) return 0;
    unsafe {
        u32* p = ptr_from_addr::<u32>(usize(PHYSMAP64_BASE + frame + (va & (PAGE64_SIZE - 1))));
        volatile_store::<u32>(p, value);
    }
    return 1;
}

extern "C" c_int vmspace64_break_cow(u64 va) {
    unsafe {
        u64 pml4 = read_cr3() & ADDR_MASK;
        u64* pte = pte_for(pml4, va & ~(PAGE64_SIZE - 1), false);
        if (pte == null) return 0;
        u64 e = *pte;
        if (!has(e, PAGE64_PRESENT) || !has(e, PAGE64_COW)) return 0;
        // Shared but never writable: a real fault.
        if (!has(e, PAGE64_COW_RW)) return 0;
        u64 frame = e & ADDR_MASK;
        u64 flags = ((e & ~ADDR_MASK) & ~(PAGE64_COW | PAGE64_COW_RW)) | PAGE64_WRITE;
        if (pmm64_frame_owners(frame) > 1) {
            u64 fresh = pmm64_alloc_user();
            if (fresh == 0) return 0;
            kmemcpy(phys_to_virt(fresh), phys_to_virt(frame), usize(PAGE64_SIZE));
            pmm64_free_frame(frame); // drops an owner, not the frame
            *pte = fresh | flags;
        } else {
            // The last owner keeps the page.
            *pte = frame | flags;
        }
        invlpg(va);
    }
    return 1;
}

extern "C" c_int vmspace64_clone(vmspace64_t* dst) {
    c_int rc = 1;
    unsafe {
        u64* pml4 = paging64_pml4();
        clone_page_t* list = ptr_cast::<clone_page_t*>(kmalloc64(usize(CLONE_MAX_PAGES) * sizeof(clone_page_t)));
        if (list == null) return 0;
        u64 count = 0;
        // Pass one: what is mapped, read from the source space.
        for (u64 a = 0; a < u64(KERNEL_HALF) && rc != 0; a++) {
            if (!has(pml4[usize(a)], PAGE64_PRESENT)) continue;
            u64* pdpt = table(REC_BASE | (REC << 39) | (REC << 30) | (REC << 21) | (a << 12));
            for (u64 b = 0; b < 512 && rc != 0; b++) {
                if (!has(pdpt[usize(b)], PAGE64_PRESENT) || has(pdpt[usize(b)], PAGE64_HUGE)) continue;
                u64* pd = table(REC_BASE | (REC << 39) | (REC << 30) | (a << 21) | (b << 12));
                for (u64 c = 0; c < 512 && rc != 0; c++) {
                    if (!has(pd[usize(c)], PAGE64_PRESENT) || has(pd[usize(c)], PAGE64_HUGE)) continue;
                    u64* pt = table(REC_BASE | (REC << 39) | (a << 30) | (b << 21) | (c << 12));
                    for (u64 d = 0; d < 512; d++) {
                        if (!has(pt[usize(d)], PAGE64_PRESENT)) continue;
                        if (count == CLONE_MAX_PAGES) {
                            rc = 0;
                            break;
                        }
                        clone_page_t* p = list + usize(count);
                        p->va = (a << 39) | (b << 30) | (c << 21) | (d << 12);
                        p->frame = pt[usize(d)] & ADDR_MASK;
                        p->flags = pt[usize(d)] & (PAGE64_PRESENT | PAGE64_WRITE | PAGE64_USER);
                        count++;
                    }
                }
            }
        }
        // Pass two: build the same layout in the destination.
        if (rc != 0) {
            u64 saved = read_cr3();
            write_cr3(dst->pml4_phys);
            for (u64 i = 0; i < count; i++) {
                const clone_page_t* p = list + usize(i);
                u64 fresh = pmm64_alloc_high();
                if (fresh == 0) {
                    rc = 0;
                    break;
                }
                kmemcpy(phys_to_virt(fresh), phys_to_virt(p->frame), usize(PAGE64_SIZE));
                if (paging64_map(p->va, fresh, p->flags) != PAGING64_OK) {
                    pmm64_free_frame(fresh);
                    rc = 0;
                    break;
                }
            }
            write_cr3(saved);
        }
        kfree64(ptr_cast::<c_void*>(list));
    }
    return rc;
}

extern "C" void vmspace64_destroy(vmspace64_t* vs) {
    unsafe {
        u64 saved = read_cr3();
        if (vs->pml4_phys == 0) return;
        // Not the space being stood in.
        if ((saved & ADDR_MASK) == vs->pml4_phys) return;
        // Already destroyed through another copy: forget it.
        if (!live_remove(vs->pml4_phys)) {
            vs->pml4_phys = 0;
            return;
        }
        write_cr3(vs->pml4_phys);
        free_low_half_tables();
        write_cr3(saved);
        pmm64_free_frame(vs->pml4_phys);
        vs->pml4_phys = 0;
    }
}
