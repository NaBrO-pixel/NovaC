// Uses nlib.shapes only through nlib.front's re-exports (D-079); the
// driver cases in tests/run_tests.py compile it against the interfaces
// and check that linking another nlib.shapes is E8010.
@mode(controlled) module reexport_main;
import nlib.front;
extern "C" c_int printf(const c_char* fmt, ...);

i32 main() {
    front.sh.Point p = {.x = 6, .y = 7};
    unsafe { printf(c"%d %d\n", front.area(p), front.version()); }
    return 0;
}
