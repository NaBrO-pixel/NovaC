// nova_panic64.nc - the NovarisOS kernel's NovaC panic handler. A NovaC
// check that fails (bounds, overflow, conversion) reports on COM1 through
// serial64 and stops the CPU (NOVAC_ABI.md §9.1).
@mode(kernel) module nova_panic64;

extern "C" void serial64_putc(c_char c);
extern "C" void serial64_puts(const c_char* s);
extern "C" void serial64_putdec(u64 v);

unsafe void put_bytes(const u8* p, usize n) {
    usize i = 0;
    while (i < n) {
        serial64_putc(bitcast::<c_char>(p[i]));
        i += 1;
    }
}

@panic_handler
void kernel_panic(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) {
    unsafe {
        serial64_puts(c"NovaC panic: ");
        put_bytes(file, file_len);
        serial64_puts(c":");
        serial64_putdec(u64(line));
        serial64_puts(c":");
        serial64_putdec(u64(column));
        serial64_puts(c": ");
        put_bytes(msg, msg_len);
        serial64_puts(c"\n");
        while (true) {
            asm volatile ("cli; hlt" : : : "memory");
        }
    }
}
