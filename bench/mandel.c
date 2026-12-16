#include <stdio.h>
#ifndef N
#define N 1500
#endif
#ifndef ITERS
#define ITERS 100
#endif
int main(void) {
    unsigned inside = 0;
    for (unsigned y = 0; y < N; y++) {
        double ci = (double)y * 2.0 / (double)N - 1.0;
        for (unsigned x = 0; x < N; x++) {
            double cr = (double)x * 3.0 / (double)N - 2.0;
            double zr = 0.0, zi = 0.0;
            unsigned k = 0;
            while (k < ITERS && zr * zr + zi * zi <= 4.0) {
                double t = zr * zr - zi * zi + cr;
                zi = 2.0 * zr * zi + ci;
                zr = t;
                k++;
            }
            if (k == ITERS) inside++;
        }
    }
    printf("%u\n", inside);
    return 0;
}
