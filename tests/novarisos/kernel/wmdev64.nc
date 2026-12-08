// wmdev64.nc - NovarisOS kernel/wmdev64.c ported to NovaC: /dev/wm, a
// surface for a display driver without a compositor. The same symbols and
// layouts as the C file (include/wmdev64.h); what it deliberately is not
// is explained in the header.
//
// Port notes:
// - The rectangle sums are signed 32-bit and come from user space. In C
//   an overflowing one is undefined behaviour; here they wrap (`+%`), and
//   the clipping that follows is the C's.
@mode(kernel) module wmdev64;

// include/wmdev64.h
constexpr usize WM64_DEV_TITLE_MAX = 64;
constexpr u32 WM64_MAX_W = 2048;
constexpr u32 WM64_MAX_H = 2048;
constexpr u32 WM64_EV_NONE = 0;
struct wm64_create {
    u32 w;
    u32 h;
    c_char[WM64_DEV_TITLE_MAX] title;
}
struct wm64_rect {
    i32 x;
    i32 y;
    i32 w;
    i32 h;
}
struct wm64_info {
    u32 w;
    u32 h;
    u32 stride;
    u32 cap_h;
    u32 bytes;
}
struct wm64_event {
    u32 type;
    i32 a;
    i32 b;
    i32 c;
    i32 d;
}
// include/paging64.h, include/ramfs64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;
constexpr c_int RAMFS64_DEV_WM = 7;

extern "C" {
    void kmemset(c_void* dst, u8 value, usize n);
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    void serial64_putc(c_char c);
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    u64 pmm64_alloc_frame();
    void pmm64_free_frame(u64 phys);
    c_int fb64_ready();
    u32 fb64_width();
    u32 fb64_height();
    void fb64_put_pixel(u32 x, u32 y, u32 color);
    c_int ramfs64_create(const c_char* path, c_int is_dir);
    c_int ramfs64_set_device(c_int node, c_int device);
}

// Sixteen: the one thing here that wants a window wants one window.
constexpr c_int WM64_MAX_WINDOWS = 16;
constexpr u64 WM64_MAX_FRAMES = 2048; // 8MB: 2048x1024x4

struct wm64_window_t {
    c_int used;
    u32 w; // the client area
    u32 h;
    u32 stride; // the buffer, which never changes
    u32 cap_h;
    u64 bytes; // stride * cap_h * 4, page-rounded
    u64[usize(WM64_MAX_FRAMES)] frames;
    u64 nframes;
    c_char[WM64_DEV_TITLE_MAX] title;
    u64 damages; // blits asked for
    u64 pixels;  // and the pixels they drew
    c_int refs;  // descriptors that name this window
}

static wm64_window_t[usize(WM64_MAX_WINDOWS)] windows = {};

unsafe u8* phys(u64 f) { return ptr_from_addr::<u8>(usize(PHYSMAP64_BASE + f)); }

// Each window as it opens and, as it closes, how much it drew.
unsafe void say_window(const c_char* what, c_int slot, const wm64_window_t* w) {
    serial64_puts(c"NOVARIS64: [wm] ");
    serial64_puts(what);
    serial64_puts(c" window ");
    serial64_putdec(u64(slot));
    serial64_puts(c" ");
    serial64_putdec(u64(w->w));
    serial64_puts(c"x");
    serial64_putdec(u64(w->h));
    serial64_puts(c" \"");
    serial64_puts(&w->title[0]);
    serial64_puts(c"\" damages ");
    serial64_putdec(w->damages);
    serial64_puts(c" pixels ");
    serial64_putdec(w->pixels);
    serial64_putc(10);
}

// --- registration ---
extern "C" c_int wmdev64_register() {
    unsafe {
        // No framebuffer, no device: a driver told so declines to draw.
        if (fb64_ready() == 0) return 0;
        c_int node = ramfs64_create(c"/dev/wm", 0);
        if (node < 0) return 0;
        return ramfs64_set_device(node, RAMFS64_DEV_WM);
    }
}

// --- the screen ---
extern "C" c_int wmdev64_screen(wm64_rect* out) {
    if (out == null) return -14; // -EFAULT
    unsafe {
        if (fb64_ready() == 0) return -19; // -ENODEV
        // The whole framebuffer is the work area.
        out->x = 0;
        out->y = 0;
        out->w = bitcast::<i32>(fb64_width());
        out->h = bitcast::<i32>(fb64_height());
    }
    return 0;
}

// --- windows ---
unsafe void free_window(wm64_window_t* win) {
    for (u64 i = 0; i < win->nframes; i++) pmm64_free_frame(win->frames[usize(i)]);
    win->nframes = 0;
    win->used = 0;
}

extern "C" c_int wmdev64_create(const wm64_create* req) {
    if (req == null) return -14; // -EFAULT
    unsafe {
        u32 w = req->w;
        u32 h = req->h;
        if (w == 0 || h == 0 || w > WM64_MAX_W || h > WM64_MAX_H) return -22; // -EINVAL
        c_int slot = 0;
        while (slot < WM64_MAX_WINDOWS && windows[usize(slot)].used != 0) slot++;
        if (slot == WM64_MAX_WINDOWS) return -24; // -EMFILE
        wm64_window_t* win = &mut windows[usize(slot)];
        // The buffer is exactly the client area: this device never resizes.
        u64 bytes = u64(w) * u64(h) * 4;
        bytes = (bytes + PAGE64_SIZE - 1) & ~(PAGE64_SIZE - 1);
        u64 npages = bytes / PAGE64_SIZE;
        if (npages > WM64_MAX_FRAMES) return -12; // -ENOMEM
        win->nframes = 0;
        for (u64 i = 0; i < npages; i++) {
            u64 f = pmm64_alloc_frame();
            if (f == 0) {
                win->used = 1; // so free_window walks it
                free_window(win);
                return -12;
            }
            // Not whatever the frames' last owner left behind.
            kmemset(ptr_cast::<c_void*>(phys(f)), 0, usize(PAGE64_SIZE));
            win->frames[usize(win->nframes)] = f;
            win->nframes++;
        }
        win->used = 1;
        win->w = w;
        win->h = h;
        win->stride = w;
        win->cap_h = h;
        win->bytes = bytes;
        kstrlcpy(&mut win->title[0], &req->title[0], WM64_DEV_TITLE_MAX);
        win->damages = 0;
        win->pixels = 0;
        win->refs = 1;
        say_window(c"opened", slot, win);
        return slot;
    }
}

unsafe wm64_window_t* get(c_int win) {
    if (win < 0 || win >= WM64_MAX_WINDOWS || windows[usize(win)].used == 0) return null;
    return &mut windows[usize(win)];
}

extern "C" void wmdev64_close(c_int win) {
    unsafe {
        wm64_window_t* w = get(win);
        if (w == null) return;
        w->refs--;
        if (w->refs > 0) return; // another copy still names it
        say_window(c"closed", win, w);
        free_window(w);
    }
}

extern "C" c_int wmdev64_getinfo(c_int win, wm64_info* out) {
    unsafe {
        wm64_window_t* w = get(win);
        if (out == null) return -14;
        if (w == null) return -9; // -EBADF
        out->w = w->w;
        out->h = w->h;
        out->stride = w->stride;
        out->cap_h = w->cap_h;
        out->bytes = truncate::<u32>(w->bytes);
    }
    return 0;
}

extern "C" c_int wmdev64_getsize(c_int win, wm64_rect* out) {
    unsafe {
        wm64_window_t* w = get(win);
        if (out == null) return -14;
        if (w == null) return -9;
        out->x = 0;
        out->y = 0;
        out->w = bitcast::<i32>(w->w);
        out->h = bitcast::<i32>(w->h);
    }
    return 0;
}

extern "C" c_int wmdev64_title(c_int win, const c_char* title) {
    unsafe {
        wm64_window_t* w = get(win);
        if (title == null) return -14;
        if (w == null) return -9;
        // Kept and not shown: there is no decoration to put it in.
        kstrlcpy(&mut w->title[0], title, WM64_DEV_TITLE_MAX);
    }
    return 0;
}

// --- showing it ---
extern "C" c_int wmdev64_damage(c_int win, const wm64_rect* r) {
    unsafe {
        wm64_window_t* w = get(win);
        if (r == null) return -14;
        if (w == null) return -9;
        if (fb64_ready() == 0) return -19;
        wm64_rect box = *r;
        w->damages++;
        if (box.w <= 0 || box.h <= 0) return 0; // nothing changed
        // Clipped to the window, then to the screen.
        i32 ww = bitcast::<i32>(w->w);
        i32 wh = bitcast::<i32>(w->h);
        if (box.x < 0) {
            box.w +%= box.x;
            box.x = 0;
        }
        if (box.y < 0) {
            box.h +%= box.y;
            box.y = 0;
        }
        if (box.x >= ww || box.y >= wh) return 0;
        if (box.x +% box.w > ww) box.w = ww - box.x;
        if (box.y +% box.h > wh) box.h = wh - box.y;
        u32 fbw = fb64_width();
        u32 fbh = fb64_height();
        // Straight to the framebuffer at the window's own coordinates:
        // with two windows the later blit wins ("no compositor").
        for (i32 row = 0; row < box.h; row++) {
            u32 sy = bitcast::<u32>(box.y + row);
            u32 dy = sy;
            if (dy >= fbh) break;
            u64 off = (u64(sy) * u64(w->stride) + u64(bitcast::<u32>(box.x))) * 4;
            for (i32 col = 0; col < box.w; col++) {
                u32 dx = bitcast::<u32>(box.x + col);
                u64 poff = off + u64(bitcast::<u32>(col)) * 4;
                if (dx >= fbw) break;
                // Per pixel: a row can cross a frame boundary, and the
                // frames are not contiguous.
                const u32* px = ptr_cast::<const u32*>(phys(w->frames[usize(poff / PAGE64_SIZE)]) + usize(poff % PAGE64_SIZE));
                fb64_put_pixel(dx, dy, *px);
                w->pixels++;
            }
        }
    }
    return 0;
}

// --- input ---
extern "C" c_int wmdev64_poll(c_int win, wm64_event* out) {
    if (out == null) return -14;
    unsafe {
        if (get(win) == null) return -9;
        // Always empty: nothing here decides which window has focus.
        out->type = WM64_EV_NONE;
        out->a = 0;
        out->b = 0;
        out->c = 0;
        out->d = 0;
    }
    return 0;
}

extern "C" const u64* wmdev64_frames(c_int win, u64* nframes, u64* bytes) {
    unsafe {
        wm64_window_t* w = get(win);
        if (w == null) return null;
        if (nframes != null) *nframes = w->nframes;
        if (bytes != null) *bytes = w->bytes;
        return &w->frames[0];
    }
}

// Every open window, for the deadline report.
extern "C" void wmdev64_report() {
    unsafe {
        for (c_int i = 0; i < WM64_MAX_WINDOWS; i++)
            if (windows[usize(i)].used != 0) say_window(c"still open:", i, &windows[usize(i)]);
    }
}

extern "C" void wmdev64_ref(c_int win) {
    unsafe {
        wm64_window_t* w = get(win);
        if (w != null) w->refs++;
    }
}
