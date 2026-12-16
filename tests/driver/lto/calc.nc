// A module for tests/driver/lto_main.nc: with -flto its functions are
// inlined into the caller's module and disappear from the executable.
module lto.calc;
public i64 scale(i64 x) { return x * 3 + 1; }
public i64 sum_to(i64 n) {
    i64 s = 0;
    for (i64 i = 1; i <= n; i++) s = s + scale(i);
    return s;
}
