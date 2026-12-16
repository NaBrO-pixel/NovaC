// -fprofile-generate / -fprofile-use (F-703, D-073): a branch taken 999
// times in 1000 gets the profile's weights.
module pgo;
import std.io;
public i64 classify(i64 v) {
    if (v % 1000 == 0) { return v / 7; }
    return v + 1;
}
int main(void) {
    i64 s = 0;
    for (i64 i = 1; i <= 1000; i++) s = s + classify(i);
    io.println("{}", s);
    return 0;
}
