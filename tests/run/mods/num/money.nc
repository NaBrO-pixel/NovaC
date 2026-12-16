// Imported by tests/run/operators.nc (D-084): a type whose operators
// come from core.ops implementations in this module.
@mode(controlled) module mods.num.money;
import core.ops;

public struct Cents { public i64 v; }
public Cents cents(i64 v) { return Cents{v}; }
impl ops.Add for Cents { public Cents add(const Self& self, const Self& o) { return Cents{self->v + o->v}; } }
impl ops.Ord for Cents {
    public i32 cmp(const Self& self, const Self& o) { return self->v < o->v ? -1 : self->v > o->v ? 1 : 0; }
}
