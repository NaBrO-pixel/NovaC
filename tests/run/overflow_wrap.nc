// @overflow(wrap) on a function (D-016): `+ - *`, compound assignment,
// `++ --` and unary `-` wrap instead of panicking, at run time and when
// folded as constants. Other functions keep the default.
@mode(controlled) module overflow_wrap;
extern "C" c_int printf(const c_char* fmt, ...);

constexpr i32 BIG = 2147483647;

@overflow(wrap) i32 add(i32 a, i32 b) { return a + b; }
@overflow(wrap) u8 mul(u8 a, u8 b) { return a * b; }
@overflow(wrap) i8 neg(i8 a) { return -a; }
@overflow(wrap) u32 hash(const u8[4]& d) {
    u32 h = 2166136261;
    for (usize i = 0; i < 4; i++) {
        h = h ^ u32((*d)[i]);
        h *= 16777619;
    }
    return h;
}
@overflow(wrap) i32 folded() { return BIG + 1; }
@overflow(wrap) u16 steps() {
    u16 x = 0;
    x--;
    u16 y = 65535;
    y++;
    return x + y;
}
@overflow(trap) i32 checked(i32 a) { return a + 1; }

int main(void) {
    u8[4] d = {1, 2, 3, 4};
    unsafe {
        printf(c"%d %u %d %u\n", add(BIG, 1), u32(mul(16, 17)), i32(neg(-128)), hash(&d));
        printf(c"%d %u %d\n", folded(), u32(steps()), checked(41));
    }
    return 0;
}

// STDOUT: -2147483648 16 -128 1463068797
// STDOUT: -2147483648 65535 42
