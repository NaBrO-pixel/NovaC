// mmio<T> (core.mmio) and core.arch (F-607, D-069): a register simulated by
// ordinary memory, read and written with volatile accesses; the counter,
// the spin hint and the I/O barrier, which run at any privilege level.
@mode(controlled) module mmio_arch;
import core.mmio.{mmio};
import core.arch;
import std.io;

struct Uart { mmio<u32> data; mmio<u32> status; mmio<u8> ctrl; }
static u32[4] fake = {5, 7, 0, 0};

int main(void) {
    mmio<u32>* r = null;
    Uart* u = null;
    unsafe {
        r = ptr_cast_mut::<mmio<u32>*>(&mut fake[1]);
        u = ptr_cast_mut::<Uart*>(&mut fake[0]);
    }
    u32 v = 0;
    unsafe {
        v = r->read();          // 7
        r->write(v * 6);        // 42
        u->data.write(u->status.read() + 1); // fake[0] = 43
        u->ctrl.write(0xff);
    }
    arch.io_barrier();
    u64 t0 = arch.ticks();
    for (i32 i = 0; i < 1000; i++) arch.spin_hint();
    u64 t1 = arch.ticks();
    unsafe { io.println("{} {} {} {}", fake[0], fake[1], fake[2], t1 >= t0); }
    return sizeof(mmio<u16>) == 2 && sizeof(Uart) == 12 ? 0 : 1;
}
// STDOUT: 43 42 255 true
