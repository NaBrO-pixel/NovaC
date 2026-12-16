// win32_64.nc - NovarisOS kernel/win32_64.c ported to NovaC: the Win32
// functions a 64-bit PE can call, reached through pe64's syscall thunks.
// The same symbols and behaviour as the C file (include/win32_64.h).
//
// Port notes:
// - The C's anonymous enum of function numbers is a set of u64 constants.
// - Arguments arrive as u64 and are turned into pointers with
//   ptr_from_addr, as the C casts them.
@mode(kernel) module win32_64;

// include/win32_64.h
constexpr u64 WIN32_64_BASE = 0x2000;
constexpr u64 WIN32_64_EXIT = 0x2FFF; // ExitProcess: leaves ring 3
// include/initrd64.h, include/pe64.h
constexpr c_int INITRD64_OK = 0;
constexpr c_int PE64_OK = 0;
struct pe64_info_t {
    u64 image_base;
    u64 entry;
    u64 image_size;
    u64 imports;
    u64 relocs;
    u64 pages;
}

extern "C" {
    c_int kstrcmp(const c_char* a, const c_char* b);
    c_int kstricmp(const c_char* a, const c_char* b);
    void serial64_putc(c_char c);
    c_int initrd64_open(const c_char* name, const c_void** data, u64* length);
    u64 pe64_module_base(const c_char* name);
    u64 pe64_export_by_base(u64 base, const c_char* function);
    c_int pe64_load_dll_here(const c_void* image, u64 size, const c_char* name, u64 bias, pe64_info_t* out);
}

// Handles are opaque: anything not NULL and not INVALID_HANDLE_VALUE.
constexpr u64 HANDLE_STDOUT = 1;
constexpr u64 HANDLE_STDERR = 2;
constexpr u32 STD_OUTPUT_HANDLE = 0xFFFFFFF5; // (uint32_t)-11
constexpr u32 STD_ERROR_HANDLE = 0xFFFFFFF4;  // (uint32_t)-12

constexpr u64 FN_GETSTDHANDLE = WIN32_64_BASE;
constexpr u64 FN_WRITEFILE = WIN32_64_BASE + 1;
constexpr u64 FN_GETLASTERROR = WIN32_64_BASE + 2;
constexpr u64 FN_SETLASTERROR = WIN32_64_BASE + 3;
constexpr u64 FN_LOADLIBRARYA = WIN32_64_BASE + 4;
constexpr u64 FN_GETPROCADDRESS = WIN32_64_BASE + 5;
constexpr u64 FN_FREELIBRARY = WIN32_64_BASE + 6;
// ExitProcess is WIN32_64_EXIT: the syscall stub recognises it without C.

struct export_t {
    const c_char* name;
    u64 number;
}
constexpr usize NEXPORTS = 8;
static const export_t[NEXPORTS] exports = {
    {c"GetStdHandle", FN_GETSTDHANDLE},
    {c"WriteFile", FN_WRITEFILE},
    {c"GetLastError", FN_GETLASTERROR},
    {c"SetLastError", FN_SETLASTERROR},
    {c"LoadLibraryA", FN_LOADLIBRARYA},
    {c"GetProcAddress", FN_GETPROCADDRESS},
    {c"FreeLibrary", FN_FREELIBRARY},
    {c"ExitProcess", WIN32_64_EXIT},
};

static u64 bytes_written = 0;
static u32 last_error = 0;
static u64 loads = 0;

extern "C" u64 win32_64_bytes_written() { unsafe { return bytes_written; } }
extern "C" u64 win32_64_loads() { unsafe { return loads; } }

extern "C" c_int win32_64_resolve(const c_char* dll, const c_char* function) {
    unsafe {
        // Only kernel32 so far, compared case-insensitively.
        if (kstricmp(dll, c"KERNEL32.dll") != 0 && kstricmp(dll, c"kernel32.dll") != 0) return -1;
        for (usize i = 0; i < NEXPORTS; i++)
            if (kstrcmp(function, exports[i].name) == 0) return c_int(exports[i].number);
    }
    return -1;
}

extern "C" u64 win32_64_call(u64 number, u64 a1, u64 a2, u64 a3, u64 a4) {
    unsafe {
        switch (number) {
        case FN_GETSTDHANDLE:
            if (truncate::<u32>(a1) == STD_OUTPUT_HANDLE) return HANDLE_STDOUT;
            if (truncate::<u32>(a1) == STD_ERROR_HANDLE) return HANDLE_STDERR;
            return 0; // NULL: "no such handle"
        case FN_WRITEFILE: {
            // WriteFile(hFile, lpBuffer, nBytes, lpWritten, lpOverlapped):
            // non-zero on success, the count through the fourth argument.
            const c_char* buf = ptr_from_addr::<c_char>(usize(a2));
            u32 n = truncate::<u32>(a3);
            u32* written = ptr_from_addr::<u32>(usize(a4));
            if (a1 != HANDLE_STDOUT && a1 != HANDLE_STDERR) {
                last_error = 6; // ERROR_INVALID_HANDLE
                return 0;
            }
            for (u32 i = 0; i < n; i++) serial64_putc(buf[usize(i)]);
            bytes_written +%= u64(n);
            // NULL only with lpOverlapped, which nothing here does: skipped.
            if (written != null) *written = n;
            return 1;
        }
        case FN_LOADLIBRARYA: {
            // LoadLibraryA(lpLibFileName) -> HMODULE, the image from the
            // initrd, loaded into the calling process's space.
            const c_char* name = ptr_from_addr::<c_char>(usize(a1));
            if (name == null) {
                last_error = 87; // ERROR_INVALID_PARAMETER
                return 0;
            }
            // Already loaded: the same handle, not a second copy.
            u64 base = pe64_module_base(name);
            if (base != 0) return base;
            const c_void* image = null;
            u64 len = 0;
            if (initrd64_open(name, &mut image, &mut len) != INITRD64_OK) {
                last_error = 126; // ERROR_MOD_NOT_FOUND
                return 0;
            }
            // Bias 0: load where it asked.
            pe64_info_t info = {};
            if (pe64_load_dll_here(image, len, name, 0, &mut info) != PE64_OK) {
                last_error = 193; // ERROR_BAD_EXE_FORMAT
                return 0;
            }
            loads +%= 1;
            return info.image_base; // the HMODULE
        }
        case FN_GETPROCADDRESS: {
            // GetProcAddress(hModule, lpProcName), by name only.
            if (a1 == 0 || a2 == 0) {
                last_error = 87;
                return 0;
            }
            u64 a = pe64_export_by_base(a1, ptr_from_addr::<c_char>(usize(a2)));
            if (a == 0) last_error = 127; // ERROR_PROC_NOT_FOUND
            return a;
        }
        case FN_FREELIBRARY:
            return 1; // accepted and ignored: nothing unmaps modules
        case FN_GETLASTERROR:
            return u64(last_error);
        case FN_SETLASTERROR:
            last_error = truncate::<u32>(a1);
            return 0;
        default:
            return 0;
        }
    }
}
