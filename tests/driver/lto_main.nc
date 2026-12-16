// -flto (F-703, D-073): whole-program optimisation across NovaC modules.
module lto_main;
import lto.calc;
import std.io;
int main(void) {
    io.println("{}", calc.sum_to(100));
    return 0;
}
