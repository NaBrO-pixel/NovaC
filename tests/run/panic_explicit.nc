// panic("message") (NOVAC_SPEC.md §11): a builtin taking a string literal;
// it ends the path, so a function needs no return after it.
module panic_explicit;

i32 pick(i32 k) {
    if (k == 0) { return 10; }
    panic("no such choice");   // PANIC: no such choice
}

int main(void) {
    i32 a = pick(0);
    i32 b = pick(a - 10 + 1);
    return b;
}
