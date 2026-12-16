// alloc.map (F-523, D-090): a hash map in memory from an Allocator.
//
//     import alloc.map.{Map};
//     import std.heap.{Heap};
//     Map<str, i32, Heap> ages = Map::<str, i32, Heap>.with(Heap.new());
//     ages.insert("ada", 36);
//     str who = "ada";
//     if (ages.get(&who) is some(a)) { io.println("{}", *a); }
//
// Keys implement core.hash.Hash and core.ops.Eq (the integer types, bool
// and str do). Open addressing with linear probing; the table doubles
// when three quarters full. Keys and values are dropped when removed,
// replaced or when the Map is. Out of memory panics. Iteration is by slot:
// `slots()`, then `key_at(i)` and `value_at(i)` for i below it.
@mode(controlled) module alloc.map;
import core.hash.{Hash};
import core.ops.{Eq};
import core.mem;
import alloc.allocator.{Allocator};

constexpr u8 EMPTY = 0;
constexpr u8 FULL = 1;
constexpr u8 GONE = 2; // removed: probing continues past it

public struct Map<K: Hash + Eq, V, A: Allocator> {
    u8* state; K* keys; V* vals;
    usize cap;  // a power of two, or 0
    usize len;  // FULL slots
    usize used; // FULL and GONE slots
    A a;
}

impl<K: Hash + Eq, V, A: Allocator> Map<K, V, A> {
    // An empty Map that allocates from a; nothing is allocated yet.
    public Self with(A a) { return Self{null, null, null, 0, 0, 0, a}; }

    public usize len(const Self& self) { return self->len; }
    public bool is_empty(const Self& self) { return self->len == 0; }

    // The slot holding key, if any.
    optional<usize> find(const Self& self, const K& key) {
        if (self->cap == 0) { return none; }
        usize mask = self->cap - 1;
        usize i = usize(key->hash() & u64(mask));
        for (usize n = 0; n < self->cap; n++) {
            unsafe {
                u8 st = self->state[i];
                if (st == EMPTY) { return none; }
                if (st == FULL && *(self->keys + i) == *key) { return some(i); }
            }
            i = (i + 1) & mask;
        }
        return none;
    }

    public bool contains(const Self& self, const K& key) { return self->find(key).is_some(); }

    public optional<const V&> get(const Self& self, const K& key) {
        if (self->find(key) is some(i)) { unsafe { return some(&*(self->vals + i)); } }
        return none;
    }
    public optional<V&> get_mut(Self& self, const K& key) {
        if (self->find(key) is some(i)) { unsafe { return some(&mut *(self->vals + i)); } }
        return none;
    }

    // Maps key to value; the value it replaced, if any (the new key is
    // then dropped and the old one kept).
    public optional<V> insert(Self& self, K key, V value) {
        if (self->find(&key) is some(i)) {
            unsafe {
                V old = ptr_read::<V>(self->vals + i);
                ptr_write::<V>(self->vals + i, value);
                return some(old);
            }
        }
        if ((self->used + 1) * 4 > self->cap * 3) {
            self->resize(self->len * 2 >= self->cap ? (self->cap == 0 ? 8 : self->cap * 2) : self->cap);
        }
        usize mask = self->cap - 1;
        usize i = usize(key.hash() & u64(mask));
        unsafe {
            while (self->state[i] == FULL) { i = (i + 1) & mask; }
            if (self->state[i] == EMPTY) { self->used += 1; }
            self->state[i] = FULL;
            ptr_write::<K>(self->keys + i, key);
            ptr_write::<V>(self->vals + i, value);
        }
        self->len += 1;
        return none;
    }

    // The value of key, removed with it.
    public optional<V> remove(Self& self, const K& key) {
        if (self->find(key) is some(i)) {
            unsafe {
                self->state[i] = GONE;
                mem.drop(ptr_read::<K>(self->keys + i));
                self->len -= 1;
                return some(ptr_read::<V>(self->vals + i));
            }
        }
        return none;
    }

    // Drops every entry; the memory is kept.
    public void clear(Self& self) {
        for (usize i = 0; i < self->cap; i++) {
            unsafe {
                if (self->state[i] == FULL) {
                    mem.drop(ptr_read::<K>(self->keys + i));
                    mem.drop(ptr_read::<V>(self->vals + i));
                }
                self->state[i] = EMPTY;
            }
        }
        self->len = 0;
        self->used = 0;
    }

    // Slot-wise iteration: for i < slots(), key_at(i) and value_at(i) are
    // some for the slots holding an entry.
    public usize slots(const Self& self) { return self->cap; }
    public optional<const K&> key_at(const Self& self, usize i) {
        if (i >= self->cap) { return none; }
        unsafe {
            if (self->state[i] != FULL) { return none; }
            return some(&*(self->keys + i));
        }
    }
    public optional<const V&> value_at(const Self& self, usize i) {
        if (i >= self->cap) { return none; }
        unsafe {
            if (self->state[i] != FULL) { return none; }
            return some(&*(self->vals + i));
        }
    }

    // Moves every entry into a table of n slots (a power of two).
    void resize(Self& self, usize n) {
        u8* st = self->a.alloc(n, 1);
        u8* ks = self->a.alloc(sizeof(K) * n, alignof(K));
        u8* vs = self->a.alloc(sizeof(V) * n, alignof(V));
        if (st == null || ks == null || vs == null) { panic("Map: out of memory"); }
        K* keys = null;
        V* vals = null;
        unsafe {
            keys = ptr_cast::<K*>(ks);
            vals = ptr_cast::<V*>(vs);
            for (usize i = 0; i < n; i++) { st[i] = EMPTY; }
            usize mask = n - 1;
            for (usize i = 0; i < self->cap; i++) {
                if (self->state[i] != FULL) { continue; }
                K k = ptr_read::<K>(self->keys + i);
                usize j = usize(k.hash() & u64(mask));
                while (st[j] == FULL) { j = (j + 1) & mask; }
                st[j] = FULL;
                ptr_write::<K>(keys + j, k);
                ptr_write::<V>(vals + j, ptr_read::<V>(self->vals + i));
            }
        }
        self->release();
        self->state = st;
        self->keys = keys;
        self->vals = vals;
        self->cap = n;
        self->used = self->len;
    }

    // Frees the table's memory, without dropping entries.
    void release(Self& self) {
        if (self->cap == 0) { return; }
        unsafe {
            self->a.free(self->state, self->cap, 1);
            self->a.free(ptr_cast::<u8*>(self->keys), sizeof(K) * self->cap, alignof(K));
            self->a.free(ptr_cast::<u8*>(self->vals), sizeof(V) * self->cap, alignof(V));
        }
    }

    void drop(Self& self) {
        self->clear();
        self->release();
    }
}
