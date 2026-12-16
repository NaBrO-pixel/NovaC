// A sub-slice ending past the slice.
str cut(str s, usize n) { return s.sub(0, n); } // PANIC: slice range end is out of bounds
int main(void) {
    return i32(cut("abc", 4).len);
}
