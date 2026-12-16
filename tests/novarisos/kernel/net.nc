// net.nc - NovarisOS kernel/net.c ported to NovaC: Ethernet, ARP, IPv4,
// ICMP and UDP, and the loopback. The same symbols and layouts as the C
// file (include/net.h, include/netdev.h); the design notes are in the C
// original.
//
// Port notes:
// - The build-time sizes (`#ifndef UDP_PORTS ...`, overridden with -D by
//   Makefile.amd64) are @config constexprs (D-050); `#if
//   NET_LOOPBACK_DELAY_TICKS` becomes an `if` on the constant.
// - TCP registers its input routine through a C function pointer (D-049).
//   C starts it NULL; here it starts as a function that drops the
//   segment, so the pointer is never null.
// - netdev_t's `send` callback may be NULL in C, so the struct holds it as
//   `c_void*` and ptr_cast turns it into a function pointer after the null
//   check (D-049).
// - Function-local statics become module statics; C's silent unsigned
//   wraparound is written `+%`/`-%` where the C relies on it, and u8
//   operands are widened before shifts, as C's integer promotion does.
@mode(kernel) module net;

// include/netdev.h
constexpr u32 ETH_ALEN = 6;
constexpr u32 ETH_MTU = 1500;
constexpr u32 ETH_HDR_LEN = 14;
constexpr u32 ETH_FRAME_MAX = ETH_HDR_LEN + ETH_MTU;
struct netdev_t {
    c_char[8] name;
    u8[6] mac;
    c_int up;
    c_void* send; // c_int (*)(netdev_t*, const u8*, u32), or NULL
    c_void* driver;
    u32 tx_packets;
    u32 tx_bytes;
    u32 tx_errors;
    u32 rx_packets;
    u32 rx_bytes;
    u32 rx_errors;
    u32 rx_dropped;
}

// include/net.h
constexpr u16 ETH_P_IP = 0x0800;
constexpr u16 ETH_P_ARP = 0x0806;
constexpr u8 IP_PROTO_ICMP = 1;
constexpr u8 IP_PROTO_TCP = 6;
constexpr u8 IP_PROTO_UDP = 17;
constexpr u32 NET_UDP_MAX_PAYLOAD = 1472;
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
    void tcp_init();
    void tcp_tick();
    c_int rtl8139_init();
    void rtl8139_poll();
}

unsafe void copy(c_void* dst, const c_void* src, u32 n) { kmemcpy(dst, src, usize(n)); }

// --- headers, as they are on the wire ---
@packed struct eth_header_t {
    u8[6] dest;
    u8[6] src;
    u16 type;
}
@packed struct arp_packet_t {
    u16 htype;
    u16 ptype;
    u8 hlen;
    u8 plen;
    u16 oper;
    u8[6] sender_mac;
    u32 sender_ip;
    u8[6] target_mac;
    u32 target_ip;
}
@packed struct ip_header_t {
    u8 version_ihl;
    u8 tos;
    u16 total_length;
    u16 id;
    u16 flags_fragment;
    u8 ttl;
    u8 protocol;
    u16 checksum;
    u32 src;
    u32 dest;
}
@packed struct icmp_header_t {
    u8 type;
    u8 code;
    u16 checksum;
    u16 id;
    u16 seq;
}
@packed struct udp_header_t {
    u16 src_port;
    u16 dest_port;
    u16 length;
    u16 checksum;
}

// --- state ---
static netdev_t* dev = null;
static net_config_t config = {};
static net_stats_t stats = {};
static u16 ip_id = 0;
static const u8[6] broadcast_mac = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

constexpr usize ARP_ENTRIES = 16;
constexpr u32 ARP_TTL_TICKS = 100 * 120; // two minutes at 100Hz
struct arp_entry_t {
    u32 ip;
    u8[6] mac;
    u32 stamp;
    c_int valid;
}
static arp_entry_t[ARP_ENTRIES] arp_cache = {};

// --- checksum ---
extern "C" u16 net_checksum(const c_void* data, u32 len, u32 initial) {
    u32 sum = initial;
    unsafe {
        const u8* p = ptr_cast::<const u8*>(data);
        while (len > 1) {
            sum +%= (u32(p[0]) << 8) | u32(p[1]);
            p = p + 2;
            len -= 2;
        }
        if (len != 0) sum +%= u32(p[0]) << 8;
    }
    while ((sum >> 16) != 0) sum = (sum & 0xFFFF) + (sum >> 16);
    return truncate::<u16>(~sum);
}

// --- addresses as text ---
unsafe c_char* put_dec(c_char* out, u32 v) {
    c_char[4] tmp = {};
    usize n = 0;
    if (v == 0) {
        tmp[n] = 48;
        n++;
    }
    while (v != 0) {
        tmp[n] = c_char(48 + v % 10);
        n++;
        v /= 10;
    }
    while (n != 0) {
        n--;
        *out = tmp[n];
        out = out + 1;
    }
    return out;
}

extern "C" void net_format_ip(u32 ip, c_char* out) {
    unsafe {
        c_char* p = put_dec(out, (ip >> 24) & 0xFF);
        *p = 46; // '.'
        p = put_dec(p + 1, (ip >> 16) & 0xFF);
        *p = 46;
        p = put_dec(p + 1, (ip >> 8) & 0xFF);
        *p = 46;
        p = put_dec(p + 1, ip & 0xFF);
        *p = 0;
    }
}

extern "C" c_int net_parse_ip(const c_char* text, u32* out) {
    u32[4] parts = {0, 0, 0, 0};
    usize n = 0;
    unsafe {
        while (*text != 0 && n < 4) {
            if (*text < 48 || *text > 57) return 0;
            u32 v = 0;
            while (*text >= 48 && *text <= 57) {
                v = v * 10 + u32(*text - 48);
                text = text + 1;
                if (v > 255) return 0;
            }
            parts[n] = v;
            n++;
            if (*text == 46) text = text + 1;
            else break;
        }
        if (n != 4 || *text != 0) return 0;
        *out = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3];
    }
    return 1;
}

// --- the ARP cache ---
unsafe void arp_store(u32 ip, const u8* mac) {
    arp_entry_t* slot = null;
    for (usize i = 0; i < ARP_ENTRIES; i++) {
        if (arp_cache[i].valid != 0 && arp_cache[i].ip == ip) {
            slot = &mut arp_cache[i];
            break;
        }
        if (arp_cache[i].valid == 0 && slot == null) slot = &mut arp_cache[i];
    }
    if (slot == null) {
        slot = &mut arp_cache[0];
        for (usize i = 1; i < ARP_ENTRIES; i++) {
            if (arp_cache[i].stamp < slot->stamp) slot = &mut arp_cache[i];
        }
    }
    slot->ip = ip;
    copy(ptr_cast::<c_void*>(&mut slot->mac), ptr_cast::<const c_void*>(mac), ETH_ALEN);
    slot->stamp = pit_get_ticks();
    slot->valid = 1;
}

unsafe const u8* arp_find(u32 ip) {
    u32 now = pit_get_ticks();
    for (usize i = 0; i < ARP_ENTRIES; i++) {
        if (arp_cache[i].valid == 0 || arp_cache[i].ip != ip) continue;
        if (now -% arp_cache[i].stamp > ARP_TTL_TICKS) {
            arp_cache[i].valid = 0;
            return null;
        }
        return &arp_cache[i].mac[0];
    }
    return null;
}

extern "C" u32 net_arp_entries() {
    u32 n = 0;
    unsafe {
        for (usize i = 0; i < ARP_ENTRIES; i++)
            if (arp_cache[i].valid != 0) n++;
    }
    return n;
}

// --- sending ---
static u8[ETH_FRAME_MAX] eth_frame = {};

unsafe c_int eth_send(const u8* dest_mac, u16 type, const u8* payload, u32 len) {
    if (dev == null || dev->send == null) return -1;
    if (len > ETH_MTU) return -1;
    eth_header_t* eh = ptr_cast::<eth_header_t*>(&mut eth_frame);
    copy(ptr_cast::<c_void*>(&mut eh->dest), ptr_cast::<const c_void*>(dest_mac), ETH_ALEN);
    copy(ptr_cast::<c_void*>(&mut eh->src), ptr_cast::<const c_void*>(&dev->mac), ETH_ALEN);
    eh->type = htons(type);
    copy(ptr_cast::<c_void*>(&mut eth_frame[usize(ETH_HDR_LEN)]), ptr_cast::<const c_void*>(payload), len);
    @callconv(c) c_int fn(netdev_t*, const u8*, u32) send =
        ptr_cast::<@callconv(c) c_int fn(netdev_t*, const u8*, u32)>(dev->send);
    c_int r = send(dev, &eth_frame[0], ETH_HDR_LEN + len);
    if (r == 0) stats.tx_frames +%= 1;
    return r;
}

unsafe void arp_request(u32 ip) {
    arp_packet_t a = {};
    a.htype = htons(1); // Ethernet
    a.ptype = htons(ETH_P_IP);
    a.hlen = u8(ETH_ALEN);
    a.plen = 4;
    a.oper = htons(1); // request
    copy(ptr_cast::<c_void*>(&mut a.sender_mac), ptr_cast::<const c_void*>(&dev->mac), ETH_ALEN);
    a.sender_ip = htonl(config.ip);
    a.target_ip = htonl(ip);
    eth_send(&broadcast_mac[0], ETH_P_ARP, ptr_cast::<const u8*>(&a), u32(sizeof(arp_packet_t)));
    stats.tx_arp +%= 1;
}

extern "C" c_int net_arp_lookup(u32 ip, u8* mac_out) {
    unsafe {
        const u8* mac = arp_find(ip);
        if (mac != null) {
            copy(ptr_cast::<c_void*>(mac_out), ptr_cast::<const c_void*>(mac), ETH_ALEN);
            return 1;
        }
        if (dev != null) arp_request(ip);
    }
    return 0;
}

// Which MAC a datagram for dest_ip goes to: the host if on our subnet,
// the gateway otherwise.
unsafe c_int next_hop_mac(u32 dest_ip, u8* mac_out) {
    if (dest_ip == 0xFFFFFFFF ||
        (config.netmask != 0 && (dest_ip | ~config.netmask) == 0xFFFFFFFF &&
         (dest_ip & config.netmask) == (config.ip & config.netmask))) {
        copy(ptr_cast::<c_void*>(mac_out), ptr_cast::<const c_void*>(&broadcast_mac), ETH_ALEN);
        return 1;
    }
    u32 hop = dest_ip;
    if (config.netmask != 0 && (dest_ip & config.netmask) != (config.ip & config.netmask)) {
        if (config.gateway == 0) {
            stats.dropped_no_route +%= 1;
            return 0;
        }
        hop = config.gateway;
    }
    return net_arp_lookup(hop, mac_out);
}

// --- loopback ---
@config constexpr u32 LOOPBACK_QUEUE = 32;
// -DNET_LOOPBACK_DELAY_TICKS=n holds every loopback packet n ticks.
@config constexpr u32 NET_LOOPBACK_DELAY_TICKS = 0;
// -DNET_LOOPBACK_DROP_EVERY=n drops every nth loopback packet.
@config constexpr u32 NET_LOOPBACK_DROP_EVERY = 0;

struct loop_packet_t {
    u32 len;
    u32 stamp;
    u8[ETH_MTU] data;
}
static loop_packet_t[LOOPBACK_QUEUE] loop_q = {};
static u32 loop_head = 0;
static u32 loop_tail = 0;
static u32 loop_packets = 0;
static u8[ETH_MTU] loop_copy = {};
static u32 loop_seen = 0;

extern "C" c_int net_is_local(u32 ip) {
    unsafe { return (ip >> 24) == 127 || (config.configured != 0 && ip == config.ip) ? 1 : 0; }
}

extern "C" u32 net_source_ip(u32 dest_ip) {
    unsafe { return (dest_ip >> 24) == 127 ? dest_ip : config.ip; }
}

extern "C" u32 net_loopback_packets() { unsafe { return loop_packets; } }

// Delivers what was queued before this call, not what delivering it queues.
unsafe void loopback_drain() {
    u32 n = (loop_head -% loop_tail) % LOOPBACK_QUEUE;
    while (n != 0) {
        n--;
        loop_packet_t* p = &mut loop_q[usize(loop_tail)];
        if (NET_LOOPBACK_DELAY_TICKS != 0 && pit_get_ticks() -% p->stamp < NET_LOOPBACK_DELAY_TICKS)
            break; // not due yet, nor anything after
        u32 len = p->len;
        copy(ptr_cast::<c_void*>(&mut loop_copy), ptr_cast::<const c_void*>(&p->data), len);
        loop_tail = (loop_tail + 1) % LOOPBACK_QUEUE;
        stats.rx_ip +%= 1;
        ip_receive(&loop_copy[0], len);
    }
}

static u8[ETH_MTU] ip_packet = {};

extern "C" c_int net_send_ip(u32 dest_ip, u8 protocol, const u8* payload, u32 len) {
    u8[6] mac = {};
    bool local = net_is_local(dest_ip) != 0;
    u32 hdr = u32(sizeof(ip_header_t));
    unsafe {
        if (dev == null && !local) return -1;
        if (len + hdr > ETH_MTU) return -1;
        if (!local && next_hop_mac(dest_ip, &mut mac[0]) == 0) return -2; // ARP pending
        ip_header_t* ih = ptr_cast::<ip_header_t*>(&mut ip_packet);
        ih->version_ihl = 0x45; // IPv4, 5 dwords of header
        ih->tos = 0;
        ih->total_length = htons(truncate::<u16>(hdr + len));
        ih->id = htons(ip_id);
        ip_id +%= 1;
        ih->flags_fragment = htons(0x4000); // don't fragment
        ih->ttl = 64;
        ih->protocol = protocol;
        ih->checksum = 0;
        ih->src = htonl(net_source_ip(dest_ip));
        ih->dest = htonl(dest_ip);
        ih->checksum = htons(net_checksum(ptr_cast::<const c_void*>(ih), hdr, 0));
        copy(ptr_cast::<c_void*>(&mut ip_packet[usize(hdr)]), ptr_cast::<const c_void*>(payload), len);
        if (local) {
            u32 next = (loop_head + 1) % LOOPBACK_QUEUE;
            u32 every = NET_LOOPBACK_DROP_EVERY; // a variable: 0 is legal here
            if (every != 0) {
                loop_seen +%= 1;
                if (loop_seen % every == 0) return 0; // "sent"
            }
            if (next == loop_tail) return -1; // full: dropped, like a wire
            loop_packet_t* q = &mut loop_q[usize(loop_head)];
            q->len = hdr + len;
            q->stamp = pit_get_ticks();
            copy(ptr_cast::<c_void*>(&mut q->data), ptr_cast::<const c_void*>(&ip_packet), q->len);
            loop_head = next;
            loop_packets +%= 1;
            stats.tx_ip +%= 1;
            return 0;
        }
        c_int r = eth_send(&mac[0], ETH_P_IP, &ip_packet[0], hdr + len);
        if (r == 0) stats.tx_ip +%= 1;
        return r;
    }
}

static u8[ETH_MTU] udp_buf = {};

extern "C" c_int net_send_udp(u32 dest_ip, u16 src_port, u16 dest_port, const u8* payload, u32 len) {
    if (len > NET_UDP_MAX_PAYLOAD) return -1;
    u32 hdr = u32(sizeof(udp_header_t));
    unsafe {
        udp_header_t* uh = ptr_cast::<udp_header_t*>(&mut udp_buf);
        uh->src_port = htons(src_port);
        uh->dest_port = htons(dest_port);
        uh->length = htons(truncate::<u16>(hdr + len));
        uh->checksum = 0; // "not computed", which UDP over IPv4 allows
        copy(ptr_cast::<c_void*>(&mut udp_buf[usize(hdr)]), ptr_cast::<const c_void*>(payload), len);
        return net_send_ip(dest_ip, IP_PROTO_UDP, &udp_buf[0], hdr + len);
    }
}

// --- UDP delivery ---
@config constexpr u32 UDP_PORTS = 8;
@config constexpr u32 UDP_QUEUE = 4;

struct udp_port_t {
    u16 port;
    c_int bound;
    udp_datagram_t[UDP_QUEUE] q;
    u32 head;
    u32 tail;
}
static udp_port_t[UDP_PORTS] udp_ports = {};

extern "C" c_int net_udp_bind(u16 port) {
    unsafe {
        for (usize i = 0; i < usize(UDP_PORTS); i++)
            if (udp_ports[i].bound != 0 && udp_ports[i].port == port) return 1;
        for (usize i = 0; i < usize(UDP_PORTS); i++) {
            udp_port_t* p = &mut udp_ports[i];
            if (p->bound != 0) continue;
            p->port = port;
            p->bound = 1;
            p->head = 0;
            p->tail = 0;
            return 1;
        }
    }
    return 0;
}

extern "C" void net_udp_unbind(u16 port) {
    unsafe {
        for (usize i = 0; i < usize(UDP_PORTS); i++) {
            if (udp_ports[i].bound != 0 && udp_ports[i].port == port) {
                udp_ports[i].bound = 0;
                return;
            }
        }
    }
}

extern "C" c_int net_udp_recv(u16 port, udp_datagram_t* out) {
    unsafe {
        for (usize i = 0; i < usize(UDP_PORTS); i++) {
            udp_port_t* p = &mut udp_ports[i];
            if (p->bound == 0 || p->port != port) continue;
            if (p->tail == p->head) return 0;
            copy(ptr_cast::<c_void*>(out), ptr_cast::<const c_void*>(&p->q[usize(p->tail)]), u32(sizeof(udp_datagram_t)));
            p->tail = (p->tail + 1) % UDP_QUEUE;
            return 1;
        }
    }
    return 0;
}

extern "C" c_int net_udp_pending(u16 port) {
    unsafe {
        for (usize i = 0; i < usize(UDP_PORTS); i++) {
            const udp_port_t* p = &udp_ports[i];
            if (p->bound != 0 && p->port == port) return p->tail != p->head ? 1 : 0;
        }
    }
    return 0;
}

unsafe void udp_deliver(u32 src_ip, u16 src_port, u16 dest_port, const u8* data, u32 len) {
    for (usize i = 0; i < usize(UDP_PORTS); i++) {
        udp_port_t* p = &mut udp_ports[i];
        if (p->bound == 0 || p->port != dest_port) continue;
        u32 next = (p->head + 1) % UDP_QUEUE;
        if (next == p->tail) return; // full: drop the newest
        if (len > NET_UDP_MAX_PAYLOAD) len = NET_UDP_MAX_PAYLOAD;
        udp_datagram_t* d = &mut p->q[usize(p->head)];
        d->src_ip = src_ip;
        d->src_port = src_port;
        d->len = truncate::<u16>(len);
        copy(ptr_cast::<c_void*>(&mut d->data), ptr_cast::<const c_void*>(data), len);
        p->head = next;
        return;
    }
}

// --- ICMP ---
static u32 ping_replies = 0;
static u32 ping_sent_tick = 0;
static u32 ping_last_ticks = 0;

extern "C" c_int net_ping(u32 dest_ip, u16 seq) {
    u32 hdr = u32(sizeof(icmp_header_t));
    u8[40] packet = {}; // sizeof(icmp_header_t) + 32
    unsafe {
        icmp_header_t* ih = ptr_cast::<icmp_header_t*>(&mut packet);
        ih->type = 8; // echo request
        ih->code = 0;
        ih->checksum = 0;
        ih->id = htons(0x4E56); // 'NV'
        ih->seq = htons(seq);
        for (u32 i = 0; i < 32; i++) packet[usize(hdr + i)] = truncate::<u8>(97 + i % 26); // 'a' + ...
        ih->checksum = htons(net_checksum(ptr_cast::<const c_void*>(&packet), 40, 0));
        ping_sent_tick = pit_get_ticks();
        return net_send_ip(dest_ip, IP_PROTO_ICMP, &packet[0], 40);
    }
}

extern "C" u32 net_ping_replies() { unsafe { return ping_replies; } }
extern "C" u32 net_ping_last_ticks() { unsafe { return ping_last_ticks; } }

static u8[ETH_MTU] icmp_reply = {};

unsafe void icmp_receive(u32 src_ip, const u8* data, u32 len) {
    if (len < u32(sizeof(icmp_header_t))) return;
    const icmp_header_t* ih = ptr_cast::<const icmp_header_t*>(data);
    if (ih->type == 0) { // echo reply
        ping_replies +%= 1;
        ping_last_ticks = pit_get_ticks() -% ping_sent_tick;
        return;
    }
    if (ih->type == 8) { // echo request: answer it
        if (len > ETH_MTU) return;
        copy(ptr_cast::<c_void*>(&mut icmp_reply), ptr_cast::<const c_void*>(data), len);
        icmp_header_t* rh = ptr_cast::<icmp_header_t*>(&mut icmp_reply);
        rh->type = 0;
        rh->checksum = 0;
        rh->checksum = htons(net_checksum(ptr_cast::<const c_void*>(&icmp_reply), len, 0));
        net_send_ip(src_ip, IP_PROTO_ICMP, &icmp_reply[0], len);
    }
}

// --- receiving ---
// TCP lives in its own file and registers itself here. Until it does,
// segments are dropped.
extern "C" void net_no_tcp(u32 src_ip, u32 dest_ip, const u8* seg, u32 len) { }
static @callconv(c) void fn(u32, u32, const u8*, u32) tcp_input = net_no_tcp;

extern "C" void net_register_tcp(@callconv(c) void fn(u32, u32, const u8*, u32) f) {
    unsafe { tcp_input = f; }
}

unsafe void arp_receive(const u8* data, u32 len) {
    if (len < u32(sizeof(arp_packet_t))) return;
    const arp_packet_t* a = ptr_cast::<const arp_packet_t*>(data);
    if (ntohs(a->ptype) != ETH_P_IP || a->plen != 4) return;
    u32 sender = ntohl(a->sender_ip);
    u32 target = ntohl(a->target_ip);
    // Learn from every ARP that crosses the wire, request or reply.
    if (sender != 0) arp_store(sender, &a->sender_mac[0]);
    if (ntohs(a->oper) == 1 && config.configured != 0 && target == config.ip) {
        arp_packet_t r = {};
        r.htype = htons(1);
        r.ptype = htons(ETH_P_IP);
        r.hlen = u8(ETH_ALEN);
        r.plen = 4;
        r.oper = htons(2); // reply
        copy(ptr_cast::<c_void*>(&mut r.sender_mac), ptr_cast::<const c_void*>(&dev->mac), ETH_ALEN);
        r.sender_ip = htonl(config.ip);
        copy(ptr_cast::<c_void*>(&mut r.target_mac), ptr_cast::<const c_void*>(&a->sender_mac), ETH_ALEN);
        r.target_ip = a->sender_ip;
        eth_send(&a->sender_mac[0], ETH_P_ARP, ptr_cast::<const u8*>(&r), u32(sizeof(arp_packet_t)));
        stats.tx_arp +%= 1;
    }
}

unsafe void ip_receive(const u8* data, u32 len) {
    if (len < u32(sizeof(ip_header_t))) return;
    const ip_header_t* ih = ptr_cast::<const ip_header_t*>(data);
    if ((ih->version_ihl >> 4) != 4) return;
    u32 hdr_len = u32(ih->version_ihl & 0x0F) * 4;
    if (hdr_len < u32(sizeof(ip_header_t)) || hdr_len > len) return;
    if (net_checksum(ptr_cast::<const c_void*>(ih), hdr_len, 0) != 0) {
        stats.dropped_checksum +%= 1;
        return;
    }
    u32 total = u32(ntohs(ih->total_length));
    if (total < hdr_len || total > len) return;
    u32 src = ntohl(ih->src);
    u32 dest = ntohl(ih->dest);
    // Ours, broadcast, or not for us. No forwarding: this is a host.
    if (config.configured != 0 && dest != config.ip && dest != 0xFFFFFFFF && (dest >> 24) != 127 &&
        !(config.netmask != 0 && (dest | ~config.netmask) == 0xFFFFFFFF)) {
        return;
    }
    const u8* payload = data + usize(hdr_len);
    u32 payload_len = total - hdr_len;
    switch (ih->protocol) {
    case IP_PROTO_ICMP:
        stats.rx_icmp +%= 1;
        icmp_receive(src, payload, payload_len);
        break;
    case IP_PROTO_UDP: {
        stats.rx_udp +%= 1;
        u32 uhdr = u32(sizeof(udp_header_t));
        if (payload_len < uhdr) break;
        const udp_header_t* uh = ptr_cast::<const udp_header_t*>(payload);
        u32 ulen = u32(ntohs(uh->length));
        if (ulen < uhdr || ulen > payload_len) break;
        udp_deliver(src, ntohs(uh->src_port), ntohs(uh->dest_port), payload + usize(uhdr), ulen - uhdr);
        break;
    }
    case IP_PROTO_TCP:
        stats.rx_tcp +%= 1;
        tcp_input(src, dest, payload, payload_len);
        break;
    default:
        stats.rx_other +%= 1;
    }
}

extern "C" void netdev_receive(netdev_t* d, const u8* frame, u32 len) {
    if (len < ETH_HDR_LEN) return;
    unsafe {
        d->rx_packets +%= 1;
        d->rx_bytes +%= len;
        stats.rx_frames +%= 1;
        const eth_header_t* eh = ptr_cast::<const eth_header_t*>(frame);
        const u8* payload = frame + usize(ETH_HDR_LEN);
        u32 payload_len = len - ETH_HDR_LEN;
        switch (ntohs(eh->type)) {
        case ETH_P_ARP:
            stats.rx_arp +%= 1;
            arp_receive(payload, payload_len);
            break;
        case ETH_P_IP:
            stats.rx_ip +%= 1;
            ip_receive(payload, payload_len);
            break;
        default:
            stats.rx_other +%= 1;
        }
    }
}

// --- the device register ---
extern "C" void netdev_register(netdev_t* d) { unsafe { dev = d; } }
extern "C" netdev_t* netdev_get() { unsafe { return dev; } }

// --- lifecycle ---
extern "C" const net_config_t* net_config() { return &config; }
extern "C" const net_stats_t* net_stats() { return &stats; }

extern "C" void net_set_config(u32 ip, u32 mask, u32 gw, u32 dns) {
    unsafe {
        config.ip = ip;
        config.netmask = mask;
        config.gateway = gw;
        config.dns = dns;
        config.configured = ip != 0 ? 1 : 0;
    }
}

extern "C" c_int net_available() { unsafe { return dev != null && dev->up != 0 ? 1 : 0; } }

extern "C" c_int net_init() {
    unsafe {
        tcp_init(); // first: the loopback needs TCP with no card
        if (rtl8139_init() == 0) return 0;
    }
    return net_available();
}

// Drain the card, then let TCP retransmit whatever has timed out.
extern "C" void net_poll() {
    unsafe {
        rtl8139_poll();
        loopback_drain();
        tcp_tick();
    }
}
