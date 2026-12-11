// std.thread (F-702, D-072): the argument must be Send, a thread is joined
// at most once (thread_join_twice.nc); ptr_read/ptr_write are unsafe; `f::<T>` checks its type
// arguments like a call.
@mode(controlled) module threads_bad;
import std.thread;

void with_ptr(u8* p) { }
void with_int(i32 v) { }
T ident<T: Copy>(T x) { return x; }
@nocopy struct Tok { i32 v; }

void f(u8* p, i64* q) {
    thread.thread t = thread.spawn(with_ptr, p);            // ERROR E4100
    thread.thread u = thread.spawn(with_int, 3);
    thread.join(u);
    i64 x = ptr_read::<i64>(q);                             // ERROR E6003
    ptr_write::<i64>(q, 1);                                 // ERROR E6003
    unsafe {
        ptr_write::<void>(q, 1);                            // ERROR E4007
        i64 y = ptr_read(q);                                // ERROR E4002
    }
    i32 fn(i32) a = ident::<i32, i32>;                      // ERROR E4101
    Tok fn(Tok) b = ident::<Tok>;                           // ERROR E4100
    i32 fn(i32) c = ident::<i32>;
}
