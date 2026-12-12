// alloc (F-507, D-087): a reference to an element borrows the Vec, so the
// Vec cannot grow (and move its elements) while the reference is used.
@mode(controlled) module alloc_borrow;
import alloc.vec.{Vec};
import std.heap.{Heap};

int main(void) {
    Vec<i32, Heap> v = Vec::<i32, Heap>.with(Heap.new());
    v.push(1);
    const i32& first = v.at(0);
    v.push(2);                                               // ERROR E5011
    i32 k = *first;
    return 0;
}
