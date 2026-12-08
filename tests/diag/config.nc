// @config (D-050): only on integer and bool constexprs; a -D value must
// fit the type.
// ARGS: -DSMALL=300 -DFLAG=2 -DHEX=0x10 -DBAD=12abc
@mode(controlled) module cfgx;
@config constexpr u8 SMALL = 1;                  // ERROR E3043
@config constexpr bool FLAG = false;             // ERROR E3043
@config constexpr u16 HEX = 1;
@config constexpr u32 BAD = 1;                   // ERROR E3043
@config constexpr f64 RATIO = 1.0;               // ERROR E3043
@config static u32 S = 1;                        // ERROR E3041
@config(x) constexpr u32 ARGS = 1;               // ERROR E3041
static const u8[HEX] T = {};
