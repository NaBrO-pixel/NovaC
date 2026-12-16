// x86_64-unknown-none has no SSE: floating point is E7010 (D-068).
// ARGS: --target=x86_64-unknown-none
module ff;
f64 half(f64 x) { return x / 2.0; }     // ERROR E7010, ERROR E7010, ERROR E7010
int main(void) { return 0; }
