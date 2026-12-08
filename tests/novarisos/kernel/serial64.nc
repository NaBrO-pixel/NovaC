// serial64.nc - NovarisOS kernel/serial64.c ported to NovaC: polling COM1
// output for the 64-bit bring-up. Same symbols and behaviour as the C
// file (include/serial64.h), so the rest of the kernel links unchanged.
@mode(kernel) module serial64;

constexpr u16 COM1 = 0x3F8;
constexpr u16 UART_DATA = 0;
constexpr u16 UART_INT_ENABLE = 1;
constexpr u16 UART_FIFO_CTRL = 2;
constexpr u16 UART_LINE_CTRL = 3;
constexpr u16 UART_MODEM_CTRL = 4;
constexpr u16 UART_LINE_STATUS = 5;
constexpr u8 LSR_THR_EMPTY = 0x20;

// include/io.h
unsafe void outb(u16 port, u8 val) {
    asm volatile ("outb %0, %1" : : "a"(val), "Nd"(port));
}
unsafe u8 inb(u16 port) {
    u8 ret = 0;
    asm volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

void wait_thr_empty() {
    unsafe {
        while ((inb(COM1 + UART_LINE_STATUS) & LSR_THR_EMPTY) == 0) { }
    }
}

extern "C" void serial64_init() {
    unsafe {
        outb(COM1 + UART_INT_ENABLE, 0x00); // no interrupts: we poll
        outb(COM1 + UART_LINE_CTRL, 0x80);  // DLAB on
        outb(COM1 + UART_DATA, 0x03);       // divisor 3 => 38400 baud
        outb(COM1 + UART_INT_ENABLE, 0x00);
        outb(COM1 + UART_LINE_CTRL, 0x03);  // DLAB off, 8N1
        outb(COM1 + UART_FIFO_CTRL, 0xC7);  // enable and clear the FIFOs
        outb(COM1 + UART_MODEM_CTRL, 0x0F); // DTR/RTS/OUT2
    }
}

extern "C" void serial64_putc(c_char c) {
    unsafe {
        if (bitcast::<u8>(c) == '\n') {
            wait_thr_empty();
            outb(COM1 + UART_DATA, '\r');
        }
        wait_thr_empty();
        outb(COM1 + UART_DATA, bitcast::<u8>(c));
    }
}

extern "C" void serial64_puts(const c_char* s) {
    unsafe {
        while (*s != 0) {
            serial64_putc(*s);
            s = s + 1;
        }
    }
}

extern "C" void serial64_puthex(u64 v) {
    const c_char* digits = c"0123456789abcdef";
    c_char[17] buf = {0};
    i32 i = 15;
    while (i >= 0) {
        unsafe { buf[usize(i)] = digits[usize(v & 0xF)]; }
        v >>= 4;
        i -= 1;
    }
    serial64_puts(c"0x");
    serial64_puts(&buf[0]);
}

extern "C" void serial64_putdec(u64 v) {
    c_char[21] buf = {0};
    usize i = 20;
    if (v == 0) {
        serial64_putc(bitcast::<c_char>(u8('0')));
        return;
    }
    while (v != 0 && i > 0) {
        i -= 1;
        buf[i] = c_char(48 + v % 10);
        v /= 10;
    }
    serial64_puts(&buf[i]);
}
