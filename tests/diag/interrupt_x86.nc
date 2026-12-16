// @interrupt on x86-64 (F-603): the handler signatures x86_intrcc allows
// (E7041), no direct calls (E7042), kernel functions only (E3041).
// ARGS: --target=x86_64-linux-gnu
@mode(kernel) module ibad;
struct Frame { u64 rip; u64 cs; u64 rflags; u64 rsp; u64 ss; }
@interrupt void ok(const Frame& f) { }
@interrupt void ok2(Frame* f, u64 code) { }
@interrupt i32 ret(const Frame& f) { return 0; }             // ERROR E7041
@interrupt void noargs() { }                                 // ERROR E7041
@interrupt void by_value(Frame f) { }                        // ERROR E7041
@interrupt void code32(const Frame& f, u32 code) { }         // ERROR E7041
@interrupt void three(const Frame& f, u64 a, u64 b) { }      // ERROR E7041
@interrupt void scalar(const u64& f) { }                     // ERROR E7041
@interrupt(machine) void level(const Frame& f) { }           // ERROR E3041
@interrupt @naked void both(const Frame& f) { asm("iretq"); } // ERROR E3041
@interrupt extern "C" void imported(const Frame& f);         // ERROR E3041
struct S { i32 v; }
impl S { @interrupt void m(const Self& self) { } }           // ERROR E3041
void call(const Frame& f) {
    ok(f);                                                   // ERROR E7042
}
int main(void) { return 0; }
