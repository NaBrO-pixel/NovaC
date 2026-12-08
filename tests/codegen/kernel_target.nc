// x86_64-novaris-kernel (NOVAC_ABI.md §10.2): no red zone, no implicit
// calls to memcpy/memset, inline asm in AT&T syntax, volatile MMIO
// accesses, and __nova_panic left to the kernel.
// ARGS: --target=x86_64-novaris-kernel -O2
@mode(kernel) module kt;
extern "C" u8 inb(u16 port) {
    u8 v = 0;
    unsafe { asm volatile ("inb %1, %0" : "=a"(v) : "Nd"(port)); }
    return v;
}
extern "C" u64 cr3() {
    u64 v = 0;
    unsafe { asm volatile ("mov %%cr3, %[out]" : [out] "=r"(v) : : "memory"); }
    return v;
}
extern "C" void mmio(usize base) {
    unsafe {
        u32* r = ptr_from_addr::<u32>(base);
        volatile_store::<u32>(r, volatile_load::<u32>(r) | 1);
    }
}
public u32 at(usize i) { u32[4] a = {1, 2, 3, 4}; return a[i]; }
// CHECK: declare void @__nova_panic(ptr) 
// CHECK: define zeroext i8 @inb(i16 zeroext %0)
// CHECK: asm sideeffect "inb $1, $0", "={ax},N{dx},
// CHECK: define i64 @cr3()
// CHECK: asm sideeffect "mov %cr3, $0", "=r,~{memory},
// CHECK: define void @mmio(i64 %0)
// CHECK: load volatile i32
// CHECK: store volatile i32
// CHECK: call void @__nova_panic(
// CHECK: noredzone nounwind "no-builtins"
// CHECK-NOT: dprintf
