// Function pointer types (D-049): `R fn(P...)`, with an optional
// `@callconv(c)` prefix; as parameters, locals, statics, fields, results.
module fnt;
struct Ops { i32 fn(i32) op; @callconv(c) c_int fn(const c_void*, usize) cb; }
static const i32 fn(i32) K = add1;
i32 fn(i32) pick(bool b) { return add1; }
void use(void fn() f, @callconv(c) void fn(i32) g) {
    i32 fn(i32, i64) h = two;
    @callconv(c) u8 fn() c = cf;
    f();
    ops.op(1);
}
