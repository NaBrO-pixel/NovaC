// @interrupt on x86-64 (F-603, NOVAC_ABI.md §6.1): x86_intrcc, the frame
// the CPU pushed passed byval, and an optional error code.
// ARGS: --target=x86_64-novaris-kernel
@mode(kernel) module ix;
struct Frame { u64 rip; u64 cs; u64 rflags; u64 rsp; u64 ss; }
static u64 ticks = 0;
static u64 last_error = 0;
@interrupt void timer(const Frame& f) {
    unsafe { ticks = ticks + 1; }
}
@interrupt @export("page_fault") extern "C" void page_fault(const Frame& f, u64 error) {
    unsafe { last_error = error ^ f->rip; }
}
@interrupt void nmi(Frame* f) { }
// The IDT holds the handlers' addresses.
static void fn(Frame*) vectors = nmi;
// CHECK: @_NC2ixM7vectors = internal global ptr @_NC2ixM3nmi
// CHECK: define internal x86_intrcc void @_NC2ixM5timer(ptr byval(%struct.Frame) %0)
// CHECK: define x86_intrcc void @page_fault(ptr byval(%struct.Frame) %0, i64 %1)
// CHECK: define internal x86_intrcc void @_NC2ixM3nmi(ptr byval(%struct.Frame) %0)
