// Operator interfaces (D-084): negative tests.
@mode(controlled) module operators_bad;
import core.ops;

struct V { i32 x; }
enum Color : u8 { Red, Green }
impl ops.Add for V { V add(const Self& self, const Self& o) { return V{self->x + o->x}; } }
impl ops.Eq for Color { bool eq(const Self& self, const Self& o) { return true; } }  // ERROR E4104
struct W { i32 x; }
impl ops.Add for W { W add(Self self, W o) { return self; } }       // ERROR E4102
T plain<T>(T a, T b) { return a + b; }                              // ERROR E4011
T neg<T: Integer>(T a) { return -a; }                               // ERROR E4011
T big<T: Integer>(T a) { return a + 200; }                          // ERROR E4041
bool lt<T: ops.Eq>(T a, T b) { return a < b; }                      // ERROR E4011
void f(V a, V b) {
    V c = a * b;                                                     // ERROR E4011
    bool l = a < b;                                                  // ERROR E4011
    bool e = a == b;                                                 // ERROR E4011
    V d = -a;                                                        // ERROR E4011
    a += b;                                                          // ERROR E4011
    V ok = a + b;
}
int main(void) { return 0; }
