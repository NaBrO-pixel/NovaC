// Send and Sync (F-701, D-071): built-in bounds inferred from a type's
// structure. Raw pointers are neither; @unsafe_impl asserts them; no impl
// block can. (Reference rules are unit-tested: type arguments holding
// references are not implemented yet.)
@mode(controlled) module send_sync_bad;
import core.sync.{atomic, atomic_bool, atomic_ptr, spin_lock};

enum Color : u8 { Red, Green }
struct Plain { i32 a; f64 b; Color c; i32 fn(i32) cb; }
struct Raw { u8* p; }
struct Outer { Plain pl; Raw r; }
union U { u32 a; u8* b; }
@unsafe_impl(Send) struct SendRaw { u8* p; }
@unsafe_impl(Send, Sync) struct Shared { u8* p; }
struct Box<T> { T v; }
@unsafe_impl(Copy) struct BadArg { i32 a; }          // ERROR E3041
@unsafe_impl struct NoArg { i32 a; }                 // ERROR E3041
impl Send for Plain { }                              // ERROR E4104
impl Sync for Raw { }                                // ERROR E4104

void need_send<T: Send>(T x) { }
void need_sync<T: Sync>(T x) { }
void need_both<T: Send + Sync>(T x) { need_send(x); need_sync(x); }
void unbounded<T>(T x) { need_send(x); }             // ERROR E4100

void f(Plain p, Raw r, SendRaw s, Shared sh, u8* q, atomic<u32> a, atomic_ptr<u8> ap, atomic_bool ab,
       spin_lock l, Plain[2] arr, optional<Plain> op, Outer o, U u, Box<Plain> bp, Box<Raw> br) {
    need_send(p);
    need_send(5);
    need_both(arr);
    need_both(op);
    need_both(a);
    need_both(ap);
    need_both(ab);
    need_both(l);
    need_both(sh);
    need_both(bp);
    need_send(s);
    need_send(r);                                    // ERROR E4100
    need_send(q);                                    // ERROR E4100
    need_sync(s);                                    // ERROR E4100
    need_both(o);                                    // ERROR E4100, ERROR E4100
    need_sync(u);                                    // ERROR E4100
    need_send(br);                                   // ERROR E4100
}
