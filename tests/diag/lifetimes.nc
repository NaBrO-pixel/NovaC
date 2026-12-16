// Explicit lifetimes and references in structs (D-055): negative tests.
@mode(controlled) module lifetimes;

const i32&'a undeclared(const i32&'b x) { return x; }          // ERROR E3044, ERROR E3044
struct NoLt { const i32& r; }                                   // ERROR E5023
struct View<'a> { const i32&'a p; }
struct Outer<'a> { View v; }                                    // ERROR E5023
void arity(View<'a, 'a> v) { }                                  // ERROR E4096
struct Dup<'a, 'a> { i32 x; }                                   // ERROR E3002

// Elision cannot choose between two parameters holding references.
View two(View a, View b) { return a; }                          // ERROR E5022

