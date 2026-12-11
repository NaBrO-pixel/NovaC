/* Common definitions shared by every compiler subsystem.
 *
 * Nothing in here knows about NovaC itself: integer types, the source span
 * type, and the out-of-memory policy. */
#ifndef NC_SUPPORT_COMMON_H
#define NC_SUPPORT_COMMON_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* A half-open byte range [lo, hi) in one source file. `file` indexes the
 * session's source map; NC_NO_FILE marks diagnostics that have no location
 * (command-line errors). */
typedef struct nc_span {
    uint32_t file;
    uint32_t lo;
    uint32_t hi;
} nc_span;

/* 128-bit host integers for constant evaluation of i128/u128 (F-805,
 * D-076). Every supported host compiler (GCC, Clang on 64-bit hosts) has
 * them. */
__extension__ typedef unsigned __int128 nc_u128;
#define NC_U128_MAX (~(nc_u128)0)
/* Decimal digits of v into buf (at least 40 bytes); returns buf. */
char *nc_u128_str(nc_u128 v, char *buf);

#define NC_NO_FILE UINT32_MAX
#define NC_NO_SPAN ((nc_span){NC_NO_FILE, 0, 0})

/* Span covering both a and b (which must be in the same file). */
nc_span nc_span_join(nc_span a, nc_span b);

/* Allocation that cannot fail: on exhaustion the compiler reports an
 * internal error and exits with status 3 (NOVAC_COMPILER_ARCHITECTURE.md
 * §11). Memory obtained here is released with free(). */
void *nc_xmalloc(size_t size);
void *nc_xcalloc(size_t count, size_t size);
void *nc_xrealloc(void *ptr, size_t size);

/* Report an internal compiler error and exit with status 3. */
_Noreturn void nc_ice(const char *stage, const char *message);

#endif
