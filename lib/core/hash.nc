// core.hash (F-523, D-090): hashing for hash maps. The integer types, bool
// and str implement Hash here; a struct, union or enum implements it with
// an impl block, usually by combining its fields' hashes:
//
//     impl hash.Hash for Point {
//         u64 hash(const Self& self) { return hash.combine(self->x.hash(), self->y.hash()); }
//     }
//
// Equal values (by core.ops.Eq) must have equal hashes. The hashes are not
// designed to resist inputs chosen to collide.
@mode(controlled) module core.hash;

public interface Hash { u64 hash(const Self& self); }

// A 64-bit integer's bits, mixed so that nearby values spread out
// (the splitmix64 finaliser).
public u64 mix(u64 x) {
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
    return x ^ (x >> 31);
}

// Bytes, by FNV-1a, then mixed. All arithmetic here wraps (`*%`, `+%`).
public u64 bytes(slice<const u8> b) {
    u64 h = 0xcbf29ce484222325;
    for (usize i = 0; i < b.len; i++) { h = (h ^ u64(b[i])) *% 0x100000001b3; }
    return mix(h);
}

// Two hashes as one, order-dependent.
public u64 combine(u64 a, u64 b) { return mix(a ^ (b +% 0x9e3779b97f4a7c15 +% (a << 6) +% (a >> 2))); }

impl Hash for i8 { u64 hash(const Self& self) { return mix(u64(i64(*self))); } }
impl Hash for i16 { u64 hash(const Self& self) { return mix(u64(i64(*self))); } }
impl Hash for i32 { u64 hash(const Self& self) { return mix(u64(i64(*self))); } }
impl Hash for i64 { u64 hash(const Self& self) { return mix(bitcast::<u64>(*self)); } }
impl Hash for isize { u64 hash(const Self& self) { return mix(bitcast::<u64>(i64(*self))); } }
impl Hash for u8 { u64 hash(const Self& self) { return mix(u64(*self)); } }
impl Hash for u16 { u64 hash(const Self& self) { return mix(u64(*self)); } }
impl Hash for u32 { u64 hash(const Self& self) { return mix(u64(*self)); } }
impl Hash for u64 { u64 hash(const Self& self) { return mix(*self); } }
impl Hash for usize { u64 hash(const Self& self) { return mix(u64(*self)); } }
impl Hash for i128 {
    u64 hash(const Self& self) { u128 v = bitcast::<u128>(*self); return combine(mix(truncate::<u64>(v)), mix(truncate::<u64>(v >> 64))); }
}
impl Hash for u128 {
    u64 hash(const Self& self) { return combine(mix(truncate::<u64>(*self)), mix(truncate::<u64>(*self >> 64))); }
}
impl Hash for bool { u64 hash(const Self& self) { return mix(*self ? 1 : 0); } }
impl Hash for str { u64 hash(const Self& self) { return bytes(*self); } }
