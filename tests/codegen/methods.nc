// Methods are mangled as Type.method within the module (NOVAC_ABI.md §7);
// references are pointers, with the borrow rules' attributes (D-074).
module geom;
struct Point { f64 x; f64 y; }
impl Point {
    public f64 len2(const Self& self) { return self->x * self->x + self->y * self->y; }
    public void getMax(Self& self) { }
}
public void touch(i32& r) { *r = 1; }
// CHECK: define double @_NC4geomM5Point4len2(ptr noalias nonnull readonly align 8 dereferenceable(16) %0)
// CHECK: define void @_NC4geomM5Point6getMax(ptr noalias nonnull align 8 dereferenceable(16) %0)
// CHECK: define void @_NC4geomM5touch(ptr noalias nonnull align 4 dereferenceable(4) %0)
