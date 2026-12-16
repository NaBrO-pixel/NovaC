// `@cfg` conditional compilation (NOVAC_SPEC.md §10, D-056): removed code
// is parsed but never checked, so it may name things that do not exist.
// ARGS: --feature=fast --feature fancy
@mode(controlled) module cfg;
extern "C" c_int printf(const c_char* fmt, ...);

@cfg(target.arch == "x86_64") i32 arch() { return 1; }
@cfg(target.arch == "aarch64") i32 arch() { return 2; }
@cfg(target.arch == "riscv64") i32 arch() { return 3; }
@cfg(target.os == "windows") i32 broken() { return no_such_thing(); }

struct S {
    i32 a;
    @cfg(feature("fast")) i32 extra;
    @cfg(!feature("fast")) i64 never;
}

i32 features() {
    i32 n = 0;
    @cfg(feature("fast")) n += 10;
    @cfg(feature("fancy") && feature("fast")) { n += 100; }
    @cfg(feature("missing")) n = undeclared;
    @cfg(target.pointer_width == 64 || false) n += 1000;
    return n;
}

int main(void) {
    S s = S{ .a = 1, .extra = 2 };
    i32 os = 0;
    @cfg(target.os == "linux") os = 7;
    @cfg(target.freestanding) os = 8;
    unsafe { printf(c"%d %d %d %d\n", arch() / arch(), s.a + s.extra, features(), os); }
    return 0;
}
// STDOUT: 1 3 1110 7
