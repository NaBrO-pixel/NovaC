// Methods are mangled as Type.method within the module (NOVAC_ABI.md §7);
// references are pointers.
module geom;
struct Point { f64 x; f64 y; }
impl Point {
    public f64 len2(const Self& self) { return self->x * self->x + self->y * self->y; }
    public void getMax(Self& self) { }
}
public void touch(i32& r) { *r = 1; }
// CHECK: define double @_NC4geomM5Point4len2(ptr %0)
// CHECK: define void @_NC4geomM5Point6getMax(ptr %0)
// CHECK: define void @_NC4geomM5touch(ptr %0)
