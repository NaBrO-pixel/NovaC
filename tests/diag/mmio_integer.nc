// mmio<T> needs an integer T (the built-in `Integer` bound, D-069), and the
// bound is the compiler's: no impl block can provide it.
@mode(controlled) module mmio_bad;
import core.mmio.{mmio};
struct S { i32 a; }
void f(mmio<f32>* p) { }                     // ERROR E4100
void g(mmio<S>* q) { }                       // ERROR E4100
void h(mmio<u64>* ok, mmio<i8>* ok2, mmio<usize>* ok3) { }
impl Integer for S { }                       // ERROR E4104
T twice<T: Integer>(T x) { return x; }
i32 use_it() { return twice::<i32>(4) + i32(twice::<u8>(1)); }
bool bad() { return twice::<bool>(true); }   // ERROR E4100
int main(void) { return 0; }
