/* C half of tests/run/c_statics.nc: data NovaC imports with
 * extern "C" { static ... } (D-051). */
#include <stdint.h>

struct point { int32_t x; int32_t y; };

int c_counter = 5;
const uint32_t c_table[4] = {10, 20, 30, 40};
struct point c_origin = {3, -4};
volatile int c_flag;
const unsigned char c_blob[] = {1, 2, 3, 4, 5, 6, 7};
const unsigned int c_blob_len = sizeof c_blob;
long c_renamed_storage = 77;

int c_read_counter(void) { return c_counter; }
