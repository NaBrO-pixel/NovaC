// Constant generic parameters (D-083): negative tests.
@mode(controlled) module const_generics_bad;

struct Buf<T, constexpr usize N> { T[N] items; }   // ERROR E4089
struct Arr<constexpr usize N> { u8[N] d; }
i32 times<constexpr u8 K>(i32 x) { return x * i32(K); }
void f8<T>() { }
void f1<constexpr f32 X>() { }                     // ERROR E4104
void f2<constexpr usize N>(N x) { }                // ERROR E4083
void f3<T, constexpr usize N>(T[N + 1] a) { }      // ERROR E9001
void f4<constexpr usize N, constexpr usize N>() { } // ERROR E3002
void f5<constexpr usize N>() { N = 3; }            // ERROR E4004
void f6<constexpr usize N>() { u8[N] a = {1, 2}; } // ERROR E9001
void f7<constexpr usize N>() { const usize* p = &N; }  // ERROR E4004
interface I<constexpr usize N> { }                 // ERROR E9001

int main(void) {
    i32 x = 2;
    usize n = 3;
    times::<i32>(1);                               // ERROR E4101
    f8::<4>();                                     // ERROR E4101
    times::<x>(1);                                 // ERROR E4001
    times::<300>(1);                               // ERROR E4041
    Arr<n> q = {};                                 // ERROR E4089
    Buf<i32, 0> z = {};                            // note: in the instance
    Buf<4, i32> w = {};                            // ERROR E4101, ERROR E4101
    Arr<3> ok = {};
    Arr<(1 + 2)> same = ok;
    Arr<4> other = ok;                             // ERROR E4001
    return 0;
}
