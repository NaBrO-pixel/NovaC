// tcp.nc - NovarisOS kernel/tcp.c ported to NovaC: enough of TCP to fetch
// a file. The same symbols and behaviour as the C file (include/tcp.h);
// the design notes, which are long and worth reading, are in the C
// original.
//
// Port notes:
// - Sequence numbers and tick counts wrap, and the C relies on it: every
//   addition or subtraction on them is `+%`/`-%`. seq_lt/seq_le look at
//   the sign of the difference through bitcast::<i32>, as the C's
//   (int32_t) cast does.
// - The -D sizes from include/tcp.h and the file (TCP_MAX_CONNECTIONS,
//   TCP_SEND_BUFFER, TCP_RECV_BUFFER, TCP_MAX_LISTEN, TCP_OOO_SLOTS) are
//   @config constexprs (D-050); Makefile.amd64 sets several of them.
// - tcp_state_t is a C enum and therefore an int at the boundary: the
//   states are c_int constants, and tcp_state returns c_int.
// - tcp_receive is handed to net_register_tcp as a C function pointer
//   (D-049), so it is an `extern "C"` function. That makes it a global
//   symbol where the C one was static; nothing else defines the name.
// - Function-local statics become module statics, and the struct
//   holding out-of-order segments, anonymous in C, is named.
@mode(kernel) module tcp;

// include/tcp.h
@config constexpr u32 TCP_MAX_CONNECTIONS = 4;
@config constexpr u32 TCP_SEND_BUFFER = 16384;
@config constexpr u32 TCP_RECV_BUFFER = 65536;
constexpr u32 TCP_MSS = 1460;

constexpr c_int TCP_CLOSED = 0;
constexpr c_int TCP_LISTEN = 1;
constexpr c_int TCP_SYN_SENT = 2;
constexpr c_int TCP_SYN_RECEIVED = 3;
constexpr c_int TCP_ESTABLISHED = 4;
constexpr c_int TCP_FIN_WAIT_1 = 5;
constexpr c_int TCP_FIN_WAIT_2 = 6;
constexpr c_int TCP_CLOSING = 7;
constexpr c_int TCP_TIME_WAIT = 8;
constexpr c_int TCP_CLOSE_WAIT = 9;
constexpr c_int TCP_LAST_ACK = 10;

// include/net.h
constexpr u8 IP_PROTO_TCP = 6;
struct net_config_t {
    u32 ip;
    u32 netmask;
    u32 gateway;
    u32 dns;
    c_int configured;
}
u16 htons(u16 v) { return (v << 8) | (v >> 8); }
u16 ntohs(u16 v) { return htons(v); }
u32 htonl(u32 v) {
    return ((v & 0x000000FF) << 24) | ((v & 0x0000FF00) << 8) | ((v & 0x00FF0000) >> 8) | ((v & 0xFF000000) >> 24);
}
u32 ntohl(u32 v) { return htonl(v); }

extern "C" {
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    u32 pit_get_ticks();
    u16 net_checksum(const c_void* data, u32 len, u32 initial);
    c_int net_send_ip(u32 dest_ip, u8 protocol, const u8* payload, u32 len);
    u32 net_source_ip(u32 dest_ip);
    c_int net_is_local(u32 ip);
    const net_config_t* net_config();
    void net_poll();
    void net_register_tcp(@callconv(c) void fn(u32, u32, const u8*, u32) f);
}

@packed struct tcp_header_t {
    u16 src_port;
    u16 dest_port;
    u32 seq;
    u32 ack;
    u8 data_offset; // high nibble: header length in dwords
    u8 flags;
    u16 window;
    u16 checksum;
    u16 urgent;
}
constexpr u32 TCP_HDR = 20; // sizeof(tcp_header_t)

constexpr u8 TCP_FIN = 0x01;
constexpr u8 TCP_SYN = 0x02;
constexpr u8 TCP_RST = 0x04;
constexpr u8 TCP_PSH = 0x08;
constexpr u8 TCP_ACK = 0x10;

// Retransmission: one second, doubling, five attempts.
constexpr u32 RTO_INITIAL_TICKS = 100;
constexpr u32 RTO_MAX_TRIES = 5;

@config constexpr u32 TCP_OOO_SLOTS = 4;

struct ooo_slot_t {
    c_int used;
    u32 seq;
    u32 len;
    u8[TCP_MSS] data;
}

struct tcp_conn_t {
    c_int in_use;
    c_int state;
    u32 remote_ip;
    u16 remote_port;
    u16 local_port;
    u32 snd_next;    // next sequence number to send
    u32 snd_max;     // the highest sequence number ever sent
    u32 snd_unacked; // oldest byte not yet acknowledged
    u32 rcv_next;    // next sequence number expected
    // The one SYN or FIN in flight, kept so it can be retransmitted.
    u8[TCP_MSS] pending;
    u32 pending_len;
    u8 pending_flags;
    u32 pending_seq;
    u32 rto_deadline;
    u32 rto_ticks;
    u32 tries;
    u8[TCP_RECV_BUFFER] recv;
    u32 recv_head;
    u32 recv_tail;
    // The send ring: byte s is sndbuf[(snd_head + s - snd_unacked) % TCP_SEND_BUFFER].
    u8[TCP_SEND_BUFFER] sndbuf;
    u32 snd_head;
    u32 snd_len;
    u32 snd_wnd;
    u32 data_rto_deadline; // 0: no data timer running
    u32 data_rto_ticks;
    u32 data_tries;
    c_int fin_queued;     // tcp_close with data still queued
    c_int output_pending; // the receive path saw room open
    // Congestion control, Reno's shape.
    u32 cwnd;
    u32 ssthresh;
    u32 dupacks;
    u32 recover; // snd_next when fast recovery began
    c_int in_recovery;
    // Segments that arrived ahead of a gap.
    ooo_slot_t[TCP_OOO_SLOTS] ooo;
    u32 ooo_fin_seq;  // a FIN seen ahead of the data before it
    u32 dupacks_owed; // one per segment that arrived past a gap
    c_int ooo_fin;
    c_int peer_finished;
    c_int ack_pending;
    c_int accepted; // passive opens: handed out by tcp_accept already
    u32 last_advertised; // the window in the last ACK we sent
    u32 time_wait_until;
}

static tcp_conn_t[TCP_MAX_CONNECTIONS] conns = {};
static u16 next_port = 49152;

@config constexpr u32 TCP_MAX_LISTEN = 4;
static u16[TCP_MAX_LISTEN] listening = {};
static u32 bytes_received = 0;
static u32 retransmits = 0;

// Diagnostics: is the loop that acknowledges running, and do its ACKs leave?
static u32 tick_calls = 0;
static u32 ack_ok = 0;
static u32 ack_failed = 0;

static u32 ooo_held = 0;
static u32 fast_retransmits = 0;
static u32 closed_by_reset = 0;
static u32 closed_by_retries = 0;
static u32 closed_by_data_retries = 0;

// --- sequence arithmetic ---
bool seq_le(u32 a, u32 b) { return bitcast::<i32>(a -% b) <= 0; }
bool seq_lt(u32 a, u32 b) { return bitcast::<i32>(a -% b) < 0; }

u32 min_u32(u32 a, u32 b) { return a < b ? a : b; }

// --- the receive ring ---
unsafe u32 recv_free(const tcp_conn_t* c) {
    return TCP_RECV_BUFFER - 1 - ((c->recv_head -% c->recv_tail) % TCP_RECV_BUFFER);
}

unsafe void recv_push(tcp_conn_t* c, const u8* data, u32 len) {
    for (u32 i = 0; i < len; i++) {
        u32 next = (c->recv_head + 1) % TCP_RECV_BUFFER;
        if (next == c->recv_tail) return; // full: the window lied
        c->recv[usize(c->recv_head)] = data[usize(i)];
        c->recv_head = next;
    }
}

// --- sending ---
// The checksum covers a pseudo header of addresses, protocol and length.
unsafe u16 segment_checksum(u32 src_ip, u32 dest_ip, const u8* segment, u32 len) {
    u32 sum = 0;
    sum +%= (src_ip >> 16) & 0xFFFF;
    sum +%= src_ip & 0xFFFF;
    sum +%= (dest_ip >> 16) & 0xFFFF;
    sum +%= dest_ip & 0xFFFF;
    sum +%= u32(IP_PROTO_TCP);
    sum +%= len;
    return net_checksum(ptr_cast::<const c_void*>(segment), len, sum);
}

static u8[TCP_HDR + TCP_MSS] out_segment = {};

unsafe c_int send_segment(tcp_conn_t* c, u8 flags, u32 seq, const u8* data, u32 len) {
    if (len > TCP_MSS) return -1;
    tcp_header_t* th = ptr_cast::<tcp_header_t*>(&mut out_segment);
    th->src_port = htons(c->local_port);
    th->dest_port = htons(c->remote_port);
    th->seq = htonl(seq);
    th->ack = htonl(c->rcv_next);
    th->data_offset = truncate::<u8>((TCP_HDR / 4) << 4);
    th->flags = flags;
    u32 window = recv_free(c);
    if (window > 65535) window = 65535;
    th->window = htons(truncate::<u16>(window));
    c->last_advertised = window;
    th->checksum = 0;
    th->urgent = 0;
    if (len != 0)
        kmemcpy(ptr_cast::<c_void*>(&mut out_segment[usize(TCP_HDR)]), ptr_cast::<const c_void*>(data), usize(len));
    u32 total = TCP_HDR + len;
    th->checksum = htons(segment_checksum(net_source_ip(c->remote_ip), c->remote_ip, &out_segment[0], total));
    return net_send_ip(c->remote_ip, IP_PROTO_TCP, &out_segment[0], total);
}

// Sends and remembers, so the tick can send it again.
unsafe c_int send_tracked(tcp_conn_t* c, u8 flags, const u8* data, u32 len) {
    c->pending_seq = c->snd_next;
    c->pending_flags = flags;
    c->pending_len = len;
    if (len != 0) kmemcpy(ptr_cast::<c_void*>(&mut c->pending), ptr_cast::<const c_void*>(data), usize(len));
    c_int r = send_segment(c, flags, c->pending_seq, data, len);
    // SYN and FIN each occupy one sequence number.
    c->snd_next +%= len;
    if ((flags & (TCP_SYN | TCP_FIN)) != 0) c->snd_next +%= 1;
    if (seq_lt(c->snd_max, c->snd_next)) c->snd_max = c->snd_next;
    c->rto_ticks = RTO_INITIAL_TICKS;
    c->rto_deadline = pit_get_ticks() +% c->rto_ticks;
    c->tries = 0;
    return r;
}

// Whether the acknowledgement actually left the machine.
unsafe bool send_ack(tcp_conn_t* c) {
    return send_segment(c, TCP_ACK, c->snd_next, null, 0) == 0;
}

static u8[TCP_HDR] reset_segment = {};

unsafe void send_reset(u32 dest_ip, u16 dest_port, u16 src_port, u32 seq) {
    tcp_header_t* th = ptr_cast::<tcp_header_t*>(&mut reset_segment);
    kmemset(ptr_cast::<c_void*>(&mut reset_segment), 0, usize(TCP_HDR));
    th->src_port = htons(src_port);
    th->dest_port = htons(dest_port);
    th->seq = htonl(seq);
    th->data_offset = truncate::<u8>((TCP_HDR / 4) << 4);
    th->flags = TCP_RST;
    th->checksum = htons(segment_checksum(net_source_ip(dest_ip), dest_ip, &reset_segment[0], TCP_HDR));
    net_send_ip(dest_ip, IP_PROTO_TCP, &reset_segment[0], TCP_HDR);
}

// --- receiving ---
unsafe tcp_conn_t* find_conn(u32 remote_ip, u16 remote_port, u16 local_port) {
    for (usize i = 0; i < usize(TCP_MAX_CONNECTIONS); i++) {
        tcp_conn_t* c = &mut conns[i];
        if (c->in_use == 0) continue;
        if (c->remote_ip == remote_ip && c->remote_port == remote_port && c->local_port == local_port) return c;
    }
    return null;
}

unsafe bool is_listening(u16 port) {
    for (usize i = 0; i < usize(TCP_MAX_LISTEN); i++)
        if (listening[i] == port) return true;
    return false;
}

unsafe void zero_conn(tcp_conn_t* c) {
    kmemset(ptr_cast::<c_void*>(c), 0, sizeof(tcp_conn_t));
}

// A SYN for a listening port: take a slot, answer SYN+ACK, and leave it
// half-open until the client's ACK completes it.
unsafe tcp_conn_t* accept_syn(u32 src_ip, u16 src_port, u16 dest_port, u32 their_seq) {
    for (usize i = 0; i < usize(TCP_MAX_CONNECTIONS); i++) {
        tcp_conn_t* c = &mut conns[i];
        if (c->in_use != 0) continue;
        zero_conn(c);
        c->in_use = 1;
        c->state = TCP_SYN_RECEIVED;
        c->remote_ip = src_ip;
        c->remote_port = src_port;
        c->local_port = dest_port;
        c->rcv_next = their_seq +% 1; // the SYN takes one
        c->snd_wnd = TCP_MSS;         // until the handshake's ACK says
        c->snd_next = 0x4E560000 +% pit_get_ticks() *% 64;
        c->snd_unacked = c->snd_next;
        c->snd_max = c->snd_next;
        send_tracked(c, TCP_SYN | TCP_ACK, null, 0);
        return c;
    }
    return null;
}

// --- reassembly ---
unsafe void ooo_store(tcp_conn_t* c, u32 seq, const u8* data, u32 len) {
    usize free_slot = usize(TCP_OOO_SLOTS); // none
    for (usize i = 0; i < usize(TCP_OOO_SLOTS); i++) {
        if (c->ooo[i].used == 0) {
            if (free_slot == usize(TCP_OOO_SLOTS)) free_slot = i;
            continue;
        }
        if (c->ooo[i].seq == seq) return; // have it already
    }
    if (free_slot == usize(TCP_OOO_SLOTS)) return; // full: dropped, and resent later
    ooo_slot_t* s = &mut c->ooo[free_slot];
    s->used = 1;
    s->seq = seq;
    s->len = len;
    kmemcpy(ptr_cast::<c_void*>(&mut s->data), ptr_cast::<const c_void*>(data), usize(len));
    ooo_held +%= 1;
}

// Moves into the receive ring whatever the last in-order segment made
// contiguous, and forgets what is now behind.
unsafe void ooo_drain(tcp_conn_t* c) {
    bool progress = true;
    while (progress) {
        progress = false;
        for (usize i = 0; i < usize(TCP_OOO_SLOTS); i++) {
            ooo_slot_t* s = &mut c->ooo[i];
            if (s->used == 0) continue;
            u32 end = s->seq +% s->len;
            if (seq_le(end, c->rcv_next)) {
                s->used = 0;
                continue;
            }
            if (seq_lt(c->rcv_next, s->seq)) continue; // still a gap
            u32 skip = c->rcv_next -% s->seq;
            u32 take = s->len -% skip;
            if (take > recv_free(c)) continue; // no room yet
            recv_push(c, &s->data[usize(skip)], take);
            c->rcv_next +%= take;
            bytes_received +%= take;
            s->used = 0;
            progress = true;
        }
    }
}

// --- congestion control ---
unsafe u32 flight(const tcp_conn_t* c) { return c->snd_next -% c->snd_unacked; }

unsafe void cc_init(tcp_conn_t* c) {
    c->cwnd = 4 * TCP_MSS; // RFC 3390's initial window
    c->ssthresh = 0xFFFFFFFF;
    c->dupacks = 0;
    c->in_recovery = 0;
}

static u8[TCP_MSS] retransmit_seg = {};

// The oldest unacknowledged segment, sent again without moving snd_next.
unsafe void retransmit_first(tcp_conn_t* c) {
    u32 n = min_u32(flight(c), c->snd_len);
    if (n > TCP_MSS) n = TCP_MSS;
    if (n == 0) return;
    for (u32 i = 0; i < n; i++)
        retransmit_seg[usize(i)] = c->sndbuf[usize((c->snd_head +% i) % TCP_SEND_BUFFER)];
    send_segment(c, TCP_ACK | TCP_PSH, c->snd_unacked, &retransmit_seg[0], n);
    retransmits +%= 1;
}

// Every ACK: `data` bytes newly acknowledged, `seg_len` the bytes the
// segment itself carried, `wnd` the window it advertised.
unsafe void cc_on_ack(tcp_conn_t* c, u32 ack, u32 data, u32 seg_len, u32 wnd) {
    if (c->cwnd == 0) cc_init(c);
    if (data == 0) {
        // A duplicate: nothing new acknowledged, no data of its own, the
        // window unchanged, and something still in flight.
        if (ack == c->snd_unacked && seg_len == 0 && wnd == c->snd_wnd && flight(c) != 0 && c->snd_len != 0) {
            c->dupacks +%= 1;
            if (c->dupacks == 3 && c->in_recovery == 0) {
                // Fast retransmit: resend the segment at snd_unacked alone, now.
                u32 half = flight(c) / 2;
                c->ssthresh = half > 2 * TCP_MSS ? half : 2 * TCP_MSS;
                c->cwnd = c->ssthresh +% 3 * TCP_MSS;
                c->recover = c->snd_next;
                c->in_recovery = 1;
                retransmit_first(c);
                fast_retransmits +%= 1;
            } else if (c->in_recovery != 0) {
                c->cwnd +%= TCP_MSS; // each one is a segment that left
            }
        }
        return;
    }
    c->dupacks = 0;
    if (c->in_recovery != 0) {
        if (seq_le(c->recover, ack)) { // all of it recovered
            c->in_recovery = 0;
            c->cwnd = c->ssthresh;
        } else {
            retransmit_first(c); // the next hole
        }
        return;
    }
    if (c->cwnd < c->ssthresh) {
        c->cwnd +%= min_u32(data, TCP_MSS); // slow start
    } else {
        u32 inc = TCP_MSS * TCP_MSS / c->cwnd; // avoidance
        c->cwnd +%= inc != 0 ? inc : 1;
    }
    if (c->cwnd > TCP_SEND_BUFFER) c->cwnd = TCP_SEND_BUFFER;
}

unsafe void cc_on_timeout(tcp_conn_t* c) {
    u32 half = flight(c) / 2;
    if (c->cwnd == 0) cc_init(c);
    c->ssthresh = half > 2 * TCP_MSS ? half : 2 * TCP_MSS;
    c->cwnd = TCP_MSS;
    c->dupacks = 0;
    c->in_recovery = 0;
}

extern "C" void tcp_receive(u32 src_ip, u32 dest_ip, const u8* seg, u32 len) {
    if (len < TCP_HDR) return;
    unsafe {
        const tcp_header_t* th = ptr_cast::<const tcp_header_t*>(seg);
        u32 hdr_len = u32(th->data_offset >> 4) * 4;
        if (hdr_len < TCP_HDR || hdr_len > len) return;
        // The checksum is mandatory.
        if (segment_checksum(src_ip, dest_ip, seg, len) != 0) return;
        u16 src_port = ntohs(th->src_port);
        u16 dest_port = ntohs(th->dest_port);
        u8 flags = th->flags;

        tcp_conn_t* c = find_conn(src_ip, src_port, dest_port);
        if (c == null) {
            // A SYN for a listening port is a connection being opened to us.
            if ((flags & (TCP_SYN | TCP_ACK)) == TCP_SYN && is_listening(dest_port)) {
                if (accept_syn(src_ip, src_port, dest_port, ntohl(th->seq)) != null) return;
                // No slot free: reset rather than drop.
            }
            if ((flags & TCP_RST) == 0) send_reset(src_ip, src_port, dest_port, ntohl(th->ack));
            return;
        }

        u32 seq = ntohl(th->seq);
        u32 ack = ntohl(th->ack);
        const u8* data = seg + usize(hdr_len);
        u32 data_len = len - hdr_len;

        if ((flags & TCP_RST) != 0) {
            closed_by_reset +%= 1;
            c->state = TCP_CLOSED;
            return;
        }

        // An acknowledgement of what is in flight retires it.
        if ((flags & TCP_ACK) != 0 && seq_le(c->snd_unacked, ack) && seq_le(ack, c->snd_max)) {
            if (seq_lt(c->snd_next, ack)) c->snd_next = ack;
            u32 delta = ack -% c->snd_unacked;
            u32 acked = min_u32(delta, c->snd_len);
            cc_on_ack(c, ack, acked, data_len, u32(ntohs(th->window)));
            if (acked != 0) {
                c->snd_head = (c->snd_head + acked) % TCP_SEND_BUFFER;
                c->snd_len -= acked;
                c->data_tries = 0;
                c->data_rto_ticks = RTO_INITIAL_TICKS;
                // Progress restarts the timer; nothing left in flight stops it.
                c->data_rto_deadline = ack != c->snd_next && c->snd_len != 0 ? pit_get_ticks() +% c->data_rto_ticks : 0;
            }
            c->snd_wnd = u32(ntohs(th->window));
            c->output_pending = 1;
            c->snd_unacked = ack;
            u32 ctl = (c->pending_flags & (TCP_SYN | TCP_FIN)) != 0 ? 1 : 0;
            if (seq_le(c->pending_seq +% c->pending_len +% ctl, ack)) {
                c->pending_len = 0;
                c->pending_flags = 0;
            }
        }

        switch (c->state) {
        case TCP_SYN_RECEIVED:
            // The third segment of the handshake.
            if ((flags & TCP_ACK) != 0) {
                c->state = TCP_ESTABLISHED;
                c->pending_len = 0;
                c->pending_flags = 0;
            }
            return;
        case TCP_SYN_SENT:
            if ((flags & (TCP_SYN | TCP_ACK)) == (TCP_SYN | TCP_ACK)) {
                c->rcv_next = seq +% 1;
                c->state = TCP_ESTABLISHED;
                c->ack_pending = 1;
            }
            return;
        case TCP_ESTABLISHED, TCP_FIN_WAIT_1, TCP_FIN_WAIT_2:
            break;
        case TCP_LAST_ACK:
            if ((flags & TCP_ACK) != 0) c->state = TCP_CLOSED;
            return;
        default:
            return;
        }

        if (data_len != 0) {
            // All of the segment or none of it.
            if (seq == c->rcv_next && data_len <= recv_free(c)) {
                recv_push(c, data, data_len);
                c->rcv_next +%= data_len;
                bytes_received +%= data_len;
                ooo_drain(c);
            } else if (seq_lt(c->rcv_next, seq) && data_len <= TCP_MSS && seq_lt(seq -% c->rcv_next, recv_free(c))) {
                // Ahead of a gap and inside the window: keep it.
                ooo_store(c, seq, data, data_len);
                if (c->dupacks_owed < 8) c->dupacks_owed++;
                if ((flags & TCP_FIN) != 0) {
                    c->ooo_fin = 1;
                    c->ooo_fin_seq = seq +% data_len;
                }
            }
            // Acknowledged at once, in order or not.
            c->ack_pending = 1;
        }

        // The FIN counts only once everything before it has arrived.
        bool fin_now = false;
        if ((flags & TCP_FIN) != 0 && seq +% data_len == c->rcv_next) fin_now = true;
        if (c->ooo_fin != 0 && c->ooo_fin_seq == c->rcv_next) fin_now = true;
        if ((flags & TCP_FIN) != 0 && seq +% data_len +% 1 == c->rcv_next && c->peer_finished != 0)
            c->ack_pending = 1;
        if (fin_now && c->peer_finished == 0) {
            c->ooo_fin = 0;
            c->rcv_next +%= 1;
            c->peer_finished = 1;
            c->ack_pending = 1;
            if (c->state == TCP_ESTABLISHED) {
                c->state = TCP_CLOSE_WAIT;
            } else if (c->state == TCP_FIN_WAIT_1 || c->state == TCP_FIN_WAIT_2) {
                c->state = TCP_TIME_WAIT;
                c->time_wait_until = pit_get_ticks() +% 200; // two seconds, not two minutes
            }
        } else if ((flags & TCP_ACK) != 0 && c->state == TCP_FIN_WAIT_1 && seq_le(c->snd_next, ack)) {
            c->state = TCP_FIN_WAIT_2;
        }
    }
}

// --- sending what the ring holds ---
static u8[TCP_MSS] output_seg = {};

// Sends from snd_next while the peer's window has room. Stops, without
// moving snd_next, at the first segment that could not leave.
unsafe void tcp_output(tcp_conn_t* c) {
    bool sent = false;
    c->output_pending = 0;
    if (c->state != TCP_ESTABLISHED && c->state != TCP_CLOSE_WAIT) return;
    while (true) {
        u32 in_flight = c->snd_next -% c->snd_unacked;
        u32 wnd = min_u32(c->snd_wnd, TCP_SEND_BUFFER);
        if (c->cwnd != 0 && wnd > c->cwnd) wnd = c->cwnd;
        if (in_flight >= c->snd_len) break; // all of it is out
        u32 avail = c->snd_len - in_flight;
        u32 room = wnd > in_flight ? wnd - in_flight : 0;
        if (room == 0) break; // the window is full
        u32 n = min_u32(avail, room);
        if (n > TCP_MSS) n = TCP_MSS;
        for (u32 i = 0; i < n; i++)
            output_seg[usize(i)] = c->sndbuf[usize((c->snd_head +% in_flight +% i) % TCP_SEND_BUFFER)];
        if (send_segment(c, TCP_ACK | TCP_PSH, c->snd_next, &output_seg[0], n) != 0) break;
        c->snd_next +%= n;
        if (seq_lt(c->snd_max, c->snd_next)) c->snd_max = c->snd_next;
        c->ack_pending = 0; // every segment carries the ACK
        sent = true;
    }
    if (sent && c->data_rto_deadline == 0) {
        if (c->data_rto_ticks == 0) c->data_rto_ticks = RTO_INITIAL_TICKS;
        c->data_rto_deadline = pit_get_ticks() +% c->data_rto_ticks;
    }
}

// The FIN, once everything before it has been acknowledged.
unsafe void send_fin(tcp_conn_t* c) {
    c->fin_queued = 0;
    if (c->state == TCP_ESTABLISHED) {
        send_tracked(c, TCP_ACK | TCP_FIN, null, 0);
        c->state = TCP_FIN_WAIT_1;
    } else if (c->state == TCP_CLOSE_WAIT) {
        send_tracked(c, TCP_ACK | TCP_FIN, null, 0);
        c->state = TCP_LAST_ACK;
    }
}

// --- the public interface ---
extern "C" void tcp_init() {
    unsafe { net_register_tcp(tcp_receive); }
}

extern "C" c_int tcp_connect(u32 dest_ip, u16 dest_port) {
    unsafe {
        if (net_config()->configured == 0 && net_is_local(dest_ip) == 0) return -1;
        for (usize i = 0; i < usize(TCP_MAX_CONNECTIONS); i++) {
            tcp_conn_t* c = &mut conns[i];
            if (c->in_use != 0) continue;
            zero_conn(c);
            c->in_use = 1;
            c->state = TCP_SYN_SENT;
            c->remote_ip = dest_ip;
            c->remote_port = dest_port;
            c->local_port = next_port;
            next_port +%= 1;
            if (next_port < 49152) next_port = 49152;
            // An initial sequence number that is not zero.
            c->snd_next = 0x4E560000 +% pit_get_ticks() *% 64;
            c->snd_unacked = c->snd_next;
            c->snd_max = c->snd_next;
            c->snd_wnd = TCP_MSS; // until the SYN+ACK says
            // A failure here means ARP is resolving; the tick retransmits.
            send_tracked(c, TCP_SYN, null, 0);
            return c_int(i);
        }
    }
    return -2;
}

unsafe tcp_conn_t* handle_conn(c_int handle) {
    if (handle < 0 || u32(handle) >= TCP_MAX_CONNECTIONS) return null;
    tcp_conn_t* c = &mut conns[usize(handle)];
    return c->in_use != 0 ? c : null;
}

extern "C" c_int tcp_state(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        return c != null ? c->state : TCP_CLOSED;
    }
}

extern "C" c_int tcp_connect_wait(u32 dest_ip, u16 dest_port, u32 ticks) {
    c_int h = tcp_connect(dest_ip, dest_port);
    if (h < 0) return h;
    unsafe {
        u32 deadline = pit_get_ticks() +% ticks;
        while (pit_get_ticks() < deadline) {
            net_poll();
            c_int s = tcp_state(h);
            if (s == TCP_ESTABLISHED) return h;
            if (s == TCP_CLOSED) {
                tcp_close(h);
                return -3;
            }
            asm volatile ("hlt");
        }
    }
    tcp_close(h);
    return -4;
}

extern "C" c_int tcp_send(c_int handle, const u8* data, u32 len) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        // CLOSE_WAIT too: the peer has finished sending, not receiving.
        if (c == null || (c->state != TCP_ESTABLISHED && c->state != TCP_CLOSE_WAIT)) return -1;
        if (c->pending_flags != 0) return 0; // a SYN or FIN still in flight
        if (c->fin_queued != 0) return -1;   // closed for sending
        // Into the send ring, as much as fits; tcp_output decides what of
        // it the window lets go now.
        u32 take = min_u32(len, TCP_SEND_BUFFER - c->snd_len);
        for (u32 i = 0; i < take; i++)
            c->sndbuf[usize((c->snd_head + c->snd_len + i) % TCP_SEND_BUFFER)] = data[usize(i)];
        c->snd_len += take;
        tcp_output(c);
        return c_int(take);
    }
}

extern "C" c_int tcp_send_all(c_int handle, const u8* data, u32 len, u32 ticks) {
    u32 sent = 0;
    unsafe {
        u32 deadline = pit_get_ticks() +% ticks;
        while (sent < len && pit_get_ticks() < deadline) {
            c_int n = tcp_send(handle, data + usize(sent), len - sent);
            if (n < 0) return n;
            if (n == 0) {
                net_poll();
                asm volatile ("hlt");
                continue;
            }
            sent += u32(n);
        }
    }
    return c_int(sent);
}

extern "C" c_int tcp_recv(c_int handle, u8* out, u32 max) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        if (c == null) return -1;
        u32 n = 0;
        while (n < max && c->recv_tail != c->recv_head) {
            out[usize(n)] = c->recv[usize(c->recv_tail)];
            n++;
            c->recv_tail = (c->recv_tail + 1) % TCP_RECV_BUFFER;
        }
        // Draining the ring opens the window: the window update, one per
        // MSS freed.
        if (n != 0 && recv_free(c) >= c->last_advertised + TCP_MSS) c->ack_pending = 1;
        return c_int(n);
    }
}

extern "C" c_int tcp_eof(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        if (c == null) return 1;
        return c->peer_finished != 0 && c->recv_tail == c->recv_head ? 1 : 0;
    }
}

extern "C" c_int tcp_tx_idle(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        return c != null && c->pending_len == 0 && c->pending_flags == 0 && c->snd_len == 0 && c->fin_queued == 0 ? 1 : 0;
    }
}

extern "C" void tcp_close(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        if (c == null) return;
        // Data still to go: the FIN follows it, from the tick.
        if ((c->state == TCP_ESTABLISHED || c->state == TCP_CLOSE_WAIT) && (c->snd_len != 0 || c->pending_flags != 0)) {
            c->fin_queued = 1;
            return;
        }
        if (c->state == TCP_ESTABLISHED) {
            send_tracked(c, TCP_ACK | TCP_FIN, null, 0);
            c->state = TCP_FIN_WAIT_1;
        } else if (c->state == TCP_CLOSE_WAIT) {
            send_tracked(c, TCP_ACK | TCP_FIN, null, 0);
            c->state = TCP_LAST_ACK;
        } else {
            c->in_use = 0;
            c->state = TCP_CLOSED;
        }
    }
}

extern "C" void tcp_tick() {
    unsafe {
        u32 now = pit_get_ticks();
        tick_calls +%= 1;
        for (usize i = 0; i < usize(TCP_MAX_CONNECTIONS); i++) {
            tcp_conn_t* c = &mut conns[i];
            if (c->in_use == 0) continue;
            if (c->state == TCP_CLOSED || (c->state == TCP_TIME_WAIT && now >= c->time_wait_until)) {
                c->in_use = 0;
                continue;
            }
            // Acknowledgements are sent from here, not from the interrupt
            // handler, and the flag is cleared before the send (see the C).
            // First the duplicates owed for segments past a gap.
            while (c->dupacks_owed != 0) {
                if (!send_ack(c)) break;
                c->dupacks_owed--;
                c->ack_pending = 0;
            }
            if (c->ack_pending != 0) {
                c->ack_pending = 0;
                if (send_ack(c)) {
                    ack_ok +%= 1;
                } else {
                    c->ack_pending = 1; // not sent: ask again
                    ack_failed +%= 1;
                }
            }
            // The data timer: go back to the oldest unacknowledged byte, or
            // probe a shut window with one byte.
            if (c->snd_len != 0 && c->data_rto_deadline != 0 && now >= c->data_rto_deadline) {
                c->data_tries +%= 1;
                if (c->data_tries > RTO_MAX_TRIES) {
                    closed_by_data_retries +%= 1;
                    c->state = TCP_CLOSED;
                    continue;
                }
                retransmits +%= 1;
                cc_on_timeout(c);
                c->snd_next = c->snd_unacked;
                c->data_rto_ticks *%= 2;
                c->data_rto_deadline = 0;
                if (c->snd_wnd == 0) {
                    c->snd_wnd = 1;
                    tcp_output(c);
                    c->snd_wnd = 0;
                }
                c->output_pending = 1;
            }
            if (c->snd_len != 0 && c->snd_wnd == 0 && c->data_rto_deadline == 0 && c->snd_next == c->snd_unacked) {
                if (c->data_rto_ticks == 0) c->data_rto_ticks = RTO_INITIAL_TICKS;
                c->data_rto_deadline = now +% c->data_rto_ticks; // persist
            }
            if (c->output_pending != 0 || (c->snd_len != 0 && c->snd_next -% c->snd_unacked < c->snd_len))
                tcp_output(c);
            if (c->fin_queued != 0 && c->snd_len == 0 && c->pending_flags == 0) send_fin(c);

            if (c->pending_len == 0 && c->pending_flags == 0) continue;
            if (now < c->rto_deadline) continue;
            c->tries +%= 1;
            if (c->tries > RTO_MAX_TRIES) {
                closed_by_retries +%= 1;
                c->state = TCP_CLOSED;
                continue;
            }
            retransmits +%= 1;
            const u8* again = c->pending_len != 0 ? &c->pending[0] : null;
            send_segment(c, c->pending_flags, c->pending_seq, again, c->pending_len);
            c->rto_ticks *%= 2;
            c->rto_deadline = now +% c->rto_ticks;
        }
    }
}

extern "C" c_int tcp_listen(u16 port) {
    if (port == 0) return -1;
    unsafe {
        for (usize i = 0; i < usize(TCP_MAX_LISTEN); i++)
            if (listening[i] == port) return 0; // already
        for (usize i = 0; i < usize(TCP_MAX_LISTEN); i++) {
            if (listening[i] == 0) {
                listening[i] = port;
                return 0;
            }
        }
    }
    return -1;
}

extern "C" void tcp_unlisten(u16 port) {
    unsafe {
        for (usize i = 0; i < usize(TCP_MAX_LISTEN); i++)
            if (listening[i] == port) listening[i] = 0;
    }
}

extern "C" c_int tcp_accept(u16 port) {
    unsafe {
        for (usize i = 0; i < usize(TCP_MAX_CONNECTIONS); i++) {
            tcp_conn_t* c = &mut conns[i];
            if (c->in_use == 0 || c->accepted != 0) continue;
            if (c->local_port != port) continue;
            // ESTABLISHED only: a half-open connection is not one yet.
            if (c->state != TCP_ESTABLISHED) continue;
            c->accepted = 1;
            return c_int(i);
        }
    }
    return -1;
}

extern "C" c_int tcp_accept_ready(u16 port) {
    unsafe {
        for (usize i = 0; i < usize(TCP_MAX_CONNECTIONS); i++) {
            const tcp_conn_t* c = &conns[i];
            if (c->in_use != 0 && c->accepted == 0 && c->local_port == port && c->state == TCP_ESTABLISHED) return 1;
        }
    }
    return 0;
}

extern "C" u32 tcp_recv_ready(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        if (c == null) return 0;
        return (c->recv_head -% c->recv_tail) % TCP_RECV_BUFFER;
    }
}

extern "C" u32 tcp_peer_ip(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        return c != null ? c->remote_ip : 0;
    }
}

extern "C" u16 tcp_peer_port(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        return c != null ? c->remote_port : 0;
    }
}

extern "C" u16 tcp_local_port(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        return c != null ? c->local_port : 0;
    }
}

extern "C" u32 tcp_bytes_received() { unsafe { return bytes_received; } }
extern "C" u32 tcp_retransmits() { unsafe { return retransmits; } }
extern "C" u32 tcp_tick_calls() { unsafe { return tick_calls; } }
extern "C" u32 tcp_acks_sent() { unsafe { return ack_ok; } }
extern "C" u32 tcp_acks_failed() { unsafe { return ack_failed; } }

extern "C" u32 tcp_send_space(c_int handle) {
    unsafe {
        tcp_conn_t* c = handle_conn(handle);
        if (c == null || (c->state != TCP_ESTABLISHED && c->state != TCP_CLOSE_WAIT) || c->fin_queued != 0 || c->pending_flags != 0)
            return 0;
        return TCP_SEND_BUFFER - c->snd_len;
    }
}

extern "C" u32 tcp_ooo_held() { unsafe { return ooo_held; } }
extern "C" u32 tcp_fast_retransmits() { unsafe { return fast_retransmits; } }

// Why connections ended badly: a reset from the peer, or the SYN/FIN or
// the data retransmitted RTO_MAX_TRIES times without an answer.
extern "C" void tcp_bad_closes(u32* reset, u32* control, u32* data) {
    unsafe {
        *reset = closed_by_reset;
        *control = closed_by_retries;
        *data = closed_by_data_retries;
    }
}
