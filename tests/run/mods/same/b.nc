// The same type names as mods.same.a, with other layouts (D-094).
@mode(controlled) module mods.same.b;
import core.fmt;
import std.io;

public struct Error { public u8[16] text; public usize len; }
impl fmt.Display for Error {
    void fmt(const Self& self, fmt.Out& o) {
        str all = &self->text;
        fmt.put(o, "b.Error '{}'", all.sub(0, self->len));
    }
}

public enum Kind : u32 { Only = 7 }
impl fmt.Display for Kind { void fmt(const Self& self, fmt.Out& o) { fmt.put(o, "b.Only {}", u32(*self)); } }

// Formats an Error here, so this module's object holds its own instances.
public void show(const Error& e, Kind k) { io.println("in b: {} {}", e, k); }
