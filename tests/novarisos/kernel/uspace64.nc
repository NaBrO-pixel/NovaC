// uspace64.nc - NovarisOS kernel/uspace64.c ported to NovaC: a Linux
// process's heap, its mappings, and its first stack.
//
// Differences from the C file:
// - proc64_t and the other shared structures are declared field for field
//   as in include/proc64.h and include/elf64.h (as in proc64.nc).
// - C rounds lengths and addresses a program supplied with unsigned
//   arithmetic that wraps (`(length + PAGE64_SIZE - 1) & ~...`). The port
//   uses `+%` there, so a hostile length behaves exactly as it does in C
//   instead of stopping the kernel with an overflow panic. Kernel-side
//   arithmetic keeps NovaC's checks.
// - Error returns `(uint64_t)-E` are `err(E)`.
// - build_stack's argument tables, function statics in C, are module
//   statics.
@mode(kernel) module uspace64;

// include/uspace64.h
constexpr u64 USPACE64_MMAP_BASE = 0x0000100000000000;
constexpr u64 USPACE64_LIMIT = 0x0000800000000000;

// include/paging64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PAGE_MASK = 0xFFFFFFFFFFFFF000; // ~(PAGE64_SIZE - 1)
constexpr u64 PAGE64_PRESENT = 1 << 0;
constexpr u64 PAGE64_WRITE = 1 << 1;
constexpr u64 PAGE64_USER = 1 << 2;
constexpr u64 PAGE64_PWT = 1 << 3;
constexpr u64 PAGE64_PCD = 1 << 4;
constexpr u64 PAGE64_COW = 1 << 9;
constexpr u64 PAGE64_COW_RW = 1 << 10;
constexpr u64 PAGE64_SHARED = 1 << 11;
constexpr c_int PAGING64_OK = 0;
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;

// include/proc64.h
constexpr usize PROC64_RESV_MAX = 4096;
constexpr usize PROC64_FD_MAX = 2048;
constexpr usize PROC64_PATH_MAX = 1024;

// The auxiliary vector types glibc's startup reads.
constexpr u64 AT_NULL = 0;
constexpr u64 AT_PHDR = 3;
constexpr u64 AT_PHENT = 4;
constexpr u64 AT_PHNUM = 5;
constexpr u64 AT_PAGESZ = 6;
constexpr u64 AT_BASE = 7;
constexpr u64 AT_FLAGS = 8;
constexpr u64 AT_ENTRY = 9;
constexpr u64 AT_UID = 11;
constexpr u64 AT_EUID = 12;
constexpr u64 AT_GID = 13;
constexpr u64 AT_EGID = 14;
constexpr u64 AT_HWCAP = 16;
constexpr u64 AT_CLKTCK = 17;
constexpr u64 AT_SECURE = 23;
constexpr u64 AT_RANDOM = 25;

constexpr u64 MAP_FIXED = 0x10;
constexpr u64 MAP_FIXED_NOREPLACE = 0x100000;
constexpr u64 MAP_ANONYMOUS = 0x20;
constexpr u64 PROT_WRITE = 0x2;

struct vmspace64_t {
    u64 pml4_phys;
}
struct proc64_fd_t {
    c_int kind;
    u64 sigmask;
    c_int node;
    u64 pos;
    c_int rx;
    c_int tx;
    c_int sock;
    c_int nonblock;
    c_int cloexec;
    c_int used;
}
struct proc64_resv_t {
    u64 start;
    u64 end;
    u64 flags;
}
struct proc64_t {
    c_int used;
    c_int pid;
    c_int parent;
    c_int exited;
    c_int exit_status;
    c_int term_sig;
    c_int vfork_parent;
    vmspace64_t space;
    u64 brk_base;
    u64 brk_current;
    u64 mmap_next;
    u32 nresv;
    proc64_resv_t[PROC64_RESV_MAX] resv;
    proc64_fd_t[PROC64_FD_MAX] fds;
    c_char[PROC64_PATH_MAX] exe_path;
    c_char[16] comm;
    c_char[PROC64_PATH_MAX] cwd;
    c_int cpu;
}
struct elf64_info_t {
    u64 entry;
    u64 phdr_va;
    u64 phent;
    u64 phnum;
    u64 brk_start;
    u64 base;
    c_int is_dyn;
    c_int has_interp;
}

extern "C" {
    u64 pmm64_alloc_frame();
    u64 pmm64_alloc_user();
    u64 pmm64_alloc_high();
    void pmm64_free_frame(u64 phys);
    c_int pmm64_ref_frame(u64 phys);
    u64 pmm64_total_frames();
    u64 pmm64_free_frames();
    c_int paging64_map(u64 virt, u64 phys, u64 flags);
    c_int paging64_unmap(u64 virt);
    c_int paging64_translate(u64 virt, u64* phys_out);
    void kmemset(c_void* dst, u8 value, usize n);
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    usize kstrlen(const c_char* s);
    void serial64_puts(const c_char* s);
    void serial64_puthex(u64 v);
    void serial64_putdec(u64 v);
    void serial64_putc(c_char c);
    proc64_t* proc64_current();
    proc64_t* proc64_get(c_int pid);
    u64 vmspace64_next_mapped(u64 va, u64 end);
    u64 vmspace64_user_frame(vmspace64_t* vs, u64 va, c_int write);
    c_int vmspace64_install(vmspace64_t* vs, u64 va, u64 frame, u64 flags);
    c_int vmspace64_set_writable(u64 va, c_int writable);
}

u64 err(i64 e) { return bitcast::<u64>(-e); }

// Rounds a length a program gave up to whole pages, wrapping as C does.
u64 page_round(u64 n) { return (n +% (PAGE64_SIZE - 1)) & PAGE_MASK; }

unsafe c_void* phys_ptr(u64 phys) { return ptr_from_addr::<c_void>(usize(PHYSMAP64_BASE + phys)); }

static u64 pages_allocated = 0;

// One page of zeros that every spilled PROT_NONE reservation points at,
// mapped read-only and never freed.
static u64 zero_frame = 0;

extern "C" u64 uspace64_zero_frame() { unsafe { return zero_frame; } }

unsafe u64 get_zero_frame() {
    if (zero_frame == 0) {
        zero_frame = pmm64_alloc_frame();
        if (zero_frame != 0) kmemset(phys_ptr(zero_frame), 0, usize(PAGE64_SIZE));
    }
    return zero_frame;
}

extern "C" u64 uspace64_pages_allocated() { unsafe { return pages_allocated; } }

// The heap and the mmap bump pointer live in the process.
unsafe proc64_t* cur() { return proc64_current(); }

extern "C" void uspace64_reset(vmspace64_t* space, u64 brk_start) {
    unsafe {
        proc64_t* p = cur();
        if (p == null) return;
        p->brk_base = brk_start;
        p->brk_current = brk_start;
        p->mmap_next = USPACE64_MMAP_BASE;
        p->nresv = 0;
        pages_allocated = 0;
    }
}

// Does [start, start+length) lie wholly inside the user half? A
// subtraction, so a length large enough to wrap is refused.
bool fits_in_user_half(u64 start, u64 length) {
    if (start >= USPACE64_LIMIT) return false;
    return length <= USPACE64_LIMIT - start;
}

// --- reservations: PROT_NONE ranges kept as a sorted list (see the C file)

static u64 resv_spilled = 0; // pages that fell back to the zero page
static u32 resv_peak = 0;    // most regions any process has held

extern "C" u64 uspace64_resv_spilled() { unsafe { return resv_spilled; } }
extern "C" u32 uspace64_resv_peak() { unsafe { return resv_peak; } }

unsafe proc64_resv_t* rv(const proc64_t* p, u32 i) {
    return ptr_cast_mut::<proc64_resv_t*>(&p->resv[usize(i)]);
}

// The first region whose end is past `va`.
unsafe u32 resv_first_after(const proc64_t* p, u64 va) {
    u32 lo = 0;
    u32 hi = p->nresv;
    while (lo < hi) {
        u32 mid = (lo + hi) / 2;
        if (rv(p, mid)->end <= va) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

unsafe bool resv_overlaps(const proc64_t* p, u64 start, u64 end) {
    u32 i = resv_first_after(p, start);
    return i < p->nresv && rv(p, i)->start < end;
}

unsafe void resv_delete(proc64_t* p, u32 i) {
    for (u32 k = i + 1; k < p->nresv; k++) p->resv[usize(k - 1)] = p->resv[usize(k)];
    p->nresv -= 1;
}

unsafe bool resv_insert(proc64_t* p, u32 i, u64 start, u64 end, u64 flags) {
    if (usize(p->nresv) >= PROC64_RESV_MAX) return false;
    for (u32 k = p->nresv; k > i; k--) p->resv[usize(k)] = p->resv[usize(k - 1)];
    proc64_resv_t* r = rv(p, i);
    r->start = start;
    r->end = end;
    r->flags = flags;
    p->nresv += 1;
    if (p->nresv > resv_peak) resv_peak = p->nresv;
    return true;
}

// Points every page in [start, end) that is not already mapped at the
// zero page, read-only. Returns how many it mapped, or -1 on failure.
unsafe i64 map_zero_page(u64 start, u64 end) {
    u64 z = get_zero_frame();
    i64 n = 0;
    if (z == 0) return -1;
    for (u64 va = start; va < end; va += PAGE64_SIZE) {
        u64 had = 0;
        if (paging64_translate(va, &mut had) == PAGING64_OK) continue;
        if (paging64_map(va, z, PAGE64_PRESENT | PAGE64_USER) != PAGING64_OK) return -1;
        n += 1;
    }
    return n;
}

// The old representation, for a range the list has no room for.
unsafe bool spill_to_zero_page(u64 start, u64 end) {
    i64 n = map_zero_page(start, end);
    if (n < 0) return false;
    resv_spilled += u64(n);
    return true;
}

static u64 lazy_faults = 0; // pages backed on first touch
extern "C" u64 uspace64_lazy_faults() { unsafe { return lazy_faults; } }

// One fresh zeroed page at `va`, mapped with `flags`; false if memory ran
// out, which is said once per page, with the numbers.
unsafe bool back_page(u64 va, u64 flags) {
    u64 frame = pmm64_alloc_user();
    if (frame == 0) {
        serial64_puts(c"NOVARIS64: [oom] backing ");
        serial64_puthex(va);
        serial64_puts(c" free=");
        serial64_putdec(pmm64_free_frames());
        serial64_puts(c"/");
        serial64_putdec(pmm64_total_frames());
        serial64_putc(c_char(10));
        return false;
    }
    kmemset(phys_ptr(frame), 0, usize(PAGE64_SIZE));
    if (paging64_map(va, frame, flags) != PAGING64_OK) {
        pmm64_free_frame(frame);
        return false;
    }
    pages_allocated += 1;
    return true;
}

// A range the list has no room for, backed now instead.
unsafe bool spill_range(u64 start, u64 end, u64 flags) {
    if (flags == 0) return spill_to_zero_page(start, end);
    for (u64 va = start; va < end; va += PAGE64_SIZE) {
        u64 had = 0;
        if (paging64_translate(va, &mut had) == PAGING64_OK) continue;
        if (!back_page(va, flags)) return false;
        resv_spilled += 1;
    }
    return true;
}

// Takes [start, end) out of the list, splitting a region that straddles
// it (spilling the upper piece if there is no slot).
unsafe void resv_remove(proc64_t* p, u64 start, u64 end) {
    u32 i = resv_first_after(p, start);
    while (i < p->nresv && rv(p, i)->start < end) {
        proc64_resv_t* r = rv(p, i);
        u64 rs = r->start;
        u64 re = r->end;
        if (rs < start && re > end) {
            u64 fl = r->flags;
            r->end = start;
            if (!resv_insert(p, i + 1, end, re, fl)) spill_range(end, re, fl);
            return;
        }
        if (rs < start) {
            r->end = start;
            i += 1;
            continue;
        }
        if (re > end) {
            r->start = end;
            return;
        }
        resv_delete(p, i);
    }
}

// Records [start, end), joined to a neighbour it touches.
unsafe bool resv_add(proc64_t* p, u64 start, u64 end, u64 flags) {
    u32 i = resv_first_after(p, start);
    bool join_prev = i > 0 && rv(p, i - 1)->end == start && rv(p, i - 1)->flags == flags;
    bool join_next = i < p->nresv && rv(p, i)->start == end && rv(p, i)->flags == flags;

    if (join_prev && join_next) {
        rv(p, i - 1)->end = rv(p, i)->end;
        resv_delete(p, i);
    } else if (join_prev) {
        rv(p, i - 1)->end = end;
    } else if (join_next) {
        rv(p, i)->start = start;
    } else if (!resv_insert(p, i, start, end, flags)) {
        return spill_range(start, end, flags);
    }
    return true;
}

// The first touch, made on behalf of another process (process_vm_writev).
extern "C" c_int uspace64_back_in(c_int pid, u64 va_in, c_int write) {
    unsafe {
        proc64_t* p = proc64_get(pid);
        if (p == null || va_in >= USPACE64_LIMIT) return 0;
        u64 va = va_in & PAGE_MASK;
        u32 i = resv_first_after(p, va);
        if (i >= p->nresv || rv(p, i)->start > va) return 0;
        u64 flags = rv(p, i)->flags;
        if (flags == 0) return 0;
        if (write != 0 && (flags & PAGE64_WRITE) == 0) return 0;
        if (vmspace64_user_frame(&mut p->space, va, 0) != 0) return 0; // already there
        u64 frame = pmm64_alloc_high();
        if (frame == 0) return 0;
        kmemset(phys_ptr(frame), 0, usize(PAGE64_SIZE));
        if (vmspace64_install(&mut p->space, va, frame, flags) == 0) {
            pmm64_free_frame(frame);
            return 0;
        }
        pages_allocated += 1;
        lazy_faults += 1;
        return 1;
    }
}

// A page fault on a page that is not there: the first touch of anonymous
// memory gets a frame now; every other fault returns 0.
extern "C" c_int uspace64_fault(u64 va_in, c_int write) {
    unsafe {
        proc64_t* p = cur();
        if (p == null || va_in >= USPACE64_LIMIT) return 0;
        u64 va = va_in & PAGE_MASK;
        u32 i = resv_first_after(p, va);
        if (i >= p->nresv || rv(p, i)->start > va) return 0;
        u64 flags = rv(p, i)->flags;
        if (flags == 0) return 0; // reserved
        if (write != 0 && (flags & PAGE64_WRITE) == 0) return 0;
        u64 had = 0;
        if (paging64_translate(va, &mut had) == PAGING64_OK) return 0;
        if (!back_page(va, flags)) return 0;
        lazy_faults += 1;
        return 1;
    }
}

// Frees every page really mapped in [start, end); the zero page is never
// freed.
unsafe void unmap_pages(u64 start, u64 end) {
    u64 va = vmspace64_next_mapped(start, end);
    while (va < end) {
        u64 frame = 0;
        if (paging64_translate(va, &mut frame) == PAGING64_OK) {
            frame = frame & PAGE_MASK;
            paging64_unmap(va);
            if (frame != zero_frame) pmm64_free_frame(frame);
        }
        va = vmspace64_next_mapped(va + PAGE64_SIZE, end);
    }
}

// Is every page in [start, end) unmapped and unreserved?
unsafe bool range_free(u64 start, u64 end) {
    if (resv_overlaps(cur(), start, end)) return false;
    return vmspace64_next_mapped(start, end) == end;
}

// Where a mapping the caller did not place goes: the first range at or
// after the bump pointer with nothing in it. 0 when nothing fits.
unsafe u64 find_free(u64 length) {
    proc64_t* p = cur();
    u64 s = p->mmap_next;
    while (true) {
        if (!fits_in_user_half(s, length)) return 0;
        u64 e = s + length;
        u32 i = resv_first_after(p, s);
        if (i < p->nresv && rv(p, i)->start < e) {
            s = (rv(p, i)->end + PAGE64_SIZE - 1) & PAGE_MASK;
            continue;
        }
        u64 m = vmspace64_next_mapped(s, e);
        if (m < e) {
            // Past the whole run of mapped pages, not one page at a time.
            s = m + PAGE64_SIZE;
            while (fits_in_user_half(s, PAGE64_SIZE) && vmspace64_next_mapped(s, s + PAGE64_SIZE) == s)
                s += PAGE64_SIZE;
            continue;
        }
        return s;
    }
}

unsafe void bump_past(u64 end) {
    if (end > cur()->mmap_next) cur()->mmap_next = end;
}

// Maps [start, end) as anonymous zeroed user memory, backed on first
// touch. `zero_existing`: a fresh mmap drops pages already there (they
// come back as zeros); brk keeps them, since the page holding the break
// is live heap.
unsafe bool map_anon(u64 start, u64 end, u64 flags, bool zero_existing) {
    resv_remove(cur(), start, end);
    u64 va = vmspace64_next_mapped(start, end);
    while (va < end) {
        u64 existing = 0;
        if (paging64_translate(va, &mut existing) == PAGING64_OK) {
            existing = existing & PAGE_MASK;
            if (existing != zero_frame && !zero_existing) {
                paging64_map(va, existing, flags);
            } else {
                paging64_unmap(va);
                if (existing != zero_frame) pmm64_free_frame(existing);
            }
        }
        va = vmspace64_next_mapped(va + PAGE64_SIZE, end);
    }
    return resv_add(cur(), start, end, flags);
}

extern "C" u64 uspace64_brk(u64 addr_in) {
    unsafe {
        proc64_t* p = cur();
        if (addr_in == 0 || addr_in < p->brk_base) return p->brk_current;
        u64 want = page_round(addr_in);
        if (want > p->brk_current) {
            if (!map_anon(p->brk_current, want, PAGE64_PRESENT | PAGE64_WRITE | PAGE64_USER, false))
                return p->brk_current; // Linux reports failure this way
        }
        p->brk_current = addr_in;
        return p->brk_current;
    }
}

extern "C" u64 uspace64_mmap(u64 addr_in, u64 length_in, u64 prot, u64 flags) {
    unsafe {
        if (length_in == 0) return err(22); // -EINVAL
        u64 length = page_round(length_in);
        u64 start = 0;
        u64 end = 0;

        if ((flags & MAP_FIXED_NOREPLACE) != 0) {
            // Exactly here, and only if the whole range is free (EEXIST
            // otherwise, changing nothing): Wine reserves its address
            // space with this and halves the range around a refusal.
            start = addr_in & PAGE_MASK;
            if (!fits_in_user_half(start, length)) return err(12); // -ENOMEM
            end = start + length;
            if (!range_free(start, end)) return err(17); // -EEXIST
        } else if ((flags & MAP_FIXED) != 0) {
            start = addr_in & PAGE_MASK;
            if (!fits_in_user_half(start, length)) return err(12);
            end = start + length;
        } else {
            // A hint is honoured only when the whole range fits and is free.
            start = addr_in & PAGE_MASK;
            if (addr_in == 0 || !(fits_in_user_half(start, length) && range_free(start, start + length)))
                start = find_free(length);
            if (start == 0) return err(12);
            end = start + length;
        }

        u64 pflags = PAGE64_PRESENT | PAGE64_USER;
        if ((prot & PROT_WRITE) != 0) pflags = pflags | PAGE64_WRITE;

        // A reservation: the range goes in the list, no page tables.
        if (prot == 0 && (flags & MAP_ANONYMOUS) != 0) {
            // MAP_FIXED over pages that are there replaces them.
            unmap_pages(start, end);
            resv_remove(cur(), start, end);
            if (!resv_add(cur(), start, end, 0)) return err(12);
        } else if (!map_anon(start, end, pflags, true)) {
            return err(12); // -ENOMEM
        }

        // A fixed mapping does not move the bump pointer.
        if ((flags & (MAP_FIXED | MAP_FIXED_NOREPLACE)) == 0) bump_past(end);
        return start;
    }
}

// Maps a list of frames somebody else owns (a file's) into this process,
// taking a reference on each. `cow`: a private mapping, read-only until a
// write breaks it.
unsafe u64 map_frames(u64 addr_in, c_int fixed, const u64* frames, u64 n, u64 prot, bool cow) {
    if (frames == null || n == 0) return err(22); // -EINVAL

    u64 start = fixed != 0 ? (addr_in & PAGE_MASK) : find_free(n * PAGE64_SIZE);
    if (fixed == 0 && start == 0) return err(12);
    if (!fits_in_user_half(start, n * PAGE64_SIZE)) return err(12);

    // Whatever was there is replaced, and released.
    if (fixed != 0) {
        resv_remove(cur(), start, start + n * PAGE64_SIZE);
        for (u64 i = 0; i < n; i++) {
            u64 va = start + i * PAGE64_SIZE;
            u64 old = 0;
            if (paging64_translate(va, &mut old) != PAGING64_OK) continue;
            paging64_unmap(va);
            pmm64_free_frame(old & PAGE_MASK);
        }
    }

    u64 pflags = PAGE64_PRESENT | PAGE64_USER;
    if ((prot & PROT_WRITE) != 0) pflags = pflags | PAGE64_WRITE;

    if (cow) {
        // The write permission is remembered in PAGE64_COW_RW.
        pflags = (pflags & ~PAGE64_WRITE) | PAGE64_COW;
        if ((prot & PROT_WRITE) != 0) pflags = pflags | PAGE64_COW_RW;
    } else {
        pflags = pflags | PAGE64_SHARED;
    }

    // Each mapping is an owner of every frame it maps.
    for (u64 i = 0; i < n; i++) {
        if (paging64_map(start + i * PAGE64_SIZE, frames[usize(i)], pflags) != PAGING64_OK) {
            for (u64 done = 0; done < i; done++) {
                paging64_unmap(start + done * PAGE64_SIZE);
                pmm64_free_frame(frames[usize(done)]);
            }
            return err(12); // -ENOMEM
        }
        pmm64_ref_frame(frames[usize(i)]);
    }

    if (fixed == 0) bump_past(start + n * PAGE64_SIZE);
    return start;
}

extern "C" u64 uspace64_map_frames(u64 addr_in, c_int fixed, const u64* frames, u64 n, u64 prot) {
    unsafe { return map_frames(addr_in, fixed, frames, n, prot, false); }
}

// The same frames, mapped copy-on-write: MAP_PRIVATE of a file.
extern "C" u64 uspace64_map_frames_cow(u64 addr_in, c_int fixed, const u64* frames, u64 n, u64 prot) {
    unsafe { return map_frames(addr_in, fixed, frames, n, prot, true); }
}

// Maps a fixed range of physical memory (a device) uncacheable.
extern "C" u64 uspace64_map_phys(u64 length_in, u64 phys, u64 prot) {
    unsafe {
        if (length_in == 0) return err(22); // -EINVAL
        u64 length = page_round(length_in);
        if ((phys & (PAGE64_SIZE - 1)) != 0) return err(22);

        u64 start = find_free(length);
        if (start == 0) return err(12);

        u64 pflags = PAGE64_PRESENT | PAGE64_USER | PAGE64_PCD | PAGE64_PWT;
        if ((prot & PROT_WRITE) != 0) pflags = pflags | PAGE64_WRITE;

        for (u64 off = 0; off < length; off += PAGE64_SIZE) {
            if (paging64_map(start + off, phys +% off, pflags) != PAGING64_OK) {
                // Undo the part that was mapped.
                for (u64 done = 0; done < off; done += PAGE64_SIZE) paging64_unmap(start + done);
                return err(12); // -ENOMEM
            }
        }

        bump_past(start + length);
        return start;
    }
}

// mprotect(2): reserved ranges take the new protection (and stay lazily
// backed); pages already there get the write bit set or cleared.
extern "C" void uspace64_protect(u64 addr_in, u64 length, u64 prot) {
    unsafe {
        u64 start = addr_in & PAGE_MASK;
        u64 end = start +% page_round(length);
        proc64_t* p = cur();

        u64 nf = prot == 0 ? 0 : PAGE64_PRESENT | PAGE64_USER | ((prot & PROT_WRITE) != 0 ? PAGE64_WRITE : 0);
        u64 at = start;
        while (at < end) {
            u32 i = resv_first_after(p, at);
            if (i >= p->nresv || rv(p, i)->start >= end) break;
            u64 s = rv(p, i)->start < at ? at : rv(p, i)->start;
            u64 e = rv(p, i)->end > end ? end : rv(p, i)->end;
            if (rv(p, i)->flags != nf) {
                resv_remove(p, s, e);
                resv_add(p, s, e, nf);
            }
            at = e;
        }

        u64 va = vmspace64_next_mapped(start, end);
        while (va < end) {
            vmspace64_set_writable(va, (prot & PROT_WRITE) != 0 ? 1 : 0);
            va = vmspace64_next_mapped(va + PAGE64_SIZE, end);
        }
    }
}

// madvise(MADV_DONTNEED / MADV_FREE) on anonymous memory: the pages go
// back and read as zeros when next touched.
extern "C" void uspace64_discard(u64 addr_in, u64 length) {
    unsafe {
        proc64_t* p = cur();
        u64 start = addr_in & PAGE_MASK;
        u64 end = start +% page_round(length);
        if (p == null) return;
        u64 va = vmspace64_next_mapped(start, end);
        while (va < end) {
            u32 i = resv_first_after(p, va);
            if (i < p->nresv && rv(p, i)->start <= va && rv(p, i)->flags != 0) {
                u64 frame = 0;
                if (paging64_translate(va, &mut frame) == PAGING64_OK) {
                    frame = frame & PAGE_MASK;
                    paging64_unmap(va);
                    if (frame != zero_frame) pmm64_free_frame(frame);
                }
            }
            va = vmspace64_next_mapped(va + PAGE64_SIZE, end);
        }
    }
}

extern "C" u64 uspace64_munmap(u64 addr_in, u64 length) {
    unsafe {
        u64 start = addr_in & PAGE_MASK;
        if (length == 0) return err(22);
        u64 end = start +% page_round(length);
        resv_remove(cur(), start, end);
        unmap_pages(start, end);
        return 0;
    }
}

// Room for every argument and variable execve accepts (128 each) and
// more. Static: this is never re-entered.
constexpr usize ARG_MAX = 256;
static u64[ARG_MAX] argv_va = {};
static u64[ARG_MAX] env_va = {};

extern "C" u64 uspace64_build_stack(vmspace64_t* space, u64 stack_top, u64 stack_pages, const c_char** argv,
                                    const elf64_info_t* elf, u64 interp_base, const c_char** envp) {
    unsafe {
        u64 saved_cr3;
        asm volatile ("mov %%cr3, %0" : "=r"(saved_cr3));
        asm volatile ("mov %0, %%cr3" : : "r"(space->pml4_phys) : "memory");

        u64 p = stack_top;

        // AT_RANDOM points at sixteen bytes glibc copies into its guards.
        p -= 16;
        u64 random_va = p;
        u8* rnd = ptr_from_addr::<u8>(usize(p));
        for (usize i = 0; i < 16; i++) rnd[i] = u8(0x5A + i * 7);

        usize nargv = 0;
        if (argv != null)
            while (argv[nargv] != null) nargv += 1;
        if (nargv > ARG_MAX) {
            serial64_puts(c"NOVARIS64: [exec] more than 256 arguments - the rest are dropped\n");
            nargv = ARG_MAX;
        }
        for (usize a = nargv; a > 0; a--) {
            u64 l = u64(kstrlen(argv[a - 1])) + 1;
            p -= l;
            argv_va[a - 1] = p;
            kmemcpy(ptr_from_addr::<c_void>(usize(p)), ptr_cast::<const c_void*>(argv[a - 1]), usize(l));
        }

        // The environment, laid down the same way.
        usize nenv = 0;
        if (envp != null)
            while (envp[nenv] != null) nenv += 1;
        if (nenv > ARG_MAX) {
            serial64_puts(c"NOVARIS64: [exec] more than 256 environment variables - the rest are dropped\n");
            nenv = ARG_MAX;
        }
        for (usize e = nenv; e > 0; e--) {
            u64 l = u64(kstrlen(envp[e - 1])) + 1;
            p -= l;
            env_va[e - 1] = p;
            kmemcpy(ptr_from_addr::<c_void>(usize(p)), ptr_cast::<const c_void*>(envp[e - 1]), usize(l));
        }

        p = p & 0xFFFFFFFFFFFFFFF0;

        // argc, argv, NULL, envp, NULL, then sixteen auxv pairs, counted
        // so that rsp lands 16-byte aligned pointing at argc.
        u64 n = 3 + u64(nargv) + u64(nenv) + 2 * 16;
        p -= n * 8;
        p = p & 0xFFFFFFFFFFFFFFF0;
        u64 rsp = p;

        u64* v = ptr_from_addr::<u64>(usize(p));
        usize k = 0;
        v[k] = u64(nargv); // argc
        k += 1;
        for (usize a = 0; a < nargv; a++) {
            v[k] = argv_va[a];
            k += 1;
        }
        v[k] = 0; // argv terminator
        k += 1;
        for (usize e = 0; e < nenv; e++) {
            v[k] = env_va[e];
            k += 1;
        }
        v[k] = 0; // envp terminator
        k += 1;

        u64[32] aux = {
            AT_PHDR, elf->phdr_va,
            AT_PHENT, elf->phent,
            AT_PHNUM, elf->phnum,
            AT_PAGESZ, PAGE64_SIZE,
            // Where the dynamic loader was mapped; 0 for a static binary.
            AT_BASE, interp_base,
            AT_FLAGS, 0,
            AT_ENTRY, elf->entry,
            AT_UID, 0,
            AT_EUID, 0,
            AT_GID, 0,
            AT_EGID, 0,
            AT_SECURE, 0,
            AT_CLKTCK, 100,
            AT_HWCAP, 0,
            AT_RANDOM, random_va,
            AT_NULL, 0,
        };
        for (usize i = 0; i < 32; i++) {
            v[k] = aux[i];
            k += 1;
        }

        asm volatile ("mov %0, %%cr3" : : "r"(saved_cr3) : "memory");
        return rsp;
    }
}
