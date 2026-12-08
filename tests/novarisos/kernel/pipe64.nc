// pipe64.nc - NovarisOS kernel/pipe64.c ported to NovaC: pipes, the byte
// rings under pipe(2), socketpair and Unix sockets, with descriptors in
// flight for SCM_RIGHTS. The same symbols and layouts as the C file
// (include/pipe64.h); the reference-counting rules are in the C original.
@mode(kernel) module pipe64;

// include/pipe64.h
constexpr c_int PIPE64_MAX = 2048;
constexpr u64 PIPE64_BUF = 65536;
constexpr c_int PIPE64_INFLIGHT = 16;
struct fdpass64_t {
    c_int kind; // FD64_FILE, FD64_PIPE, FD64_SOCKET
    c_int node;
    u64 pos;
    c_int rx;
    c_int tx;
    c_int sock;     // FD64_INET: the socket in inet64.c
    c_int nonblock; // O_NONBLOCK, which travels with it
}
// include/proc64.h
constexpr c_int FD64_FILE = 0;
constexpr c_int FD64_INET = 5;

extern "C" {
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    c_void* kmalloc64(usize size);
    void kfree64(c_void* ptr);
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    void ramfs64_unref_node(c_int node);
    void inet64_reset();
    void inet64_unref(c_int s);
}

constexpr c_int BATCH_MAX = 8;
struct batch64_t {
    fdpass64_t[usize(BATCH_MAX)] fds;
    c_int n;
}
struct pipe64_t {
    u8* buf;
    u64 head; // next byte to read
    u64 tail; // next byte to write
    u64 len;  // bytes in the ring
    c_int readers;
    c_int writers;
    batch64_t[usize(PIPE64_INFLIGHT)] inflight; // descriptors in flight, oldest first
    c_int in_head;
    c_int in_count;
    c_int used;
}

static pipe64_t[usize(PIPE64_MAX)] pipes = {};
static c_int said_full = 0;

unsafe pipe64_t* at(c_int p) { return &mut pipes[usize(p)]; }

unsafe void clear(pipe64_t* q, c_int used) {
    q->head = 0;
    q->tail = 0;
    q->len = 0;
    q->readers = 0;
    q->writers = 0;
    q->in_head = 0;
    q->in_count = 0;
    q->used = used;
}

extern "C" void pipe64_init() {
    unsafe {
        // Sockets hold pipes; they go with them.
        inet64_reset();
        for (c_int i = 0; i < PIPE64_MAX; i++) {
            // Not freed: the heap is reset along with everything else.
            at(i)->buf = null;
            clear(at(i), 0);
        }
    }
}

extern "C" c_int pipe64_valid(c_int p) {
    unsafe { return p >= 0 && p < PIPE64_MAX && at(p)->used != 0 ? 1 : 0; }
}

extern "C" c_int pipe64_create() {
    unsafe {
        c_int i = 0;
        while (i < PIPE64_MAX && at(i)->used != 0) i++;
        if (i == PIPE64_MAX) {
            // Said once: the first time a ceiling is reached is the news.
            if (said_full == 0) {
                said_full = 1;
                serial64_puts(c"NOVARIS64: [pipe] all ");
                serial64_putdec(u64(PIPE64_MAX));
                serial64_puts(c" pipes are in use - pipe2 and socketpair now return -ENFILE\n");
            }
            return -1;
        }
        pipe64_t* q = at(i);
        q->buf = ptr_cast::<u8*>(kmalloc64(usize(PIPE64_BUF)));
        if (q->buf == null) return -1;
        clear(q, 1);
        return i;
    }
}

extern "C" void pipe64_ref(c_int p, c_int reader, c_int writer) {
    if (pipe64_valid(p) == 0) return;
    unsafe {
        if (reader != 0) at(p)->readers++;
        if (writer != 0) at(p)->writers++;
    }
}

// Give back a descriptor that was sent and never received.
unsafe void drop_inflight(const fdpass64_t* f) {
    if (f->kind == FD64_FILE) {
        ramfs64_unref_node(f->node);
    } else {
        pipe64_unref(f->rx, 1, 0);
        pipe64_unref(f->tx, 0, 1);
    }
    if (f->kind == FD64_INET) inet64_unref(f->sock);
}

extern "C" void pipe64_unref(c_int p, c_int reader, c_int writer) {
    if (pipe64_valid(p) == 0) return;
    unsafe {
        pipe64_t* q = at(p);
        if (reader != 0 && q->readers > 0) q->readers--;
        if (writer != 0 && q->writers > 0) q->writers--;
        // Nobody left on either side: the buffer goes back, the slot is free.
        if (q->readers == 0 && q->writers == 0) {
            // Descriptors sent and never received are given back too.
            while (q->in_count > 0) {
                batch64_t* b = &mut q->inflight[usize(q->in_head)];
                for (c_int k = 0; k < b->n; k++) drop_inflight(&b->fds[usize(k)]);
                q->in_head = (q->in_head + 1) % PIPE64_INFLIGHT;
                q->in_count--;
            }
            kfree64(ptr_cast::<c_void*>(q->buf));
            q->buf = null;
            q->used = 0;
            q->len = 0;
        }
    }
}

extern "C" c_int pipe64_send_fds(c_int p, const fdpass64_t* fds_in, c_int n) {
    if (pipe64_valid(p) == 0 || n <= 0) return 0;
    if (n > BATCH_MAX) return 0;
    unsafe {
        pipe64_t* q = at(p);
        if (q->in_count >= PIPE64_INFLIGHT) return 0;
        batch64_t* b = &mut q->inflight[usize((q->in_head + q->in_count) % PIPE64_INFLIGHT)];
        for (c_int k = 0; k < n; k++) b->fds[usize(k)] = fds_in[usize(k)];
        b->n = n;
        q->in_count++;
    }
    return 1;
}

extern "C" c_int pipe64_recv_fds(c_int p, fdpass64_t* out, c_int max) {
    unsafe {
        if (pipe64_valid(p) == 0 || at(p)->in_count == 0) return 0;
        pipe64_t* q = at(p);
        batch64_t* b = &mut q->inflight[usize(q->in_head)];
        c_int n = b->n < max ? b->n : max;
        for (c_int k = 0; k < n; k++) out[usize(k)] = b->fds[usize(k)];
        // The surplus is closed, as Linux does: the sender gave it away.
        for (c_int k = n; k < b->n; k++) drop_inflight(&b->fds[usize(k)]);
        q->in_head = (q->in_head + 1) % PIPE64_INFLIGHT;
        q->in_count--;
        return n;
    }
}

extern "C" c_int pipe64_inflight(c_int p) {
    unsafe { return pipe64_valid(p) != 0 ? at(p)->in_count : 0; }
}
extern "C" u64 pipe64_available(c_int p) {
    unsafe { return pipe64_valid(p) != 0 ? at(p)->len : 0; }
}
extern "C" u64 pipe64_space(c_int p) {
    unsafe { return pipe64_valid(p) != 0 ? PIPE64_BUF - at(p)->len : 0; }
}
extern "C" c_int pipe64_readers(c_int p) {
    unsafe { return pipe64_valid(p) != 0 ? at(p)->readers : 0; }
}
extern "C" c_int pipe64_writers(c_int p) {
    unsafe { return pipe64_valid(p) != 0 ? at(p)->writers : 0; }
}

// Copies n bytes out of the ring from `from`, returning where it stopped.
unsafe u64 ring_out(const pipe64_t* q, u64 from, u8* out, u64 n) {
    u64 got = 0;
    u64 pos = from;
    while (got < n) {
        u64 run = PIPE64_BUF - pos; // to the wrap
        if (run > n - got) run = n - got;
        kmemcpy(ptr_cast::<c_void*>(out + usize(got)), ptr_cast::<const c_void*>(q->buf + usize(pos)), usize(run));
        pos = (pos + run) % PIPE64_BUF;
        got += run;
    }
    return pos;
}

extern "C" i64 pipe64_read(c_int p, c_void* buf, u64 n) {
    if (pipe64_valid(p) == 0) return -9; // -EBADF
    unsafe {
        pipe64_t* q = at(p);
        // Empty: "not yet" with a writer attached, end of file without.
        if (q->len == 0) return q->writers == 0 ? 0 : -11; // -EAGAIN
        if (n > q->len) n = q->len;
        q->head = ring_out(q, q->head, ptr_cast::<u8*>(buf), n);
        q->len -= n;
    }
    return i64(n);
}

// pipe64_read without taking anything: MSG_PEEK on a connected socket.
extern "C" i64 pipe64_peek(c_int p, c_void* buf, u64 n) {
    if (pipe64_valid(p) == 0) return -9;
    unsafe {
        const pipe64_t* q = at(p);
        if (q->len == 0) return q->writers == 0 ? 0 : -11;
        if (n > q->len) n = q->len;
        ring_out(q, q->head, ptr_cast::<u8*>(buf), n);
    }
    return i64(n);
}

extern "C" i64 pipe64_write(c_int p, const c_void* buf, u64 n) {
    if (pipe64_valid(p) == 0) return -9; // -EBADF
    unsafe {
        pipe64_t* q = at(p);
        // Nobody will read it: -EPIPE (no SIGPIPE yet).
        if (q->readers == 0) return -32;
        u64 room = PIPE64_BUF - q->len;
        if (room == 0) return -11; // -EAGAIN
        if (n > room) n = room;    // a short write
        const u8* src = ptr_cast::<const u8*>(buf);
        u64 put = 0;
        while (put < n) {
            u64 run = PIPE64_BUF - q->tail;
            if (run > n - put) run = n - put;
            kmemcpy(ptr_cast::<c_void*>(q->buf + usize(q->tail)), ptr_cast::<const c_void*>(src + usize(put)), usize(run));
            q->tail = (q->tail + run) % PIPE64_BUF;
            put += run;
        }
        q->len += put;
        return i64(put);
    }
}

extern "C" u64 pipe64_live() {
    u64 n = 0;
    unsafe {
        for (c_int i = 0; i < PIPE64_MAX; i++)
            if (at(i)->used != 0) n++;
    }
    return n;
}
