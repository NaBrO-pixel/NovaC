// NovaC reads and writes data defined in C (D-051): `extern "C" { static
// ... }` declares it without an initialiser. Reading a const one is safe;
// a mutable one needs `unsafe`, like any mutable static. An array C
// declares without a length is imported as its first element, and its
// address used as a pointer. The C half is c_statics.c.
// C-SOURCE: c_statics.c
@mode(controlled) module c_statics;

struct point {
    i32 x;
    i32 y;
}

extern "C" {
    static c_int c_counter;
    static const u32[4] c_table;
    static point c_origin;
    static c_int c_flag;
    static const u8 c_blob;
    static const c_uint c_blob_len;
    @link_name("c_renamed_storage") static c_long renamed;
    c_int c_read_counter();
}

int main(void) {
    // const: safe to read
    u32 sum = 0;
    for (usize i = 0; i < 4; i++) sum += c_table[i];
    if (sum != 100) return 1;
    if (c_blob_len != 7) return 2;
    unsafe {
        if (c_counter != 5) return 3;
        c_counter += 10;
        if (c_read_counter() != 15) return 4;
        if (c_origin.x != 3 || c_origin.y != -4) return 5;
        c_origin.y = 9;
        if (c_origin.y != 9) return 6;
        volatile_store::<c_int>(&mut c_flag, 1);
        if (volatile_load::<c_int>(&c_flag) != 1) return 7;
        const u8* blob = &c_blob;
        u32 total = 0;
        for (usize i = 0; i < usize(c_blob_len); i++) total += u32(blob[i]);
        if (total != 28) return 8;
        if (renamed != 77) return 9;
    }
    return 0;
}
// EXIT: 0
