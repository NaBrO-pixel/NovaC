// Unwrapping an empty optional.
i32 get(optional<i32> o) { return o.unwrap(); } // PANIC: unwrapped `none`
int main(void) {
    return get(none);
}
