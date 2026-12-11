// `public import` re-exports (D-079): items reached through a facade
// module qualified (`api.abs`) and through an import list, renamed on
// re-export (`double`), types, enums, constants, generic types and
// interfaces re-exported, a re-exported module (`geo`), and re-exports of
// re-exports. A re-exported item is the same item as the original: the
// types are interchangeable.
@mode(controlled) module reexports;
import mods.facade.api;
import mods.facade.api.{double, Point as P, geo};
import mods.facade.top;
import mods.geo.shapes;
import std.io;

struct Mine { i32 v; }
impl api.Show for Mine { i32 show(const Self& self) { return self->v; } }

i32 len(shapes.Point p) { return shapes.manhattan(p); }

int main(void) {
    io.println("{} {} {}", api.abs(-4), double(5), api.quad(3));     // STDOUT: 4 10 12
    P p = api.make(2, -6);
    io.println("{} {}", len(p), geo.manhattan(p));                     // STDOUT: 8 8
    api.Kind k = api.Kind.LINE;
    io.println("{} {}", i32(k), api.ORIGIN);                           // STDOUT: 3 0
    api.Pair<i32, i32> pr = {.first = 1, .second = 2};
    Mine m = {5};
    io.println("{} {}", pr.first + pr.second, shapes.shown(&m));       // STDOUT: 3 5
    top.geo.Point t = shapes.Point{.x = 1, .y = 1};   // a type through a re-exported module
    io.println("{} {}", top.magnitude(-7), top.geo.manhattan(t));      // STDOUT: 7 2
    return 0;
}
