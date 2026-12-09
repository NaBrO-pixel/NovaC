// Slices borrow what they view (D-057): the borrow checker applies.
@mode(controlled) module slices_borrow;
slice<const i32> escape(slice<const i32> unused) {
    i32[2] local = {1, 2};
    return &local;                             // ERROR E5021
}
str<'static> escape_str() {
    u8[2] b = {65, 66};
    return &b;                                 // ERROR E5021
}
void conflict() {
    i32[2] a = {1, 2};
    slice<const i32> s = &a;
    a[0] = 5;                                  // ERROR E5011
    i32 y = s[0];
}
void two_mut() {
    i32[2] a = {1, 2};
    slice<i32> m = &mut a;
    slice<i32> n = &mut a;                     // ERROR E5012
    m[0] = 1;
}
void alias(slice<i32> m) {
    slice<i32> n = m;                          // a reborrow of m
    m[0] = 1;                                  // ERROR E5012
    n[0] = 2;
}
slice<i32> pass(slice<i32> m) { return m; }   // OK: what m views outlives the call
void fine() {
    i32[2] a = {1, 2};
    slice<i32> m = &mut a;
    m[0] = 3;
    a[1] = 4;                                  // OK: m is no longer used
    slice<const i32> s = &a;
    slice<const i32> t = s.sub(0, 1);
    i32 y = t[0] + s[1];
}
