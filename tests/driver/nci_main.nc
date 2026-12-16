// Imports nlib.shapes through its interface file only (D-064): the
// driver cases in tests/run_tests.py write {tmp}/ifc/nlib/shapes.nci.
@mode(controlled) module nci_main;
import nlib.shapes;
import nlib.shapes.{Pair, Show};
extern "C" c_int printf(const c_char* fmt, ...);

constexpr i32 BIG = shapes.twice(shapes.LIMIT);

i32 main() {
    shapes.Point p = shapes.Point{3, 4};
    Pair<i32> q = Pair<i32>{8, 9};
    i32 k = shapes.pick(shapes.area(p), p.sum(), false);
    unsafe {
        printf(c"%d %d %d %d %d %d\n", k, p.show(), shapes.first(&q), BIG, i32(shapes.Color.GREEN), shapes.counter);
    }
    return 0;
}
