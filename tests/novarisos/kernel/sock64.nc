// sock64.nc - NovarisOS kernel/sock64.c ported to NovaC: Unix-domain
// sockets, which pair two processes through crossed pipes. The same
// symbols and behaviour as the C file (include/sock64.h); the reference
// counting rules are explained in the C original.
@mode(kernel) module sock64;

// include/sock64.h
constexpr c_int SOCK64_MAX = 32;
constexpr c_int SOCK64_BACKLOG = 8;
constexpr c_int SOCK64_UNBOUND = 0;
constexpr c_int SOCK64_BOUND = 1;
constexpr c_int SOCK64_LISTENING = 2;
constexpr c_int SOCK64_CONNECTED = 3;

extern "C" {
    c_int pipe64_create();
    void pipe64_ref(c_int p, c_int reader, c_int writer);
    void pipe64_unref(c_int p, c_int reader, c_int writer);
}

struct pending64_t {
    c_int rx; // the server side of a pending pair
    c_int tx;
}
struct sock64_t {
    c_int state;
    c_int node; // the filesystem name, or -1
    c_int backlog;
    pending64_t[usize(SOCK64_BACKLOG)] queue;
    c_int head; // a ring, so accept is first-come
    c_int count;
    c_int used;
}

static sock64_t[usize(SOCK64_MAX)] socks = {};
static u64 accepted = 0;

unsafe sock64_t* sock(c_int s) { return &mut socks[usize(s)]; }

unsafe void reset(sock64_t* k, c_int used) {
    k->state = SOCK64_UNBOUND;
    k->node = -1;
    k->backlog = 0;
    k->head = 0;
    k->count = 0;
    k->used = used;
}

extern "C" void sock64_init() {
    unsafe {
        for (c_int i = 0; i < SOCK64_MAX; i++) reset(sock(i), 0);
        accepted = 0;
    }
}

extern "C" c_int sock64_valid(c_int s) {
    unsafe { return s >= 0 && s < SOCK64_MAX && sock(s)->used != 0 ? 1 : 0; }
}
extern "C" c_int sock64_state(c_int s) {
    unsafe { return sock64_valid(s) != 0 ? sock(s)->state : -1; }
}

extern "C" c_int sock64_create() {
    unsafe {
        for (c_int i = 0; i < SOCK64_MAX; i++) {
            if (sock(i)->used == 0) {
                reset(sock(i), 1);
                return i;
            }
        }
    }
    return -1;
}

extern "C" void sock64_destroy(c_int s) {
    if (sock64_valid(s) == 0) return;
    unsafe {
        sock64_t* k = sock(s);
        // Connections never accepted: their pipes go back, which is what
        // makes the connecting side see end of file.
        while (k->count > 0) {
            pending64_t* p = &mut k->queue[usize(k->head)];
            pipe64_unref(p->rx, 1, 0);
            pipe64_unref(p->tx, 0, 1);
            k->head = (k->head + 1) % SOCK64_BACKLOG;
            k->count--;
        }
        k->used = 0;
        k->state = SOCK64_UNBOUND;
        k->node = -1;
    }
}

extern "C" c_int sock64_bind(c_int s, c_int node) {
    if (sock64_valid(s) == 0) return -9; // -EBADF
    unsafe {
        sock64_t* k = sock(s);
        if (k->state != SOCK64_UNBOUND) return -22; // -EINVAL
        k->node = node;
        k->state = SOCK64_BOUND;
    }
    return 0;
}

extern "C" c_int sock64_listen(c_int s, c_int backlog) {
    if (sock64_valid(s) == 0) return -9;
    unsafe {
        sock64_t* k = sock(s);
        // A listener with no name is one nobody could find: refused.
        if (k->state != SOCK64_BOUND && k->state != SOCK64_LISTENING) return -22;
        if (backlog < 1) backlog = 1;
        if (backlog > SOCK64_BACKLOG) backlog = SOCK64_BACKLOG;
        k->backlog = backlog;
        k->state = SOCK64_LISTENING;
    }
    return 0;
}

extern "C" c_int sock64_listener_for_node(c_int node) {
    if (node < 0) return -1;
    unsafe {
        for (c_int i = 0; i < SOCK64_MAX; i++) {
            const sock64_t* k = sock(i);
            if (k->used != 0 && k->state == SOCK64_LISTENING && k->node == node) return i;
        }
    }
    return -1;
}

extern "C" c_int sock64_connect(c_int s, c_int listener, c_int* out_rx, c_int* out_tx) {
    if (sock64_valid(s) == 0) return -9;
    unsafe {
        if (sock(s)->state == SOCK64_CONNECTED) return -106; // -EISCONN
        if (sock64_valid(listener) == 0 || sock(listener)->state != SOCK64_LISTENING) return -111; // -ECONNREFUSED
        sock64_t* l = sock(listener);
        if (l->count >= l->backlog) return -11; // -EAGAIN

        // Two pipes, crossed: `a` carries the caller's writes to the
        // server, `b` the server's back.
        c_int a = pipe64_create();
        if (a < 0) return -23; // -ENFILE
        c_int b = pipe64_create();
        if (b < 0) {
            pipe64_unref(a, 0, 0);
            return -23;
        }
        // Referenced now for both sides; the queue owns the server's half.
        pipe64_ref(b, 1, 0); // caller reads b
        pipe64_ref(a, 0, 1); // caller writes a
        pending64_t* slot = &mut l->queue[usize((l->head + l->count) % SOCK64_BACKLOG)];
        slot->rx = a; // server reads a
        slot->tx = b; // server writes b
        pipe64_ref(a, 1, 0);
        pipe64_ref(b, 0, 1);
        l->count++;

        sock(s)->state = SOCK64_CONNECTED;
        *out_rx = b;
        *out_tx = a;
    }
    return 0;
}

extern "C" c_int sock64_accept(c_int s, c_int* out_rx, c_int* out_tx) {
    if (sock64_valid(s) == 0) return -9;
    unsafe {
        sock64_t* k = sock(s);
        if (k->state != SOCK64_LISTENING) return -22;
        if (k->count == 0) return -11; // -EAGAIN
        const pending64_t* p = &k->queue[usize(k->head)];
        *out_rx = p->rx;
        *out_tx = p->tx;
        // The references connect took move into the new descriptor.
        k->head = (k->head + 1) % SOCK64_BACKLOG;
        k->count--;
        accepted +%= 1;
    }
    return 0;
}

// A wait-key namespace of its own, beside the pipe, process and vfork keys.
extern "C" u64 sock64_wait_key(c_int s) {
    return 0x4000000000000000 +% bitcast::<u64>(i64(s));
}

extern "C" c_int sock64_pending(c_int s) {
    unsafe { return sock64_valid(s) != 0 ? sock(s)->count : 0; }
}

extern "C" u64 sock64_live() {
    u64 n = 0;
    unsafe {
        for (c_int i = 0; i < SOCK64_MAX; i++)
            if (sock(i)->used != 0) n++;
    }
    return n;
}

extern "C" u64 sock64_accepted() { unsafe { return accepted; } }
