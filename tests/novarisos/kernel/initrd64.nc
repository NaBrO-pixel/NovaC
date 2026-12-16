// initrd64.nc - NovarisOS kernel/initrd64.c ported to NovaC: reading files
// out of the archive GRUB loaded as a Multiboot module. The same symbols
// and behaviour as the C file (include/initrd64.h).
@mode(kernel) module initrd64;

// include/multiboot.h (the fields used here)
@packed struct multiboot_info {
    u32 flags;
    u32 mem_lower;
    u32 mem_upper;
    u32 boot_device;
    u32 cmdline;
    u32 mods_count;
    u32 mods_addr;
}
@packed struct multiboot_module {
    u32 mod_start;
    u32 mod_end;
    u32 string;
    u32 reserved;
}
constexpr u32 MULTIBOOT_INFO_MODS = 1 << 3;

// include/initrd64.h
constexpr c_int INITRD64_OK = 0;
constexpr c_int INITRD64_NO_MODULE = -1;
constexpr c_int INITRD64_BAD_MAGIC = -2;

// include/paging64.h
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;

extern "C" {
    void pmm64_reserve_region(u64 start, u64 end);
    c_int kstrncmp(const c_char* a, const c_char* b, usize n);
}

constexpr u32 INITRD_MAGIC = 0x324C5453; // 'STL2'
constexpr u32 FILE_MAGIC = 0xBEEFCAFE;
constexpr usize NAME_MAX = 124;

@packed struct initrd_header_t {
    u32 magic;
    u32 nfiles;
}
@packed struct initrd_file_t {
    u32 magic;
    c_char[NAME_MAX] name;
    u32 offset;
    u32 length;
}

static const u8* archive = null; // through the direct map
static const initrd_file_t* files = null;
static u64 nfiles = 0;
static u64 archive_len = 0;

// Where GRUB put the archive, or 0,0 if it loaded none, read through the
// boot identity map.
unsafe void module_range(const multiboot_info* mbi, u64* start, u64* end) {
    *start = 0;
    *end = 0;
    if ((mbi->flags & MULTIBOOT_INFO_MODS) == 0 || mbi->mods_count == 0) return;
    const multiboot_module* mods = ptr_from_addr::<multiboot_module>(usize(mbi->mods_addr));
    *start = u64(mods->mod_start);
    *end = u64(mods->mod_end);
}

// Reserve the archive's frames before anything allocates (see the C file).
extern "C" void initrd64_reserve(const multiboot_info* mbi) {
    u64 start = 0;
    u64 end = 0;
    unsafe { module_range(mbi, &mut start, &mut end); }
    if (end > start) unsafe { pmm64_reserve_region(start, end); }
}

extern "C" c_int initrd64_init(const multiboot_info* mbi) {
    u64 start = 0;
    u64 end = 0;
    unsafe {
        archive = null;
        files = null;
        nfiles = 0;
        archive_len = 0;
        module_range(mbi, &mut start, &mut end);
        if (end <= start) return INITRD64_NO_MODULE;
        // Through the direct map, so it stays readable in every address space.
        archive = ptr_from_addr::<u8>(usize(PHYSMAP64_BASE + start));
        archive_len = end - start;
        if (archive_len < u64(sizeof(initrd_header_t))) return INITRD64_BAD_MAGIC;
        const initrd_header_t* hdr = ptr_cast::<const initrd_header_t*>(archive);
        if (hdr->magic != INITRD_MAGIC) return INITRD64_BAD_MAGIC;
        nfiles = u64(hdr->nfiles);
        if (u64(sizeof(initrd_header_t)) + nfiles * u64(sizeof(initrd_file_t)) > archive_len) {
            nfiles = 0;
            return INITRD64_BAD_MAGIC;
        }
        files = ptr_cast::<const initrd_file_t*>(archive + sizeof(initrd_header_t));
    }
    return INITRD64_OK;
}

extern "C" c_int initrd64_open(const c_char* name, const c_void** data, u64* length) {
    unsafe {
        if (files == null) return INITRD64_NO_MODULE;
        for (u64 i = 0; i < nfiles; i++) {
            const initrd_file_t* f = files + usize(i);
            if (f->magic != FILE_MAGIC) continue;
            // The name field is fixed-width, NUL-terminated only when shorter.
            if (kstrncmp(&f->name[0], name, NAME_MAX) != 0) continue;
            // An offset or length past the end would point past the archive.
            if (u64(f->offset) + u64(f->length) > archive_len) return INITRD64_BAD_MAGIC;
            if (data != null) *data = ptr_cast::<const c_void*>(archive + usize(f->offset));
            if (length != null) *length = u64(f->length);
            return INITRD64_OK;
        }
    }
    return INITRD64_NO_MODULE;
}

extern "C" u64 initrd64_file_count() { unsafe { return nfiles; } }
extern "C" u64 initrd64_size() { unsafe { return archive_len; } }

extern "C" const c_char* initrd64_name(u64 index) {
    unsafe {
        if (files == null || index >= nfiles) return null;
        return &(files + usize(index))->name[0];
    }
}
