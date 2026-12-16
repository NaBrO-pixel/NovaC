// C string constexprs and @config C strings (D-052): a build passes
// -DNAME=\"text\" as it does to C; the name stands for its literal, in
// expressions and in static initialisers, and an empty default is how
// C's `#ifdef NAME` on a string macro is spelt.
// ARGS: -DURL="https://novaris.test:18783/p\x61ge.html" -DTAB="a\tb\101"
// EXIT: 0
@mode(controlled) module cfgs;
extern "C" { c_int strcmp(const c_char* a, const c_char* b); }
@config constexpr const c_char* URL = c"https://default";
@config constexpr const c_char* TAB = c"";
@config constexpr const c_char* PROXY = c"";
constexpr const c_char* SAME = URL;
static const c_char* KEPT = URL;
i32 main() {
    unsafe {
        if (strcmp(URL, c"https://novaris.test:18783/page.html") != 0) return 1;
        if (strcmp(SAME, URL) != 0 || strcmp(KEPT, URL) != 0) return 2;
        if (strcmp(TAB, c"a\tbA") != 0) return 3;
        if (PROXY[0] != 0) return 4;
    }
    return 0;
}
