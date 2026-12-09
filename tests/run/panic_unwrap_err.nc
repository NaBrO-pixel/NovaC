// Unwrapping an error.
result<i32, u8> fail(u8 c) { return err(c); }
int main(void) {
    return fail(3).unwrap(); // PANIC: unwrapped an `err`
}
