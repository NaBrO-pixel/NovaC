// core.mmio (F-607, D-069): memory-mapped device registers. An mmio<T> has
// the layout of T, and every read and write is one volatile access of the
// whole register (D-027): never merged, split, elided or reordered with
// other volatile accesses by the compiler. Hardware ordering against
// ordinary memory needs core.arch.io_barrier() (NOVAC_MEMORY_MODEL.md §8.5).
//
// A register exists at an address, so obtaining one is unsafe:
//     mmio<u32>* uart = ptr_from_addr::<mmio<u32>>(0x0900_0000);
// Reading and writing through it are then safe calls.
@mode(controlled) module core.mmio;

public struct mmio<T: Integer> {
    T reg;
}

impl<T: Integer> mmio<T> {
    // One volatile load of the register.
    public T read(const Self& self) {
        unsafe { return volatile_load::<T>(&self->reg); }
    }
    // One volatile store to the register.
    public void write(Self& self, T v) {
        unsafe { volatile_store::<T>(&mut self->reg, v); }
    }
}
