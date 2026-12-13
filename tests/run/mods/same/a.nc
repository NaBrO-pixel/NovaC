// Declares Error and Kind; mods.same.b declares types of the same names
// (tests/run/same_type_names.nc, D-094).
@mode(controlled) module mods.same.a;
import core.fmt;
import std.io;

public struct Error { public i32 code; }
impl fmt.Display for Error { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "a.Error {}", self->code); } }

public enum Kind : u8 { First, Second }
impl fmt.Display for Kind { void fmt(const Self& self, fmt.Out& o) { o->write_str(*self == Kind.First ? "a.First" : "a.Second"); } }

// Formats an Error here, so this module's object holds its own instances.
public void show(const Error& e, Kind k) { io.println("in a: {} {}", e, k); }
