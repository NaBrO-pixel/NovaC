// The import graph has a cycle: mods.cyc_a -> mods.cyc_b -> mods.cyc_a (E3031).
module import_cycle;
import mods.cyc_a;
int main(void) { return cyc_a.a(); }
