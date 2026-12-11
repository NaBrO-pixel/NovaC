// Modules and imports (D-019, D-063): qualified (`shapes.f`) and renamed
// (`as sh`) module imports, item imports (`.{abs, twice as dbl}`), types,
// enums, constants, statics and methods of another module, an instance of
// another module's generic function (whose body calls a private function
// there) and generic struct, another module's interface as a bound and
// implemented here, and a destructor defined in another module. The
// imported modules are found under tests/run/mods and compiled with this one.
@mode(controlled) module modules;
import mods.geo.shapes;
import mods.geo.shapes as sh;
import mods.util.num.{abs, twice as dbl};
extern "C" c_int printf(const c_char* fmt, ...);

struct Local { i32 v; }
impl shapes.Show for Local { i32 show(const Self& self) { return self->v; } }

int main(void) {
    shapes.Point p = shapes.make(-3, 4);
    sh.Point q = sh.Point{1, 2};
    shapes.Kind k = shapes.Kind.LINE;
    unsafe { printf(c"%d %d %d %d %d\n", shapes.manhattan(p), p.sum(), q.flipped().x, i32(k), shapes.ORIGIN); }  // STDOUT: 7 1 2 3 0
    i32 made = 0;
    unsafe { made = shapes.CREATED; }
    unsafe { printf(c"%d %d %d\n", abs(-9), dbl(21), made); }  // STDOUT: 9 42 1

    shapes.Pair<i32, u8> pr = {.first = 5, .second = 6};
    i64 big = shapes.pick(false, i64(1), i64(2));
    Local l = {77};
    unsafe { printf(c"%d %lld %d %d %d\n", pr.first + i32(pr.second), big, shapes.pick(true, 8, 9), shapes.shown(&p), shapes.shown(&l)); }  // STDOUT: 11 2 8 -296 77
    // A method of `impl Show for Point` is as visible as the public interface.
    unsafe { printf(c"%d\n", p.show()); }  // STDOUT: -296
    // Methods of another module's generic impl, instantiated here (D-065).
    shapes.Boxed<i64> bx = shapes.Boxed::<i64>.of(i64(41));
    unsafe { printf(c"%lld\n", bx.get() + 1); }  // STDOUT: 42

    {
        shapes.Handle h1 = {10};
        shapes.Handle h2 = {20};
    }
    i32 rel = 0;
    unsafe { rel = shapes.RELEASED; }
    unsafe { printf(c"%d\n", rel); }  // STDOUT: 30
    return 0;
}
