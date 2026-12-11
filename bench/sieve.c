#include <stdio.h>
#ifndef N
#define N 2000000
#endif
#ifndef REPS
#define REPS 60
#endif
int main(void) {
    static unsigned char composite[N];
    unsigned long count = 0;
    for (unsigned r = 0; r < REPS; r++) {
        for (unsigned long i = 0; i < N; i++) composite[i] = 0;
        count = 0;
        for (unsigned long i = 2; i < N; i++) {
            if (composite[i] == 0) {
                count++;
                for (unsigned long j = i * i; j < N; j += i) composite[j] = 1;
            }
        }
    }
    printf("%lu\n", count);
    return 0;
}
