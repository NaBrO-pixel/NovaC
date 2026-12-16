module geom;
struct Point { f64 x; f64 y; }
impl Point {
    public f64 len2(const Self& self) { return self->x * self->x + self->y * self->y; }
    void scale(Self& self, f64 k) { self->x *= k; }
    Self origin() { return Self{0.0, 0.0}; }
}
impl Shape for Point { }
void use(Point& p, const i32& n) {
    p->scale(2.0);
    f64 l = p->len2() + Point.origin().len2() + Self.origin().x;
}
