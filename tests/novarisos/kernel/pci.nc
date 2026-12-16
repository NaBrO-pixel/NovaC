// pci.nc - NovarisOS kernel/pci.c ported to NovaC: the PCI bus, enumerated
// once at boot through configuration ports 0xCF8/0xCFC. The same symbols
// and pci_device_t layout as the C file (include/pci.h).
@mode(kernel) module pci;

// include/pci.h
constexpr u16 PCI_CONFIG_ADDRESS = 0xCF8;
constexpr u16 PCI_CONFIG_DATA = 0xCFC;
constexpr u8 PCI_VENDOR_ID = 0x00;
constexpr u8 PCI_DEVICE_ID = 0x02;
constexpr u8 PCI_COMMAND = 0x04;
constexpr u8 PCI_PROG_IF = 0x09;
constexpr u8 PCI_SUBCLASS = 0x0A;
constexpr u8 PCI_CLASS = 0x0B;
constexpr u8 PCI_HEADER_TYPE = 0x0E;
constexpr u8 PCI_BAR0 = 0x10;
constexpr u8 PCI_BAR1 = 0x14;
constexpr u8 PCI_INTERRUPT_LINE = 0x3C;
constexpr u16 PCI_CMD_IO_SPACE = 0x0001;
constexpr u16 PCI_CMD_MEM_SPACE = 0x0002;
constexpr u16 PCI_CMD_BUS_MASTER = 0x0004;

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

constexpr u32 PCI_MAX_DEVICES = 32;
static pci_device_t[32] devices = {};
static u32 device_count = 0;

// include/io.h
unsafe void outl(u16 port, u32 val) {
    asm volatile ("outl %0, %1" : : "a"(val), "Nd"(port));
}
unsafe u32 inl(u16 port) {
    u32 ret = 0;
    asm volatile ("inl %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

u32 config_address(u8 bus, u8 slot, u8 func, u8 off) {
    // Bit 31 enables the transaction; the data port is a doubleword window.
    return 0x80000000 | (u32(bus) << 16) | (u32(slot & 0x1F) << 11) | (u32(func & 0x07) << 8) | u32(off & 0xFC);
}

extern "C" u32 pci_config_read32(u8 bus, u8 slot, u8 func, u8 off) {
    unsafe {
        outl(PCI_CONFIG_ADDRESS, config_address(bus, slot, func, off));
        return inl(PCI_CONFIG_DATA);
    }
}

extern "C" u16 pci_config_read16(u8 bus, u8 slot, u8 func, u8 off) {
    u32 dword = pci_config_read32(bus, slot, func, off);
    return truncate::<u16>(dword >> (u32(off & 2) * 8));
}

extern "C" u8 pci_config_read8(u8 bus, u8 slot, u8 func, u8 off) {
    u32 dword = pci_config_read32(bus, slot, func, off);
    return truncate::<u8>(dword >> (u32(off & 3) * 8));
}

extern "C" void pci_config_write32(u8 bus, u8 slot, u8 func, u8 off, u32 value) {
    unsafe {
        outl(PCI_CONFIG_ADDRESS, config_address(bus, slot, func, off));
        outl(PCI_CONFIG_DATA, value);
    }
}

extern "C" void pci_config_write16(u8 bus, u8 slot, u8 func, u8 off, u16 value) {
    // Read-modify-write: the data port is a doubleword window.
    u32 dword = pci_config_read32(bus, slot, func, off);
    u32 shift = u32(off & 2) * 8;
    dword = (dword & ~(u32(0xFFFF) << shift)) | (u32(value) << shift);
    pci_config_write32(bus, slot, func, off, dword);
}

void record(u8 bus, u8 slot, u8 func, u16 vendor) {
    unsafe {
        if (device_count >= PCI_MAX_DEVICES) return;
        pci_device_t* d = &mut devices[usize(device_count)];
        device_count += 1;
        d->bus = bus;
        d->slot = slot;
        d->func = func;
        d->vendor = vendor;
        d->device = pci_config_read16(bus, slot, func, PCI_DEVICE_ID);
        d->class_code = pci_config_read8(bus, slot, func, PCI_CLASS);
        d->subclass = pci_config_read8(bus, slot, func, PCI_SUBCLASS);
        d->prog_if = pci_config_read8(bus, slot, func, PCI_PROG_IF);
        d->irq = pci_config_read8(bus, slot, func, PCI_INTERRUPT_LINE);
        d->bar[0] = pci_config_read32(bus, slot, func, PCI_BAR0);
        d->bar[1] = pci_config_read32(bus, slot, func, PCI_BAR1);
    }
}

extern "C" u32 pci_init() {
    unsafe { device_count = 0; }
    for (u32 bus = 0; bus < 256; bus++) {
        for (u32 slot = 0; slot < 32; slot++) {
            u8 b = truncate::<u8>(bus);
            u8 s = truncate::<u8>(slot);
            u16 vendor = pci_config_read16(b, s, 0, PCI_VENDOR_ID);
            if (vendor == 0xFFFF) continue;
            record(b, s, 0, vendor);
            // Bit 7 of the header type: more than one function.
            u8 header = pci_config_read8(b, s, 0, PCI_HEADER_TYPE);
            if ((header & 0x80) == 0) continue;
            for (u8 func = 1; func < 8; func++) {
                u16 fv = pci_config_read16(b, s, func, PCI_VENDOR_ID);
                if (fv != 0xFFFF) record(b, s, func, fv);
            }
        }
    }
    unsafe { return device_count; }
}

extern "C" u32 pci_device_count() { unsafe { return device_count; } }

extern "C" const pci_device_t* pci_device_at(u32 index) {
    unsafe { return index < device_count ? &devices[usize(index)] : null; }
}

extern "C" const pci_device_t* pci_find(u16 vendor, u16 device) {
    unsafe {
        for (u32 i = 0; i < device_count; i++) {
            if (devices[usize(i)].vendor == vendor && devices[usize(i)].device == device) return &devices[usize(i)];
        }
        return null;
    }
}

extern "C" void pci_enable_bus_master(const pci_device_t* dev) {
    unsafe {
        if (dev == null) return;
        u16 cmd = pci_config_read16(dev->bus, dev->slot, dev->func, PCI_COMMAND);
        cmd |= PCI_CMD_IO_SPACE | PCI_CMD_MEM_SPACE | PCI_CMD_BUS_MASTER;
        pci_config_write16(dev->bus, dev->slot, dev->func, PCI_COMMAND, cmd);
    }
}

extern "C" u32 pci_bar_io(const pci_device_t* dev, c_int which) {
    unsafe {
        if (dev == null || which < 0 || which > 1) return 0;
        u32 bar = dev->bar[usize(which)];
        if ((bar & 1) == 0) return 0; // a memory BAR, not an I/O one
        return bar & ~u32(0x3);
    }
}
