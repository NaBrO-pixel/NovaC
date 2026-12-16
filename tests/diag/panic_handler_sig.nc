// A @panic_handler must take the panic message and position (E3042), takes
// no arguments, and cannot be an extern "C" function or a method (E3041).
module ps;
@panic_handler
void wrong(const u8* msg, usize msg_len) { }                 // ERROR E3042
@panic_handler
i32 returns(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) { return 0; } // ERROR E3042
@panic_handler(x)                                            // ERROR E3041
void args(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) { }
@panic_handler                                               // ERROR E3041
extern "C" void c_one(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) { }
