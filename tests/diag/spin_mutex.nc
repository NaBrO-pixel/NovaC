// core.sync.spin_mutex<T> (D-078): what the types reject. `= {}` needs
// data this module could zero itself.
@mode(controlled) module spin_diag;
import core.sync.{spin_mutex, spin_guard, spin_lock};
import std.thread;

struct Mine { i32 a; spin_lock l; }
static const spin_mutex<Mine> ok = {};                  // its fields are visible here
static const spin_mutex<u8*> p = {};                    // ERROR E4100
static const spin_mutex<thread.thread> t = {};          // ERROR E3032

i32 sneak(void) { return ok.data.a; }                   // ERROR E3032
void unlock(void) { ok.lk.unlock(); }                   // ERROR E3032
