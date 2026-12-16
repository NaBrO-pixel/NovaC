#include <stdio.h>
#ifndef N
#define N 200
#endif
#ifndef REPS
#define REPS 60
#endif
static double a[N][N], b[N][N], c[N][N];
int main(void) {
    for (unsigned long i = 0; i < N; i++)
        for (unsigned long j = 0; j < N; j++) {
            a[i][j] = (double)((i * 7 + j * 3) % 17) / 8.0;
            b[i][j] = (double)((i * 5 + j * 11) % 13) / 4.0;
        }
    double trace = 0.0;
    for (unsigned r = 0; r < REPS; r++) {
        for (unsigned long i = 0; i < N; i++)
            for (unsigned long j = 0; j < N; j++) c[i][j] = 0.0;
        for (unsigned long i = 0; i < N; i++)
            for (unsigned long k = 0; k < N; k++) {
                double aik = a[i][k];
                for (unsigned long j = 0; j < N; j++) c[i][j] = c[i][j] + aik * b[k][j];
            }
        trace = 0.0;
        for (unsigned long i = 0; i < N; i++) trace = trace + c[i][i];
    }
    printf("%lld\n", (long long)trace);
    return 0;
}
