// std.sync.mutex<T> (D-078): what the types reject.
@mode(controlled) module mutex_diag;
import std.sync.{mutex, mutex_guard};
import core.sync.{atomic};

struct Hidden { atomic<u32> a; }
static const mutex<i32*> ptrs = {};                    // ERROR E4100
static const mutex<i32> m = {};

i32 sneak(void) { return m.data; }                    // ERROR E3032
void raw(void) { m.raw.unlock(); }                    // ERROR E3032
void literal(void) { mutex<i32> x = {.data = 1}; }    // ERROR E3032
