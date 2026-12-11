// `public import` (D-079): a re-exported name collides like any import.
module reexports_bad;
public import mods.lib.{open_fn};
public i32 open_fn() { return 0; }              // ERROR E3030
