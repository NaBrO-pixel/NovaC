// Stack-size reports (F-804): --emit-stack-sizes prints each function's
// frame; --max-stack=N rejects larger ones (E7050).
@mode(controlled) module stack_sizes;
extern "C" void consume(u8* p);
@export("leaf") extern "C" i32 leaf(i32 x) { return x + 1; }
@export("big") extern "C" void big() {
    u8[8192] buf = {};
    unsafe { consume(&mut buf[0]); }
}
@export("small") extern "C" void small() {
    u8[64] buf = {};
    unsafe { consume(&mut buf[0]); }
}
