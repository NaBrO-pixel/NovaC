// pmm64.nc - NovarisOS kernel/pmm64.c ported to NovaC: physical frames on
// a machine whose addresses are 64 bits. The same symbols, layout and
// behaviour as the C file (include/pmm64.h); the comments that explain
// the design are in the C original and are not repeated here.
//
// Port notes:
// - for_each_available took a function pointer (mmap_fn). It was ported
//   before function pointers existed (D-049), so it takes which pass to run.
// - `for (f = start; f-- > stop; )` relies on unsigned wraparound at 0,
//   which is a panic in NovaC; the downward scan is written so that f
//   never goes below stop.
// - The tables are reached through raw pointers into the KERNEL_VMA
//   window, so the bodies are unsafe, as the C is everywhere.
@mode(kernel) module pmm64;

// include/multiboot.h
@packed struct multiboot_info {
    u32 flags;
    u32 mem_lower;
    u32 mem_upper;
    u32 boot_device;
    u32 cmdline;
    u32 mods_count;
    u32 mods_addr;
    u32[4] syms;
    u32 mmap_length;
    u32 mmap_addr;
    u32 drives_length;
    u32 drives_addr;
    u32 config_table;
    u32 boot_loader_name;
    u32 apm_table;
    u32 vbe_control_info;
    u32 vbe_mode_info;
    u16 vbe_mode;
    u16 vbe_interface_seg;
    u16 vbe_interface_off;
    u16 vbe_interface_len;
    u64 framebuffer_addr;
    u32 framebuffer_pitch;
    u32 framebuffer_width;
    u32 framebuffer_height;
    u8 framebuffer_bpp;
    u8 framebuffer_type;
    u8[6] color_info;
}
@packed struct multiboot_module {
    u32 mod_start;
    u32 mod_end;
    u32 string;
    u32 reserved;
}
@packed struct multiboot_mmap_entry {
    u32 size;
    u64 addr;
    u64 len;
    u32 type;
}
constexpr u32 MULTIBOOT_INFO_MODS = 1 << 3;
constexpr u32 MULTIBOOT_INFO_MMAP = 1 << 6;
constexpr u32 MULTIBOOT_MEMORY_AVAILABLE = 1;

// include/pmm64.h
constexpr u64 PMM64_FRAME_SIZE = 4096;
constexpr u64 PMM64_USER_RESERVE = 2048;

// include/serial64.h
extern "C" void serial64_putc(c_char c);
extern "C" void serial64_puts(const c_char* s);
extern "C" void serial64_puthex(u64 v);
extern "C" void serial64_putdec(u64 v);

constexpr u64 KERNEL_VMA = 0xFFFFFFFF80000000;
constexpr u64 BOOT_WINDOW_BYTES = 0x40000000; // 1GB mapped by boot64.s
constexpr u8 REF_MAX = 255;

static u8* bitmap = null;
static u64 bitmap_phys_addr = 0;
static u64 bitmap_size_bytes = 0;
static u64 frame_count = 0;
static u8* refs = null;
static u64 refs_phys_addr = 0;
static u64 refs_size_bytes = 0;
static u8* ram = null;
static u64 ram_phys_addr = 0;
static u64 ram_size_bytes = 0;
static u64 highest_addr = 0;
static u64 double_frees = 0;
static u64 alloc_hint = 0;
static u64 high_hint = 0;
static c_int ready = 0;
static u64 used_count = 0;
static c_int user_oom = 0;
static u64 watch_phys = 0;

u8 bit_mask(u64 bit) { return u8(1) << truncate::<u8>(bit & 7); }

unsafe void bitmap_set(u64 bit) {
    u8 m = bit_mask(bit);
    usize i = usize(bit >> 3);
    if ((bitmap[i] & m) == 0 && bit < frame_count) used_count += 1;
    bitmap[i] |= m;
}
unsafe void bitmap_clear(u64 bit) {
    u8 m = bit_mask(bit);
    usize i = usize(bit >> 3);
    if ((bitmap[i] & m) != 0 && bit < frame_count) used_count -= 1;
    bitmap[i] &= ~m;
}
unsafe bool bitmap_test(u64 bit) {
    return (bitmap[usize(bit >> 3)] & bit_mask(bit)) != 0;
}

unsafe void mark_range(u64 start_frame, u64 count, bool used) {
    for (u64 i = 0; i < count; i++) {
        u64 f = start_frame + i;
        if (f >= frame_count) break;
        if (used) bitmap_set(f);
        else bitmap_clear(f);
    }
}

enum Pass : u8 { NOTE_HIGHEST, FREE_REGION }

// Pass 1: how high does RAM go.
unsafe void note_highest(u64 start, u64 end) {
    if (end > highest_addr) highest_addr = end;
}

// Pass 2: mark it free, and mark it as memory.
unsafe void free_region(u64 start, u64 end) {
    u64 sf = start / PMM64_FRAME_SIZE;
    u64 ef = end / PMM64_FRAME_SIZE; // a partial tail frame stays used
    if (ef > sf) mark_range(sf, ef - sf, false);
    if (ram != null) {
        for (u64 f = sf; f < ef && f < frame_count; f++) ram[usize(f >> 3)] |= bit_mask(f);
    }
}

unsafe void visit(Pass pass, u64 start, u64 end) {
    if (pass == Pass.NOTE_HIGHEST) note_highest(start, end);
    else free_region(start, end);
}

unsafe void for_each_available(const multiboot_info* mbi, Pass pass) {
    if ((mbi->flags & MULTIBOOT_INFO_MMAP) == 0) {
        visit(pass, 0, u64(mbi->mem_lower) * 1024);
        visit(pass, 0x100000, 0x100000 + u64(mbi->mem_upper) * 1024);
        return;
    }
    u64 addr = u64(mbi->mmap_addr);
    u64 end = u64(mbi->mmap_addr) + u64(mbi->mmap_length);
    while (addr < end) {
        // Below 4GB and identity mapped by boot64.s.
        const multiboot_mmap_entry* e = ptr_from_addr::<multiboot_mmap_entry>(usize(addr));
        if (e->type == MULTIBOOT_MEMORY_AVAILABLE && e->len > 0) visit(pass, e->addr, e->addr + e->len);
        addr += u64(e->size) + 4;
    }
}

extern "C" void pmm64_init(const multiboot_info* mbi, u64 kernel_phys_start, u64 kernel_phys_end) {
    unsafe {
        ready = 0;
        highest_addr = 0;
        double_frees = 0;
        alloc_hint = 0;

        for_each_available(mbi, Pass.NOTE_HIGHEST);
        if (highest_addr == 0) return;

        frame_count = (highest_addr + PMM64_FRAME_SIZE - 1) / PMM64_FRAME_SIZE;
        bitmap_size_bytes = (frame_count + 7) / 8;
        high_hint = frame_count;

        // Above the kernel and above anything the bootloader loaded.
        u64 place = kernel_phys_end;
        if ((mbi->flags & MULTIBOOT_INFO_MODS) != 0 && mbi->mods_count != 0) {
            const multiboot_module* mods = ptr_from_addr::<multiboot_module>(usize(mbi->mods_addr));
            for (u32 i = 0; i < mbi->mods_count; i++) {
                if (u64(mods[usize(i)].mod_end) > place) place = u64(mods[usize(i)].mod_end);
            }
        }
        place = (place + PMM64_FRAME_SIZE - 1) & ~(PMM64_FRAME_SIZE - 1);

        refs_size_bytes = frame_count;
        ram_size_bytes = (frame_count + 7) / 8;

        if (place + bitmap_size_bytes + refs_size_bytes + ram_size_bytes > BOOT_WINDOW_BYTES) {
            bitmap_phys_addr = 0;
            refs_phys_addr = 0;
            ram_phys_addr = 0;
            return;
        }

        bitmap_phys_addr = place;
        bitmap = ptr_from_addr::<u8>(usize(KERNEL_VMA + place));

        refs_phys_addr = place + bitmap_size_bytes;
        refs = ptr_from_addr::<u8>(usize(KERNEL_VMA + refs_phys_addr));
        for (u64 i = 0; i < refs_size_bytes; i++) refs[usize(i)] = 0;

        ram_phys_addr = refs_phys_addr + refs_size_bytes;
        ram = ptr_from_addr::<u8>(usize(KERNEL_VMA + ram_phys_addr));
        for (u64 i = 0; i < ram_size_bytes; i++) ram[usize(i)] = 0;

        // Everything used, then free only what the bootloader vouched for.
        for (u64 i = 0; i < bitmap_size_bytes; i++) bitmap[usize(i)] = 0xFF;
        used_count = frame_count;
        for_each_available(mbi, Pass.FREE_REGION);

        // The first megabyte is never ours.
        mark_range(0, 0x100000 / PMM64_FRAME_SIZE, true);

        pmm64_reserve_region(kernel_phys_start, kernel_phys_end);
        pmm64_reserve_region(bitmap_phys_addr, ram_phys_addr + ram_size_bytes);

        ready = 1;
    }
}

extern "C" void pmm64_reserve_region(u64 start_addr, u64 end_addr) {
    u64 sf = start_addr / PMM64_FRAME_SIZE;
    u64 ef = (end_addr + PMM64_FRAME_SIZE - 1) / PMM64_FRAME_SIZE;
    unsafe {
        if (ef > sf) mark_range(sf, ef - sf, true);
    }
}

extern "C" u64 pmm64_alloc_frame() {
    unsafe {
        if (ready == 0) return 0;
        for (i32 pass = 0; pass < 2; pass++) {
            u64 start = pass == 0 ? alloc_hint : 0;
            u64 stop = pass == 0 ? frame_count : alloc_hint;
            for (u64 f = start; f < stop; f++) {
                // A byte with every frame taken is passed in one test.
                if ((f & 7) == 0 && f + 8 <= stop && bitmap[usize(f >> 3)] == 0xFF) {
                    f += 7;
                    continue;
                }
                if (!bitmap_test(f)) {
                    bitmap_set(f);
                    watch_report(c"ALLOCATED to a new owner", f);
                    alloc_hint = f + 1;
                    return f * PMM64_FRAME_SIZE;
                }
            }
        }
        return 0;
    }
}

extern "C" u64 pmm64_alloc_user() {
    unsafe {
        if (pmm64_free_frames() < PMM64_USER_RESERVE) {
            user_oom = 1;
            return 0;
        }
        u64 f = pmm64_alloc_high();
        if (f == 0) user_oom = 1;
        return f;
    }
}

extern "C" c_int pmm64_take_user_oom() {
    unsafe {
        c_int was = user_oom;
        user_oom = 0;
        return was;
    }
}

extern "C" u64 pmm64_alloc_high() {
    unsafe {
        if (ready == 0) return 0;
        if (high_hint > frame_count) high_hint = frame_count;
        for (i32 pass = 0; pass < 2; pass++) {
            u64 start = pass == 0 ? high_hint : frame_count;
            u64 stop = pass == 0 ? 0 : high_hint;
            u64 f = start;
            while (f > stop) {
                f -= 1;
                // At the top bit of a full byte, skip to the byte below.
                if ((f & 7) == 7 && f >= stop + 7 && bitmap[usize(f >> 3)] == 0xFF) {
                    f -= 7;
                    continue;
                }
                if (!bitmap_test(f)) {
                    bitmap_set(f);
                    watch_report(c"ALLOCATED to a new owner", f);
                    high_hint = f;
                    return f * PMM64_FRAME_SIZE;
                }
            }
        }
        // Out of high memory is not out of memory.
        return pmm64_alloc_frame();
    }
}

extern "C" u64 pmm64_alloc_above(u64 min_phys) {
    u64 first = (min_phys + PMM64_FRAME_SIZE - 1) / PMM64_FRAME_SIZE;
    unsafe {
        if (ready == 0) return 0;
        for (u64 f = first; f < frame_count; f++) {
            if (!bitmap_test(f)) {
                bitmap_set(f);
                watch_report(c"ALLOCATED to a new owner", f);
                return f * PMM64_FRAME_SIZE;
            }
        }
        return 0;
    }
}

extern "C" void pmm64_watch_frame(u64 phys) {
    unsafe { watch_phys = phys & ~(PMM64_FRAME_SIZE - 1); }
}

unsafe void watch_report(const c_char* what, u64 f) {
    if (watch_phys == 0 || f != watch_phys / PMM64_FRAME_SIZE) return;
    serial64_puts(c"NOVARIS64: [frame ");
    serial64_puthex(watch_phys);
    serial64_puts(c"] ");
    serial64_puts(what);
    serial64_puts(c" owners=");
    u64 extra = refs != null ? u64(refs[usize(f)]) : 0;
    serial64_putdec(bitmap_test(f) ? 1 + extra : 0);
    serial64_putc(bitcast::<c_char>(u8('\n')));
}

extern "C" void pmm64_free_frame(u64 phys) {
    u64 f = phys / PMM64_FRAME_SIZE;
    unsafe {
        if (ready == 0 || f >= frame_count) return;
        if (!bitmap_test(f)) {
            double_frees += 1;
            watch_report(c"double-free", f);
            return;
        }
        if (refs != null && refs[usize(f)] != 0) {
            refs[usize(f)] -= 1;
            watch_report(c"unref", f);
            return;
        }
        bitmap_clear(f);
        watch_report(c"FREED to allocator", f);
        if (f < alloc_hint) alloc_hint = f;
        if (f >= high_hint) high_hint = f + 1;
    }
}

extern "C" u64 pmm64_total_frames() {
    unsafe { return ready != 0 ? frame_count : 0; }
}

extern "C" u64 pmm64_free_frames() {
    unsafe {
        if (ready == 0) return 0;
        return frame_count - used_count;
    }
}

static const u8[16] USED_BITS = {0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4};

extern "C" u64 pmm64_free_frames_scanned() {
    unsafe {
        u64 used = 0;
        u64 whole = frame_count / 8;
        if (ready == 0) return 0;
        for (u64 b = 0; b < whole; b++) {
            u8 v = bitmap[usize(b)];
            if (v == 0xFF) {
                used += 8;
                continue;
            }
            used += u64(USED_BITS[usize(v & 0xF)]) + u64(USED_BITS[usize(v >> 4)]);
        }
        for (u64 f = whole * 8; f < frame_count; f++) {
            if (bitmap_test(f)) used += 1;
        }
        return frame_count - used;
    }
}

extern "C" u64 pmm64_used_frames() { return pmm64_total_frames() - pmm64_free_frames(); }

extern "C" u64 pmm64_double_frees() { unsafe { return double_frees; } }
extern "C" u64 pmm64_highest_addr() { unsafe { return highest_addr; } }
extern "C" u64 pmm64_bitmap_phys() { unsafe { return bitmap_phys_addr; } }
extern "C" u64 pmm64_bitmap_bytes() { unsafe { return bitmap_size_bytes; } }
extern "C" c_int pmm64_ready() { unsafe { return ready; } }

extern "C" c_int pmm64_ref_frame(u64 phys) {
    u64 f = phys / PMM64_FRAME_SIZE;
    unsafe {
        if (ready == 0 || refs == null || f >= frame_count) return 0;
        if (!bitmap_test(f)) return 0; // not allocated: not shareable
        if (refs[usize(f)] >= REF_MAX) return 0;
        refs[usize(f)] += 1;
        watch_report(c"ref", f);
        return 1;
    }
}

extern "C" u64 pmm64_frame_owners(u64 phys) {
    u64 f = phys / PMM64_FRAME_SIZE;
    unsafe {
        if (ready == 0 || f >= frame_count) return 0;
        if (!bitmap_test(f)) return 0;
        return 1 + (refs != null ? u64(refs[usize(f)]) : 0);
    }
}

extern "C" c_int pmm64_owns(u64 phys) {
    u64 f = phys / PMM64_FRAME_SIZE;
    unsafe {
        if (ready == 0 || ram == null || f >= frame_count) return 0;
        return c_int((ram[usize(f >> 3)] >> truncate::<u8>(f & 7)) & 1);
    }
}

extern "C" u64 pmm64_refs_phys() { unsafe { return refs_phys_addr; } }
extern "C" u64 pmm64_refs_bytes() { unsafe { return refs_size_bytes; } }
