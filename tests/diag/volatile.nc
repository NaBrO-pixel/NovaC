// volatile_load / volatile_store (D-027): unsafe, of a scalar type, with
// one type argument and the right number of arguments.
@mode(controlled) module vo;
struct S { i32 a; }
void safe_code(u32* p) {
    u32 x = volatile_load::<u32>(p);                         // ERROR E6003
    volatile_store::<u32>(p, 1);                             // ERROR E6003
}
unsafe void misuse(u32* p, const u32* q, S* s) {
    S v = volatile_load::<S>(s);                             // ERROR E4007
    u32 a = volatile_load(p);                                // ERROR E4002
    u32 b = volatile_load::<u32>(p, 1);                      // ERROR E4002
    volatile_store::<u32>(p);                                // ERROR E4002
    volatile_store::<u32>(q, 1);                             // ERROR E4001
    u64 c = volatile_load::<u64>(p);                         // ERROR E4001
}
