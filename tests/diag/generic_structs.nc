// Generic structs and unions (D-062): type-argument count and presence,
// bounds, void and reference arguments, lifetime and constant parameters,
// duplicate parameters, infinite size through a parameter, distinct
// instances, and a generic body's error reported once, not per instance.
@mode(controlled) module gstruct_diag;
interface Show { i32 show(const Self& self); }
struct Pair<A, B> { A first; B second; }
struct Shown<T: Show> { T v; }
struct Mixed<'a, T> { const T&'a r; }                  // valid since D-077
struct CParam<constexpr usize N> { i32 x; }            // valid since D-083
struct Dup<T, T> { T a; }                              // ERROR E3002
struct Inf<T> { Inf<T> inner; }                        // ERROR E4080
struct Unk<T> { Nope<T> n; }                           // ERROR E3001
i32 once<T>(T* p) { return *p; }                       // ERROR E6003
void f(i32 x) {
    Pair p0 = {1, 2};                                  // ERROR E4101
    Pair<i32> p1 = {};                                 // ERROR E4101
    Pair<i32, i32, i32> p2 = {};                       // ERROR E4101
    Shown<i32> s = {};                                 // ERROR E4100
    Pair<void, i32> v = {};                            // ERROR E4104
    Pair<const i32&, i32> r = {&x, 1};                 // valid since D-082
    Pair<i32, i32> ok = {1, 2};
    Pair<u8, i32> wrong = ok;                          // ERROR E4001
    i32 a = once(&mut x);
    i64 b = once::<i64>(null);
}
int main(void) { return 0; }
struct Plain { i32 x; }
void g(Plain<i32> p) { }                              // ERROR E4101
