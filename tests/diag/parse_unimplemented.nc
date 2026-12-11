// Constructs of later phases are recognised and rejected, never ignored.
import core.mem;                    // ERROR E3034
interface Ord { }                   // OK since Phase 6 (D-061)
void f(i32 x) {
    defer f(1);                     // OK since Phase 6 (D-034)
}
