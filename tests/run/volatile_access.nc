// volatile_load / volatile_store read and write through a pointer (D-027).
// EXIT: 0
@mode(controlled) module va;
i32 main() {
    u32 reg = 5;
    u8 flag = 0;
    unsafe {
        u32* p = &mut reg;
        volatile_store::<u32>(p, volatile_load::<u32>(p) + 1);
        volatile_store::<u8>(&mut flag, 7);
        if (volatile_load::<u32>(p) != 6) return 1;
        if (volatile_load::<u8>(&flag) != 7) return 2;
    }
    return 0;
}
