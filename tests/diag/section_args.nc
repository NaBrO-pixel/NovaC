// Malformed @section / @used, and on declarations they do not apply to.
@mode(controlled) module section_args;
@section static i32 a = 0;                // ERROR E3041
@section(".a", ".b") static i32 b = 0;    // ERROR E3041
@section(4) static i32 c = 0;             // ERROR E3041
@used(1) static i32 d = 0;                // ERROR E3041
@section(".t") struct S { i32 x; }        // ERROR E3041
@used extern "C" i32 puts(const c_char* s);  // ERROR E3041
int main(void) { return 0; }
