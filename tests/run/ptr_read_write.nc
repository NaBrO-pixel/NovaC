// ptr_read::<T> and ptr_write::<T> (D-072): ptr_read copies *p bitwise and
// leaves it owning its value; ptr_write moves a value into *p without
// dropping the old one. Together they move a non-Copy value through raw
// memory exactly once, which std.thread relies on. And `f::<T>` names an
// instance of a generic function as a function pointer.
@mode(controlled) module ptr_read_write;
import std.io;
extern "C" c_void* malloc(usize n);
extern "C" void free(c_void* p);

struct Noisy { i32 id; }
impl Noisy {
    void drop(Self& self) { io.println("drop {}", self->id); }
}

T ident<T>(T x) { return x; }
i32 apply(i32 fn(i32) f, i32 v) { return f(v); }

int main(void) {
    unsafe {
        Noisy* slot = ptr_cast_mut::<Noisy*>(malloc(sizeof(Noisy)));
        Noisy a = {1};
        ptr_write::<Noisy>(slot, a);           // a moves into *slot: not dropped here
        Noisy b = {2};
        ptr_write::<Noisy>(slot, b);           // overwrites 1 without dropping it
        io.println("written");
        {
            Noisy c = ptr_read::<Noisy>(slot); // the only owner of 2 from here
            io.println("read {}", c.id);
        }                                      // drop 2
        free(ptr_cast_mut::<c_void*>(slot));
        i64 x = 5;
        ptr_write::<i64>(&mut x, ptr_read::<i64>(&x) + 1);
        io.println("{}", x);
    }
    i32 fn(i32) f = ident::<i32>;
    u8 fn(u8) g = ident::<u8>;
    io.println("{} {} {}", f(7), g(250), apply(ident::<i32>, 9));
    return 0;
}
// STDOUT: written
// STDOUT: read 2
// STDOUT: drop 2
// STDOUT: 6
// STDOUT: 7 250 9
