// Imported by tests/run/reexports.nc and tests/diag/reexports.nc (D-079):
// a facade module re-exporting items and a module of others.
module mods.facade.api;
public import mods.util.num.{abs, twice as double};    // items, one renamed
public import mods.geo.shapes.{Point, Kind, ORIGIN, Pair, Show, make};
public import mods.geo.shapes as geo;                  // a module
import mods.util.num.{twice};                          // private: not re-exported
public i32 quad(i32 v) { return twice(twice(v)); }
