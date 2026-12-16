#include <stdio.h>
#include <stdint.h>
#ifndef N
#define N 300000000
#endif
int main(void) {
    uint64_t h = 14695981039346656037ull;
    uint32_t x = 1;
    for (uint32_t i = 0; i < N; i++) {
        x = x * 1664525u + 1013904223u;
        h = (h ^ (uint64_t)(x >> 24)) * 1099511628211ull;
    }
    printf("%llu\n", (unsigned long long)h);
    return 0;
}
