// Uses of imported modules (D-063): private and missing items through a
// qualified name, private types and fields, names of modules not imported, a local
// shadowing a module's name, and duplicate or clashing import names.
module modules_use;
import mods.lib;
import mods.lib as l2;
import mods.lib.{open_fn, Open as O};
import mods.lib.{open_fn};                   // ERROR E3030
i32 O() { return 0; }                        // ERROR E3030

void f(void) {
    i32 a = lib.open_fn() + l2.open_fn() + open_fn();
    O o = {1};
    lib.Open p = lib.Open{2};
    i32 b = lib.closed_fn();                 // ERROR E3032
    i32 c = lib.missing;                     // ERROR E3001
    lib.Closed q;                            // ERROR E3032
    other.Thing t;                           // ERROR E3001
    i32 lib = 3;                             // ERROR E3030
    lib.Sealed s = lib.seal();
    i32 d = s.shown;
    i32 e = s.secret;                        // ERROR E3032
    lib.Sealed u = {1, 2};                   // ERROR E3032
    i32 g = p.loud();                        // a public interface's method
    i32 h = p.hush();                        // ERROR E4084
}
int main(void) { return 0; }
