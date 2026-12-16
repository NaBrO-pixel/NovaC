#include <stdio.h>
#include <stdint.h>
#include <stddef.h>
#ifndef N
#define N 1000000
#endif
static void sift(uint32_t *a, size_t start, size_t end) {
    size_t root = start;
    while (2 * root + 1 < end) {
        size_t child = 2 * root + 1;
        if (child + 1 < end && a[child] < a[child + 1]) child++;
        if (a[root] >= a[child]) return;
        uint32_t t = a[root];
        a[root] = a[child];
        a[child] = t;
        root = child;
    }
}
static void heapsort(uint32_t *a, size_t n) {
    size_t i = n / 2;
    while (i > 0) { i--; sift(a, i, n); }
    size_t end = n;
    while (end > 1) {
        end--;
        uint32_t t = a[0];
        a[0] = a[end];
        a[end] = t;
        sift(a, 0, end);
    }
}
int main(void) {
    static uint32_t v[N];
    uint32_t x = 2463534242u;
    for (size_t i = 0; i < N; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        v[i] = x;
    }
    heapsort(v, N);
    uint64_t check = 0;
    for (size_t i = 0; i < N; i += 1000) check += v[i] >> 8;
    for (size_t i = 1; i < N; i++)
        if (v[i - 1] > v[i]) { puts("unsorted"); return 1; }
    printf("%llu\n", (unsigned long long)check);
    return 0;
}
