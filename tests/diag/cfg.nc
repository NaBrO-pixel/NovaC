// `@cfg` conditions (D-056): E3045 for anything but the documented forms.
@cfg(target.vendor == "x") i32 a() { return 0; }     // ERROR E3045
@cfg(feature(1)) i32 b() { return 0; }               // ERROR E3045
@cfg(1 + 1 == 2) i32 c() { return 0; }               // ERROR E3045
@cfg(target.arch) i32 d() { return 0; }              // ERROR E3045
@cfg(target.arch == 64) i32 e() { return 0; }        // ERROR E3045
i32 f() {
    @cfg(true) @inline return 1;                     // ERROR E3041
}
