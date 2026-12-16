// A @panic_handler replaces the default handler: __nova_panic passes it
// the message and the source position (NOVAC_ABI.md §9.1).
// STDOUT: handler: index out of bounds at line 22
// EXIT: 42
@mode(controlled) module ph;
extern "C" c_int write(c_int fd, const c_char* buf, usize n);
extern "C" void _exit(c_int code);

@panic_handler
void on_panic(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) {
    unsafe {
        write(1, c"handler: ", 9);
        write(1, ptr_cast::<const c_char*>(msg), msg_len);
        u8[2] digits = {u8(48 + line / 10), u8(48 + line % 10)};
        write(1, c" at line ", 9);
        write(1, ptr_cast::<const c_char*>(&digits[0]), 2);
        write(1, c"\n", 1);
        _exit(42);
    }
}

i32 main() { i32[3] a = {1, 2, 3}; usize i = 3; return a[i]; }
