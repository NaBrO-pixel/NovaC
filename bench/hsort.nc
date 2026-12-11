// Heap sort of xorshift-generated u32 values: data-dependent indexing,
// swaps through a mutable slice.
module hsort;
import std.io;
@config constexpr usize N = 1000000;
void sift(slice<u32> a, usize start, usize end) {
    usize root = start;
    while (2 * root + 1 < end) {
        usize child = 2 * root + 1;
        if (child + 1 < end && a[child] < a[child + 1]) child++;
        if (a[root] >= a[child]) return;
        u32 t = a[root];
        a[root] = a[child];
        a[child] = t;
        root = child;
    }
}
void heapsort(slice<u32> a) {
    usize n = a.len;
    usize i = n / 2;
    while (i > 0) { i--; sift(a, i, n); }
    usize end = n;
    while (end > 1) {
        end--;
        u32 t = a[0];
        a[0] = a[end];
        a[end] = t;
        sift(a, 0, end);
    }
}
int main(void) {
    u32[N] v = {};
    u32 x = 2463534242;
    for (usize i = 0; i < N; i++) {
        x = x ^ (x << 13);
        x = x ^ (x >> 17);
        x = x ^ (x << 5);
        v[i] = x;
    }
    heapsort(&mut v);
    u64 check = 0;
    for (usize i = 0; i < N; i += 1000) check = check + u64(v[i] >> 8);
    for (usize i = 1; i < N; i++) {
        if (v[i - 1] > v[i]) { io.println("unsorted"); return 1; }
    }
    io.println("{}", check);
    return 0;
}
