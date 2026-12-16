// unwrap_err() of a success.
result<i32, u8> good() { return ok(1); }
int main(void) {
    return i32(good().unwrap_err()); // PANIC: unwrap_err() on an `ok`
}
