// Re-exports nlib.shapes (D-079), for tests/driver/reexport_main.nc: an
// importer of nlib.front alone depends on nlib.shapes's interface too.
module nlib.front;
public import nlib.shapes as sh;
public import nlib.shapes.{area};
public i32 version() { return 2; }
