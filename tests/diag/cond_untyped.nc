// An untyped `?:` takes one type for both branches (D-091): a branch that
// does not fit it is an error, wherever the type comes from.
module cu;
void f(bool b, u8 small) {
    u8 x = b ? 1 : 300;                                      // ERROR E4041
    bool q = (b ? 1 : 256) == small;                         // ERROR E4041
    optional<u8> o = b ? -1 : 2;                             // ERROR E4041
}
