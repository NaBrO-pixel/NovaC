// std.sync.mutex<T> (D-078): the borrow checker keeps the data behind
// the guard, and the guard behind the mutex.
@mode(controlled) module mutex_flow;
import std.sync.{mutex, mutex_guard};

i32& escape(const mutex<i32>& m) {
    mutex_guard<i32> g = m->lock();
    return g.get();                                    // ERROR E5021
}
void outlive(void) {
    mutex<i32> m = {};
    i32 zero = 0;
    i32& r = &mut zero;
    {
        mutex_guard<i32> g = m.lock();
        r = g.get();                                   // ERROR E5020
    }
    *r = 1;
}
void exclusive(void) {
    mutex<i32> m = {};
    mutex_guard<i32> g = m.lock();
    *m.get_mut() = 2;                                  // ERROR E5011
    *g.get() = 3;
}
void move_out(mutex<i32> m) {
    mutex_guard<i32> g = m.lock();
    mutex<i32> n = m;                                  // ERROR E5010
    *g.get() = 1;
}
int main(void) { return 0; }
