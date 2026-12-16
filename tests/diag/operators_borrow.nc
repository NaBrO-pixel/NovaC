// Operator interfaces (D-084): `a + b` borrows both operands like the
// call `a.add(&b)` it stands for.
@mode(controlled) module operators_borrow;
import core.ops;
struct V { i32 x; }
impl ops.Add for V { V add(const Self& self, const Self& o) { return V{self->x + o->x}; } }
void f(void) {
    V a = {1};
    V& r = &mut a;
    V c = a + a;                 // ERROR E5012, ERROR E5012
    r->x = 2;
    V d = a + a;                 // the exclusive borrow has ended
}
int main(void) { return 0; }
