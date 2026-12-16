// std.sync.mutex<T> and core.sync.spin_mutex<T> (D-078): neither a lock
// owning data nor its guard is Copy.
@mode(controlled) module mutex_moves;
import std.sync.{mutex, mutex_guard};
import core.sync.{spin_mutex, spin_guard};

void guard(void) {
    mutex<i32> m = {};
    mutex_guard<i32> g = m.lock();
    mutex_guard<i32> h = g;
    *g.get() = 3;                                      // ERROR E5001
}
i32 lock(mutex<i32> m) {
    mutex<i32> n = m;
    mutex_guard<i32> g = m.lock();                     // ERROR E5001
    return *g.peek();
}
void spin(spin_mutex<i32> m) {
    spin_mutex<i32> n = m;
    spin_guard<i32> g = m.lock();                      // ERROR E5001
}
void spin_guard_copy(const spin_mutex<i32>& m) {
    spin_guard<i32> g = m->lock();
    spin_guard<i32> h = g;
    i32 v = *g.peek();                                 // ERROR E5001
}
int main(void) { return 0; }
