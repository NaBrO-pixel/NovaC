// pe64.nc - NovarisOS kernel/pe64.c ported to NovaC: loading a 64-bit
// Windows executable and the DLLs beside it. The same symbols and
// behaviour as the C file (include/pe64.h); the design notes are in the C
// original, the thunk layout among them.
//
// Port notes:
// - load_common's eight `goto done` each follow `rc = <an error>`, and
//   `done:` fills `out` only when rc is PE64_OK; so each is `return rc`
//   here, and the success path fills `out` at the end (D-034).
// - Address arithmetic on values read from the file wraps, as the C's
//   does (`+%`), so a hostile image cannot make the loader panic. The two
//   header bounds checks are made in 64 bits: in the C, `pe_off + 24`
//   and `opt + size_opt` are 32-bit sums that can wrap past the check.
// - The module table, an anonymous struct in C, is named.
@mode(kernel) module pe64;

// include/pe64.h
constexpr c_int PE64_OK = 0;
constexpr c_int PE64_NOT_PE = -1;
constexpr c_int PE64_NOT_PE32PLUS = -2;
constexpr c_int PE64_WRONG_MACHINE = -3;
constexpr c_int PE64_TRUNCATED = -4;
constexpr c_int PE64_NOMEM = -5;
constexpr c_int PE64_MAP_FAILED = -6;
constexpr c_int PE64_BAD_IMPORT = -7;
struct pe64_info_t {
    u64 image_base; // where it was actually put
    u64 entry;      // absolute address of the entry point
    u64 image_size; // SizeOfImage
    u64 imports;    // how many import thunks were written
    u64 relocs;     // how many base relocations were applied
    u64 pages;      // pages mapped, image and thunks together
}
// include/vmspace64.h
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
    c_int kstrcmp(const c_char* a, const c_char* b);
    c_int kstricmp(const c_char* a, const c_char* b);
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    c_int paging64_map(u64 virt, u64 phys, u64 flags);
    c_int paging64_translate(u64 virt, u64* phys_out);
    u64 pmm64_alloc_high();
    void pmm64_free_frame(u64 phys);
    c_int win32_64_resolve(const c_char* dll, const c_char* function);
}

constexpr u16 IMAGE_FILE_MACHINE_AMD64 = 0x8664;
constexpr u16 PE32PLUS_MAGIC = 0x20B;
constexpr u32 DIR_EXPORT = 0;
constexpr u32 DIR_IMPORT = 1;
constexpr u32 DIR_BASERELOC = 5;
constexpr u64 IMAGE_ORDINAL_FLAG64 = 1 << 63;
constexpr u16 REL_BASED_ABSOLUTE = 0;
constexpr u16 REL_BASED_DIR64 = 10;

@packed struct data_dir_t {
    u32 VirtualAddress;
    u32 Size;
}
@packed struct section_hdr_t {
    c_char[8] Name;
    u32 VirtualSize;
    u32 VirtualAddress;
    u32 SizeOfRawData;
    u32 PointerToRawData;
    u32 PointerToRelocations;
    u32 PointerToLinenumbers;
    u16 NumberOfRelocations;
    u16 NumberOfLinenumbers;
    u32 Characteristics;
}
@packed struct import_desc_t {
    u32 OriginalFirstThunk;
    u32 TimeDateStamp;
    u32 ForwarderChain;
    u32 Name;
    u32 FirstThunk;
}
@packed struct reloc_block_t {
    u32 VirtualAddress;
    u32 SizeOfBlock;
}
@packed struct export_dir_t {
    u32 Characteristics;
    u32 TimeDateStamp;
    u16 MajorVersion;
    u16 MinorVersion;
    u32 Name;
    u32 Base; // the ordinal the table starts at
    u32 NumberOfFunctions;
    u32 NumberOfNames;
    u32 AddressOfFunctions;
    u32 AddressOfNames;
    u32 AddressOfNameOrdinals;
}
constexpr u64 SECTION_HDR = 40;  // sizeof(section_hdr_t)
constexpr u64 RELOC_BLOCK = 8;   // sizeof(reloc_block_t)

// Modules loaded into the current process, in load order.
constexpr u64 MAX_MODULES = 8;
struct module_t {
    c_char[32] name;
    u64 base;
    u32 export_rva;
    u32 export_size;
}
static module_t[usize(MAX_MODULES)] modules = {};
static u64 module_count = 0;

extern "C" void pe64_reset_modules() { unsafe { module_count = 0; } }
extern "C" u64 pe64_module_count() { unsafe { return module_count; } }

// Windows compares module names case-insensitively.
unsafe bool name_matches(const c_char* a, const c_char* b) { return kstricmp(a, b) == 0; }

unsafe const u8* at(u64 addr) { return ptr_from_addr::<u8>(usize(addr)); }
unsafe u16 rd16(u64 addr) { return *ptr_from_addr::<u16>(usize(addr)); }
unsafe u32 rd32(u64 addr) { return *ptr_from_addr::<u32>(usize(addr)); }
unsafe u64 rd64(u64 addr) { return *ptr_from_addr::<u64>(usize(addr)); }
u64 addr_of(const u8* p) { return u64(addr(p)); }

// Resolves an export in an already-loaded module, which must be mapped.
// `dll` selects by name; null with a non-zero `want_base` selects by base.
unsafe u64 module_export_ex(const c_char* dll, u64 want_base, const c_char* fname, u32 ordinal, bool by_ordinal) {
    for (u64 m = 0; m < module_count; m++) {
        const module_t* mod = &modules[usize(m)];
        u64 base = mod->base;
        if (dll != null) {
            if (!name_matches(&mod->name[0], dll)) continue;
        } else {
            if (base != want_base) continue;
        }
        if (mod->export_size == 0) return 0;
        const export_dir_t* ed = ptr_from_addr::<export_dir_t>(usize(base +% u64(mod->export_rva)));
        u64 funcs = base +% u64(ed->AddressOfFunctions);
        u32 idx = 0;
        if (by_ordinal) {
            if (ordinal < ed->Base) return 0;
            idx = ordinal - ed->Base;
            if (idx >= ed->NumberOfFunctions) return 0;
        } else {
            u64 names = base +% u64(ed->AddressOfNames);
            u64 ords = base +% u64(ed->AddressOfNameOrdinals);
            u32 i = 0;
            while (i < ed->NumberOfNames) {
                const c_char* name = ptr_from_addr::<c_char>(usize(base +% u64(rd32(names +% u64(i) * 4))));
                if (kstrcmp(name, fname) == 0) break;
                i++;
            }
            if (i == ed->NumberOfNames) return 0;
            idx = u32(rd16(ords +% u64(i) * 2));
            if (idx >= ed->NumberOfFunctions) return 0;
        }
        // An export inside the export directory is a forwarder string,
        // "OTHERDLL.OtherFunc", not code: rejected.
        u32 rva = rd32(funcs +% u64(idx) * 4);
        if (rva >= mod->export_rva && rva < mod->export_rva +% mod->export_size) return 0;
        return base +% u64(rva);
    }
    return 0;
}

unsafe u64 module_export(const c_char* dll, const c_char* fname, u32 ordinal, bool by_ordinal) {
    return module_export_ex(dll, 0, fname, ordinal, by_ordinal);
}

extern "C" u64 pe64_export_by_base(u64 base, const c_char* function) {
    unsafe { return module_export_ex(null, base, function, 0, false); }
}

extern "C" u64 pe64_module_base(const c_char* name) {
    unsafe {
        for (u64 m = 0; m < module_count; m++)
            if (name_matches(&modules[usize(m)].name[0], name)) return modules[usize(m)].base;
    }
    return 0;
}

// One import thunk, 24 bytes: save rdi/rsi, move the Windows arguments
// to SysV registers (r10 for the fourth, as SYSCALL destroys rcx),
// `mov eax, number`, `syscall`, restore, `ret`.
constexpr u64 THUNK_SIZE = 24;
static const u8[14] thunk_prologue = {
    0x57,             // push rdi
    0x56,             // push rsi
    0x48, 0x89, 0xCF, // mov rdi, rcx
    0x48, 0x89, 0xD6, // mov rsi, rdx
    0x4C, 0x89, 0xC2, // mov rdx, r8
    0x4D, 0x89, 0xCA, // mov r10, r9
};

unsafe void write_thunk(u8* p, u32 number) {
    for (usize i = 0; i < 14; i++) p[i] = thunk_prologue[i];
    p[14] = 0xB8; // mov eax, number
    p[15] = truncate::<u8>(number);
    p[16] = truncate::<u8>(number >> 8);
    p[17] = truncate::<u8>(number >> 16);
    p[18] = truncate::<u8>(number >> 24);
    p[19] = 0x0F; // syscall
    p[20] = 0x05;
    p[21] = 0x5E; // pop rsi
    p[22] = 0x5F; // pop rdi
    p[23] = 0xC3; // ret
}

unsafe bool map_pages(u64 start, u64 end, u64* pages) {
    u64 va = start;
    while (va < end) {
        u64 existing = 0;
        if (paging64_translate(va, &mut existing) != PAGING64_OK) {
            u64 frame = pmm64_alloc_high();
            if (frame == 0) return false;
            kmemset(ptr_from_addr::<c_void>(usize(PHYSMAP64_BASE + frame)), 0, usize(PAGE64_SIZE));
            // Writable and executable throughout: the import thunks live
            // in a page this loader writes and the program then calls.
            if (paging64_map(va, frame, PAGE64_PRESENT | PAGE64_WRITE | PAGE64_USER) != PAGING64_OK) {
                pmm64_free_frame(frame);
                return false;
            }
            *pages += 1;
        }
        va +%= PAGE64_SIZE;
        if (va == 0) break; // wrapped past the top of the address space
    }
    return true;
}

// Everything except the CR3 switch. Runs with the target space current.
unsafe c_int load_common(const c_void* image, u64 size, u64 bias, const c_char* module_name, pe64_info_t* out) {
    const u8* f = ptr_cast::<const u8*>(image);
    u64 fa = addr_of(f);
    u64 pages = 0;
    u64 imports = 0;
    u64 relocs = 0;

    if (size < 0x40 || f[0] != 0x4D || f[1] != 0x5A) return PE64_NOT_PE; // "MZ"
    u64 pe_off = u64(rd32(fa + 0x3C));
    if (pe_off + 24 > size) return PE64_TRUNCATED;
    if (f[usize(pe_off)] != 0x50 || f[usize(pe_off + 1)] != 0x45 || f[usize(pe_off + 2)] != 0 || f[usize(pe_off + 3)] != 0)
        return PE64_NOT_PE; // "PE\0\0"
    if (rd16(fa + pe_off + 4) != IMAGE_FILE_MACHINE_AMD64) return PE64_WRONG_MACHINE;
    u64 n_sections = u64(rd16(fa + pe_off + 6));
    u64 size_opt = u64(rd16(fa + pe_off + 20));
    u64 opt = pe_off + 24;
    if (rd16(fa + opt) != PE32PLUS_MAGIC) return PE64_NOT_PE32PLUS;

    // PE32+ offsets: no BaseOfData, which moves everything after it.
    u32 entry_rva = rd32(fa + opt + 16);
    u64 want_base = rd64(fa + opt + 24);
    u32 size_image = rd32(fa + opt + 56);
    u32 size_headers = rd32(fa + opt + 60);
    u32 n_dirs = rd32(fa + opt + 108);
    const data_dir_t* dirs = ptr_from_addr::<data_dir_t>(usize(fa + opt + 112));
    const section_hdr_t* sections = ptr_from_addr::<section_hdr_t>(usize(fa + opt + size_opt));

    if (opt + size_opt + n_sections * SECTION_HDR > size) return PE64_TRUNCATED;

    u64 base = want_base +% bias;
    u64 delta = bias;

    // The image, plus one page after it for the import thunks.
    u64 thunk_va = (base +% u64(size_image) +% (PAGE64_SIZE - 1)) & ~(PAGE64_SIZE - 1);
    if (!map_pages(base, thunk_va +% PAGE64_SIZE, &mut pages)) return PE64_NOMEM;

    if (u64(size_headers) > size) return PE64_TRUNCATED;
    kmemcpy(ptr_from_addr::<c_void>(usize(base)), image, usize(size_headers));

    for (u64 i = 0; i < n_sections; i++) {
        const section_hdr_t* s = sections + usize(i);
        u64 dst = base +% u64(s->VirtualAddress);
        if (s->SizeOfRawData == 0) continue; // .bss: already zero
        if (u64(s->PointerToRawData) + u64(s->SizeOfRawData) > size) return PE64_TRUNCATED;
        kmemcpy(ptr_from_addr::<c_void>(usize(dst)), ptr_cast::<const c_void*>(f + usize(s->PointerToRawData)), usize(s->SizeOfRawData));
    }

    // Base relocations, needed whenever the image does not load where it asked.
    if (delta != 0 && n_dirs > DIR_BASERELOC && dirs[usize(DIR_BASERELOC)].Size != 0) {
        u64 p = base +% u64(dirs[usize(DIR_BASERELOC)].VirtualAddress);
        u64 end = p +% u64(dirs[usize(DIR_BASERELOC)].Size);
        while (p +% RELOC_BLOCK <= end) {
            const reloc_block_t* b = ptr_from_addr::<reloc_block_t>(usize(p));
            if (u64(b->SizeOfBlock) < RELOC_BLOCK) break;
            u64 n = (u64(b->SizeOfBlock) - RELOC_BLOCK) / 2;
            for (u64 k = 0; k < n; k++) {
                u16 e = rd16(p +% RELOC_BLOCK +% k * 2);
                u16 kind = e >> 12;
                u64 target = base +% u64(b->VirtualAddress) +% u64(e & 0xFFF);
                if (kind == REL_BASED_DIR64) {
                    u64* slot = ptr_from_addr::<u64>(usize(target));
                    *slot +%= delta;
                    relocs++;
                } else if (kind != REL_BASED_ABSOLUTE) {
                    // A 32-bit relocation cannot follow a move of more than 2GB.
                    return PE64_BAD_IMPORT;
                }
            }
            p +%= u64(b->SizeOfBlock);
        }
    }

    // Registered before its own imports are resolved, so its exports are
    // readable the moment anything asks.
    if (module_name != null) {
        if (module_count >= MAX_MODULES) return PE64_NOMEM;
        module_t* mod = &mut modules[usize(module_count)];
        kstrlcpy(&mut mod->name[0], module_name, 32);
        mod->base = base;
        if (n_dirs > DIR_EXPORT) {
            mod->export_rva = dirs[usize(DIR_EXPORT)].VirtualAddress;
            mod->export_size = dirs[usize(DIR_EXPORT)].Size;
        } else {
            mod->export_rva = 0;
            mod->export_size = 0;
        }
        module_count++;
    }

    // Imports: another loaded module's export, or a kernel thunk in the
    // page above the image.
    u64 thunk_next = thunk_va;
    if (n_dirs > DIR_IMPORT && dirs[usize(DIR_IMPORT)].Size != 0) {
        const import_desc_t* d = ptr_from_addr::<import_desc_t>(usize(base +% u64(dirs[usize(DIR_IMPORT)].VirtualAddress)));
        while (d->Name != 0) {
            const c_char* dll = ptr_from_addr::<c_char>(usize(base +% u64(d->Name)));
            u32 first = d->OriginalFirstThunk != 0 ? d->OriginalFirstThunk : d->FirstThunk;
            u64* lookup = ptr_from_addr::<u64>(usize(base +% u64(first)));
            u64* iat = ptr_from_addr::<u64>(usize(base +% u64(d->FirstThunk)));
            while (*lookup != 0) {
                const c_char* name = null;
                u32 ordinal = 0;
                bool by_ordinal = (*lookup & IMAGE_ORDINAL_FLAG64) != 0;
                if (by_ordinal) {
                    ordinal = u32(*lookup & 0xFFFF);
                } else {
                    // IMAGE_IMPORT_BY_NAME: a 2-byte hint, then the name.
                    name = ptr_from_addr::<c_char>(usize(base +% (*lookup & 0x7FFFFFFF) +% 2));
                }
                // A real loaded module wins: an ordinary ring-3 call.
                u64 addr = module_export(dll, name, ordinal, by_ordinal);
                if (addr != 0) {
                    *iat = addr;
                    imports++;
                } else {
                    // Otherwise the kernel provides it, only ever by name.
                    if (by_ordinal) return PE64_BAD_IMPORT;
                    c_int number = win32_64_resolve(dll, name);
                    if (number < 0) return PE64_BAD_IMPORT;
                    if (thunk_next +% THUNK_SIZE > thunk_va +% PAGE64_SIZE) return PE64_NOMEM;
                    write_thunk(ptr_from_addr::<u8>(usize(thunk_next)), u32(number));
                    *iat = thunk_next;
                    thunk_next +%= THUNK_SIZE;
                    imports++;
                }
                lookup = lookup + 1;
                iat = iat + 1;
            }
            d = d + 1;
        }
    }

    if (out != null) {
        out->image_base = base;
        out->entry = base +% u64(entry_rva);
        out->image_size = u64(size_image);
        out->imports = imports;
        out->relocs = relocs;
        out->pages = pages;
    }
    return PE64_OK;
}

// The public entry points differ only in whether the image's exports are
// recorded and whether it may move.
unsafe c_int load_in_space(const c_void* image, u64 size, vmspace64_t* space, u64 bias, const c_char* module_name, pe64_info_t* out) {
    u64 saved_cr3 = 0;
    asm volatile ("mov %%cr3, %0" : "=r"(saved_cr3));
    asm volatile ("mov %0, %%cr3" : : "r"(space->pml4_phys) : "memory");
    c_int rc = load_common(image, size, bias, module_name, out);
    asm volatile ("mov %0, %%cr3" : : "r"(saved_cr3) : "memory");
    return rc;
}

extern "C" c_int pe64_load(const c_void* image, u64 size, vmspace64_t* space, pe64_info_t* out) {
    unsafe { return load_in_space(image, size, space, 0, null, out); }
}

extern "C" c_int pe64_load_dll(const c_void* image, u64 size, vmspace64_t* space, const c_char* name, u64 bias, pe64_info_t* out) {
    unsafe { return load_in_space(image, size, space, bias, name, out); }
}

// No CR3 switch: the caller is a syscall from the process this module
// belongs to, so its space is already loaded.
extern "C" c_int pe64_load_dll_here(const c_void* image, u64 size, const c_char* name, u64 bias, pe64_info_t* out) {
    unsafe { return load_common(image, size, bias, name, out); }
}
