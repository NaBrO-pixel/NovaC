// std.process and std.time (F-507, D-087): a monotonic clock that does not
// go backwards, wall-clock time after 2020, and exit with a status after
// flushing buffered output (stdout is a pipe here, so fully buffered).
@mode(controlled) module std_process;
import std.io;
import std.time;
import std.process;

int main(void) {
    u64 a = time.monotonic_ns();
    u64 b = time.monotonic_ns();
    io.println("{} {}", b >= a, time.unix_ns() > 1577836800000000000);
    io.println("bye");   // buffered: exit flushes it
    process.exit(7);
}
// STDOUT: true true
// STDOUT: bye
// EXIT: 7
