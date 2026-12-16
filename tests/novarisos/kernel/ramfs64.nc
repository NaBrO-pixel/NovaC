// ramfs64.nc - NovarisOS kernel/ramfs64.c ported to NovaC: files and
// directories, kept in the kernel heap.
//
// Differences from the C file:
// - The node table is a heap pointer indexed with checked conversions of
//   C's `int` node numbers; every index has been range-checked by
//   `valid` or comes from a child list, as in C.
// - The flags C keeps as `int` (is_dir, is_link, used, unlinked) stay
//   `c_int`, so the node has the same shape; they are tested with `!= 0`.
// - The constant files (/etc/passwd and the rest) are C strings written
//   with their length from kstrlen, where C used `sizeof - 1`.
// - Path buffers are `uninit`, as in C; every byte read has been written.
// - Character literals are u8 in NovaC, so the ones compared with C's
//   `char` are named c_char constants.
@mode(kernel) module ramfs64;

// include/ramfs64.h
constexpr c_int RAMFS64_MAX_NODES = 4096;
constexpr usize RAMFS64_NAME_MAX = 256;
constexpr usize RAMFS64_PATH_MAX = 1024;
constexpr c_int RAMFS64_LINK_MAX = 40;
constexpr u64 RAMFS64_CONTIGUOUS_MAX = 32 * 1024 * 1024;
constexpr c_int RAMFS64_DEV_NONE = 0;
constexpr c_int RAMFS64_DEV_NULL = 5;
constexpr c_int RAMFS64_DEV_CON = 6;

// include/paging64.h, include/initrd64.h
constexpr u64 PAGE64_SIZE = 4096;
constexpr u64 PHYSMAP64_BASE = 0xFFFF880000000000;
constexpr c_int INITRD64_OK = 0;

extern "C" {
    c_void* kmalloc64(usize size);
    void kfree64(c_void* ptr);
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    usize kstrlen(const c_char* s);
    usize kstrnlen(const c_char* s, usize max);
    c_int kstrncmp(const c_char* a, const c_char* b, usize n);
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    u64 pmm64_alloc_frame();
    void pmm64_free_frame(u64 phys);
    u32 inet64_dns();
    c_int initrd64_open(const c_char* name, const c_void** data, u64* length);
    u64 initrd64_file_count();
    const c_char* initrd64_name(u64 index);
}

struct node64_t {
    c_char[RAMFS64_NAME_MAX] name; // one component, not a path
    c_int parent;                  // node index; -1 for the root
    u8* data;                      // a symlink keeps its target here
    u64 size;
    u64 capacity;
    c_int is_dir;
    c_int is_link;
    u32 mode;      // the permission bits, as mkdir(2) and open(2) gave them
    u64* frames;   // physical frames backing the file once shared-mapped
    u64 nframes;
    u64 fcap;      // entries the frames array can hold
    c_int openers; // descriptors open on this node
    c_int unlinked;
    c_int device;  // RAMFS64_DEV_*; 0 = an ordinary file
    c_int used;
    c_int first_child; // child list: node indices, -1 for "no more"
    c_int next_sibling;
}

// In the heap rather than in BSS: 4096 nodes are about 1.2MB.
static node64_t* nodes = null;
static u64 node_count = 0;

// Free nodes, threaded through next_sibling.
static c_int free_head = 0;

constexpr c_int ROOT = 0;

// Character literals are u8; the paths here are C's `char`.
constexpr c_char SLASH = 47; // '/'
constexpr c_char DOT = 46;   // '.'
constexpr c_char NL = 10;    // '\n'

unsafe node64_t* node(c_int n) { return &mut nodes[usize(n)]; }

unsafe bool valid(c_int n) {
    return nodes != null && n >= 0 && n < RAMFS64_MAX_NODES && node(n)->used != 0;
}

unsafe c_char* name_of(node64_t* nd) { return &mut nd->name[0]; }

unsafe c_int alloc_node(const c_char* name, c_int parent, bool is_dir) {
    if (nodes == null || free_head < 0) return -1;
    c_int i = free_head;
    node64_t* nd = node(i);
    free_head = nd->next_sibling;

    kstrlcpy(name_of(nd), name, RAMFS64_NAME_MAX);
    nd->parent = parent;
    nd->data = null;
    nd->size = 0;
    nd->capacity = 0;
    nd->is_dir = is_dir ? 1 : 0;
    nd->is_link = 0;
    nd->frames = null;
    nd->nframes = 0;
    nd->fcap = 0;
    nd->openers = 0;
    nd->unlinked = 0;
    // What do_stat used to invent, for a caller that passes no mode.
    nd->mode = is_dir ? 0o755 : 0o644;
    nd->device = RAMFS64_DEV_NONE;
    nd->used = 1;
    nd->first_child = -1;
    nd->next_sibling = -1;

    // Into the parent's child list, at the front.
    if (parent >= 0 && parent < RAMFS64_MAX_NODES) {
        nd->next_sibling = node(parent)->first_child;
        node(parent)->first_child = i;
    }

    node_count += 1;
    return i;
}

// Takes a node out of its parent's child list.
unsafe void detach_from_parent(c_int n) {
    c_int parent = node(n)->parent;
    if (parent >= 0 && parent < RAMFS64_MAX_NODES) {
        c_int c = node(parent)->first_child;
        if (c == n) {
            node(parent)->first_child = node(n)->next_sibling;
        } else {
            while (c >= 0 && node(c)->next_sibling != n) c = node(c)->next_sibling;
            if (c >= 0) node(c)->next_sibling = node(n)->next_sibling;
        }
    }
    node(n)->parent = -1;
    node(n)->next_sibling = -1;
}

unsafe void free_frames(node64_t* nd) {
    for (u64 i = 0; i < nd->nframes; i++) pmm64_free_frame(nd->frames[usize(i)]);
    kfree64(ptr_cast::<c_void*>(nd->frames));
}

// Lets the storage go and returns the slot. Only called when the node has
// no name and no openers left.
unsafe void release_node(c_int n) {
    node64_t* nd = node(n);
    if (nd->data != null) kfree64(ptr_cast::<c_void*>(nd->data));
    nd->data = null;

    // The filesystem holds one owner of each frame; a mapping holds
    // another, so this is a release rather than a free.
    if (nd->frames != null) {
        free_frames(nd);
        nd->frames = null;
        nd->nframes = 0;
        nd->fcap = 0;
    }

    nd->used = 0;
    nd->first_child = -1;
    nd->next_sibling = free_head;
    free_head = n;
    if (node_count != 0) node_count -= 1;
}

unsafe void free_node(c_int n) {
    detach_from_parent(n);
    release_node(n);
}

extern "C" void ramfs64_ref_node(c_int n) {
    unsafe { if (valid(n)) node(n)->openers += 1; }
}

extern "C" void ramfs64_unref_node(c_int n) {
    unsafe {
        if (!valid(n)) return;
        node64_t* nd = node(n);
        if (nd->openers > 0) nd->openers -= 1;
        // The last descriptor on a file that no longer has a name.
        if (nd->openers == 0 && nd->unlinked != 0) release_node(n);
    }
}

// One component of a path, by name, in one directory.
unsafe c_int find_child(c_int dir, const c_char* name, u64 len) {
    if (!valid(dir) || node(dir)->is_dir == 0) return -1;
    for (c_int i = node(dir)->first_child; i >= 0; i = node(i)->next_sibling) {
        if (u64(kstrnlen(name_of(node(i)), RAMFS64_NAME_MAX)) != len) continue;
        if (kstrncmp(name_of(node(i)), name, usize(len)) == 0) return i;
    }
    return -1;
}

unsafe c_char at(const c_char* p, u64 i) { return p[usize(i)]; }

// Walks `path` from the root. `want_parent` resolves all but the last
// component and copies the final name into `name_out`; `follow_final`
// says whether a final symlink is followed. Components in the middle are
// always followed.
unsafe c_int walk(const c_char* path, bool want_parent, bool follow_final, c_char* name_out) {
    // Two, alternating: expanding a link builds a new path out of the old
    // one, and the old one may itself be one of these buffers.
    c_char[RAMFS64_PATH_MAX][2] bufs = uninit;
    usize which = 0;
    c_int links = 0;

    if (nodes == null || path == null || *path != SLASH) return -1; // absolute only

    const c_char* p = path;
    c_int cur = ROOT;

    while (*p != 0) {
        while (*p == SLASH) p = p + 1;
        if (*p == 0) break;

        const c_char* start = p;
        u64 len = 0;
        while (*p != 0 && *p != SLASH) {
            p = p + 1;
            len += 1;
        }

        const c_char* probe = p;
        while (*probe == SLASH) probe = probe + 1;
        bool is_last = *probe == 0;

        if (is_last && want_parent) {
            if (len == 0 || len >= u64(RAMFS64_NAME_MAX)) return -1;
            if (name_out != null) {
                kmemcpy(ptr_cast::<c_void*>(name_out), ptr_cast::<const c_void*>(start), usize(len));
                name_out[usize(len)] = 0;
            }
            return cur;
        }

        if (len == 1 && at(start, 0) == DOT) continue;
        if (len == 2 && at(start, 0) == DOT && at(start, 1) == DOT) {
            // The root's parent is the root, as it is everywhere.
            if (node(cur)->parent >= 0) cur = node(cur)->parent;
            continue;
        }

        c_int child = find_child(cur, start, len);
        if (child < 0) return -1;

        if (node(child)->is_link != 0 && (!is_last || follow_final)) {
            c_char* out = &mut bufs[which][0];
            const c_char* target = ptr_cast::<const c_char*>(node(child)->data);
            u64 tlen = node(child)->size;

            links += 1;
            if (links > RAMFS64_LINK_MAX) return -1; // -ELOOP
            if (target == null || tlen == 0) return -1;
            if (tlen >= u64(RAMFS64_PATH_MAX)) return -1;

            // The link's target with whatever was left of the old path
            // appended. An absolute target restarts at the root; a
            // relative one carries on from the link's directory.
            kmemcpy(ptr_cast::<c_void*>(out), ptr_cast::<const c_void*>(target), usize(tlen));
            u64 n = tlen;
            for (const c_char* rest = p; *rest != 0; rest = rest + 1) {
                if (n + 2 >= u64(RAMFS64_PATH_MAX)) return -1;
                if (rest == p && *rest != SLASH) {
                    out[usize(n)] = SLASH;
                    n += 1;
                }
                out[usize(n)] = *rest;
                n += 1;
            }
            out[usize(n)] = 0;

            if (*out == SLASH) cur = ROOT;

            p = out;
            which = 1 - which;
            continue;
        }

        cur = child;
    }

    if (want_parent) return -1; // the path was just "/"
    return cur;
}

unsafe void write_text(const c_char* path, const c_char* text) {
    c_int n = ramfs64_create(path, 0);
    if (n >= 0) ramfs64_write(n, 0, ptr_cast::<const c_void*>(text), u64(kstrlen(text)));
}

unsafe void make_device(const c_char* path, c_int device) {
    c_int n = ramfs64_create(path, 0);
    if (n >= 0) {
        ramfs64_set_device(n, device);
        ramfs64_set_mode(n, 0o666);
    }
}

extern "C" void ramfs64_init() {
    unsafe {
        if (nodes == null) {
            nodes = ptr_cast::<node64_t*>(kmalloc64(sizeof(node64_t) * usize(RAMFS64_MAX_NODES)));
            if (nodes == null) return; // nothing else here can work
        } else {
            // Everything the previous filesystem held, given back: the
            // heap blocks and the frames both.
            for (c_int i = 0; i < RAMFS64_MAX_NODES; i++) {
                node64_t* nd = node(i);
                if (nd->used == 0) continue;
                if (nd->data != null) kfree64(ptr_cast::<c_void*>(nd->data));
                if (nd->frames != null) free_frames(nd);
            }
        }

        // Every node free, threaded into one list.
        for (c_int i = 0; i < RAMFS64_MAX_NODES; i++) {
            node64_t* nd = node(i);
            nd->used = 0;
            nd->data = null;
            nd->capacity = 0;
            nd->size = 0;
            nd->frames = null;
            nd->nframes = 0;
            nd->fcap = 0;
            nd->first_child = -1;
            nd->next_sibling = i + 1 < RAMFS64_MAX_NODES ? i + 1 : -1;
        }
        free_head = 0;
        node_count = 0;

        // The root, and it must be node 0: walk starts there.
        alloc_node(c"/", -1, true);

        // The directories a Linux program expects.
        ramfs64_mkdirp(c"/tmp");
        ramfs64_mkdirp(c"/root");
        ramfs64_mkdirp(c"/etc");

        // /dev/null, which Wine opens first, and /dev/console for stdout
        // and stderr.
        ramfs64_mkdirp(c"/dev");
        make_device(c"/dev/null", RAMFS64_DEV_NULL);
        make_device(c"/dev/console", RAMFS64_DEV_CON);

        // glibc looks the user up to answer getpwuid, and Wine asks it
        // where HOME is.
        write_text(c"/etc/passwd", c"root:x:0:0:root:/root:/bin/sh\n");
        write_text(c"/etc/nsswitch.conf", c"passwd: files\ngroup: files\nshadow: files\nhosts: files dns\n");

        // The network's: localhost from the hosts file, anything else
        // from DNS at the server DHCP named (QEMU's 10.0.2.3 before then).
        c_char[64] resolv = uninit;
        usize o = 0;
        u32 dns = inet64_dns();
        if (dns == 0) dns = 0x0A000203;
        for (const c_char* q = c"nameserver "; *q != 0; q = q + 1) {
            resolv[o] = *q;
            o += 1;
        }
        for (c_int b = 3; b >= 0; b--) {
            u32 v = (dns >> u32(b * 8)) & 0xFF;
            if (v >= 100) {
                resolv[o] = c_char(48 + v / 100);
                o += 1;
            }
            if (v >= 10) {
                resolv[o] = c_char(48 + (v / 10) % 10);
                o += 1;
            }
            resolv[o] = c_char(48 + v % 10);
            o += 1;
            resolv[o] = b != 0 ? DOT : NL;
            o += 1;
        }
        write_text(c"/etc/hosts", c"127.0.0.1\tlocalhost\n::1\tlocalhost ip6-localhost\n");
        c_int n = ramfs64_create(c"/etc/resolv.conf", 0);
        if (n >= 0) ramfs64_write(n, 0, ptr_cast::<const c_void*>(&resolv), u64(o));
    }
}

extern "C" c_int ramfs64_lookup(const c_char* path) { unsafe { return walk(path, false, true, null); } }

extern "C" c_int ramfs64_lookup_nofollow(const c_char* path) { unsafe { return walk(path, false, false, null); } }

extern "C" c_int ramfs64_create(const c_char* path, c_int is_dir) {
    unsafe {
        c_char[RAMFS64_NAME_MAX] component = uninit;
        c_char* comp = &mut component[0];
        c_int parent = walk(path, true, true, comp);
        if (parent < 0) return -1;
        c_int existing = find_child(parent, comp, u64(kstrnlen(comp, RAMFS64_NAME_MAX)));
        if (existing >= 0) return existing;
        return alloc_node(comp, parent, is_dir != 0);
    }
}

extern "C" c_int ramfs64_symlink(const c_char* path, const c_char* target) {
    unsafe {
        if (target == null || *target == 0) return -22; // -EINVAL
        u64 tlen = u64(kstrlen(target));
        if (tlen >= u64(RAMFS64_PATH_MAX)) return -36; // -ENAMETOOLONG

        c_char[RAMFS64_NAME_MAX] component = uninit;
        c_char* comp = &mut component[0];
        c_int parent = walk(path, true, true, comp);
        if (parent < 0) return -2; // -ENOENT
        if (find_child(parent, comp, u64(kstrnlen(comp, RAMFS64_NAME_MAX))) >= 0) return -17; // -EEXIST

        c_int n = alloc_node(comp, parent, false);
        if (n < 0) return -28; // -ENOSPC

        // The target is the node's contents, never interpreted here: a
        // link to a path that does not exist is legal and dangles.
        node64_t* nd = node(n);
        nd->is_link = 1;
        if (!ensure_capacity(nd, tlen + 1)) {
            free_node(n);
            return -12;
        }
        kmemcpy(ptr_cast::<c_void*>(nd->data), ptr_cast::<const c_void*>(target), usize(tlen));
        nd->data[usize(tlen)] = 0;
        nd->size = tlen;
        return n;
    }
}

extern "C" const c_char* ramfs64_readlink(c_int n) {
    unsafe {
        if (!valid(n) || node(n)->is_link == 0) return null;
        return ptr_cast::<const c_char*>(node(n)->data);
    }
}

extern "C" c_int ramfs64_is_link(c_int n) {
    unsafe { return valid(n) && node(n)->is_link != 0 ? 1 : 0; }
}

// Up the parent chain, then reversed.
extern "C" c_int ramfs64_path(c_int n, c_char* out, u64 size) {
    unsafe {
        c_int[64] chain = uninit;
        usize depth = 0;
        u64 len_out = 0;

        if (!valid(n) || out == null || size < 2) return -1;

        c_int cur = n;
        while (cur > 0 && depth < 64) {
            chain[depth] = cur;
            depth += 1;
            cur = node(cur)->parent;
        }
        if (cur > 0) return -1; // deeper than this can describe

        if (depth == 0) {
            out[0] = SLASH;
            out[1] = 0;
            return 1;
        }

        while (depth > 0) {
            depth -= 1;
            const c_char* nm = name_of(node(chain[depth]));
            u64 len = u64(kstrnlen(nm, RAMFS64_NAME_MAX));
            if (len_out + len + 2 > size) return -1;
            out[usize(len_out)] = SLASH;
            len_out += 1;
            kmemcpy(ptr_cast::<c_void*>(out + usize(len_out)), ptr_cast::<const c_void*>(nm), usize(len));
            len_out += len;
        }
        out[usize(len_out)] = 0;
        return c_int(len_out);
    }
}

extern "C" c_int ramfs64_mkdirp(const c_char* path) {
    unsafe {
        c_char[RAMFS64_PATH_MAX] partial = uninit;
        u64 n = 0;
        const c_char* p = path;
        c_int cur = ROOT;

        if (path == null || *path != SLASH) return -1;

        partial[0] = SLASH;
        n = 1;
        while (*p != 0) {
            while (*p == SLASH) p = p + 1;
            if (*p == 0) break;
            const c_char* start = p;
            u64 len = 0;
            while (*p != 0 && *p != SLASH) {
                p = p + 1;
                len += 1;
            }

            if (n + len + 1 >= u64(RAMFS64_PATH_MAX)) return -1;
            if (n > 1) {
                partial[usize(n)] = SLASH;
                n += 1;
            }
            kmemcpy(ptr_cast::<c_void*>(&mut partial[usize(n)]), ptr_cast::<const c_void*>(start), usize(len));
            n += len;
            partial[usize(n)] = 0;

            cur = ramfs64_lookup(&partial[0]);
            if (cur < 0) cur = ramfs64_create(&partial[0], 1);
            if (cur < 0) return -1;
        }
        return cur;
    }
}

// Copy between a frame-backed file and a plain buffer, a page at a time:
// the frames are not contiguous.
unsafe void frame_copy(node64_t* nd, u64 off, c_void* buf, u64 len, bool to_file) {
    u8* b = ptr_cast::<u8*>(buf);
    u64 done = 0;
    while (done < len) {
        u64 page = (off + done) / PAGE64_SIZE;
        u64 in_page = (off + done) % PAGE64_SIZE;
        u64 run = PAGE64_SIZE - in_page;
        if (page >= nd->nframes) break;
        if (run > len - done) run = len - done;
        c_void* p = ptr_from_addr::<c_void>(usize(PHYSMAP64_BASE + nd->frames[usize(page)] + in_page));
        c_void* q = ptr_cast::<c_void*>(b + usize(done));
        if (to_file) kmemcpy(p, q, usize(run));
        else kmemcpy(q, p, usize(run));
        done += run;
    }
}

// Give this file frames, and make them the file. Called the first time
// anything maps it MAP_SHARED, and to grow a framed file. Returns false
// if the frames could not be had, leaving the node as it was.
unsafe bool make_framed(node64_t* nd, u64 bytes) {
    u64 need = (bytes + PAGE64_SIZE - 1) / PAGE64_SIZE;
    if (need == 0) need = 1;
    if (nd->frames != null && nd->nframes >= need) return true;

    // Grow the array by doubling; frames already there keep their
    // identity, since somebody may be mapping them.
    if (need > nd->fcap) {
        u64 cap = nd->fcap != 0 ? nd->fcap : 16;
        while (cap < need) cap *= 2;
        u64* fresh = ptr_cast::<u64*>(kmalloc64(usize(cap) * sizeof(u64)));
        if (fresh == null) return false;
        for (u64 got = 0; got < nd->nframes; got++) fresh[usize(got)] = nd->frames[usize(got)];
        if (nd->frames != null) kfree64(ptr_cast::<c_void*>(nd->frames));
        nd->frames = fresh;
        nd->fcap = cap;
    }

    for (u64 got = nd->nframes; got < need; got++) {
        u64 f = pmm64_alloc_frame();
        if (f == 0) {
            // Undo, so a failure leaves a file rather than half of one.
            for (u64 k = nd->nframes; k < got; k++) pmm64_free_frame(nd->frames[usize(k)]);
            return false;
        }
        kmemset(ptr_from_addr::<c_void>(usize(PHYSMAP64_BASE + f)), 0, usize(PAGE64_SIZE));
        nd->frames[usize(got)] = f;
    }
    nd->nframes = need;

    // First time: move the contents in and let the heap copy go.
    if (nd->data != null) {
        frame_copy(nd, 0, ptr_cast::<c_void*>(nd->data), nd->size, true);
        kfree64(ptr_cast::<c_void*>(nd->data));
        nd->data = null;
        nd->capacity = 0;
    }
    return true;
}

unsafe bool ensure_capacity(node64_t* nd, u64 want) {
    if (want <= nd->capacity) return true;
    u64 cap = nd->capacity != 0 ? nd->capacity : 64;
    while (cap < want) cap *= 2;

    u8* fresh = ptr_cast::<u8*>(kmalloc64(usize(cap)));
    if (fresh == null) return false;
    for (u64 i = 0; i < nd->size; i++) fresh[usize(i)] = nd->data[usize(i)];
    for (u64 i = nd->size; i < cap; i++) fresh[usize(i)] = 0;

    if (nd->data != null) kfree64(ptr_cast::<c_void*>(nd->data));
    nd->data = fresh;
    nd->capacity = cap;
    return true;
}

extern "C" i64 ramfs64_read(c_int n, u64 offset, c_void* buf, u64 len) {
    unsafe {
        if (!valid(n)) return -9;
        node64_t* nd = node(n);
        if (nd->is_dir != 0) return -21; // -EISDIR

        if (offset >= nd->size) return 0;
        u64 count = len;
        if (count > nd->size - offset) count = nd->size - offset;

        if (nd->frames != null) frame_copy(nd, offset, buf, count, false);
        else kmemcpy(buf, ptr_cast::<const c_void*>(nd->data + usize(offset)), usize(count));
        return i64(count);
    }
}

extern "C" i64 ramfs64_write(c_int n, u64 offset, const c_void* buf, u64 len) {
    unsafe {
        if (!valid(n)) return -9;
        node64_t* nd = node(n);
        if (nd->is_dir != 0) return -21;

        u64 end = offset + len;
        if (nd->frames == null && end <= RAMFS64_CONTIGUOUS_MAX && ensure_capacity(nd, end)) {
            kmemcpy(ptr_cast::<c_void*>(nd->data + usize(offset)), buf, usize(len));
        } else {
            // Framed already, too big for one heap block, or the heap
            // refused: frames answer all three.
            if (!make_framed(nd, end)) return -12;
            frame_copy(nd, offset, ptr_cast_mut::<c_void*>(buf), len, true);
        }
        if (end > nd->size) nd->size = end;
        return i64(len);
    }
}

extern "C" c_int ramfs64_truncate(c_int n) {
    unsafe {
        if (!valid(n)) return -9;
        node(n)->size = 0;
        return 0;
    }
}

// ftruncate(2): set a file's length, either way. Growing zeroes what it
// exposes.
extern "C" c_int ramfs64_resize(c_int n, u64 len) {
    unsafe {
        if (!valid(n)) return -9;                // -EBADF
        node64_t* nd = node(n);
        if (nd->is_dir != 0) return -21;         // -EISDIR

        if (len > nd->size) {
            if (nd->frames != null) {
                // Fresh frames arrive zeroed.
                if (!make_framed(nd, len)) return -28;
            } else {
                if (!ensure_capacity(nd, len)) return -28; // -ENOSPC
                kmemset(ptr_cast::<c_void*>(nd->data + usize(nd->size)), 0, usize(len - nd->size));
            }
        }
        nd->size = len;
        return 0;
    }
}

// The frames backing this file, creating them if this is the first shared
// mapping. The caller takes a reference on each frame it maps.
extern "C" const u64* ramfs64_frames(c_int n, u64 bytes, u64* out_n) {
    unsafe {
        if (!valid(n) || node(n)->is_dir != 0) return null;
        node64_t* nd = node(n);
        u64 want = bytes < nd->size ? nd->size : bytes;
        if (!make_framed(nd, want)) return null;
        if (out_n != null) *out_n = nd->nframes;
        return nd->frames;
    }
}

// rename(2): the node itself moves, so the replacement is atomic from
// outside.
extern "C" c_int ramfs64_rename(const c_char* oldpath, const c_char* newpath) {
    unsafe {
        c_int src = ramfs64_lookup_nofollow(oldpath);
        if (src < 0) return -2;     // -ENOENT
        if (src == ROOT) return -16; // -EBUSY

        c_char[RAMFS64_NAME_MAX] component = uninit;
        c_char* comp = &mut component[0];
        c_int dst_parent = walk(newpath, true, true, comp);
        if (dst_parent < 0) return -2;

        c_int existing = find_child(dst_parent, comp, u64(kstrnlen(comp, RAMFS64_NAME_MAX)));
        if (existing == src) return 0; // the same name

        if (existing >= 0) {
            // Linux refuses to replace a directory with a file or the
            // other way round, and a non-empty directory either way.
            node64_t* ex = node(existing);
            if (ex->is_dir != node(src)->is_dir) return ex->is_dir != 0 ? -21 : -20; // EISDIR/ENOTDIR
            if (ex->is_dir != 0 && ex->first_child >= 0) return -39; // -ENOTEMPTY
            // Replacing a file somebody has open is an unlink of the old one.
            detach_from_parent(existing);
            ex->unlinked = 1;
            if (ex->openers == 0) release_node(existing);
        }

        // A directory cannot move into its own subtree.
        if (node(src)->is_dir != 0) {
            for (c_int a = dst_parent; a >= 0; a = node(a)->parent) {
                if (a == src) return -22; // -EINVAL
                if (a == ROOT) break;
            }
        }

        // Out of the old parent's child list; the node is kept.
        c_int op = node(src)->parent;
        if (op >= 0 && op < RAMFS64_MAX_NODES) {
            c_int c = node(op)->first_child;
            if (c == src) {
                node(op)->first_child = node(src)->next_sibling;
            } else {
                while (c >= 0 && node(c)->next_sibling != src) c = node(c)->next_sibling;
                if (c >= 0) node(c)->next_sibling = node(src)->next_sibling;
            }
        }

        kstrlcpy(name_of(node(src)), comp, RAMFS64_NAME_MAX);
        node(src)->parent = dst_parent;
        node(src)->next_sibling = node(dst_parent)->first_child;
        node(dst_parent)->first_child = src;
        return 0;
    }
}

unsafe bool has_children(c_int dir) { return valid(dir) && node(dir)->first_child >= 0; }

extern "C" c_int ramfs64_unlink(const c_char* path) {
    unsafe {
        // Does not follow a final symlink: unlinking a link removes the link.
        c_int i = ramfs64_lookup_nofollow(path);
        if (i < 0) return -2;                    // -ENOENT
        if (node(i)->is_dir != 0) return -21;    // -EISDIR

        // The name goes now; the file goes when the last descriptor closes.
        detach_from_parent(i);
        node(i)->unlinked = 1;
        if (node(i)->openers == 0) release_node(i);
        return 0;
    }
}

extern "C" c_int ramfs64_rmdir(const c_char* path) {
    unsafe {
        c_int i = ramfs64_lookup_nofollow(path);
        if (i < 0) return -2;
        if (node(i)->is_dir == 0) return -20;    // -ENOTDIR
        if (i == ROOT) return -16;               // -EBUSY
        if (has_children(i)) return -39;         // -ENOTEMPTY
        free_node(i);
        return 0;
    }
}

extern "C" c_int ramfs64_child(c_int dir, u64 index, c_int* out_node) {
    unsafe {
        if (!valid(dir) || node(dir)->is_dir == 0) return 0;
        u64 seen = 0;
        for (c_int i = node(dir)->first_child; i >= 0; i = node(i)->next_sibling) {
            if (seen == index) {
                if (out_node != null) *out_node = i;
                return 1;
            }
            seen += 1;
        }
        return 0;
    }
}

extern "C" const c_char* ramfs64_name(c_int n) {
    unsafe {
        if (!valid(n)) return null;
        return name_of(node(n));
    }
}

extern "C" const c_void* ramfs64_data(c_int n) {
    unsafe {
        if (!valid(n)) return null;
        return ptr_cast::<const c_void*>(node(n)->data);
    }
}

extern "C" u64 ramfs64_size(c_int n) {
    unsafe {
        if (!valid(n)) return 0;
        return node(n)->size;
    }
}

extern "C" u32 ramfs64_mode(c_int n) {
    unsafe { return valid(n) ? node(n)->mode : 0; }
}

extern "C" void ramfs64_set_mode(c_int n, u32 mode) {
    unsafe { if (valid(n)) node(n)->mode = mode & 0o7777; }
}

extern "C" c_int ramfs64_is_dir(c_int n) {
    unsafe {
        if (!valid(n)) return 0;
        return node(n)->is_dir;
    }
}

extern "C" c_int ramfs64_parent(c_int n) {
    unsafe {
        if (!valid(n)) return -1;
        return node(n)->parent;
    }
}

// A device node is a file whose bytes are not in the heap; syscall64
// decides what each device number means.
extern "C" c_int ramfs64_set_device(c_int n, c_int device) {
    unsafe {
        if (!valid(n) || node(n)->is_dir != 0) return 0;
        node(n)->device = device;
        return 1;
    }
}

extern "C" c_int ramfs64_device(c_int n) {
    unsafe {
        if (!valid(n)) return RAMFS64_DEV_NONE;
        return node(n)->device;
    }
}

extern "C" u64 ramfs64_count() { unsafe { return node_count; } }

// Files the initrd held that this filesystem could not store, for the
// boot path to read out.
static u64 seed_failures = 0;

extern "C" u64 ramfs64_seed_failures() { unsafe { return seed_failures; } }

extern "C" void ramfs64_seed_from_initrd() {
    unsafe {
        u64 count = initrd64_file_count();
        for (u64 i = 0; i < count; i++) {
            const c_char* name = initrd64_name(i);
            if (name == null) continue;
            const c_void* data = null;
            u64 len = 0;
            if (initrd64_open(name, &mut data, &mut len) != INITRD64_OK) continue;

            // The archive stores relative names; the filesystem is rooted.
            c_char[RAMFS64_PATH_MAX] path = uninit;
            c_char[RAMFS64_PATH_MAX] dir = uninit;
            path[0] = SLASH;
            kstrlcpy(&mut path[1], name, RAMFS64_PATH_MAX - 1);

            // Every directory on the way has to exist first.
            c_int cut = -1;
            for (usize c = 0; path[c] != 0; c++)
                if (path[c] == SLASH) cut = c_int(c);
            if (cut > 0) {
                kstrlcpy(&mut dir[0], &path[0], usize(cut) + 1);
                ramfs64_mkdirp(&dir[0]);
            }

            c_int n = ramfs64_create(&path[0], 0);
            if (n < 0) {
                seed_failures += 1;
                continue;
            }
            // Checked: a file too big to store must not look empty.
            if (ramfs64_write(n, 0, data, len) != i64(len)) seed_failures += 1;
        }
    }
}
