// optional, result, `is` and `try` (D-058): what the checker rejects.
@mode(controlled) module optional_result_diag;
struct Res { i32 v; }
impl Res { void drop(Self& self) {} }
extern "C" void cb(optional<@callconv(c) void fn(i32)> f);   // OK: a nullable C callback
extern "C" void bad(optional<i32> x);                        // ERROR E7030
struct Holder { optional<Res> r; }                           // OK: dropped by its tag (D-086)
optional<i32> o1() { return null; }                          // ERROR E4001
void f(optional<i32> o, result<i32, u8> r) {
    auto n = none;                                           // ERROR E4097
    auto k = ok(1);                                          // ERROR E4097
    result<i32, u8> r2 = ok();                               // ERROR E4002
    result<void, u8> r3 = ok(1);                             // ERROR E4002
    i32 a = o;                                               // ERROR E4001
    i32 b = o.value;                                         // ERROR E4075
    o.get();                                                 // ERROR E4084
    r.is_some();                                             // ERROR E4084
    i32 c = o.or(1, 2);                                      // ERROR E4002
    bool d = o is ok(x);                                     // ERROR E4098
    bool e = r is some(x);                                   // ERROR E4098
    bool g = o is some(x);                                   // ERROR E4067
    if (o is some(v) || v > 0) {}                            // ERROR E4067, ERROR E3001
    if (!(o is some(w))) {}                                  // ERROR E4067
    if (o is some(v)) { i32 z = v; }                         // OK
    i32 after = v;                                           // ERROR E3001
    i32 h = 5;
    if (h is some(q)) {}                                     // ERROR E4098
    i32 t = try o;                                           // ERROR E4068
}
optional<i32> g1(result<i32, u8> r) { return some(try r); } // ERROR E4068
result<i32, u16> g2(result<i32, u8> r) { return ok(try r); } // ERROR E4068
optional<i32> g3(i32 x) { return some(try x); }             // ERROR E4068
optional<i32> g4(optional<i32> o) {
    defer { i32 z = try o; }                                 // ERROR E4066
    return o;
}
optional<i32> g5(optional<i32> o) { return some(try o); }   // OK
