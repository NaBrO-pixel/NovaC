// T(c ? 1 : 2) (D-097): integer branches take T, so each must fit it;
// an enum's branches take its underlying type.
module cuc;
enum Mode : u8 { Off = 0, On = 1 }
void f(bool b) {
    u8 x = u8(b ? 1 : 300);                                  // ERROR E4041
    i8 y = i8(b ? -129 : 0);                                 // ERROR E4041
    Mode m = Mode(b ? 0 : 256);                              // ERROR E4041
}
