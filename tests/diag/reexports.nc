// `public import` (D-079): importing what a facade does not re-export.
module reexports_diag;
import mods.facade;
import mods.facade.{seal};                      // ERROR E3032
import mods.facade.{hidden};                    // ERROR E3032
import mods.facade.{missing};                   // ERROR E3001
public import mods.lib.{closed_fn};             // ERROR E3032
