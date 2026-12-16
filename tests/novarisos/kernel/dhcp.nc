// dhcp.nc - NovarisOS kernel/dhcp.c ported to NovaC: the DHCP client
// (DISCOVER, OFFER, REQUEST, ACK) that configures the network at boot.
// The same symbols and behaviour as the C file (include/dhcp.h).
//
// Port notes:
// - The options are walked with the same bounds as the C: every read is
//   limited by the length the datagram arrived with.
// - A 4-byte option value is read byte by byte; the C's
//   `*(const uint32_t*)v` is an unaligned load.
// - Function-local statics become module statics.
@mode(kernel) module dhcp;

// include/net.h, include/netdev.h
constexpr u32 ETH_ALEN = 6;
constexpr u32 NET_UDP_MAX_PAYLOAD = 1472;
struct udp_datagram_t {
    u32 src_ip;
    u16 src_port;
    u16 len;
    u8[NET_UDP_MAX_PAYLOAD] data;
}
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
u16 htons(u16 v) { return (v << 8) | (v >> 8); }
u32 htonl(u32 v) {
    return ((v & 0x000000FF) << 24) | ((v & 0x0000FF00) << 8) | ((v & 0x00FF0000) >> 8) | ((v & 0xFF000000) >> 24);
}
u32 ntohl(u32 v) { return htonl(v); }

extern "C" {
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    u32 pit_get_ticks();
    netdev_t* netdev_get();
    void net_poll();
    void net_set_config(u32 ip, u32 mask, u32 gw, u32 dns);
    c_int net_send_udp(u32 dest_ip, u16 src_port, u16 dest_port, const u8* payload, u32 len);
    c_int net_udp_bind(u16 port);
    void net_udp_unbind(u16 port);
    c_int net_udp_recv(u16 port, udp_datagram_t* out);
}

constexpr u16 DHCP_SERVER_PORT = 67;
constexpr u16 DHCP_CLIENT_PORT = 68;
constexpr u8 BOOTREQUEST = 1;
constexpr u8 BOOTREPLY = 2;
constexpr u8 DHCP_DISCOVER = 1;
constexpr u8 DHCP_OFFER = 2;
constexpr u8 DHCP_REQUEST = 3;
constexpr u8 DHCP_ACK = 5;
constexpr u8 DHCP_NAK = 6;
constexpr u8 OPT_SUBNET_MASK = 1;
constexpr u8 OPT_ROUTER = 3;
constexpr u8 OPT_DNS = 6;
constexpr u8 OPT_REQUESTED_IP = 50;
constexpr u8 OPT_MESSAGE_TYPE = 53;
constexpr u8 OPT_SERVER_ID = 54;
constexpr u8 OPT_PARAM_REQUEST = 55;
constexpr u8 OPT_END = 255;

@packed struct dhcp_message_t {
    u8 op;
    u8 htype;
    u8 hlen;
    u8 hops;
    u32 xid;
    u16 secs;
    u16 flags;
    u32 ciaddr;
    u32 yiaddr;
    u32 siaddr;
    u32 giaddr;
    u8[16] chaddr;
    u8[64] sname;
    u8[128] file;
    u32 magic;
    u8[312] options;
}
constexpr u32 OPTIONS_LEN = 312;
constexpr u32 FIXED_LEN = 240; // sizeof(dhcp_message_t) - sizeof(options)

// 99.130.83.99: "these are DHCP options, not BOOTP vendor data".
constexpr u32 DHCP_MAGIC = 0x63825363;

static u32 xid = 0;
static udp_datagram_t dg = {};
static dhcp_message_t msg = {};
static dhcp_message_t reply = {};
static const u8[3] wanted = {OPT_SUBNET_MASK, OPT_ROUTER, OPT_DNS};

unsafe u8* put_option(u8* p, u8 code, u8 len, const u8* value) {
    p[0] = code;
    p[1] = len;
    if (len != 0) kmemcpy(ptr_cast::<c_void*>(p + 2), ptr_cast::<const c_void*>(value), usize(len));
    return p + 2 + usize(len);
}

unsafe u8* put_u32(u8* p, u8 code, u32 host) {
    u32 v = htonl(host);
    return put_option(p, code, 4, ptr_cast::<const u8*>(&v));
}

unsafe void build(dhcp_message_t* m, const u8* mac, u8 kind, u32 requested_ip, u32 server_id) {
    kmemset(ptr_cast::<c_void*>(m), 0, sizeof(dhcp_message_t));
    m->op = BOOTREQUEST;
    m->htype = 1; // Ethernet
    m->hlen = u8(ETH_ALEN);
    m->xid = htonl(xid);
    // The broadcast flag: with no address yet, a unicast reply is unreachable.
    m->flags = htons(0x8000);
    kmemcpy(ptr_cast::<c_void*>(&mut m->chaddr), ptr_cast::<const c_void*>(mac), usize(ETH_ALEN));
    m->magic = htonl(DHCP_MAGIC);
    u8* p = &mut m->options[0];
    p = put_option(p, OPT_MESSAGE_TYPE, 1, &kind);
    if (requested_ip != 0) p = put_u32(p, OPT_REQUESTED_IP, requested_ip);
    if (server_id != 0) p = put_u32(p, OPT_SERVER_ID, server_id);
    p = put_option(p, OPT_PARAM_REQUEST, 3, &wanted[0]);
    *p = OPT_END;
}

unsafe u32 be32(const u8* v) {
    return (u32(v[0]) << 24) | (u32(v[1]) << 16) | (u32(v[2]) << 8) | u32(v[3]);
}

// Walks the options of a reply, bounded by the length it arrived with.
unsafe bool parse(const dhcp_message_t* m, u32 len, u8* type_out, u32* mask_out, u32* gw_out, u32* dns_out, u32* server_out) {
    if (len < FIXED_LEN + 4) return false;
    if (m->op != BOOTREPLY) return false;
    if (ntohl(m->magic) != DHCP_MAGIC) return false;
    if (ntohl(m->xid) != xid) return false;
    u32 options_len = len - FIXED_LEN;
    if (options_len > OPTIONS_LEN) options_len = OPTIONS_LEN;
    *type_out = 0;
    u32 i = 0;
    while (i < options_len) {
        u8 code = m->options[usize(i)];
        i++;
        if (code == OPT_END) break;
        if (code == 0) continue; // pad
        if (i >= options_len) break;
        u8 olen = m->options[usize(i)];
        i++;
        if (i + u32(olen) > options_len) break;
        const u8* v = &m->options[usize(i)];
        switch (code) {
        case OPT_MESSAGE_TYPE:
            if (olen >= 1) *type_out = v[0];
            break;
        case OPT_SUBNET_MASK:
            if (olen >= 4) *mask_out = be32(v);
            break;
        case OPT_ROUTER:
            if (olen >= 4) *gw_out = be32(v);
            break;
        case OPT_DNS:
            if (olen >= 4) *dns_out = be32(v);
            break;
        case OPT_SERVER_ID:
            if (olen >= 4) *server_out = be32(v);
            break;
        default:
            break;
        }
        i += u32(olen);
    }
    return *type_out != 0;
}

// Waits up to `ticks` for a reply of the wanted type, polling.
unsafe bool wait_for(u8 want, u32 ticks, dhcp_message_t* out, u32* mask, u32* gw, u32* dns, u32* server) {
    u32 deadline = pit_get_ticks() +% ticks;
    while (pit_get_ticks() < deadline) {
        net_poll();
        if (net_udp_recv(DHCP_CLIENT_PORT, &mut dg) == 0) {
            asm volatile ("hlt");
            continue;
        }
        u8 kind = 0;
        if (!parse(ptr_cast::<const dhcp_message_t*>(&dg.data), u32(dg.len), &mut kind, mask, gw, dns, server)) continue;
        if (kind != want) continue;
        usize n = usize(dg.len) < sizeof(dhcp_message_t) ? usize(dg.len) : sizeof(dhcp_message_t);
        kmemcpy(ptr_cast::<c_void*>(out), ptr_cast::<const c_void*>(&dg.data), n);
        return true;
    }
    return false;
}

unsafe void send_msg() {
    net_send_udp(0xFFFFFFFF, DHCP_CLIENT_PORT, DHCP_SERVER_PORT, ptr_cast::<const u8*>(&msg), u32(sizeof(dhcp_message_t)));
}

extern "C" c_int dhcp_configure(u32 timeout_ticks) {
    unsafe {
        netdev_t* dev = netdev_get();
        if (dev == null) return 0;
        // A transaction id that tells our replies from anybody else's.
        xid = 0x4E560000 | (pit_get_ticks() & 0xFFFF);
        if (net_udp_bind(DHCP_CLIENT_PORT) == 0) return 0;
        // From 0.0.0.0 to 255.255.255.255: a broadcast needs no ARP.
        net_set_config(0, 0, 0, 0);
        u32 mask = 0;
        u32 gw = 0;
        u32 dns = 0;
        u32 server = 0;
        for (u32 attempt = 0; attempt < 3; attempt++) {
            build(&mut msg, &dev->mac[0], DHCP_DISCOVER, 0, 0);
            send_msg();
            if (!wait_for(DHCP_OFFER, timeout_ticks / 3, &mut reply, &mut mask, &mut gw, &mut dns, &mut server)) continue;
            u32 offered = ntohl(reply.yiaddr);
            if (offered == 0) continue;
            build(&mut msg, &dev->mac[0], DHCP_REQUEST, offered, server);
            send_msg();
            if (!wait_for(DHCP_ACK, timeout_ticks / 3, &mut reply, &mut mask, &mut gw, &mut dns, &mut server)) continue;
            u32 ip = ntohl(reply.yiaddr);
            if (ip == 0) continue;
            // No mask offered: a /24, as on every small network.
            if (mask == 0) mask = 0xFFFFFF00;
            net_set_config(ip, mask, gw, dns);
            net_udp_unbind(DHCP_CLIENT_PORT);
            return 1;
        }
        net_udp_unbind(DHCP_CLIENT_PORT);
    }
    return 0;
}
