// @noreturn (NOVAC_SPEC.md §9): the function never returns (E4061), has
// result type void and no arguments (E3041); a call of one ends a path.
@mode(controlled) module nr;
@noreturn extern "C" void abort();
@noreturn void spin() { while (true) { } }
@noreturn void calls_abort() { unsafe { abort(); } }
@noreturn void falls_off() { }                               // ERROR E4061
@noreturn void returns(bool b) {
    if (b) return;                                           // ERROR E4061
    spin();
}
@noreturn i32 valued() { spin(); }                           // ERROR E3041
@noreturn(1) void args() { spin(); }                         // ERROR E3041
i32 no_value_needed(bool b) {
    if (b) return 1;
    spin();
}
