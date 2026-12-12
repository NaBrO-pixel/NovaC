// alloc.string (F-523, D-090): a growable byte string in memory from an
// Allocator. The bytes are not checked to be UTF-8, as `str` is not.
//
//     import alloc.string.{String};
//     import std.heap.{Heap};
//     String<Heap> s = String::<Heap>.from("n = ", Heap.new());
//     fmt.write_to(&mut s, "{}", 42);
//     io.println("{}", s);        // n = 42
//
// A String is a Write sink and is Display; `==` compares contents, and it
// hashes as its str does, so it can be an alloc.map key.
@mode(controlled) module alloc.string;
import core.fmt;
import core.hash;
import core.ops;
import alloc.allocator.{Allocator};
import alloc.vec.{Vec};

public struct String<A: Allocator> { Vec<u8, A> bytes; }

impl<A: Allocator> String<A> {
    // An empty String that allocates from a; nothing is allocated yet.
    public Self with(A a) { return Self{Vec::<u8, A>.with(a)}; }
    // A copy of s.
    public Self from(str s, A a) {
        Self r = Self.with(a);
        r.push_str(s);
        return r;
    }

    public usize len(const Self& self) { return self->bytes.len(); }
    public bool is_empty(const Self& self) { return self->bytes.len() == 0; }
    public usize capacity(const Self& self) { return self->bytes.capacity(); }
    public void reserve(Self& self, usize n) { self->bytes.reserve(n); }

    public void push(Self& self, u8 b) { self->bytes.push(b); }
    public void push_str(Self& self, str s) {
        self->bytes.reserve(s.len);
        for (usize i = 0; i < s.len; i++) { self->bytes.push(s[i]); }
    }
    // The last byte, removed; none when empty.
    public optional<u8> pop(Self& self) { return self->bytes.pop(); }
    // Keeps the first n bytes (n <= len).
    public void truncate(Self& self, usize n) {
        while (self->bytes.len() > n) { self->bytes.pop(); }
    }
    public void clear(Self& self) { self->bytes.clear(); }

    // The bytes, borrowing the String.
    public str as_str(const Self& self) { return self->bytes.as_slice(); }
    public bool equals(const Self& self, str s) {
        str t = self->as_str();
        if (t.len != s.len) { return false; }
        for (usize i = 0; i < s.len; i++) { if (t[i] != s[i]) { return false; } }
        return true;
    }
}

impl<A: Allocator> fmt.Write for String<A> {
    void write_str(Self& self, str s) { self->push_str(s); }
}

impl<A: Allocator> fmt.Display for String<A> {
    void fmt(const Self& self, fmt.Out& o) { o->write_str(self->as_str()); }
}

impl<A: Allocator> ops.Eq for String<A> {
    bool eq(const Self& self, const Self& other) { return self->equals(other->as_str()); }
}

impl<A: Allocator> hash.Hash for String<A> {
    u64 hash(const Self& self) { return hash.bytes(self->as_str()); }
}
