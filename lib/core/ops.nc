// core.ops (D-084): operator interfaces. A struct, union or enum that
// implements one gets the operator; a type parameter bounded by one may
// use it. The numeric types (and `T: Integer`) have the operators already
// and satisfy these bounds without an impl.
//
//     import core.ops;
//     impl ops.Add for Vec2 { Vec2 add(const Self& self, const Self& o) { ... } }
//     Vec2 c = a + b;    // a.add(&b)
@mode(controlled) module core.ops;

// `a == b` is `a.eq(&b)`; `a != b` is `!a.eq(&b)`.
public interface Eq { bool eq(const Self& self, const Self& other); }
// `a < b` is `a.cmp(&b) < 0`, and so on for <=, >, >=: negative, zero
// or positive as self is less than, equal to or greater than other.
public interface Ord { i32 cmp(const Self& self, const Self& other); }
// `a + b` is `a.add(&b)`; likewise -, *, / and %.
public interface Add { Self add(const Self& self, const Self& other); }
public interface Sub { Self sub(const Self& self, const Self& other); }
public interface Mul { Self mul(const Self& self, const Self& other); }
public interface Div { Self div(const Self& self, const Self& other); }
public interface Rem { Self rem(const Self& self, const Self& other); }
// `-a` is `a.neg()`.
public interface Neg { Self neg(const Self& self); }

// `str` compares by contents, bytewise (D-090): `a == b` when the bytes
// are equal, `a < b` in lexicographic order.
impl Eq for str {
    bool eq(const Self& self, const Self& other) {
        str a = *self;
        str b = *other;
        if (a.len != b.len) { return false; }
        for (usize i = 0; i < a.len; i++) { if (a[i] != b[i]) { return false; } }
        return true;
    }
}
impl Ord for str {
    i32 cmp(const Self& self, const Self& other) {
        str a = *self;
        str b = *other;
        usize n = a.len < b.len ? a.len : b.len;
        for (usize i = 0; i < n; i++) {
            if (a[i] != b[i]) { return a[i] < b[i] ? -1 : 1; }
        }
        return a.len < b.len ? -1 : a.len > b.len ? 1 : 0;
    }
}
