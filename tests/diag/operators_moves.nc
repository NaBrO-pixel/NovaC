// Operator interfaces (D-084): operands are borrowed, not moved, so a
// non-Copy value can be used again; the operator's result is a new value.
@mode(controlled) module operators_moves;
import core.ops;
@nocopy struct N { i32 x; }
impl ops.Add for N { N add(const Self& self, const Self& o) { return N{self->x + o->x}; } }
void f(void) {
    N n = {1};
    N m = n + n;
    N k = n;
    N z = n + m;                 // ERROR E5001
}
int main(void) { return 0; }
