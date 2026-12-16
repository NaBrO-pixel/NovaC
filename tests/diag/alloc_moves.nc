// alloc (F-507, D-087): Box.into_inner consumes the Box.
@mode(controlled) module alloc_moves;
import alloc.boxed.{Box};
import std.heap.{Heap};

struct R { i32 id; }
impl R { void drop(Self& self) {} }

int main(void) {
    Box<R, Heap> b = Box::<R, Heap>.new(Heap.new(), R{1});
    R r = b.into_inner();
    i32 n = b.get()->id;                                     // ERROR E5001
    return 0;
}
