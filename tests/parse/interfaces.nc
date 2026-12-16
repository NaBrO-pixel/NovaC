// interface declarations, `impl I for T`, generic parameters with bounds
// and explicit type arguments (D-061).
interface Shape {
    i64 area(const Self& self);
    @cfg(false) void hidden(Self& self);
    void grow(Self& self, i64 by);
}
impl Shape for Sq { i64 area(const Self& self) { return 0; } }
T pick<T: Shape + Copy, U>(T a, U b) { return a; }
void f() { pick::<Sq, i32>(s, 1); }
