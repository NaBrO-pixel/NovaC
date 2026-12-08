// truncate narrows integers; bitcast keeps the size (E4007).
module bd;
struct S { i32 a; }
void f(u32 x, i8 c, S s, f64 d, bool b) {
    u64 w = truncate::<u64>(x);                              // ERROR E4007
    u32 same = truncate::<u32>(x);                           // ERROR E4007
    u8 fl = truncate::<u8>(d);                               // ERROR E4007
    u16 wide = bitcast::<u16>(c);                            // ERROR E4007
    i32 st = bitcast::<i32>(s);                              // ERROR E4007
    u8 bo = bitcast::<u8>(b);                                // ERROR E4007
    u8 nn = truncate(x);                                     // ERROR E4002
}
