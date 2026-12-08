// @panic_handler (NOVAC_ABI.md §9.1): one per module, with the signature
// of the fields of __nova_panic_info (E3042).
module ph;
@panic_handler
void first(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) { }
@panic_handler
void second(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, u32 column) { } // ERROR E3042
