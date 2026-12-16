// mods/nodecl/lib.nc has no module declaration (E3033).
module import_nodecl;
import mods.nodecl.lib;
int main(void) { return lib.f(); }
