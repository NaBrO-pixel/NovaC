// mods/wrong.nc declares another module than its path names (E3033).
module import_wrong;
import mods.wrong;
int main(void) { return wrong.w(); }
