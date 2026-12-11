// Imported by tests/diag/modules.nc.
module mods.lib;
public i32 open_fn() { return 1; }
i32 closed_fn() { return 2; }
public struct Open { public i32 x; }
public struct Sealed { i32 secret; public i32 shown; }
public Sealed seal() { return Sealed{1, 2}; }
struct Closed { i32 x; }
