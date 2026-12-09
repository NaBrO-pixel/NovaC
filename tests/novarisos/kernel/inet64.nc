// inet64.nc - NovarisOS kernel/inet64.c ported to NovaC: AF_INET sockets
// for the 64-bit kernel.
//
// The shape of a connected TCP socket:
//
//     process  --write-->  [tx pipe]  --pump-->  tcp_send   --> wire
//     process  <--read---  [rx pipe]  <--pump--  tcp_recv   <-- wire
//
// The socket record holds the far end of each pipe: it is the one writer
// of rx and the one reader of tx, so the end of a connection falls out of
// the pipe rules the descriptor layer already has. The pump runs from the
// timer and from every system call that touches one of these sockets, and
// is bounded per call.
//
// Differences from the C file:
// - `#ifndef UDP_PORTS` / `TCP_MAX_CONNECTIONS` (only used in messages)
//   are @config constexprs (D-050), set by the same -D flags.
// - sched64's `volatile int sched64_external_wakers` is an imported static
//   (D-051) written with volatile_store.
// - The function statics (full_once's and inet64_stalled's flags,
//   pump_one's segment buffer, recvfrom's datagram) are module statics.
// - The /proc writers keep an index into the output, not a moving pointer.
// - inet64_connect's switch with a fallthrough is an if chain.
// - Counters C lets wrap (the statistics sums, poll counts, tick
//   differences) use `+%`/`-%`.
@mode(kernel) module inet64;

// include/inet64.h
constexpr c_int INET64_MAX = 512;
constexpr u64 INET64_WAIT_KEY = 0x5000000000000000;
constexpr c_int INET64_STREAM = 1;
constexpr c_int INET64_DGRAM = 2;

constexpr c_int SCHED64_MAX_TASKS = 1024; // include/sched64.h

// include/tcp.h
constexpr u32 TCP_MSS = 1460;
@config constexpr c_int TCP_MAX_CONNECTIONS = 4;
constexpr c_int TCP_CLOSED = 0;
constexpr c_int TCP_ESTABLISHED = 4;
constexpr c_int TCP_TIME_WAIT = 8;
constexpr c_int TCP_CLOSE_WAIT = 9;

// net.c's default, if not overridden.
@config constexpr c_int UDP_PORTS = 8;

// include/net.h, include/netdev.h
constexpr u32 NET_UDP_MAX_PAYLOAD = 1472;
constexpr usize ETH_ALEN = 6;
struct netdev_t {
    c_char[8] name;
    u8[6] mac;
    c_int up;
    c_void* send;
    c_void* driver;
    u32 tx_packets;
    u32 tx_bytes;
    u32 tx_errors;
    u32 rx_packets;
    u32 rx_bytes;
    u32 rx_errors;
    u32 rx_dropped;
}
struct net_config_t {
    u32 ip;
    u32 netmask;
    u32 gateway;
    u32 dns;
    c_int configured;
}
struct udp_datagram_t {
    u32 src_ip;
    u16 src_port;
    u16 len;
    u8[NET_UDP_MAX_PAYLOAD] data;
}
struct net_stats_t {
    u32 rx_frames;
    u32 rx_arp;
    u32 rx_ip;
    u32 rx_icmp;
    u32 rx_udp;
    u32 rx_tcp;
    u32 rx_other;
    u32 tx_frames;
    u32 tx_arp;
    u32 tx_ip;
    u32 dropped_no_route;
    u32 dropped_checksum;
}

extern "C" {
    static c_int sched64_external_wakers; // volatile in C

    u64 clock64_ticks();
    c_int sched64_wake(u64 addr, c_int max);

    c_int net_init();
    const net_config_t* net_config();
    void net_set_config(u32 ip, u32 mask, u32 gw, u32 dns);
    void net_poll();
    c_int net_send_udp(u32 dest_ip, u16 src_port, u16 dest_port, const u8* data, u32 len);
    c_int net_udp_bind(u16 port);
    void net_udp_unbind(u16 port);
    c_int net_udp_recv(u16 port, udp_datagram_t* out);
    c_int net_udp_pending(u16 port);
    c_int net_arp_lookup(u32 ip, u8* mac_out);
    u32 net_arp_entries();
    void net_format_ip(u32 ip, c_char* out);
    const net_stats_t* net_stats();
    c_int net_is_local(u32 ip);
    u32 net_source_ip(u32 dest_ip);
    u32 net_loopback_packets();
    netdev_t* netdev_get();
    c_int dhcp_configure(u32 timeout_ticks);

    void tcp_init();
    c_int tcp_connect(u32 dest_ip, u16 dest_port);
    c_int tcp_state(c_int handle);
    u16 tcp_local_port(c_int handle);
    c_int tcp_send(c_int handle, const u8* data, u32 len);
    c_int tcp_recv(c_int handle, u8* out, u32 max);
    u32 tcp_recv_ready(c_int handle);
    c_int tcp_eof(c_int handle);
    void tcp_close(c_int handle);
    c_int tcp_listen(u16 port);
    void tcp_unlisten(u16 port);
    c_int tcp_accept(u16 port);
    c_int tcp_accept_ready(u16 port);
    u32 tcp_peer_ip(c_int handle);
    u16 tcp_peer_port(c_int handle);
    c_int tcp_tx_idle(c_int handle);
    u32 tcp_send_space(c_int handle);
    u32 tcp_retransmits();

    c_int pipe64_create();
    void pipe64_ref(c_int p, c_int reader, c_int writer);
    void pipe64_unref(c_int p, c_int reader, c_int writer);
    i64 pipe64_read(c_int p, c_void* buf, u64 n);
    i64 pipe64_write(c_int p, const c_void* buf, u64 n);
    u64 pipe64_available(c_int p);
    u64 pipe64_space(c_int p);
    c_int pipe64_readers(c_int p);
    c_int pipe64_writers(c_int p);

    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    c_int kstrcmp(const c_char* a, const c_char* b);
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    void serial64_puts(const c_char* s);
    void serial64_putdec(u64 v);
    void serial64_putc(c_char c);
}

u64 pipe_wait_key(c_int p) { return 0x3000000000000000 +% bitcast::<u64>(i64(p)); }

// What net.c, tcp.c and dhcp.c call the clock. They were written for the
// 32-bit kernel's 100Hz PIT, and every timeout in them is in its ticks.
extern "C" u32 pit_get_ticks() { unsafe { return truncate::<u32>(clock64_ticks() / 10); } }

constexpr c_int S_FREE = 0;
constexpr c_int S_NEW = 1;        // made, maybe bound
constexpr c_int S_LISTEN = 2;
constexpr c_int S_CONNECTING = 3; // SYN sent, waiting for the answer
constexpr c_int S_CONNECTED = 4;  // has a TCP handle and its pipes
constexpr c_int S_DONE = 5;       // the TCP handle is gone; the pipes may linger

struct isock_t {
    c_int state;
    c_int type;
    c_int refs;      // descriptors that name it
    c_int err;       // SO_ERROR, as a positive errno

    u32 lip;         // bound address, 0 for any
    u16 lport;       // bound port, 0 for not yet
    u32 rip;         // the peer: TCP's, or UDP's default
    u16 rport;

    c_int tcp;       // tcp.c's handle, -1 for none
    c_int rx;        // the pipes, -1 for none
    c_int tx;
    c_int rx_open;   // still the writer of rx
    c_int tx_open;   // still the reader of tx
    c_int shut_wr;   // shutdown(SHUT_WR): FIN once tx is empty
    c_int fin_sent;
    u64 linger_until; // closed and waiting for the peer: give up then
    c_int udp_bound; // holds net.c's port for lport

    // For the deadline report.
    u64 bytes_out;
    u64 bytes_in;
    u32 polls;
    u32 polls_out_wanted;
    u32 polls_out_given;
    c_int last_poll_pid;
    u64 connected_at; // clock64 tick it reached S_CONNECTED
}

static isock_t[usize(INET64_MAX)] socks = {};
// One past the highest slot ever handed out: every scan stops here.
static c_int sock_hwm = 0;
static c_int card = 0;  // a card was found
static c_int ready = 0; // net_init has run
static u16 next_ephemeral = 32768;
static u64 last_arp_refresh = 0;
static u64 events = 0;

static bool full_said = false;
static bool stalled_said = false;
static u8[usize(TCP_MSS)] pump_buf = {};
static udp_datagram_t recv_dgram = {};

unsafe isock_t* sock(c_int i) { return &mut socks[usize(i)]; }

unsafe void clear_sock(isock_t* k) {
    kmemset(ptr_cast::<c_void*>(k), 0, sizeof(isock_t));
    k->tcp = -1;
    k->rx = -1;
    k->tx = -1;
}

unsafe void putdec_int(c_int v) { serial64_putdec(bitcast::<u64>(i64(v))); }

// A table that fills is said once, with how many of each kind are open,
// because what the program sees - ENFILE, ENOBUFS - surfaces far away.
unsafe void full_once(const c_char* what, c_int size) {
    c_int[6] by_state = {};
    if (full_said) return;
    full_said = true;
    for (c_int i = 0; i < sock_hwm; i++) by_state[usize(sock(i)->state)] += 1;
    serial64_puts(c"NOVARIS64: [inet] all ");
    putdec_int(size);
    serial64_puts(c" ");
    serial64_puts(what);
    serial64_puts(c" in use - sockets new ");
    putdec_int(by_state[usize(S_NEW)]);
    serial64_puts(c" listening ");
    putdec_int(by_state[usize(S_LISTEN)]);
    serial64_puts(c" connecting ");
    putdec_int(by_state[usize(S_CONNECTING)]);
    serial64_puts(c" connected ");
    putdec_int(by_state[usize(S_CONNECTED)]);
    serial64_puts(c" done ");
    putdec_int(by_state[usize(S_DONE)]);
    serial64_puts(c"\n");
}

unsafe void wake_all() {
    events = events +% 1;
    sched64_wake(INET64_WAIT_KEY, SCHED64_MAX_TASKS);
}

unsafe void wake_pipe(c_int p) { sched64_wake(pipe_wait_key(p), SCHED64_MAX_TASKS); }

extern "C" c_int inet64_valid(c_int s) {
    unsafe { return s >= 0 && s < INET64_MAX && sock(s)->state != S_FREE ? 1 : 0; }
}

// --- bring-up ---

unsafe void say_ip(u32 ip) {
    c_char[16] text = {};
    net_format_ip(ip, &mut text[0]);
    serial64_puts(&text[0]);
}

unsafe void say_mac() {
    const u8* m = &netdev_get()->mac[0];
    const c_char* hex = c"0123456789abcdef";
    c_char[18] mac = {};
    for (usize i = 0; i < 6; i++) {
        mac[i * 3] = hex[usize(m[i] >> 4)];
        mac[i * 3 + 1] = hex[usize(m[i] & 15)];
        mac[i * 3 + 2] = i < 5 ? c_char(58) : c_char(0); // ':'
    }
    serial64_puts(&mac[0]);
}

extern "C" c_int inet64_init() {
    unsafe {
        if (ready != 0) return card;
        ready = 1;
        card = net_init();
        if (card == 0) {
            serial64_puts(c"NOVARIS64: [net] no RTL8139 - loopback only\n");
            return 0;
        }

        // DHCP waits with hlt for the timer, which the caller has running.
        if (dhcp_configure(300) == 0) { // three seconds
            serial64_puts(c"NOVARIS64: [net] no DHCP answer - using QEMU's user-mode addresses\n");
            net_set_config(0x0A00020F, 0xFFFFFF00, 0x0A000202, 0x0A000203);
        }
        const net_config_t* c = net_config();

        // Resolve the gateway now, while waiting is allowed, so the first
        // datagram a program sends has somewhere to go.
        if (c->gateway != 0) {
            u8[ETH_ALEN] mac = {};
            u64 until = clock64_ticks() + 1000;
            while (net_arp_lookup(c->gateway, &mut mac[0]) == 0 && clock64_ticks() < until) {
                for (c_int i = 0; i < 20 && clock64_ticks() < until; i++) {
                    net_poll();
                    asm volatile ("hlt");
                }
            }
        }
        last_arp_refresh = clock64_ticks();

        serial64_puts(c"NOVARIS64: [net] eth0 ");
        say_mac();
        serial64_puts(c" address ");
        say_ip(c->ip);
        serial64_puts(c" gateway ");
        say_ip(c->gateway);
        serial64_puts(c" dns ");
        say_ip(c->dns);
        serial64_puts(c"\n");
        return 1;
    }
}

extern "C" c_int inet64_card_up() { unsafe { return card != 0 && net_config()->configured != 0 ? 1 : 0; } }
extern "C" u32 inet64_ip() { unsafe { return card != 0 ? net_config()->ip : 0; } }
extern "C" u32 inet64_netmask() { unsafe { return card != 0 ? net_config()->netmask : 0; } }
extern "C" u32 inet64_dns() { unsafe { return card != 0 ? net_config()->dns : 0; } }
extern "C" const u8* inet64_mac() {
    unsafe {
        if (card == 0) return null;
        return &netdev_get()->mac[0];
    }
}

// --- the pump ---

unsafe void drop_tcp(isock_t* k) {
    k->tcp = -1;
    k->state = S_DONE;
    if (k->rx_open != 0) {
        k->rx_open = 0;
        pipe64_unref(k->rx, 0, 1); // the reader sees EOF
        wake_pipe(k->rx);
    }
}

unsafe void release_pipes(isock_t* k) {
    if (k->rx_open != 0) {
        pipe64_unref(k->rx, 0, 1);
        k->rx_open = 0;
    }
    if (k->tx_open != 0) {
        pipe64_unref(k->tx, 1, 0);
        k->tx_open = 0;
    }
    // The anchors - see make_pipes.
    if (k->rx >= 0) pipe64_unref(k->rx, 1, 0);
    if (k->tx >= 0) pipe64_unref(k->tx, 0, 1);
    if (k->rx >= 0) wake_pipe(k->rx);
    if (k->tx >= 0) wake_pipe(k->tx);
    k->rx = -1;
    k->tx = -1;
}

unsafe void free_sock(isock_t* k) {
    if (k->udp_bound != 0) net_udp_unbind(k->lport);
    release_pipes(k);
    clear_sock(k);
}

// The two pipes of a connection that has just been established, with the
// stack's halves - the writer of rx, the reader of tx - and an anchor on
// the other side of each, held until the record is freed, so a descriptor
// can take its ends late.
unsafe c_int make_pipes(isock_t* k) {
    c_int rx = pipe64_create();
    if (rx < 0) return -1;
    c_int tx = pipe64_create();
    if (tx < 0) {
        pipe64_unref(rx, 0, 0);
        return -1;
    }
    pipe64_ref(rx, 1, 1);
    pipe64_ref(tx, 1, 1);
    k->rx = rx;
    k->tx = tx;
    k->rx_open = 1;
    k->tx_open = 1;
    return 0;
}

unsafe void close_tx(isock_t* k) {
    k->tx_open = 0;
    pipe64_unref(k->tx, 1, 0);
    wake_pipe(k->tx);
}

// A socket still connecting: whether the handshake has ended either way.
unsafe bool pump_connecting(isock_t* k, c_int h, c_int st) {
    if (st == TCP_ESTABLISHED || st == TCP_CLOSE_WAIT) {
        if (make_pipes(k) < 0) {
            k->err = 23; // ENFILE
            tcp_close(h);
            k->tcp = -1;
            k->state = S_DONE;
        } else {
            k->state = S_CONNECTED;
            k->connected_at = clock64_ticks();
        }
        wake_all();
        return true;
    }
    if (st == TCP_CLOSED) {
        // A reset, or five unanswered SYNs; a refusal is what a client is
        // usually told.
        k->err = 111; // ECONNREFUSED
        tcp_close(h);
        k->tcp = -1;
        k->state = S_DONE;
        wake_all();
        return true;
    }
    return false;
}

// Returns whether anything moved, so a poll can go round again while a
// transfer is running and stop as soon as it is not.
unsafe bool pump_one(isock_t* k) {
    bool moved = false;
    c_int h = k->tcp;
    u8* buf = &mut pump_buf[0];
    u32 bufsize = TCP_MSS;

    if (h < 0) {
        if (k->state == S_DONE && k->refs == 0) free_sock(k);
        return false;
    }
    c_int st = tcp_state(h);

    if (k->state == S_CONNECTING) return pump_connecting(k, h, st);

    // Received bytes into rx, as many as it has room for. With no
    // descriptor left they are taken and dropped, so the window stays open
    // and the peer can finish.
    for (c_int round = 0; round < 16; round++) {
        u32 have = tcp_recv_ready(h);
        if (have == 0) break;
        if (k->rx_open != 0 && k->refs > 0) {
            u32 room = truncate::<u32>(pipe64_space(k->rx));
            if (room == 0) break;
            if (room > bufsize) room = bufsize;
            c_int n = tcp_recv(h, buf, room);
            if (n <= 0) break;
            pipe64_write(k->rx, ptr_cast::<const c_void*>(buf), u64(n));
            k->bytes_in = k->bytes_in +% u64(n);
            wake_pipe(k->rx);
        } else {
            c_int n = tcp_recv(h, buf, bufsize);
            if (n <= 0) break;
        }
        moved = true;
    }
    if (k->rx_open != 0 && tcp_recv_ready(h) == 0 && tcp_eof(h) != 0) {
        k->rx_open = 0;
        pipe64_unref(k->rx, 0, 1);
        wake_pipe(k->rx);
        moved = true;
    }

    // The process's bytes into TCP, as much as its send ring has room for,
    // and the FIN once there are no more.
    if (k->tx_open != 0 && (st == TCP_ESTABLISHED || st == TCP_CLOSE_WAIT)) {
        for (c_int round = 0; round < 16 && pipe64_available(k->tx) > 0; round++) {
            u32 space = tcp_send_space(h);
            if (space == 0) break;
            i64 n = pipe64_read(k->tx, ptr_cast::<c_void*>(buf), u64(space < bufsize ? space : bufsize));
            if (n <= 0) break;
            c_int took = tcp_send(h, buf, truncate::<u32>(bitcast::<u64>(n)));
            if (i64(took) < n) {
                // Cannot happen - it was asked for no more than the room it
                // had - but losing bytes silently is the one thing a stream
                // must not do, so say so.
                serial64_puts(c"NOVARIS64: [inet] tcp_send took less than its space\n");
            }
            k->bytes_out = k->bytes_out +% bitcast::<u64>(n);
            wake_pipe(k->tx);
            moved = true;
        }
        // With the peer finished, everything it sent has to be out of TCP
        // first: the slot is freed as soon as our FIN is acknowledged.
        if (k->fin_sent == 0 && pipe64_available(k->tx) == 0 && tcp_tx_idle(h) != 0 &&
            (k->shut_wr != 0 || k->refs == 0) &&
            (st != TCP_CLOSE_WAIT || tcp_recv_ready(h) == 0)) {
            tcp_close(h);
            k->fin_sent = 1;
            k->linger_until = clock64_ticks() + 60000;
            // Nothing more will be read from tx; a later write gets -EPIPE.
            close_tx(k);
            moved = true;
        }
    }

    st = tcp_state(h);
    if (st == TCP_CLOSED || (k->fin_sent != 0 && st == TCP_TIME_WAIT && tcp_recv_ready(h) == 0)) {
        if (st == TCP_CLOSED && k->fin_sent == 0) {
            k->err = 104; // ECONNRESET
            if (k->tx_open != 0) close_tx(k);
        }
        drop_tcp(k);
        wake_all();
        return true;
    }

    // Closed by us and the peer never finishing: Linux gives up on
    // FIN_WAIT_2 after a minute, and so does this.
    if (k->fin_sent != 0 && k->refs == 0 && clock64_ticks() > k->linger_until) {
        tcp_close(h);
        drop_tcp(k);
        return true;
    }
    return moved;
}

unsafe bool pump() {
    bool moved = false;
    for (c_int i = 0; i < sock_hwm; i++) {
        isock_t* k = sock(i);
        if (k->state == S_FREE) continue;
        if (k->type == INET64_DGRAM) {
            if (k->udp_bound != 0 && net_udp_pending(k->lport) != 0) wake_all();
            if (k->refs == 0) free_sock(k);
            continue;
        }
        if (k->state == S_LISTEN) {
            if (tcp_accept_ready(k->lport) != 0) wake_all();
            continue;
        }
        if (pump_one(k)) moved = true;
    }
    return moved;
}

unsafe bool active() {
    for (c_int i = 0; i < sock_hwm; i++) {
        if (sock(i)->state != S_FREE) return true;
    }
    return false;
}

unsafe void note_activity() {
    volatile_store::<c_int>(&mut sched64_external_wakers, ready != 0 && active() ? 1 : 0);
}

unsafe u32 frames_seen() {
    const net_stats_t* st = net_stats();
    return st->rx_frames +% net_loopback_packets() +% st->rx_ip;
}

extern "C" void inet64_poll() {
    unsafe {
        if (ready == 0) return;

        // Keep the gateway's MAC fresh. net.c forgets an entry after two
        // minutes and drops what is sent while it asks again.
        if (card != 0 && net_config()->gateway != 0 && clock64_ticks() -% last_arp_refresh > 60000) {
            u8[ETH_ALEN] mac = {};
            last_arp_refresh = clock64_ticks();
            net_arp_lookup(net_config()->gateway, &mut mac[0]);
        }

        // A few rounds while things are moving: each one lets a segment be
        // answered, which over the loopback is the whole round trip.
        for (c_int round = 0; round < 8; round++) {
            u32 before = frames_seen();
            net_poll();
            bool moved = pump();
            u32 after = frames_seen();
            if (!moved && after == before) break;
        }
        note_activity();
    }
}

extern "C" void inet64_timer() {
    unsafe {
        if (ready == 0) return;
        if (card == 0 && !active()) return;
        inet64_poll();
    }
}

// --- sockets ---

unsafe void close_listener(isock_t* k) {
    tcp_unlisten(k->lport);
    while (true) {
        c_int h = tcp_accept(k->lport);
        if (h < 0) break;
        tcp_close(h);
    }
}

extern "C" void inet64_reset() {
    unsafe {
        for (c_int i = 0; i < sock_hwm; i++) {
            isock_t* k = sock(i);
            if (k->state == S_FREE) continue;
            if (k->state == S_LISTEN) close_listener(k);
            if (k->tcp >= 0) tcp_close(k->tcp);
            if (k->udp_bound != 0) net_udp_unbind(k->lport);
            clear_sock(k);
        }
        volatile_store::<c_int>(&mut sched64_external_wakers, 0);
        sock_hwm = 0;
    }
}

extern "C" c_int inet64_socket(c_int type) {
    unsafe {
        // No card brought up yet: a loopback, without the DHCP wait, which
        // cannot run here - interrupts are off in a system call.
        if (ready == 0) {
            ready = 1;
            tcp_init();
        }
        for (c_int i = 0; i < INET64_MAX; i++) {
            isock_t* k = sock(i);
            if (k->state != S_FREE) continue;
            if (i + 1 > sock_hwm) sock_hwm = i + 1;
            clear_sock(k);
            k->state = S_NEW;
            k->type = type;
            k->refs = 1;
            return i;
        }
        full_once(c"sockets", INET64_MAX);
        return -23; // -ENFILE
    }
}

extern "C" void inet64_ref(c_int s) {
    unsafe {
        if (inet64_valid(s) != 0) sock(s)->refs += 1;
    }
}

extern "C" void inet64_unref(c_int s) {
    unsafe {
        if (inet64_valid(s) == 0) return;
        isock_t* k = sock(s);
        if (k->refs > 0) k->refs -= 1;
        if (k->refs != 0) return;

        if (k->state == S_LISTEN) {
            // Whatever the stack completed and nobody accepted is reset
            // rather than left established forever.
            close_listener(k);
            free_sock(k);
        } else if (k->state == S_CONNECTING) {
            tcp_close(k->tcp);
            free_sock(k);
        } else if (k->type == INET64_DGRAM || k->state == S_NEW || k->state == S_DONE) {
            free_sock(k);
        }
        // S_CONNECTED: the pump sends what is left, then the FIN, and frees
        // the record once TCP has finished with the connection.
        wake_all();
    }
}

extern "C" c_int inet64_type(c_int s) { unsafe { return inet64_valid(s) != 0 ? sock(s)->type : 0; } }
extern "C" c_int inet64_rx(c_int s) { unsafe { return inet64_valid(s) != 0 ? sock(s)->rx : -1; } }
extern "C" c_int inet64_tx(c_int s) { unsafe { return inet64_valid(s) != 0 ? sock(s)->tx : -1; } }

unsafe bool port_taken(c_int type, u16 port) {
    for (c_int i = 0; i < sock_hwm; i++) {
        isock_t* k = sock(i);
        if (k->state == S_FREE || k->type != type) continue;
        if (k->lport == port && (k->state == S_LISTEN || k->udp_bound != 0 || k->state == S_NEW)) return true;
    }
    return false;
}

unsafe u16 ephemeral(c_int type) {
    for (c_int tries = 0; tries < 16384; tries++) {
        u16 p = next_ephemeral;
        next_ephemeral += 1;
        if (next_ephemeral >= 49152) next_ephemeral = 32768;
        if (!port_taken(type, p)) return p;
    }
    return 0;
}

unsafe c_int udp_attach(isock_t* k) {
    if (k->udp_bound != 0) return 0;
    if (k->lport == 0) k->lport = ephemeral(INET64_DGRAM);
    if (k->lport == 0 || net_udp_bind(k->lport) == 0) {
        full_once(c"UDP ports", UDP_PORTS);
        return -105; // -ENOBUFS
    }
    k->udp_bound = 1;
    return 0;
}

extern "C" c_int inet64_bind(c_int s, u32 ip, u16 port_in) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        u16 port = port_in;
        if (k->state != S_NEW || k->lport != 0) return -22; // -EINVAL: bound
        if (ip != 0 && net_is_local(ip) == 0 && ip != inet64_ip()) return -99; // -EADDRNOTAVAIL
        if (port != 0 && port_taken(k->type, port)) return -98; // -EADDRINUSE
        if (port == 0) port = ephemeral(k->type);
        if (port == 0) return -98;
        k->lip = ip;
        k->lport = port;
        if (k->type == INET64_DGRAM) return udp_attach(k);
        return 0;
    }
}

extern "C" c_int inet64_listen(c_int s) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        if (k->type != INET64_STREAM) return -95; // -EOPNOTSUPP
        if (k->state == S_LISTEN) return 0;
        if (k->state != S_NEW) return -22;
        if (k->lport == 0) {
            k->lport = ephemeral(INET64_STREAM);
            if (k->lport == 0) return -98;
        }
        if (tcp_listen(k->lport) < 0) return -105; // -ENOBUFS
        k->state = S_LISTEN;
        return 0;
    }
}

extern "C" c_int inet64_is_listening(c_int s) {
    unsafe { return inet64_valid(s) != 0 && sock(s)->state == S_LISTEN ? 1 : 0; }
}

extern "C" c_int inet64_accept_ready(c_int s) {
    unsafe { return inet64_is_listening(s) != 0 && tcp_accept_ready(sock(s)->lport) != 0 ? 1 : 0; }
}

extern "C" c_int inet64_accept(c_int s) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        if (k->state != S_LISTEN) return -22;

        inet64_poll();
        if (tcp_accept_ready(k->lport) == 0) return -11; // -EAGAIN

        c_int n = inet64_socket(INET64_STREAM);
        if (n < 0) return n;
        isock_t* c = sock(n);
        c_int h = tcp_accept(k->lport);
        if (h < 0) {
            free_sock(c);
            return -11;
        }

        if (make_pipes(c) < 0) {
            tcp_close(h);
            free_sock(c);
            return -23;
        }
        c->state = S_CONNECTED;
        c->connected_at = clock64_ticks();
        c->tcp = h;
        c->lip = k->lip;
        c->lport = k->lport;
        c->rip = tcp_peer_ip(h);
        c->rport = tcp_peer_port(h);
        return n;
    }
}

// connect(2) on a socket that has already been started: C's switch on
// the state, with its fallthrough from a failed S_CONNECTING into S_DONE.
// Returns 1 and sets *result when the state decides the answer.
unsafe bool connect_again(isock_t* k, u32 ip, u16 port, c_int* result) {
    if (k->state == S_CONNECTED) {
        *result = k->rip == ip && k->rport == port ? 0 : -106; // -EISCONN
        return true;
    }
    if (k->state == S_CONNECTING) {
        inet64_poll();
        if (k->state == S_CONNECTED) {
            *result = 0;
            return true;
        }
        if (k->state == S_CONNECTING) {
            *result = -115; // -EINPROGRESS
            return true;
        }
        // it failed while we looked: as S_DONE
        c_int e = k->err;
        if (e != 0) {
            k->err = 0;
            *result = -e;
            return true;
        }
        *result = -106;
        return true;
    }
    if (k->state == S_DONE) {
        c_int e = k->err;
        if (e != 0) {
            k->err = 0;
            *result = -e;
            return true;
        }
        *result = -106;
        return true;
    }
    if (k->state == S_LISTEN) {
        *result = -22;
        return true;
    }
    return false;
}

extern "C" c_int inet64_connect(c_int s, u32 ip_in, u16 port) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        u32 ip = ip_in;

        if (k->type == INET64_DGRAM) {
            c_int e = udp_attach(k);
            if (e != 0) return e;
            k->rip = ip;
            k->rport = port;
            return 0;
        }

        c_int result = 0;
        if (connect_again(k, ip, port, &mut result)) return result;

        if (port == 0) return -111;
        if (ip == 0) ip = 0x7F000001; // INADDR_ANY: here
        if (net_is_local(ip) == 0 && inet64_card_up() == 0) return -101; // -ENETUNREACH

        c_int h = tcp_connect(ip, port);
        if (h == -1) return -101;
        if (h < 0) { // table full
            full_once(c"TCP connections", TCP_MAX_CONNECTIONS);
            return -105;
        }
        k->tcp = h;
        k->rip = ip;
        k->rport = port;
        k->state = S_CONNECTING;

        inet64_poll();
        if (k->state == S_CONNECTED) return 0;
        if (k->state == S_DONE) {
            c_int e = k->err;
            k->err = 0;
            return -(e != 0 ? e : 111);
        }
        return -115;
    }
}

extern "C" c_int inet64_connecting(c_int s) {
    unsafe { return inet64_valid(s) != 0 && sock(s)->state == S_CONNECTING ? 1 : 0; }
}

extern "C" c_int inet64_take_error(c_int s) {
    unsafe {
        if (inet64_valid(s) == 0) return 0;
        c_int e = sock(s)->err;
        sock(s)->err = 0;
        return e;
    }
}

extern "C" c_int inet64_shutdown(c_int s, c_int how) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        if (k->type == INET64_STREAM && k->state != S_CONNECTED) return -107;
        if (how == 1 || how == 2) k->shut_wr = 1;
        inet64_poll();
        return 0;
    }
}

extern "C" c_int inet64_local(c_int s, u32* ip, u16* port) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        *ip = k->lip;
        if (*ip == 0 && (k->rip != 0 || k->state == S_CONNECTED)) *ip = net_source_ip(k->rip);
        *port = k->lport;
        if (k->tcp >= 0 && (k->state == S_CONNECTING || k->state == S_CONNECTED)) *port = tcp_local_port(k->tcp);
        return 0;
    }
}

extern "C" c_int inet64_peer(c_int s, u32* ip, u16* port) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        if (k->type == INET64_STREAM && k->state != S_CONNECTED && k->state != S_DONE) return -107; // -ENOTCONN
        if (k->type == INET64_DGRAM && k->rport == 0) return -107;
        *ip = k->rip;
        *port = k->rport;
        return 0;
    }
}

extern "C" i64 inet64_sendto(c_int s, const c_void* buf, u64 n, u32 ip_in, u16 port_in) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        u32 ip = ip_in;
        u16 port = port_in;
        if (k->type != INET64_DGRAM) return -95;
        if (port == 0) {
            ip = k->rip;
            port = k->rport;
        }
        if (port == 0) return -89; // -EDESTADDRREQ
        if (n > u64(NET_UDP_MAX_PAYLOAD)) return -90; // -EMSGSIZE
        c_int e = udp_attach(k);
        if (e != 0) return i64(e);
        if (net_is_local(ip) == 0 && inet64_card_up() == 0) return -101;

        const u8* data = ptr_cast::<const u8*>(buf);
        u32 len = u32(n);
        c_int r = net_send_udp(ip, k->lport, port, data, len);
        if (r == -2) {
            // The next hop's MAC is being asked for. The answer from QEMU's
            // network comes back in microseconds, so wait for it here - a
            // bounded number of polls - rather than drop the datagram.
            for (c_int i = 0; i < 200000 && r == -2; i++) {
                net_poll();
                if (i % 20000 == 19999) r = net_send_udp(ip, k->lport, port, data, len);
            }
            if (r == -2) r = net_send_udp(ip, k->lport, port, data, len);
        }
        if (r < 0 && r != -2) return -105;
        inet64_poll();
        return bitcast::<i64>(n);
    }
}

extern "C" c_int inet64_dgram_ready(c_int s) {
    unsafe {
        if (inet64_valid(s) == 0) return 0;
        isock_t* k = sock(s);
        return k->type == INET64_DGRAM && k->udp_bound != 0 && net_udp_pending(k->lport) != 0 ? 1 : 0;
    }
}

extern "C" i64 inet64_recvfrom(c_int s, c_void* buf, u64 n_in, c_int peek, u32* ip, u16* port) {
    unsafe {
        if (inet64_valid(s) == 0) return -9;
        isock_t* k = sock(s);
        if (k->type != INET64_DGRAM) return -95;
        if (k->udp_bound == 0) return -11;
        inet64_poll();
        // `peek` is unused: net.c's queue cannot be looked at without
        // taking.
        if (net_udp_recv(k->lport, &mut recv_dgram) == 0) return -11;
        u64 n = n_in;
        if (n > u64(recv_dgram.len)) n = u64(recv_dgram.len);
        kmemcpy(buf, ptr_cast::<const c_void*>(&recv_dgram.data[0]), usize(n));
        if (ip != null) *ip = recv_dgram.src_ip;
        if (port != null) *port = recv_dgram.src_port;
        return bitcast::<i64>(n);
    }
}

extern "C" c_int inet64_sockets_open() {
    unsafe {
        c_int n = 0;
        for (c_int i = 0; i < sock_hwm; i++) {
            if (sock(i)->state != S_FREE) n++;
        }
        return n;
    }
}

// --- what Linux tells a program about its interfaces ---
//
// Wine's nsiproxy.sys builds the Windows adapter table from these.

// Index 1 is lo, 2 is eth0 (when the card is up); 0 for neither.
unsafe c_int if_by_name(const c_char* name) {
    if (kstrcmp(name, c"lo") == 0) return 1;
    if (inet64_card_up() != 0 && kstrcmp(name, c"eth0") == 0) return 2;
    return 0;
}

unsafe void put_sin(u8* sa, u32 ip) {
    kmemset(ptr_cast::<c_void*>(sa), 0, 16);
    sa[0] = 2; // AF_INET
    sa[4] = truncate::<u8>(ip >> 24);
    sa[5] = truncate::<u8>(ip >> 16);
    sa[6] = truncate::<u8>(ip >> 8);
    sa[7] = truncate::<u8>(ip);
}

unsafe void put_u16(u8* p, u16 v) { *ptr_cast::<u16*>(p) = v; }
unsafe void put_int(u8* p, c_int v) { *ptr_cast::<c_int*>(p) = v; }

// One ifreq ioctl. `ifr` is the caller's struct ifreq, already checked to
// be 40 bytes of writable memory: the name, then a 24-byte union.
extern "C" c_int inet64_ifreq(u64 cmd, u8* ifr) {
    unsafe {
        c_char[16] name = {};
        u8* u = &mut ifr[16];
        c_char* ifr_name = ptr_cast::<c_char*>(ifr);

        if (cmd == 0x8910) { // SIOCGIFNAME
            c_int want = *ptr_cast::<const c_int*>(u);
            if (want == 1) kstrlcpy(ifr_name, c"lo", 16);
            else if (want == 2 && inet64_card_up() != 0) kstrlcpy(ifr_name, c"eth0", 16);
            else return -19; // -ENODEV
            return 0;
        }

        kmemcpy(ptr_cast::<c_void*>(&mut name[0]), ptr_cast::<const c_void*>(ifr), 16);
        name[15] = 0;
        c_int idx = if_by_name(&name[0]);
        if (idx == 0) return -19;

        switch (cmd) {
        case 0x8913: // SIOCGIFFLAGS
            // IFF_UP|IFF_RUNNING, and LOOPBACK or BROADCAST|MULTICAST
            put_u16(u, idx == 1 ? 0x1 | 0x8 | 0x40 : 0x1 | 0x2 | 0x40 | 0x1000);
            return 0;
        case 0x8927: // SIOCGIFHWADDR
            kmemset(ptr_cast::<c_void*>(u), 0, 16);
            put_u16(u, idx == 1 ? 772 : 1); // ARPHRD_LOOPBACK/ETHER
            if (idx == 2) kmemcpy(ptr_cast::<c_void*>(&mut u[2]), ptr_cast::<const c_void*>(inet64_mac()), 6);
            return 0;
        case 0x8921: // SIOCGIFMTU
            put_int(u, idx == 1 ? 65536 : 1500);
            return 0;
        case 0x8933: // SIOCGIFINDEX
            put_int(u, idx);
            return 0;
        case 0x8915: // SIOCGIFADDR
            put_sin(u, idx == 1 ? 0x7F000001 : inet64_ip());
            return 0;
        case 0x891B: // SIOCGIFNETMASK
            put_sin(u, idx == 1 ? 0xFF000000 : inet64_netmask());
            return 0;
        case 0x8919: // SIOCGIFBRDADDR
            put_sin(u, idx == 1 ? 0 : (inet64_ip() | ~inet64_netmask()));
            return 0;
        case 0x8B01: // SIOCGIWNAME
            return -95; // -EOPNOTSUPP: not a wireless card
        default:
            return -25; // -ENOTTY
        }
    }
}

// SIOCGIFCONF: an ifreq with its address for each interface, into the
// caller's buffer. Returns the bytes used.
extern "C" c_int inet64_ifconf(u8* buf, c_int len) {
    unsafe {
        c_int used = 0;
        c_int count = inet64_card_up() != 0 ? 2 : 1;
        for (c_int idx = 1; idx <= count; idx++) {
            if (used + 40 > len) break;
            u8* rec = &mut buf[usize(used)];
            kmemset(ptr_cast::<c_void*>(rec), 0, 40);
            kstrlcpy(ptr_cast::<c_char*>(rec), idx == 1 ? c"lo" : c"eth0", 16);
            put_sin(&mut rec[16], idx == 1 ? 0x7F000001 : inet64_ip());
            used += 40;
        }
        return used;
    }
}

// The /proc writers: each appends at `o` and returns the new end.
unsafe usize put_str(c_char* out, usize o, const c_char* s) {
    usize at = o;
    usize i = 0;
    while (s[i] != 0) {
        out[at] = s[i];
        at++;
        i++;
    }
    return at;
}

unsafe usize put_ch(c_char* out, usize o, c_char c) {
    out[o] = c;
    return o + 1;
}

unsafe usize put_u(c_char* out, usize o, u64 v_in) {
    c_char[24] t = {};
    usize n = 0;
    u64 v = v_in;
    while (true) {
        t[n] = c_char(48 + v % 10);
        n++;
        v /= 10;
        if (v == 0) break;
    }
    usize at = o;
    while (n > 0) {
        n--;
        out[at] = t[n];
        at++;
    }
    return at;
}

// An address as /proc/net/route prints it: the network-order bytes read
// as a little-endian word, in hex. 10.0.2.2 is 0202000A.
unsafe usize put_route_hex(c_char* out, usize o, u32 ip) {
    const c_char* hex = c"0123456789ABCDEF";
    u32 le = ((ip & 0xFF) << 24) | ((ip & 0xFF00) << 8) | ((ip >> 8) & 0xFF00) | (ip >> 24);
    usize at = o;
    for (u32 i = 0; i < 8; i++) {
        u32 sh = 28 - 4 * i;
        out[at] = hex[usize((le >> sh) & 15)];
        at++;
    }
    return at;
}

extern "C" c_int inet64_proc_route(c_char* out) {
    unsafe {
        usize o = 0;
        const net_config_t* c = net_config();
        o = put_str(out, o, c"Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n");
        if (inet64_card_up() != 0) {
            if (c->gateway != 0) {
                o = put_str(out, o, c"eth0\t00000000\t");
                o = put_route_hex(out, o, c->gateway);
                o = put_str(out, o, c"\t0003\t0\t0\t0\t00000000\t0\t0\t0\n");
            }
            o = put_str(out, o, c"eth0\t");
            o = put_route_hex(out, o, c->ip & c->netmask);
            o = put_str(out, o, c"\t00000000\t0001\t0\t0\t0\t");
            o = put_route_hex(out, o, c->netmask);
            o = put_str(out, o, c"\t0\t0\t0\n");
        }
        return c_int(o);
    }
}

extern "C" c_int inet64_proc_dev(c_char* out) {
    unsafe {
        usize o = 0;
        c_char sp = c_char(32);
        o = put_str(out, o, c"Inter-|   Receive                                                |  Transmit\n face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs colls carrier compressed\n");
        o = put_str(out, o, c"    lo: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n");
        if (inet64_card_up() != 0) {
            const netdev_t* d = netdev_get();
            o = put_str(out, o, c"  eth0: ");
            o = put_u(out, o, u64(d->rx_bytes));
            o = put_ch(out, o, sp);
            o = put_u(out, o, u64(d->rx_packets));
            o = put_ch(out, o, sp);
            o = put_u(out, o, u64(d->rx_errors));
            o = put_ch(out, o, sp);
            o = put_u(out, o, u64(d->rx_dropped));
            o = put_str(out, o, c" 0 0 0 0 ");
            o = put_u(out, o, u64(d->tx_bytes));
            o = put_ch(out, o, sp);
            o = put_u(out, o, u64(d->tx_packets));
            o = put_ch(out, o, sp);
            o = put_u(out, o, u64(d->tx_errors));
            o = put_str(out, o, c" 0 0 0 0 0\n");
        }
        return c_int(o);
    }
}

const c_char* state_name(c_int st) {
    switch (st) {
    case S_FREE: return c"free";
    case S_NEW: return c"new";
    case S_LISTEN: return c"listen";
    case S_CONNECTING: return c"connecting";
    case S_CONNECTED: return c"connected";
    default: return c"done";
    }
}

// Every socket at the deadline: what state the socket layer thinks it is
// in, what TCP thinks, and how much is waiting in its pipes.
extern "C" void inet64_report() {
    unsafe {
        c_int n = 0;
        for (c_int i = 0; i < sock_hwm; i++) {
            isock_t* k = sock(i);
            if (k->state == S_FREE) continue;
            n++;
            serial64_puts(c"NOVARIS64: [inet] sock ");
            putdec_int(i);
            serial64_puts(k->type == INET64_DGRAM ? c" udp " : c" tcp ");
            serial64_puts(state_name(k->state));
            serial64_puts(c" refs ");
            putdec_int(k->refs);
            serial64_puts(c" lport ");
            serial64_putdec(u64(k->lport));
            serial64_puts(c" peer ");
            say_ip(k->rip);
            serial64_putc(c_char(58)); // ':'
            serial64_putdec(u64(k->rport));
            if (k->tcp >= 0) {
                serial64_puts(c" tcpstate ");
                putdec_int(tcp_state(k->tcp));
                serial64_puts(c" idle ");
                putdec_int(tcp_tx_idle(k->tcp));
                serial64_puts(c" recvq ");
                serial64_putdec(u64(tcp_recv_ready(k->tcp)));
            }
            if (k->rx >= 0) {
                serial64_puts(c" rx ");
                serial64_putdec(pipe64_available(k->rx));
                serial64_puts(c"/r");
                putdec_int(pipe64_readers(k->rx));
                serial64_puts(c" tx ");
                serial64_putdec(pipe64_available(k->tx));
                serial64_puts(c"/w");
                putdec_int(pipe64_writers(k->tx));
            }
            if (k->err != 0) {
                serial64_puts(c" err ");
                putdec_int(k->err);
            }
            if (k->type == INET64_STREAM) {
                serial64_puts(c" out ");
                serial64_putdec(k->bytes_out);
                serial64_puts(c" in ");
                serial64_putdec(k->bytes_in);
                serial64_puts(c" polls ");
                serial64_putdec(u64(k->polls));
                serial64_puts(c" wantout ");
                serial64_putdec(u64(k->polls_out_wanted));
                serial64_puts(c" gaveout ");
                serial64_putdec(u64(k->polls_out_given));
                serial64_puts(c" lastpid ");
                putdec_int(k->last_poll_pid);
            }
            serial64_putc(c_char(10));
        }
        serial64_puts(c"NOVARIS64: [inet] ");
        putdec_int(n);
        serial64_puts(c" sockets; frames in ");
        serial64_putdec(u64(net_stats()->rx_frames));
        serial64_puts(c" out ");
        serial64_putdec(u64(net_stats()->tx_frames));
        serial64_puts(c", tcp retransmits ");
        serial64_putdec(u64(tcp_retransmits()));
        serial64_puts(c", arp entries ");
        serial64_putdec(u64(net_arp_entries()));
        serial64_putc(c_char(10));
    }
}

extern "C" void inet64_note_poll(c_int s, c_int pid, c_int want_out, c_int gave_out) {
    unsafe {
        if (inet64_valid(s) == 0) return;
        isock_t* k = sock(s);
        k->polls = k->polls +% 1;
        k->last_poll_pid = pid;
        if (want_out != 0) k->polls_out_wanted = k->polls_out_wanted +% 1;
        if (gave_out != 0) k->polls_out_given = k->polls_out_given +% 1;
    }
}

// A TCP connection that has been established for `ticks` without a byte
// either way: the shape of a page load whose request never left. Says so
// once, which lets a run that is stuck end now.
extern "C" c_int inet64_stalled(u64 ticks) {
    unsafe {
        u64 now = clock64_ticks();
        if (stalled_said) return 0;
        for (c_int i = 0; i < sock_hwm; i++) {
            isock_t* k = sock(i);
            if (k->state != S_CONNECTED || k->type != INET64_STREAM) continue;
            if (k->bytes_out != 0 || k->bytes_in != 0) continue;
            if (now -% k->connected_at < ticks) continue;
            stalled_said = true;
            serial64_puts(c"NOVARIS64: [inet] sock ");
            putdec_int(i);
            serial64_puts(c" has been connected to ");
            say_ip(k->rip);
            serial64_putc(c_char(58)); // ':'
            serial64_putdec(u64(k->rport));
            serial64_puts(c" with nothing sent or received - ending the run\n");
            return 1;
        }
        return 0;
    }
}

// A TCP socket with a peer that is not this machine.
extern "C" c_int inet64_watched(c_int s) {
    unsafe {
        if (inet64_valid(s) == 0) return 0;
        isock_t* k = sock(s);
        return k->type == INET64_STREAM && k->rport != 0 && net_is_local(k->rip) == 0 ? 1 : 0;
    }
}
