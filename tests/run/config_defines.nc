// @config constexprs take their values from -D (D-050), like C's
// `#ifndef N / #define N default` with `-DN=value`; an array length may
// depend on one, and -D names no module declares are ignored.
// ARGS: -DSLOTS=32 -D BUDGET=1800u -DNEG=-2 -DTRACE -DUNUSED=7
// EXIT: 0
@mode(controlled) module cfgd;
@config constexpr usize SLOTS = 4;
@config constexpr u32 BUDGET = 10;
@config constexpr bool TRACE = false;
@config constexpr i32 NEG = 0;
@config constexpr u8 KEPT = 5;
static const u8[SLOTS] TABLE = {};
i32 main() {
    if (sizeof(TABLE) != 32 || BUDGET != 1800 || NEG != -2 || !TRACE || KEPT != 5) return 1;
    return 0;
}
