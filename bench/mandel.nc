// Mandelbrot set membership on a grid: f64 arithmetic and branches.
module mandel;
import std.io;
@config constexpr u32 N = 1500;
@config constexpr u32 ITERS = 100;
int main(void) {
    u32 inside = 0;
    for (u32 y = 0; y < N; y++) {
        f64 ci = f64(y) * 2.0 / f64(N) - 1.0;
        for (u32 x = 0; x < N; x++) {
            f64 cr = f64(x) * 3.0 / f64(N) - 2.0;
            f64 zr = 0.0;
            f64 zi = 0.0;
            u32 k = 0;
            while (k < ITERS && zr * zr + zi * zi <= 4.0) {
                f64 t = zr * zr - zi * zi + cr;
                zi = 2.0 * zr * zi + ci;
                zr = t;
                k++;
            }
            if (k == ITERS) inside++;
        }
    }
    io.println("{}", inside);
    return 0;
}
