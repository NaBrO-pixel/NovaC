// Statics imported from C (D-051): no initialiser, a type C can share,
// `unsafe` to touch a mutable one, and no NovaC-only attributes.
@mode(controlled) module extern_static;

enum color { red, green }
enum code : c_int { ok, bad }

extern "C" {
    static color plain_enum;                    // ERROR E7030
    static code typed_enum;
    static i32& a_ref;                          // ERROR E5023
    static @callconv(c) void fn() handler;      // ERROR E7030
    static i32 fn() nova_fn;                    // ERROR E7030
    @export("x") static c_int exported;         // ERROR E3041
    static c_int counter;
    static const c_int limit;
}

c_int read_mutable() {
    return counter;                             // ERROR E6003
}

void write_const() {
    unsafe { limit = 4; }                       // ERROR E4004
}

c_int read_const() { return limit; }
c_int read_ok() { unsafe { return counter + c_int(typed_enum); } }
