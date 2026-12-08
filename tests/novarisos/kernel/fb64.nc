// fb64.nc - NovarisOS kernel/fb64.c ported to NovaC: the linear
// framebuffer, mapped uncacheable through the MMIO window. The same
// symbols and behaviour as the C file (include/fb64.h).
//
// Port notes:
// - VRAM is written with ordinary stores, as in the C: the mapping is
//   uncacheable, so every store reaches the device.
// - `x + w` and `y + h` wrap as the C's unsigned sums do (`+%`), and are
//   then clipped the same way.
@mode(kernel) module fb64;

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
constexpr u32 MULTIBOOT_INFO_FRAMEBUFFER = 1 << 12;
constexpr u8 MULTIBOOT_FRAMEBUFFER_TYPE_RGB = 1;

// include/fb64.h
constexpr c_int FB64_OK = 0;
constexpr c_int FB64_NO_MODE = -1;   // the bootloader gave us no framebuffer
constexpr c_int FB64_NOT_RGB = -2;   // EGA text or indexed colour
constexpr c_int FB64_BAD_DEPTH = -3; // a depth this driver cannot pack
constexpr c_int FB64_NO_MAP = -4;    // the framebuffer could not be mapped

// include/paging64.h, include/ramfs64.h
constexpr u64 MMIO64_BASE = 0xFFFF888000000000;
constexpr c_int PAGING64_OK = 0;
constexpr c_int RAMFS64_DEV_FB = 1;

extern "C" {
    c_int paging64_map_mmio(u64 virt, u64 phys, u64 bytes);
    c_int ramfs64_lookup(const c_char* path);
    c_int ramfs64_create(const c_char* path, c_int is_dir);
    c_int ramfs64_set_device(c_int node, c_int device);
}

static u8* base = null; // VRAM, through the MMIO mapping
static u64 phys_addr = 0;
static u32 pitch = 0; // bytes per scanline
static u32 width = 0;
static u32 height = 0;
static u32 bytes_per_pixel = 0;
static u32 depth = 0;
static u64 mapped_bytes = 0;
static u64 pixels_written = 0;
static c_int ready = 0;

constexpr u64 HUGE_MASK = 0x1FFFFF;

extern "C" c_int fb64_init(const multiboot_info* mbi) {
    unsafe {
        base = null;
        ready = 0;
        pixels_written = 0;
        if ((mbi->flags & MULTIBOOT_INFO_FRAMEBUFFER) == 0) return FB64_NO_MODE;
        if (mbi->framebuffer_type != MULTIBOOT_FRAMEBUFFER_TYPE_RGB) return FB64_NOT_RGB;
        // 32bpp or packed 24bpp; anything else would need other packing.
        if (mbi->framebuffer_bpp != 32 && mbi->framebuffer_bpp != 24) return FB64_BAD_DEPTH;
        if (mbi->framebuffer_addr == 0 || mbi->framebuffer_width == 0 || mbi->framebuffer_height == 0 || mbi->framebuffer_pitch == 0)
            return FB64_NO_MODE;
        phys_addr = mbi->framebuffer_addr;
        pitch = mbi->framebuffer_pitch;
        width = mbi->framebuffer_width;
        height = mbi->framebuffer_height;
        depth = u32(mbi->framebuffer_bpp);
        bytes_per_pixel = depth / 8;
        u64 span = u64(pitch) * u64(height);
        // 2MB pages: round the base down and the length up.
        u64 aligned_phys = phys_addr & ~HUGE_MASK;
        u64 aligned_span = (span + (phys_addr - aligned_phys) + HUGE_MASK) & ~HUGE_MASK;
        if (paging64_map_mmio(MMIO64_BASE, aligned_phys, aligned_span) != PAGING64_OK) return FB64_NO_MAP;
        base = ptr_from_addr::<u8>(usize(MMIO64_BASE + (phys_addr - aligned_phys)));
        mapped_bytes = span;
        ready = 1;
    }
    return FB64_OK;
}

// Publishes the framebuffer as /dev/fb0, once the filesystem exists.
extern "C" c_int fb64_register() {
    unsafe {
        if (ready == 0) return 0;
        if (ramfs64_create(c"/dev", 1) < 0 && ramfs64_lookup(c"/dev") < 0) return 0;
        c_int node = ramfs64_create(c"/dev/fb0", 0);
        if (node < 0) node = ramfs64_lookup(c"/dev/fb0");
        if (node < 0) return 0;
        return ramfs64_set_device(node, RAMFS64_DEV_FB);
    }
}

extern "C" c_int fb64_ready() { unsafe { return ready; } }
extern "C" u32 fb64_width() { unsafe { return width; } }
extern "C" u32 fb64_height() { unsafe { return height; } }
extern "C" u32 fb64_pitch() { unsafe { return pitch; } }
extern "C" u32 fb64_bpp() { unsafe { return depth; } }
extern "C" u64 fb64_phys() { unsafe { return phys_addr; } }
extern "C" u64 fb64_bytes() { unsafe { return mapped_bytes; } }
extern "C" u64 fb64_pixels_written() { unsafe { return pixels_written; } }

// Both depths are B,G,R[,x] in memory order, so one 0x00RRGGBB value
// describes a pixel in either.
extern "C" u32 fb64_rgb(u8 r, u8 g, u8 b) { return (u32(r) << 16) | (u32(g) << 8) | u32(b); }

unsafe u8* pixel_at(u32 x, u32 y) {
    return base + usize(u64(y) * u64(pitch) + u64(x) * u64(bytes_per_pixel));
}

extern "C" void fb64_put_pixel(u32 x, u32 y, u32 color) {
    unsafe {
        if (ready == 0 || x >= width || y >= height) return;
        u8* p = pixel_at(x, y);
        p[0] = truncate::<u8>(color);
        p[1] = truncate::<u8>(color >> 8);
        p[2] = truncate::<u8>(color >> 16);
        if (bytes_per_pixel == 4) p[3] = 0;
        pixels_written +%= 1;
    }
}

extern "C" u32 fb64_get_pixel(u32 x, u32 y) {
    unsafe {
        if (ready == 0 || x >= width || y >= height) return 0;
        const u8* p = pixel_at(x, y);
        return fb64_rgb(p[2], p[1], p[0]);
    }
}

extern "C" void fb64_fill_rect(u32 x, u32 y, u32 w, u32 h, u32 color) {
    unsafe {
        if (ready == 0) return;
        u32 x_end = x +% w;
        u32 y_end = y +% h;
        if (x_end > width) x_end = width;
        if (y_end > height) y_end = height;
        for (u32 yy = y; yy < y_end; yy++) {
            if (bytes_per_pixel == 4) {
                // A 32bpp row is a row of u32: one store per pixel.
                u32* row = ptr_cast::<u32*>(base + usize(u64(yy) * u64(pitch)));
                for (u32 xx = x; xx < x_end; xx++) row[usize(xx)] = color & 0x00FFFFFF;
                pixels_written +%= u64(x_end -% x);
            } else {
                for (u32 xx = x; xx < x_end; xx++) fb64_put_pixel(xx, yy, color);
            }
        }
    }
}

extern "C" void fb64_clear(u32 color) {
    unsafe { fb64_fill_rect(0, 0, width, height, color); }
}

extern "C" void fb64_blit(u32 x, u32 y, u32 w, u32 h, const u32* src, u32 src_pitch) {
    unsafe {
        if (ready == 0 || x >= width || y >= height) return;
        if (x +% w > width) w = width - x;
        if (y +% h > height) h = height - y;
        for (u32 row = 0; row < h; row++) {
            const u32* s = src + usize(u64(row) * u64(src_pitch));
            u8* d = pixel_at(x, y + row);
            if (bytes_per_pixel == 4) {
                u32* d32 = ptr_cast::<u32*>(d);
                for (u32 i = 0; i < w; i++) d32[usize(i)] = s[usize(i)] & 0x00FFFFFF;
            } else {
                for (u32 i = 0; i < w; i++) {
                    u32 c = s[usize(i)];
                    d[0] = truncate::<u8>(c);
                    d[1] = truncate::<u8>(c >> 8);
                    d[2] = truncate::<u8>(c >> 16);
                    d = d + 3;
                }
            }
            pixels_written +%= u64(w);
        }
    }
}
