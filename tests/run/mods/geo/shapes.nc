// Imported by tests/run/modules.nc (D-063): public items of every kind.
@mode(controlled) module mods.geo.shapes;
import mods.util.num;

public struct Point { public i32 x; public i32 y; }
public enum Kind : u8 { DOT, LINE = 3 }
public constexpr i32 ORIGIN = 0;
public static i32 CREATED = 0;
static i32 SCALE = 1;
public struct Pair<A, B> { public A first; public B second; }
public interface Show { i32 show(const Self& self); }

public static i32 RELEASED = 0;
public struct Handle { public i32 id; }
impl Handle { void drop(Self& self) { unsafe { RELEASED += self->id; } } }

public Point make(i32 x, i32 y) {
    unsafe { CREATED += 1; }
    return Point{x, y};
}
public i32 manhattan(Point p) { return num.abs(p.x) + num.abs(p.y); }
impl Point {
    public i32 sum(const Self& self) { return (self->x + self->y) * scale(); }
    public Point flipped(const Self& self) { return Point{self->y, self->x}; }
}
impl Show for Point { i32 show(const Self& self) { return self->x * 100 + self->y; } }

// Private, but called from a public generic's body: instances compiled in
// other objects reach it through a hidden symbol.
i32 scale() {
    unsafe { return SCALE; }
}
public T pick<T: Copy>(bool first, T a, T b) { return first && scale() == 1 ? a : b; }
public i32 shown<T: Show>(const T& v) { return v->show() + scale() - 1; }

// A generic impl (D-065): its methods are instantiated in importers'
// objects; `swap` calls the private `scale`.
public struct Boxed<T> { public T v; }
impl<T: Copy> Boxed<T> {
    public Boxed<T> of(T v) { return Boxed<T>{v}; }
    public T get(const Self& self) { return scale() == 1 ? self->v : self->v; }
    T hidden_get(const Self& self) { return self->v; }
    // A method with a type parameter of its own (D-080).
    public Boxed<U> rebox<U>(const Self& self, U u) { return Boxed<U>{u}; }
}
