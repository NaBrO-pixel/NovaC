// `defer` (D-034): a deferred statement cannot leave its block.
i32 f(i32 n) {
    defer return 1;                     // ERROR E4066
    while (n > 0) {
        defer break;                    // ERROR E4066
        defer { continue; }             // ERROR E4066
        defer { while (true) { break; } } // OK: the loop is inside the defer
        n--;
    }
    defer i32 x = 1;                    // ERROR E4066
    return n;
}
