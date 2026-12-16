// idt64.nc - NovarisOS kernel/idt64.c ported to NovaC: the long-mode
// interrupt descriptor table, the 8259 remap and the C-level interrupt
// dispatch. The same symbols and layouts as the C file (include/idt64.h);
// the design notes (IST stacks, the PIC remap, DPL 3 on int3/into) are in
// the C original.
//
// Port notes:
// - The handler table holds C function pointers that are NULL until
//   registered, so it is a table of `c_void*`; isr64_handler and
//   irq64_handler convert an entry with ptr_cast after the null check
//   (D-049).
// - The entry stubs are in isr64.s. Their addresses come from the
//   function names (D-049), held in two static tables, rather than from
//   51 set_gate lines.
@mode(kernel) module idt64;

// include/idt64.h
struct registers64_t {
    // Pushed by isr64.s, in ascending address order.
    u64 rax;
    u64 rbx;
    u64 rcx;
    u64 rdx;
    u64 rsi;
    u64 rdi;
    u64 rbp;
    u64 r8;
    u64 r9;
    u64 r10;
    u64 r11;
    u64 r12;
    u64 r13;
    u64 r14;
    u64 r15;
    // Pushed by the stub: a real error code or a zero standing in for one.
    u64 int_no;
    u64 err_code;
    // Pushed by the CPU.
    u64 rip;
    u64 cs;
    u64 rflags;
    u64 rsp;
    u64 ss;
}
typedef @callconv(c) void fn(registers64_t*) isr64_handler_t;
typedef @callconv(c) void fn() stub_t;

// include/gdt64.h, include/smp64.h
constexpr u16 GDT64_KCODE_SEL = 0x08;
constexpr u8 IST_DOUBLE_FAULT = 1;
constexpr u8 IST_NMI = 2;
constexpr usize SMP64_TIMER_VECTOR = 0xF0;
constexpr usize SMP64_KICK_VECTOR = 0xF1;

extern "C" {
    void smp64_enter();
    void smp64_exit();
    void serial64_puts(const c_char* s);
    void serial64_puthex(u64 v);
    void serial64_putdec(u64 v);
    void idt64_flush(idt64_ptr* ptr);
    // isr64.s
    void isr0(); void isr1(); void isr2(); void isr3(); void isr4(); void isr5();
    void isr6(); void isr7(); void isr8(); void isr9(); void isr10(); void isr11();
    void isr12(); void isr13(); void isr14(); void isr15(); void isr16(); void isr17();
    void isr18(); void isr19(); void isr20(); void isr21(); void isr22(); void isr23();
    void isr24(); void isr25(); void isr26(); void isr27(); void isr28(); void isr29();
    void isr30(); void isr31();
    void irq0(); void irq1(); void irq2(); void irq3(); void irq4(); void irq5();
    void irq6(); void irq7(); void irq8(); void irq9(); void irq10(); void irq11();
    void irq12(); void irq13(); void irq14(); void irq15();
    void irq240();
    void irq255();
    void irq241();
}

// include/io.h
unsafe void outb(u16 port, u8 val) {
    asm volatile ("outb %0, %1" : : "a"(val), "Nd"(port));
}
unsafe u8 inb(u16 port) {
    u8 ret = 0;
    asm volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

constexpr u16 PIC1_CMD = 0x20;
constexpr u16 PIC1_DATA = 0x21;
constexpr u16 PIC2_CMD = 0xA0;
constexpr u16 PIC2_DATA = 0xA1;
constexpr u8 PIC_EOI = 0x20;
// Where the IRQs land: off the CPU's exception vectors.
constexpr u8 PIC1_VECTOR_BASE = 32;
constexpr u8 PIC2_VECTOR_BASE = 40;

constexpr usize IDT_ENTRIES = 256;

@packed struct idt64_entry {
    u16 offset_low;
    u16 selector;
    u8 ist;       // bits 0-2 select an IST stack; 0 = don't switch
    u8 type_attr; // P | DPL | 0 | type
    u16 offset_mid;
    u32 offset_high;
    u32 zero;
}
@packed struct idt64_ptr {
    u16 limit;
    u64 base;
}

static idt64_entry[IDT_ENTRIES] idt = {};
static idt64_ptr idt_ptr = {};
static c_void*[IDT_ENTRIES] handlers = {}; // isr64_handler_t, or NULL

static const stub_t[32] exception_stubs = {
    isr0, isr1, isr2, isr3, isr4, isr5, isr6, isr7, isr8, isr9, isr10,
    isr11, isr12, isr13, isr14, isr15, isr16, isr17, isr18, isr19, isr20,
    isr21, isr22, isr23, isr24, isr25, isr26, isr27, isr28, isr29, isr30,
    isr31,
};
static const stub_t[16] irq_stubs = {
    irq0, irq1, irq2, irq3, irq4, irq5, irq6, irq7, irq8, irq9, irq10,
    irq11, irq12, irq13, irq14, irq15,
};

static const c_char*[32] exception_names = {
    c"divide error", c"debug", c"non-maskable interrupt", c"breakpoint",
    c"overflow", c"bound range exceeded", c"invalid opcode",
    c"device not available", c"double fault", c"coprocessor segment overrun",
    c"invalid TSS", c"segment not present", c"stack-segment fault",
    c"general protection fault", c"page fault", c"reserved",
    c"x87 floating point exception", c"alignment check", c"machine check",
    c"SIMD floating point exception", c"virtualization exception",
    c"control protection exception", c"reserved", c"reserved", c"reserved",
    c"reserved", c"reserved", c"reserved", c"hypervisor injection",
    c"VMM communication exception", c"security exception", c"reserved",
};

u64 stub_addr(stub_t s) { return u64(addr(ptr_cast::<c_void*>(s))); }

unsafe void set_gate(usize n, u64 handler, u8 ist, u8 dpl) {
    idt64_entry* e = &mut idt[n];
    e->offset_low = truncate::<u16>(handler & 0xFFFF);
    e->selector = GDT64_KCODE_SEL;
    e->ist = ist & 0x7;
    // Type 0xE, a 64-bit interrupt gate, which clears IF on entry.
    e->type_attr = 0x80 | ((dpl & 3) << 5) | 0x0E;
    e->offset_mid = truncate::<u16>((handler >> 16) & 0xFFFF);
    e->offset_high = truncate::<u32>(handler >> 32);
    e->zero = 0;
}

extern "C" void register_interrupt_handler64(u8 n, isr64_handler_t handler) {
    unsafe { handlers[usize(n)] = ptr_cast::<c_void*>(handler); }
}

unsafe u64 read_cr2() {
    u64 v = 0;
    asm volatile ("mov %%cr2, %0" : "=r"(v));
    return v;
}

unsafe u64 panic_read_msr(u32 msr) {
    u32 lo = 0;
    u32 hi = 0;
    asm volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
    return (u64(hi) << 32) | u64(lo);
}

@noreturn unsafe void panic(registers64_t* r) {
    u64 n = r->int_no;
    serial64_puts(c"\nNOVARIS64: *** unhandled exception: ");
    serial64_puts(n < 32 ? exception_names[usize(n)] : c"interrupt");
    serial64_puts(c" (vector ");
    serial64_putdec(n);
    serial64_puts(c")\n");

    serial64_puts(c"NOVARIS64:   err=");
    serial64_puthex(r->err_code);
    serial64_puts(c" rip=");
    serial64_puthex(r->rip);
    serial64_puts(c" cs=");
    serial64_puthex(r->cs);
    serial64_puts(c"\nNOVARIS64:   rflags=");
    serial64_puthex(r->rflags);
    serial64_puts(c" rsp=");
    serial64_puthex(r->rsp);
    serial64_puts(c" ss=");
    serial64_puthex(r->ss);
    if (n == 14) {
        serial64_puts(c"\nNOVARIS64:   cr2=");
        serial64_puthex(read_cr2());
    }
    // The general registers: rip and rsp alone cannot tell a misaligned
    // operand from a non-canonical one.
    serial64_puts(c"\nNOVARIS64:   rax=");
    serial64_puthex(r->rax);
    serial64_puts(c" rbx=");
    serial64_puthex(r->rbx);
    serial64_puts(c" rcx=");
    serial64_puthex(r->rcx);
    serial64_puts(c"\nNOVARIS64:   rdx=");
    serial64_puthex(r->rdx);
    serial64_puts(c" rsi=");
    serial64_puthex(r->rsi);
    serial64_puts(c" rdi=");
    serial64_puthex(r->rdi);
    serial64_puts(c"\nNOVARIS64:   rbp=");
    serial64_puthex(r->rbp);
    serial64_puts(c" r12=");
    serial64_puthex(r->r12);
    serial64_puts(c" r13=");
    serial64_puthex(r->r13);
    serial64_puts(c"\nNOVARIS64:   fsbase=");
    serial64_puthex(panic_read_msr(0xC0000100));
    serial64_puts(c" gsbase=");
    serial64_puthex(panic_read_msr(0xC0000101));
    serial64_puts(c"\nNOVARIS64: *** halted\n");
    while (true) asm volatile ("cli; hlt");
}

unsafe bool dispatch(registers64_t* r) {
    if (r->int_no >= u64(IDT_ENTRIES)) return false;
    c_void* h = handlers[usize(r->int_no)];
    if (h == null) return false;
    isr64_handler_t f = ptr_cast::<isr64_handler_t>(h);
    f(r);
    return true;
}

// Called from isr_common_stub with rdi pointing at the frame. The kernel
// lock (smp64.c) is held for the handler's length.
extern "C" void isr64_handler(registers64_t* r) {
    unsafe {
        smp64_enter();
        if (dispatch(r)) {
            smp64_exit();
            return;
        }
        panic(r);
    }
}

// Called from irq_common_stub. The PIC end-of-interrupt is sent here so
// a handler cannot forget it; the local APIC's own vectors are
// acknowledged by their handler.
extern "C" void irq64_handler(registers64_t* r) {
    unsafe {
        if (r->int_no < 48) {
            if (r->int_no >= 40) outb(PIC2_CMD, PIC_EOI);
            outb(PIC1_CMD, PIC_EOI);
        }
        smp64_enter();
        dispatch(r);
        smp64_exit();
    }
}

// An application processor's: the same table, loaded on that CPU.
extern "C" void idt64_load() { unsafe { idt64_flush(&mut idt_ptr); } }

// The 8259 pair, moved off the exception vectors and then silenced.
unsafe void pic64_remap() {
    inb(PIC1_DATA); // read for the io delay, then discarded
    inb(PIC2_DATA);
    outb(PIC1_CMD, 0x11); // ICW1: begin init, expect ICW4
    outb(PIC2_CMD, 0x11);
    outb(PIC1_DATA, PIC1_VECTOR_BASE); // ICW2: vector offsets
    outb(PIC2_DATA, PIC2_VECTOR_BASE);
    outb(PIC1_DATA, 0x04); // ICW3: a slave is wired to IRQ2
    outb(PIC2_DATA, 0x02); // ICW3: and this is which line that is
    outb(PIC1_DATA, 0x01); // ICW4: 8086 mode
    outb(PIC2_DATA, 0x01);
    outb(PIC1_DATA, 0xFF); // every line masked
    outb(PIC2_DATA, 0xFF);
}

// Whether a line is masked right now, read back from the PIC.
extern "C" c_int idt64_irq_is_masked(c_int irq) {
    if (irq < 0 || irq > 15) return 1;
    u16 port = irq < 8 ? PIC1_DATA : PIC2_DATA;
    u8 bit = truncate::<u8>(irq < 8 ? irq : irq - 8);
    unsafe { return (inb(port) & (u8(1) << bit)) != 0 ? 1 : 0; }
}

extern "C" void idt64_irq_set_mask(c_int irq, c_int masked) {
    if (irq < 0 || irq > 15) return;
    u16 port = irq < 8 ? PIC1_DATA : PIC2_DATA;
    u8 bit = truncate::<u8>(irq < 8 ? irq : irq - 8);
    unsafe {
        u8 value = inb(port);
        if (masked != 0) value |= u8(1) << bit;
        else value &= ~(u8(1) << bit);
        outb(port, value);
    }
    // A slave line does nothing unless IRQ2, its cascade, is unmasked too.
    if (irq >= 8 && masked == 0) idt64_irq_set_mask(2, 0);
}

extern "C" void idt64_install() {
    unsafe {
        for (usize i = 0; i < IDT_ENTRIES; i++) {
            handlers[i] = null;
            set_gate(i, 0, 0, 0);
        }
        for (usize i = 0; i < 32; i++) {
            u8 ist = 0;
            if (i == 2) ist = IST_NMI;
            if (i == 8) ist = IST_DOUBLE_FAULT;
            // int3 and into are ring-3 instructions: DPL 3, or they #GP.
            u8 dpl = i == 3 || i == 4 ? 3 : 0;
            set_gate(i, stub_addr(exception_stubs[i]), ist, dpl);
        }
        for (usize i = 0; i < 16; i++) set_gate(32 + i, stub_addr(irq_stubs[i]), 0, 0);
        // The application processors' LAPIC timer (smp64.c).
        set_gate(SMP64_TIMER_VECTOR, stub_addr(irq240), 0, 0);
        set_gate(0xFF, stub_addr(irq255), 0, 0);
        set_gate(SMP64_KICK_VECTOR, stub_addr(irq241), 0, 0);

        idt_ptr.limit = truncate::<u16>(sizeof(idt64_entry) * IDT_ENTRIES - 1);
        idt_ptr.base = u64(addr(&idt));
        idt64_flush(&mut idt_ptr);
        // After the table is loaded, so an asserted line finds its gate.
        pic64_remap();
    }
}
