// `public import` (D-079): using what a facade does not re-export.
module reexports_use;
import mods.facade;

i32 f(void) {
    i32 a = facade.open_fn() + facade.inner.open_fn();
    i32 b = facade.seal().shown;                // ERROR E3032
    i32 c = facade.hidden.open_fn();            // ERROR E3032
    i32 d = facade.inner.closed_fn();           // ERROR E3032
    facade.inner.Open o = {1};
    facade.hidden.Open h = {1};                 // ERROR E3001
    return a + b + c + d + o.x + h.x;
}
