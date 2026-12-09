// A sub-slice whose start is after its end.
str cut(str s, usize a, usize b) { return s.sub(a, b); } // PANIC: slice range start is after its end
int main(void) {
    return i32(cut("abc", 2, 1).len);
}
