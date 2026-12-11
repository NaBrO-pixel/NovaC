// @section and @used (F-608): controlled modules and above; @section takes
// a section name; @used takes no arguments; neither applies to an import.
module section_safe;
@section(".x") static i32 a = 0;          // ERROR E6001
@used i32 f() { return 0; }               // ERROR E6001
int main(void) { return 0; }
