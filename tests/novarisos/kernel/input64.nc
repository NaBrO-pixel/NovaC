// input64.nc - NovarisOS kernel/input64.c ported to NovaC: the PS/2
// keyboard and mouse, published as Linux input devices. The same symbols
// and layouts as the C file (include/input64.h).
//
// Port notes:
// - The two interrupt handlers are registered with idt64 as C function
//   pointers (D-049), so they are `extern "C"` functions. They were
//   static in C; here they are global, named input64_keyboard_irq and
//   input64_mouse_irq so that the new symbols cannot collide.
// - Function-local and file statics are module statics.
@mode(kernel) module input64;

// include/input64.h
struct input64_event_t {
    u64 tv_sec;
    u64 tv_usec;
    u16 type;
    u16 code;
    i32 value;
}
constexpr u16 EV64_SYN = 0x00;
constexpr u16 EV64_KEY = 0x01;
constexpr u16 EV64_REL = 0x02;
constexpr u16 REL64_X = 0x00;
constexpr u16 REL64_Y = 0x01;
constexpr u16 BTN64_LEFT = 0x110;
constexpr u16 BTN64_RIGHT = 0x111;
constexpr u16 BTN64_MIDDLE = 0x112;
constexpr u16 SYN64_REPORT = 0;
constexpr c_int INPUT64_KBD = 0;
constexpr c_int INPUT64_MOUSE = 1;
constexpr u32 INPUT64_MOD_SHIFT = 0x01;
constexpr u32 INPUT64_MOD_CTRL = 0x02;
constexpr u32 INPUT64_MOD_ALT = 0x04;

// include/idt64.h (only a pointer to it is passed), include/ramfs64.h
struct registers64_t {
    u64[22] regs;
}
constexpr c_int RAMFS64_DEV_KBD = 2;
constexpr c_int RAMFS64_DEV_MOUSE = 3;

extern "C" {
    void register_interrupt_handler64(u8 n, @callconv(c) void fn(registers64_t*) handler);
    void idt64_irq_set_mask(c_int irq, c_int masked);
    c_int ramfs64_mkdirp(const c_char* path);
    c_int ramfs64_lookup(const c_char* path);
    c_int ramfs64_create(const c_char* path, c_int is_dir);
    c_int ramfs64_set_device(c_int node, c_int device);
}

// include/io.h
unsafe void outb(u16 port, u8 val) { asm volatile ("outb %0, %1" : : "a"(val), "Nd"(port)); }
unsafe u8 inb(u16 port) {
    u8 ret = 0;
    asm volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

constexpr u16 PS2_DATA = 0x60;
constexpr u16 PS2_STATUS = 0x64;
constexpr u16 PS2_CMD = 0x64;
constexpr u8 PS2_ST_OUTPUT_FULL = 0x01; // there is a byte to read
constexpr u8 PS2_ST_INPUT_FULL = 0x02;  // the controller is still busy
constexpr u8 PS2_ST_FROM_AUX = 0x20;    // the byte came from the mouse
constexpr u8 PS2_CMD_ENABLE_AUX = 0xA8;
constexpr u8 PS2_CMD_READ_CONFIG = 0x20;
constexpr u8 PS2_CMD_WRITE_CONFIG = 0x60;
constexpr u8 PS2_CMD_TO_AUX = 0xD4;
constexpr u8 MOUSE_SET_DEFAULTS = 0xF6;
constexpr u8 MOUSE_ENABLE_REPORT = 0xF4;
constexpr u8 MOUSE_ACK = 0xFA;

constexpr u64 QUEUE_MAX = 256;
struct queue_t {
    input64_event_t[usize(QUEUE_MAX)] ev;
    u64 head; // written
    u64 tail; // read
    u64 dropped;
    u64 irqs;
}
static queue_t[2] queues = {};
static u32 modifiers = 0;
// A monotonic stand-in for the wall clock: every event has a timestamp.
static u64 event_seq = 0;

unsafe void push(c_int dev, u16 kind, u16 code, i32 value) {
    queue_t* q = &mut queues[usize(dev)];
    u64 next = (q->head + 1) % QUEUE_MAX;
    if (next == q->tail) { // full: drop the newest
        q->dropped++;
        return;
    }
    input64_event_t* e = &mut q->ev[usize(q->head)];
    e->tv_sec = event_seq / 1000000;
    e->tv_usec = event_seq % 1000000;
    e->type = kind;
    e->code = code;
    e->value = value;
    q->head = next;
    event_seq +%= 1;
}

// Every packet of related events ends with a SYN_REPORT.
unsafe void sync_report(c_int dev) { push(dev, EV64_SYN, SYN64_REPORT, 0); }

// --- the keyboard ---
// Set 1: the scancode is the Linux keycode; the top bit means released.
constexpr u8 SC_LSHIFT = 0x2A;
constexpr u8 SC_RSHIFT = 0x36;
constexpr u8 SC_CTRL = 0x1D;
constexpr u8 SC_ALT = 0x38;

static c_int kbd_extended = 0; // an 0xE0 prefix is pending

unsafe void set_mod(u32 bit, bool released) {
    if (released) modifiers &= ~bit;
    else modifiers |= bit;
}

extern "C" void input64_feed_scancode(u8 byte) {
    unsafe {
        if (byte == 0xE0) {
            kbd_extended = 1;
            return;
        }
        bool released = (byte & 0x80) != 0;
        u8 code = byte & 0x7F;
        // The extended codes are reported as their base keycode.
        kbd_extended = 0;
        switch (code) {
        case SC_LSHIFT, SC_RSHIFT:
            set_mod(INPUT64_MOD_SHIFT, released);
            break;
        case SC_CTRL:
            set_mod(INPUT64_MOD_CTRL, released);
            break;
        case SC_ALT:
            set_mod(INPUT64_MOD_ALT, released);
            break;
        default:
            break;
        }
        // value: 0 release, 1 press; repeats arrive as presses.
        push(INPUT64_KBD, EV64_KEY, u16(code), released ? 0 : 1);
        sync_report(INPUT64_KBD);
    }
}

extern "C" void input64_keyboard_irq(registers64_t* r) {
    unsafe {
        queues[usize(INPUT64_KBD)].irqs++;
        // Drain: a byte left behind is a prefix decoded as a key next time.
        while ((inb(PS2_STATUS) & PS2_ST_OUTPUT_FULL) != 0) {
            u8 st = inb(PS2_STATUS);
            if ((st & PS2_ST_FROM_AUX) != 0) break; // the mouse's, not ours
            input64_feed_scancode(inb(PS2_DATA));
        }
    }
}

// --- the mouse ---
// Three bytes: flags, then X and Y as 9-bit values signed by the flags.
static u8[3] mouse_packet = {};
static usize mouse_index = 0;
static u8 mouse_buttons = 0;

extern "C" void input64_feed_mouse_byte(u8 byte) {
    unsafe {
        // A first byte has bit 3 set and no overflow bits, or the stream
        // is out of phase and the byte is dropped, which re-syncs it.
        if (mouse_index == 0 && ((byte & 0x08) == 0 || (byte & 0xC0) != 0)) return;
        mouse_packet[mouse_index] = byte;
        mouse_index++;
        if (mouse_index < 3) return;
        mouse_index = 0;

        u8 flags = mouse_packet[0];
        i32 dx = i32(mouse_packet[1]);
        i32 dy = i32(mouse_packet[2]);
        u8 now = flags & 0x07;
        u8 changed = now ^ mouse_buttons;
        bool moved = false;
        if ((flags & 0x10) != 0) dx |= ~i32(0xFF); // sign-extend from 9 bits
        if ((flags & 0x20) != 0) dy |= ~i32(0xFF);
        if ((changed & 0x01) != 0) push(INPUT64_MOUSE, EV64_KEY, BTN64_LEFT, (now & 0x01) != 0 ? 1 : 0);
        if ((changed & 0x02) != 0) push(INPUT64_MOUSE, EV64_KEY, BTN64_RIGHT, (now & 0x02) != 0 ? 1 : 0);
        if ((changed & 0x04) != 0) push(INPUT64_MOUSE, EV64_KEY, BTN64_MIDDLE, (now & 0x04) != 0 ? 1 : 0);
        mouse_buttons = now;
        if (dx != 0) {
            push(INPUT64_MOUSE, EV64_REL, REL64_X, dx);
            moved = true;
        }
        // The mouse counts Y upwards and screens count it downwards.
        if (dy != 0) {
            push(INPUT64_MOUSE, EV64_REL, REL64_Y, -dy);
            moved = true;
        }
        if (changed != 0 || moved) sync_report(INPUT64_MOUSE);
    }
}

extern "C" void input64_mouse_irq(registers64_t* r) {
    unsafe {
        queues[usize(INPUT64_MOUSE)].irqs++;
        while ((inb(PS2_STATUS) & PS2_ST_OUTPUT_FULL) != 0) {
            u8 st = inb(PS2_STATUS);
            if ((st & PS2_ST_FROM_AUX) == 0) break; // the keyboard's
            input64_feed_mouse_byte(inb(PS2_DATA));
        }
    }
}

// --- controller setup ---
// Bounded, so a machine with no PS/2 controller does not hang the boot.
unsafe void wait_writable() {
    for (u32 i = 0; i < 100000; i++)
        if ((inb(PS2_STATUS) & PS2_ST_INPUT_FULL) == 0) return;
}

unsafe void wait_readable() {
    for (u32 i = 0; i < 100000; i++)
        if ((inb(PS2_STATUS) & PS2_ST_OUTPUT_FULL) != 0) return;
}

unsafe void controller_write(u8 cmd) {
    wait_writable();
    outb(PS2_CMD, cmd);
}

unsafe void mouse_write(u8 byte) {
    controller_write(PS2_CMD_TO_AUX);
    wait_writable();
    outb(PS2_DATA, byte);
    // Read the ACK here, so it never reaches the packet stream.
    wait_readable();
    inb(PS2_DATA);
}

extern "C" void input64_reset() {
    unsafe {
        for (usize d = 0; d < 2; d++) {
            queues[d].head = 0;
            queues[d].tail = 0;
            queues[d].dropped = 0;
            queues[d].irqs = 0;
        }
        modifiers = 0;
        kbd_extended = 0;
        mouse_index = 0;
        mouse_buttons = 0;
    }
}

extern "C" void input64_install() {
    input64_reset();
    unsafe {
        register_interrupt_handler64(33, input64_keyboard_irq); // IRQ1
        register_interrupt_handler64(44, input64_mouse_irq);    // IRQ12
        // The auxiliary port, off at power-up.
        controller_write(PS2_CMD_ENABLE_AUX);
        // IRQ12 on (bit 1) and the aux clock not disabled (bit 5).
        controller_write(PS2_CMD_READ_CONFIG);
        wait_readable();
        u8 config = inb(PS2_DATA);
        config |= 1 << 1;
        config &= ~u8(1 << 5);
        controller_write(PS2_CMD_WRITE_CONFIG);
        wait_writable();
        outb(PS2_DATA, config);
        mouse_write(MOUSE_SET_DEFAULTS);
        mouse_write(MOUSE_ENABLE_REPORT);
        idt64_irq_set_mask(1, 0);
        idt64_irq_set_mask(12, 0);
        // IRQ12 reaches the CPU through line 2 of the first PIC.
        idt64_irq_set_mask(2, 0);
    }
}

// --- reading ---
extern "C" u64 input64_read(c_int device, c_void* buf, u64 len) {
    if (device < 0 || device > 1 || buf == null) return 0;
    u64 written = 0;
    u64 size = u64(sizeof(input64_event_t));
    unsafe {
        u8* out = ptr_cast::<u8*>(buf);
        queue_t* q = &mut queues[usize(device)];
        // Whole events only.
        while (q->tail != q->head && written + size <= len) {
            const u8* src = ptr_cast::<const u8*>(&q->ev[usize(q->tail)]);
            for (u64 i = 0; i < size; i++) out[usize(written + i)] = src[usize(i)];
            written += size;
            q->tail = (q->tail + 1) % QUEUE_MAX;
        }
    }
    return written;
}

extern "C" u64 input64_queued(c_int device) {
    if (device < 0 || device > 1) return 0;
    unsafe {
        const queue_t* q = &queues[usize(device)];
        return (q->head + QUEUE_MAX - q->tail) % QUEUE_MAX;
    }
}

extern "C" u64 input64_irqs(c_int device) {
    if (device < 0 || device > 1) return 0;
    unsafe { return queues[usize(device)].irqs; }
}

extern "C" u32 input64_modifiers() { unsafe { return modifiers; } }

// /dev/input/event0 and event1, Linux's names, once the filesystem exists.
extern "C" c_int input64_register() {
    unsafe {
        if (ramfs64_mkdirp(c"/dev/input") < 0) return 0;
        c_int node = ramfs64_create(c"/dev/input/event0", 0);
        if (node < 0) node = ramfs64_lookup(c"/dev/input/event0");
        if (node < 0 || ramfs64_set_device(node, RAMFS64_DEV_KBD) == 0) return 0;
        node = ramfs64_create(c"/dev/input/event1", 0);
        if (node < 0) node = ramfs64_lookup(c"/dev/input/event1");
        if (node < 0 || ramfs64_set_device(node, RAMFS64_DEV_MOUSE) == 0) return 0;
    }
    return 1;
}
