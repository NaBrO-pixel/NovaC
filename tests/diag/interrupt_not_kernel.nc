// @interrupt needs a @mode(kernel) module (E6002).
@mode(controlled) module ick;
struct Frame { u64 rip; u64 cs; u64 rflags; u64 rsp; u64 ss; }
@interrupt void irq(const Frame& f) { }                      // ERROR E6002
int main(void) { return 0; }
