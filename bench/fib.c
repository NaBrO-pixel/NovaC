#include <stdio.h>
#ifndef N
#define N 39
#endif
static unsigned long long fib(unsigned n) {
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
}
int main(void) {
    printf("%llu\n", fib(N));
    return 0;
}
