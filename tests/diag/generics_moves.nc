// Moves and initialisation in generic bodies are checked once, at the
// definition (D-061): a type parameter is not Copy unless bounded by Copy,
// whatever the type arguments of its instances.
module generics_moves;

struct D { i32 x; }
impl D { void drop(Self& self) { } }

T use_twice<T>(T x) {
    T y = x;
    return x;                                           // ERROR E5001
}
T use_twice_copy<T: Copy>(T x) {
    T y = x;
    return x;
}
T make<T>(void) {
    T x;
    return x;                                           // ERROR E5031
}
void take<T>(T x) { }
void pass_twice<T>(T x) {
    take(x);
    take(x);                                            // ERROR E5001
}

int main(void) {
    i32 a = use_twice(5);
    return 0;
}
