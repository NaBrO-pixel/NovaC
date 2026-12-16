// A std.thread.thread is not Copy: join consumes it, so a second join is a
// use after move (F-702, D-072).
@mode(controlled) module thread_join_twice;
import std.thread;
void work(i32 v) { }
int main(void) {
    thread.thread t = thread.spawn(work, 1);
    thread.join(t);
    thread.join(t);                                         // ERROR E5001
    return 0;
}
