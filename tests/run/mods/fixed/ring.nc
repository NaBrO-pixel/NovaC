// Imported by tests/run/const_generics.nc (D-083): a generic type and
// functions with constant parameters, instantiated by the importer.
@mode(controlled) module mods.fixed.ring;

public constexpr usize DEFAULT = 3;

public struct Ring<T, constexpr usize N> { public T[N] slots; public usize head; }

impl<T: Copy, constexpr usize N> Ring<T, N> {
    public void put(Self& self, T v) {
        self->slots[self->head] = v;
        self->head = (self->head + 1) % N;
    }
    public T get(const Self& self, usize i) { return self->slots[i % N]; }
    public usize cap(const Self& self) { return N; }
}

public usize count<T, constexpr usize N>(const T[N]& a) { return N; }
