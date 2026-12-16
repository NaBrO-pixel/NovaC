// Destructors (D-053): `void drop(Self& self)` on a struct only, never
// called directly; union fields must be Copy; @nocopy takes no arguments.
@mode(controlled) module dr;
struct R { i32 v; }
impl R { void drop(Self& self) { } }
struct BadArgs { i32 v; }
impl BadArgs { void drop(const Self& self) { } }        // ERROR E4094
struct BadRet { i32 v; }
impl BadRet { i32 drop(Self& self) { return 0; } }      // ERROR E4094
struct Extra { i32 v; }
impl Extra { void drop(Self& self, i32 x) { } }         // ERROR E4094
struct NoRecv { i32 v; }
impl NoRecv { void drop() { } }                         // ERROR E4094
enum E { A, B }
impl E { void drop(Self& self) { } }                    // ERROR E4094
union U { i32 a; R r; }                                 // ERROR E4095
@nocopy struct K { i32 v; }
union V { i32 a; K k; }                                 // ERROR E4095
@nocopy(1) struct K2 { i32 v; }                         // ERROR E3041
@nocopy enum F { X }                                    // ERROR E3041
void f(R r, R& m) {
    r.drop();                                           // ERROR E5030
    R.drop(m);                                          // ERROR E5030
    m->drop();                                          // ERROR E5030
}
