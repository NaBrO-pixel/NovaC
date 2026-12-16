// @config (D-050, D-052): only on integer, bool and C string constexprs; a -D value must
// fit the type.
// ARGS: -DSMALL=300 -DFLAG=2 -DHEX=0x10 -DBAD=12abc -DS1=plain -DS2="a\0b" -DS3="ok"
@mode(controlled) module cfgx;
@config constexpr u8 SMALL = 1;                  // ERROR E3043
@config constexpr bool FLAG = false;             // ERROR E3043
@config constexpr u16 HEX = 1;
@config constexpr u32 BAD = 1;                   // ERROR E3043
@config constexpr f64 RATIO = 1.0;               // ERROR E3043
@config static u32 S = 1;                        // ERROR E3041
@config(x) constexpr u32 ARGS = 1;               // ERROR E3041
static const u8[HEX] T = {};
// D-052: C strings, from a C string literal on the command line.
@config constexpr const c_char* S1 = c"x";       // ERROR E3043
@config constexpr const c_char* S2 = c"x";       // ERROR E3043
@config constexpr const c_char* S3 = c"x";
constexpr const c_char* S4 = c"a" == null ? c"b" : c"c"; // ERROR E4082
constexpr c_char* S5 = c"x";                     // ERROR E9001
