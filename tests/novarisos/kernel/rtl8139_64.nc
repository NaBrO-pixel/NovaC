// rtl8139_64.nc - NovarisOS kernel/rtl8139_64.c ported to NovaC: the
// RTL8139 network card, polled, with its receive ring and transmit
// buffers in the kernel image. The same symbols and behaviour as the C
// file (include/rtl8139.h); why it is polled and why the buffers are
// static is explained in the C original.
//
// Port notes:
// - The card writes the receive ring by DMA, so the packet header is read
//   with volatile_load: the C's plain loads work only because nothing
//   lets the compiler keep them across the port reads.
// - netdev_t's send callback is set to rtl_send through ptr_cast (D-049),
//   so rtl_send is an `extern "C"` function: a global symbol where the C
//   one was static. The 32-bit kernel's rtl8139.c is not in this build.
// - The transmit buffers, `uint8_t[4][2048]` in C, are one flat array.
@mode(kernel) module rtl8139_64;

// include/netdev.h
constexpr u32 ETH_ALEN = 6;
constexpr u32 ETH_FRAME_MAX = 14 + 1500;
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
// include/pci.h
struct pci_device_t {
    u8 bus;
    u8 slot;
    u8 func;
    u16 vendor;
    u16 device;
    u8 class_code;
    u8 subclass;
    u8 prog_if;
    u8 irq;
    u32[2] bar;
}

extern "C" {
    void kmemcpy(c_void* dst, const c_void* src, usize n);
    void kmemset(c_void* dst, u8 value, usize n);
    c_char* kstrlcpy(c_char* dst, const c_char* src, usize size);
    u32 pci_init();
    const pci_device_t* pci_find(u16 vendor, u16 device);
    void pci_enable_bus_master(const pci_device_t* dev);
    u32 pci_bar_io(const pci_device_t* dev, c_int which);
    void netdev_register(netdev_t* d);
    void netdev_receive(netdev_t* d, const u8* frame, u32 len);
}

// include/io.h
unsafe void outb(u16 port, u8 val) { asm volatile ("outb %0, %1" : : "a"(val), "Nd"(port)); }
unsafe u8 inb(u16 port) {
    u8 ret = 0;
    asm volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}
unsafe void outw(u16 port, u16 val) { asm volatile ("outw %0, %1" : : "a"(val), "Nd"(port)); }
unsafe u16 inw(u16 port) {
    u16 ret = 0;
    asm volatile ("inw %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}
unsafe void outl(u16 port, u32 val) { asm volatile ("outl %0, %1" : : "a"(val), "Nd"(port)); }
unsafe u32 inl(u16 port) {
    u32 ret = 0;
    asm volatile ("inl %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

constexpr u16 RTL_VENDOR = 0x10EC;
constexpr u16 RTL_DEVICE = 0x8139;

constexpr u16 REG_MAC0 = 0x00;
constexpr u16 REG_TXSTATUS0 = 0x10;
constexpr u16 REG_TXADDR0 = 0x20;
constexpr u16 REG_RXBUF = 0x30;
constexpr u16 REG_CAPR = 0x38;
constexpr u16 REG_CMD = 0x37;
constexpr u16 REG_IMR = 0x3C;
constexpr u16 REG_ISR = 0x3E;
constexpr u16 REG_TXCONFIG = 0x40;
constexpr u16 REG_RXCONFIG = 0x44;
constexpr u16 REG_CONFIG1 = 0x52;

constexpr u8 CMD_RESET = 0x10;
constexpr u8 CMD_RX_ENABLE = 0x08;
constexpr u8 CMD_TX_ENABLE = 0x04;
constexpr u8 CMD_RX_EMPTY = 0x01;

constexpr u16 ISR_RER = 0x0002;
constexpr u16 ISR_TER = 0x0008;
constexpr u16 ISR_RXOVW = 0x0010;
constexpr u16 ISR_FOVW = 0x0040;

constexpr u32 RXCFG_ACCEPT = 0x0000000F;
constexpr u32 RXCFG_WRAP = 0x00000080;
constexpr u32 RXCFG_32K = 0x00001000;
constexpr u32 RXCFG_MXDMA = 0x00000700;
constexpr u32 RXCFG_RXFTH = 0x0000E000;

constexpr u32 RX_BUF_LEN = 32768;
constexpr u32 RX_BUF_PAD = 16 + 1536;
constexpr u32 TX_BUFFERS = 4;
constexpr u32 TX_BUF_SIZE = 2048;

constexpr u64 KERNEL_VMA_ = 0xFFFFFFFF80000000;

@align(4096) static u8[usize(RX_BUF_LEN + RX_BUF_PAD)] rx_ring = {};
@align(4096) static u8[usize(TX_BUFFERS * TX_BUF_SIZE)] tx_bufs = {};

struct nic_t {
    u16 io;
    u32 rx_phys;
    u32 rx_offset;
    u32[usize(TX_BUFFERS)] tx_phys;
    u32 tx_next;
    netdev_t dev;
}
static nic_t nic = {};

static c_int present = 0;
static u32 stat_poll_frames = 0;
static u32 stat_tx_busy = 0;

// The physical address of something in the kernel image.
u32 image_phys(const u8* p) { return truncate::<u32>(u64(addr(p)) - KERNEL_VMA_); }

unsafe u8* tx_buf(u32 slot) { return &mut tx_bufs[usize(slot * TX_BUF_SIZE)]; }

unsafe void rx_reset() {
    outb(nic.io + REG_CMD, CMD_TX_ENABLE);
    outl(nic.io + REG_RXBUF, nic.rx_phys);
    outb(nic.io + REG_CMD, CMD_TX_ENABLE | CMD_RX_ENABLE);
    nic.rx_offset = 0;
    outw(nic.io + REG_CAPR, 0xFFF0); // (uint16_t)-16
}

unsafe void rx_drain() {
    // Bounded, so a flood cannot hold the timer interrupt forever.
    for (u32 budget = 0; budget < 64; budget++) {
        if ((inb(nic.io + REG_CMD) & CMD_RX_EMPTY) != 0) return;
        u8* p = &mut rx_ring[usize(nic.rx_offset)];
        u16 status = u16(volatile_load::<u8>(p)) | (u16(volatile_load::<u8>(p + 1)) << 8);
        u16 length = u16(volatile_load::<u8>(p + 2)) | (u16(volatile_load::<u8>(p + 3)) << 8);
        if ((status & 0x0001) == 0 || length < 4 || u32(length) > ETH_FRAME_MAX + 4) {
            nic.dev.rx_errors +%= 1;
            rx_reset();
            return;
        }
        stat_poll_frames +%= 1;
        netdev_receive(&mut nic.dev, p + 4, u32(length) - 4);
        nic.rx_offset = (nic.rx_offset + u32(length) + 4 + 3) & ~u32(3);
        nic.rx_offset %= RX_BUF_LEN;
        outw(nic.io + REG_CAPR, truncate::<u16>(nic.rx_offset -% 16));
    }
}

extern "C" c_int rtl_send(netdev_t* dev, const u8* frame, u32 len) {
    unsafe {
        if (present == 0 || len > TX_BUF_SIZE) return -1;
        u32 pad = len < 60 ? 60 - len : 0;
        u32 slot = 0;
        u16 status_reg = 0;
        for (u32 i = 0; i < TX_BUFFERS; i++) {
            u32 s = (nic.tx_next + i) % TX_BUFFERS;
            u16 reg = nic.io + REG_TXSTATUS0 + truncate::<u16>(s * 4);
            if ((inl(reg) & 0x2000) != 0) {
                slot = s;
                status_reg = reg;
                break;
            }
        }
        // All four still owned by the card: dropped; TCP retransmits.
        if (status_reg == 0) {
            stat_tx_busy +%= 1;
            nic.dev.tx_errors +%= 1;
            return -1;
        }
        kmemcpy(ptr_cast::<c_void*>(tx_buf(slot)), ptr_cast::<const c_void*>(frame), usize(len));
        if (pad != 0) kmemset(ptr_cast::<c_void*>(tx_buf(slot) + usize(len)), 0, usize(pad));
        outl(nic.io + REG_TXADDR0 + truncate::<u16>(slot * 4), nic.tx_phys[usize(slot)]);
        outl(status_reg, len + pad);
        nic.tx_next = (slot + 1) % TX_BUFFERS;
        nic.dev.tx_packets +%= 1;
        nic.dev.tx_bytes +%= len;
    }
    return 0;
}

extern "C" c_int rtl8139_init() {
    unsafe {
        if (present != 0) return 1;
        pci_init();
        const pci_device_t* pd = pci_find(RTL_VENDOR, RTL_DEVICE);
        if (pd == null) return 0;
        u32 io = pci_bar_io(pd, 0);
        if (io == 0) return 0;
        pci_enable_bus_master(pd);
        nic.io = truncate::<u16>(io);

        outb(nic.io + REG_CONFIG1, 0x00);
        outb(nic.io + REG_CMD, CMD_RESET);
        for (u32 spin = 0; spin < 1000000; spin++)
            if ((inb(nic.io + REG_CMD) & CMD_RESET) == 0) break;

        kmemset(ptr_cast::<c_void*>(&mut rx_ring), 0, usize(RX_BUF_LEN + RX_BUF_PAD));
        nic.rx_phys = image_phys(&rx_ring[0]);
        for (u32 i = 0; i < TX_BUFFERS; i++) nic.tx_phys[usize(i)] = image_phys(tx_buf(i));

        outl(nic.io + REG_RXBUF, nic.rx_phys);
        outw(nic.io + REG_IMR, 0); // polled: no interrupts
        outl(nic.io + REG_RXCONFIG, RXCFG_ACCEPT | RXCFG_WRAP | RXCFG_32K | RXCFG_MXDMA | RXCFG_RXFTH);
        outl(nic.io + REG_TXCONFIG, 0x03000700);
        outb(nic.io + REG_CMD, CMD_TX_ENABLE | CMD_RX_ENABLE);

        for (u16 i = 0; i < u16(ETH_ALEN); i++) nic.dev.mac[usize(i)] = inb(nic.io + REG_MAC0 + i);

        kstrlcpy(&mut nic.dev.name[0], c"eth0", 8);
        nic.dev.up = 1;
        nic.dev.send = ptr_cast::<c_void*>(rtl_send);
        nic.dev.driver = ptr_cast::<c_void*>(&mut nic);
        present = 1;
        netdev_register(&mut nic.dev);
    }
    return 1;
}

extern "C" c_int rtl8139_present() { unsafe { return present; } }
extern "C" u16 rtl8139_io_base() { unsafe { return nic.io; } }

extern "C" u8 rtl8139_irq() {
    unsafe {
        const pci_device_t* pd = pci_find(RTL_VENDOR, RTL_DEVICE);
        return pd != null ? pd->irq : 0;
    }
}

extern "C" void rtl8139_poll() {
    unsafe {
        if (present == 0) return;
        // Acknowledged before the drain, so a frame that lands during it
        // leaves its bit set for the next poll.
        u16 status = inw(nic.io + REG_ISR);
        if (status != 0) outw(nic.io + REG_ISR, status);
        if ((status & ISR_RER) != 0) nic.dev.rx_errors +%= 1;
        if ((status & ISR_TER) != 0) nic.dev.tx_errors +%= 1;
        rx_drain();
        if ((status & (ISR_RXOVW | ISR_FOVW)) != 0) {
            nic.dev.rx_dropped +%= 1;
            outw(nic.io + REG_CAPR, truncate::<u16>(nic.rx_offset -% 16));
        }
    }
}

extern "C" u32 rtl8139_irq_count() { return 0; }
extern "C" u32 rtl8139_irq_frames() { return 0; }
extern "C" u32 rtl8139_poll_frames() { unsafe { return stat_poll_frames; } }
extern "C" u32 rtl8139_tx_busy() { unsafe { return stat_tx_busy; } }
