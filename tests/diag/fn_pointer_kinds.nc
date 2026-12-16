// Pointers to unsafe functions, methods and variadic C functions (D-088):
// what the checker rejects.
@mode(controlled) module fn_pointer_kinds_diag;
extern "C" c_int printf(const c_char* fmt, ...);
unsafe i32 peek(const i32* p) { return *p; }
struct R { i32 id; }
impl R {
    void drop(Self& self) {}
    U conv<U>(const Self& self, U u) { return u; }
}
struct Holder<'a> { const i32&'a r; }
void store<'a>(Holder<'a>& h, const i32&'a r) { h->r = r; }
struct View<'a> { const i32&'a p; }
impl<'a> View<'a> { i32 get(const Self& self) { return *self->p; } }
struct Slot<'a, 'b> { Holder<'a>&'b h; }
void put<'a, 'b>(Slot<'a, 'b> s, const i32&'a r) { s.h->r = r; }
void keep<'a>(Holder<'a> h, const i32&'a r) { }

void f() {
    i32 v = 1;
    i32 unsafe fn(const i32*) up = peek;
    i32 x = up(&v);                                          // ERROR E6003
    i32 fn(const i32*) sp = peek;                            // ERROR E4001
    void fn(i32, ...) bad1;                                  // ERROR E7035
    @callconv(c) void fn(...) bad2;                          // ERROR E7035
    @callconv(c) c_int fn(const c_char*, ...) pf = printf;
    unsafe { pf(c"%d", u8(1)); }                             // ERROR E7033
    unsafe { pf(); }                                         // ERROR E4002
    auto d = R.drop;                                         // ERROR E5030
    auto g = R.conv;                                         // ERROR E4104
    auto s = store;                                          // ERROR E4104
    auto w = View.get;                                       // ERROR E4104
    auto p = put;                                            // ERROR E4104
    void fn(Holder, const i32&) k = keep;
}
int main(void) { return 0; }
