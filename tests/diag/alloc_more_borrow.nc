// Borrows through the F-523 containers (D-090): a Vec slice, a Map value
// and a String's str keep their container borrowed.
@mode(controlled) module alloc_more_borrow;
import alloc.vec.{Vec};
import alloc.map.{Map};
import alloc.string.{String};
import std.heap.{Heap};
import std.io;

void f() {
    Vec<i32, Heap> v = Vec::<i32, Heap>.with(Heap.new());
    v.push(1);
    slice<i32> m = v.as_mut_slice();
    v.push(2);                                              // ERROR E5012
    m[0] = 3;
    Map<i32, i32, Heap> mp = Map::<i32, i32, Heap>.with(Heap.new());
    i32 k = 1;
    auto r = mp.get(&k);
    mp.insert(2, 2);                                        // ERROR E5011
    io.println("{}", r);
    String<Heap> s = String::<Heap>.with(Heap.new());
    str t = s.as_str();
    s.push_str("x");                                        // ERROR E5011
    io.println("{}", t);
}
int main(void) { f(); return 0; }
