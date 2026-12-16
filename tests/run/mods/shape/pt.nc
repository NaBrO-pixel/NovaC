// A type from another module that implements core.fmt.Display (D-085).
@mode(controlled) module mods.shape.pt;
import core.fmt;

public struct Pt { public i32 x; public i32 y; }
impl fmt.Display for Pt { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "{}:{}", self->x, self->y); } }
