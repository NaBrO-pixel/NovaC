// truncate::<T>(x) keeps the low bits; bitcast::<T>(x) reinterprets them
// (NOVAC_TYPE_SYSTEM.md §5.3). Neither panics.
// EXIT: 0
module bc;
i32 main() {
    u32 x = 0x12345678;
    if (truncate::<u8>(x) != 0x78) return 1;
    if (truncate::<u16>(x >> 16) != 0x1234) return 2;
    i8 c = -1;
    if (bitcast::<u8>(c) != 255) return 3;
    if (bitcast::<i32>(u32(0xFFFFFFFE)) != -2) return 4;
    i64 neg = -300;
    if (truncate::<u8>(neg) != 0xD4) return 5;
    if (truncate::<i8>(neg) != -44) return 6;
    if (bitcast::<u64>(1.0) != 0x3FF0000000000000) return 7;
    if (bitcast::<f32>(u32(0x40490FDB)) != f32(3.1415927410125732)) return 8;
    if (truncate::<u8>(0x1234) != 0x34) return 9;
    return 0;
}
