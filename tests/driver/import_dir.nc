// Imports a module found only through -I (D-063).
@mode(controlled) module import_dir;
import mods.util.num;
extern "C" c_int printf(const c_char* fmt, ...);
int main(void) {
    unsafe { printf(c"%d\n", num.twice(21)); }
    return 0;
}
