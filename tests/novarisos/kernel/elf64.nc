// elf64.nc - NovarisOS kernel/elf64.c ported to NovaC: loading a static
// or position-independent x86-64 executable into an address space. The
// same symbols and behaviour as the C file (include/elf64.h).
//
// Port notes:
// - The C breaks out of the page loop and then the segment loop with rc
//   set, so that CR3 is restored on every path. Here the loops are a
//   function that returns rc, and the caller restores CR3 after it.
// - Address arithmetic on values from the file wraps, as in C (`+%`),
//   so a hostile image cannot make the loader panic.
@mode(kernel) module elf64;

// include/elf64.h
constexpr c_int ELF64_OK = 0;
constexpr c_int ELF64_NOT_ELF = -1;
constexpr c_int ELF64_WRONG_CLASS = -2; // a 32-bit ELF, or a wrong-endian one
constexpr c_int ELF64_WRONG_MACHINE = -3;
constexpr c_int ELF64_NOT_EXEC = -4;
constexpr c_int ELF64_TRUNCATED = -5;
constexpr c_int ELF64_NOMEM = -6;
constexpr c_int ELF64_MAP_FAILED = -7;
struct elf64_info_t {
    u64 entry;      // e_entry, already biased
    u64 phdr_va;    // where the program headers landed, AT_PHDR
    u64 phent;      // AT_PHENT
    u64 phnum;      // AT_PHNUM
    u64 brk_start;  // first page past the last segment
    u64 base;       // the bias this image was loaded at
    c_int is_dyn;   // ET_DYN: position independent, needs a bias
    c_int has_interp; // it names a dynamic loader
}
struct vmspace64_t {
    u64 pml4_phys;
}
// include/paging64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PAGE64_PRESENT = 1 << 0;
constexpr u64 PAGE64_WRITE = 1 << 1;
constexpr u64 PAGE64_USER = 1 << 2;
constexpr c_int PAGING64_OK = 0;
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;

extern "C" {
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    c_int paging64_map(u64 virt, u64 phys, u64 flags);
    c_int paging64_translate(u64 virt, u64* phys_out);
    u64 pmm64_alloc_high();
    void pmm64_free_frame(u64 phys);
}

constexpr u32 PT_LOAD = 1;
constexpr u32 PT_INTERP = 3;
constexpr u32 PF_X = 0x1;
constexpr u32 PF_W = 0x2;
constexpr u16 EM_X86_64 = 62;
constexpr u16 ET_EXEC = 2;
constexpr u16 ET_DYN = 3;

@packed struct elf64_ehdr_t {
    u8[16] e_ident;
    u16 e_type;
    u16 e_machine;
    u32 e_version;
    u64 e_entry;
    u64 e_phoff;
    u64 e_shoff;
    u32 e_flags;
    u16 e_ehsize;
    u16 e_phentsize;
    u16 e_phnum;
    u16 e_shentsize;
    u16 e_shnum;
    u16 e_shstrndx;
}
// p_flags sits between p_type and p_offset (in ELF32 it is near the end).
@packed struct elf64_phdr_t {
    u32 p_type;
    u32 p_flags;
    u64 p_offset;
    u64 p_vaddr;
    u64 p_paddr;
    u64 p_filesz;
    u64 p_memsz;
    u64 p_align;
}

static u64 pages_mapped = 0;

extern "C" u64 elf64_pages_mapped() { unsafe { return pages_mapped; } }

unsafe u8* window(u64 phys) { return ptr_from_addr::<u8>(usize(PHYSMAP64_BASE + phys)); }

unsafe const elf64_phdr_t* phdr(const u8* f, const elf64_ehdr_t* eh, u64 i) {
    return ptr_from_addr::<elf64_phdr_t>(usize(u64(addr(f)) +% eh->e_phoff +% i * u64(eh->e_phentsize)));
}

extern "C" c_int elf64_interp(const c_void* image, u64 size, c_char* buf, u64 n) {
    if (size < u64(sizeof(elf64_ehdr_t))) return 0;
    unsafe {
        const u8* f = ptr_cast::<const u8*>(image);
        const elf64_ehdr_t* eh = ptr_cast::<const elf64_ehdr_t*>(image);
        if (eh->e_ident[0] != 0x7F || eh->e_ident[1] != 0x45) return 0; // 'E'
        for (u64 i = 0; i < u64(eh->e_phnum); i++) {
            const elf64_phdr_t* ph = phdr(f, eh, i);
            if (ph->p_type != PT_INTERP) continue;
            if (ph->p_offset +% ph->p_filesz > size) return 0;
            if (ph->p_filesz == 0 || ph->p_filesz > n) return 0;
            kmemcpy(ptr_cast::<c_void*>(buf), ptr_cast::<const c_void*>(f + usize(ph->p_offset)), usize(ph->p_filesz));
            buf[usize(ph->p_filesz - 1)] = 0; // it is NUL-terminated already
            return 1;
        }
    }
    return 0;
}

extern "C" c_int elf64_load(const c_void* image, u64 size, vmspace64_t* space, elf64_info_t* out) {
    return elf64_load_at(image, size, space, 0, out);
}

// The segments, mapped into the current space. Fills phdr_va and brk_start.
unsafe c_int load_segments(const u8* base, u64 size, const elf64_ehdr_t* eh, u64 bias, u64* phdr_va, u64* brk_start) {
    for (u64 i = 0; i < u64(eh->e_phnum); i++) {
        const elf64_phdr_t* ph = phdr(base, eh, i);
        if (ph->p_type != PT_LOAD || ph->p_memsz == 0) continue;
        // Loaded addresses, not file ones: an ET_DYN image asks for 0.
        u64 vaddr = ph->p_vaddr +% bias;
        if (ph->p_offset +% ph->p_filesz > size) return ELF64_TRUNCATED;
        if (ph->p_filesz > ph->p_memsz) return ELF64_TRUNCATED;
        // The program headers are wherever the segment holding them went.
        if (*phdr_va == 0 && eh->e_phoff >= ph->p_offset && eh->e_phoff < ph->p_offset +% ph->p_filesz)
            *phdr_va = vaddr +% (eh->e_phoff - ph->p_offset);
        if (vaddr +% ph->p_memsz > *brk_start) *brk_start = vaddr +% ph->p_memsz;

        u64 start = vaddr & ~(PAGE64_SIZE - 1);
        u64 end = (vaddr +% ph->p_memsz +% (PAGE64_SIZE - 1)) & ~(PAGE64_SIZE - 1);
        u64 flags = PAGE64_PRESENT | PAGE64_USER;
        if ((ph->p_flags & PF_W) != 0) flags |= PAGE64_WRITE;

        u64 va = start;
        while (va < end) {
            u64 frame = 0;
            // Two segments often share a page: reuse an existing mapping.
            if (paging64_translate(va, &mut frame) == PAGING64_OK) {
                frame &= ~(PAGE64_SIZE - 1);
                // The shared page needs the union of both permissions.
                if ((flags & PAGE64_WRITE) != 0) paging64_map(va, frame, flags);
            } else {
                frame = pmm64_alloc_high();
                if (frame == 0) return ELF64_NOMEM;
                if (paging64_map(va, frame, flags) != PAGING64_OK) {
                    pmm64_free_frame(frame);
                    return ELF64_MAP_FAILED;
                }
                // Zero first, which gives a segment its .bss.
                kmemset(ptr_cast::<c_void*>(window(frame)), 0, usize(PAGE64_SIZE));
                pages_mapped++;
            }
            u8* dst = window(frame);
            // The part of this page the file has bytes for.
            u64 copy_from = va > vaddr ? va : vaddr;
            u64 copy_to = va +% PAGE64_SIZE;
            if (copy_to > vaddr +% ph->p_filesz) copy_to = vaddr +% ph->p_filesz;
            if (copy_to > copy_from)
                kmemcpy(ptr_cast::<c_void*>(dst + usize(copy_from - va)),
                        ptr_cast::<const c_void*>(base + usize(ph->p_offset +% (copy_from - vaddr))),
                        usize(copy_to - copy_from));
            va +%= PAGE64_SIZE;
            if (va == 0) break; // wrapped past the top
        }
    }
    return ELF64_OK;
}

extern "C" c_int elf64_load_at(const c_void* image, u64 size, vmspace64_t* space, u64 bias, elf64_info_t* out) {
    unsafe {
        const u8* base = ptr_cast::<const u8*>(image);
        const elf64_ehdr_t* eh = ptr_cast::<const elf64_ehdr_t*>(image);
        u64 phdr_va = 0;
        u64 brk_start = 0;
        pages_mapped = 0;

        if (size < u64(sizeof(elf64_ehdr_t))) return ELF64_TRUNCATED;
        if (eh->e_ident[0] != 0x7F || eh->e_ident[1] != 0x45 || eh->e_ident[2] != 0x4C || eh->e_ident[3] != 0x46)
            return ELF64_NOT_ELF; // "\x7FELF"
        if (eh->e_ident[4] != 2) return ELF64_WRONG_CLASS; // ELFCLASS64
        if (eh->e_ident[5] != 1) return ELF64_WRONG_CLASS; // little endian
        if (eh->e_machine != EM_X86_64) return ELF64_WRONG_MACHINE;
        if (eh->e_type != ET_EXEC && eh->e_type != ET_DYN) return ELF64_NOT_EXEC;
        if (eh->e_phoff +% u64(eh->e_phnum) * u64(eh->e_phentsize) > size) return ELF64_TRUNCATED;

        // Map with `space` current; the kernel half is the same in every space.
        u64 saved_cr3 = 0;
        asm volatile ("mov %%cr3, %0" : "=r"(saved_cr3));
        asm volatile ("mov %0, %%cr3" : : "r"(space->pml4_phys) : "memory");
        c_int rc = load_segments(base, size, eh, bias, &mut phdr_va, &mut brk_start);
        asm volatile ("mov %0, %%cr3" : : "r"(saved_cr3) : "memory");

        if (rc == ELF64_OK && out != null) {
            // Big enough for a real interpreter path.
            c_char[128] probe = {};
            out->entry = eh->e_entry +% bias;
            out->phdr_va = phdr_va;
            out->phent = u64(eh->e_phentsize);
            out->phnum = u64(eh->e_phnum);
            out->brk_start = (brk_start +% (PAGE64_SIZE - 1)) & ~(PAGE64_SIZE - 1);
            out->base = bias;
            out->is_dyn = eh->e_type == ET_DYN ? 1 : 0;
            out->has_interp = elf64_interp(image, size, &mut probe[0], 128) != 0 ? 1 : 0;
        }
        return rc;
    }
}
