// Generic instances over two types of the same name from different modules
// are different functions (D-094): core.fmt's instances for a.Error and
// b.Error, made in this module's object and in each of a's and b's, and a
// generic function of this module, each get their own symbol. Before the
// fix, the linker kept one of the same-named instances in other objects.
@mode(controlled) module same_type_names;
import std.io;
import mods.same.a;
import mods.same.b;

usize size_of_it<T>(const T& x) { return sizeof(T); }

i32 main() {
    a.Error ea = a.Error{.code = 42};
    b.Error eb = b.Error{.text = {}, .len = 2};
    eb.text[0] = 'h';
    eb.text[1] = 'i';
    io.println("{} | {}", ea, eb);
    io.println("{} | {}", a.Kind.Second, b.Kind.Only);
    io.println("{} {}", size_of_it(&ea), size_of_it(&eb));
    a.show(&ea, a.Kind.First);
    b.show(&eb, b.Kind.Only);
    return 0;
}
// STDOUT: a.Error 42 | b.Error 'hi'
// STDOUT: a.Second | b.Only 7
// STDOUT: 4 24
// STDOUT: in a: a.Error 42 a.First
// STDOUT: in b: b.Error 'hi' b.Only 7
