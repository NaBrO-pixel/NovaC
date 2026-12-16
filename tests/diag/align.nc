// @align takes one power-of-two argument and applies to statics (E3041).
module ad;
@align(3) static u8 a = 0;                                   // ERROR E3041
@align static u8 b = 0;                                      // ERROR E3041
@align(1073741824) static u8 c = 0;                          // ERROR E3041
@align(16)                                                   // ERROR E3041
void f() { }
