// T(c ? 1 : 2) with a run-time condition and untyped branches (D-097):
// integer branches take T (an enum's underlying type for an enum), float
// branches take f64, and the value converts at run time.
// EXIT: 0
@mode(controlled) module convert_untyped_cond;
enum Mode : u8 { Off = 0, On = 1, Auto = 4 }
extern "C" c_int printf(const c_char* fmt, ...);

int main(void) {
    bool t = true;
    bool f = false;
    if (c_int(t ? 1 : 0) != 1) return 1;
    if (u8(f ? 1 : 200) != 200) return 2;
    if (i64(t ? -5000000000 : 0) != -5000000000) return 3;
    if (f32(t ? 2 : 3) != f32(2.0)) return 4;
    if (i32(t ? 2.75 : 1.0) != 2) return 5;
    if (i32(f ? 2.75 : -1.5) != -1) return 6;
    if (u16(t ? 1.0 : 2.0) != 1) return 7;
    if (Mode(f ? 1 : 4) != Mode.Auto) return 8;
    if (f64(f ? 1 : 2) != 2.0) return 9;
    // As a variadic C argument, where it was first found.
    c_int n = 0;
    unsafe { n = printf(c"%d%d\n", c_int(t ? 1 : 0), c_int(f ? 1 : 0)); }
    if (n != 3) return 10;
    return 0;
}
// STDOUT: 10
