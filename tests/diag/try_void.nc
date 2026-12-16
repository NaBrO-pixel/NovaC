// `try` as a statement (D-093): on a result<void, E> it is not an unused
// value; on a result with a value, discarding that value still warns.
module tv;
result<void, i32> step(bool fail) { if (fail) return err(1); return ok(); }
result<i32, i32> count() { return ok(3); }
result<void, i32> run(bool f) {
    try step(f);
    try count();                                             // WARNING W4001
    i32 n = try count();
    if (n > 3) return err(n);
    return ok();
}
