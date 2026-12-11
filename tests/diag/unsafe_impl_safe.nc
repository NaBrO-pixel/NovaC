// @unsafe_impl asserts what the compiler cannot check, so a safe module
// cannot use it (D-071).
module unsafe_impl_safe;
@unsafe_impl(Send) struct S { u8* p; }               // ERROR E6001
