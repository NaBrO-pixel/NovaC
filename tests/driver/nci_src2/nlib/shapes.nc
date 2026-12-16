// Another version of tests/driver/nci_src/nlib/shapes.nc: area() takes
// a scale, so objects compiled against the first interface do not link (E8010).
module nlib.shapes;

public struct Point {
    public i32 x;
    public i32 y;
}

impl Point {
    public i32 sum(const Self& self) { return self->x + self->y + bias(); }
}

public interface Show { i32 show(const Self& self); }
impl Show for Point { i32 show(const Self& self) { return self->x * 10 + self->y; } }

public struct Pair<T> {
    public T a;
    public T b;
}

public T first<T: Copy>(const Pair<T>& p) { return p->a; }

public enum Color { RED, GREEN = 5 }

public constexpr i32 LIMIT = 40;
public constexpr i32 twice(i32 v) { return v * 2; }

// Private: the interface keeps its signature, which generic bodies need.
i32 bias() { return 100; }

public T pick<T: Copy>(T a, T b, bool first) {
    if (first && bias() > 0) { return a; }
    return b;
}

public i32 area(Point p, i32 scale) { return p.x * p.y * scale; }

public static i32 counter = 7;

@cfg(feature("never"))
public i32 hidden() { return 0; }
