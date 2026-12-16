// The F-523 library and its compiler support (D-090): what the checker
// rejects.
@mode(controlled) module alloc_more_diag;
import core.ffi;
import core.hash;
import core.ops;
import alloc.map.{Map};
import alloc.string.{String};
import std.heap.{Heap};

struct NoHash { i32 v; }
impl hash.Hash for i32 { u64 hash(const Self& self) { return 0; } }   // ERROR E4093
impl ops.Eq for f64 { bool eq(const Self& self, const Self& o) { return true; } }  // ERROR E4093
impl hash.Hash for NoHash { u64 hash(const Self& self) { return 1; } }

void f(i32* p, i32 n) {
    slice<i32> a = slice_from_raw(p, 2);                    // ERROR E6003
    unsafe {
        slice<i32> b = slice_from_raw(n, 2);                // ERROR E4001
        slice<i32> c = slice_from_raw(p);                   // ERROR E4002
        slice<i32> d = slice_from_raw::<i32>(p, 1);         // ERROR E4002
        slice<const i32> e = slice_from_raw(ptr_cast::<const i32*>(p), 1);
        slice<i32> g = slice_from_raw(ptr_cast::<const i32*>(p), 1);  // ERROR E4001
    }
    Map<NoHash, i32, Heap> m = Map::<NoHash, i32, Heap>.with(Heap.new());  // ERROR E4100, ERROR E4100
    Map<f64, i32, Heap> fm = Map::<f64, i32, Heap>.with(Heap.new());       // ERROR E4100, ERROR E4100
    ffi.c_nothing x = 0;                                    // ERROR E3001
    str s = "a";
    bool lt = s < 1;                                        // ERROR E4001
}
int main(void) { return 0; }
