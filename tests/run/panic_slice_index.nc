// Indexing a slice past its length.
i32 get(slice<const i32> s, usize i) { return s[i]; } // PANIC: index out of bounds
int main(void) {
    i32[4] a = {1, 2, 3, 4};
    slice<const i32> s = &a;
    return get(s.sub(1, 3), 2);
}
