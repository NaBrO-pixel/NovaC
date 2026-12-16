// alloc, core.num and core.mem (F-507, D-087): bounds on the allocator and
// on numeric helpers, Bump.over needing unsafe, and mem.swap of one place.
@mode(controlled) module alloc_lib;
import alloc.allocator.{Allocator, Bump};
import alloc.vec.{Vec};
import core.num;
import core.mem;

struct NotAlloc { u8 x; }
struct P { i32 x; }
static u8[16] buf = {};

void f() {
    Vec<i32, NotAlloc> bad;                                  // ERROR E4100
    Bump b = Bump.over(&mut buf[0], 16);                     // ERROR E6003
    P m = num.min(P{1}, P{2});                               // ERROR E4100
    i32 a = 1;
    mem.swap(&mut a, &mut a);                                // ERROR E5012
    f64 g = num.gcd(1.5, 2.5);                               // ERROR E4100
}
int main(void) { return 0; }
