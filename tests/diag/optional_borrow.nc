// An optional reference borrows like a reference (D-058).
@mode(controlled) module optional_borrow;
optional<const i32&> escape(const i32& unused) {
    i32 local = 1;
    optional<const i32&> r = &local;
    return r;                                  // ERROR E5021
}
void conflict() {
    i32 x = 1;
    optional<const i32&> r = &x;
    x = 2;                                     // ERROR E5011
    if (r is some(p)) { i32 y = *p; }
}
