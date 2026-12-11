// The reference attributes are emitted at every level (D-074), on
// definitions and on declarations of other modules' functions, and not
// for C-convention functions, whose callers need not obey NovaC's rules.
module noalias0;
public struct Cell { public i32 v; }
public void set(Cell& c, const Cell& from) { c->v = from->v; }
public struct Opaque;
public void touch(Opaque& o) {}
extern "C" void c_side(i32& r) { *r = 1; }
// CHECK: define void @_NC8noalias0M3set(ptr noalias nonnull align 4 dereferenceable(4) %0, ptr noalias nonnull readonly align 4 dereferenceable(4) %1)
// CHECK: define void @_NC8noalias0M5touch(ptr noalias nonnull %0)
// CHECK: define void @c_side(ptr %0)
