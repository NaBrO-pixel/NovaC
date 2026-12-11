// Imports (D-063): missing modules, private and missing items, duplicate
// and clashing names, shadowing a module's name, and qualified names of
// modules that were not imported. The cycle and module-name mismatch
// diagnostics are located in the imported files: see tests/driver cases.
module modules;
import mods.lib;
import mods.lib as l2;
import mods.lib.{open_fn, Open as O};
import mods.nowhere;                         // ERROR E3034
import mods.lib.{closed_fn};                 // ERROR E3032
import mods.lib.{absent};                    // ERROR E3001
