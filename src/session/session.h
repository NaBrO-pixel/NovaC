/* A compilation session: the state shared by every stage of one ncc
 * invocation (source files, interned strings, diagnostics, the long-lived
 * arena). Passed explicitly; there is no global compiler state
 * (NOVAC_COMPILER_ARCHITECTURE.md §5.1). */
#ifndef NC_SESSION_SESSION_H
#define NC_SESSION_SESSION_H

#include "diag/diag.h"
#include "support/arena.h"
#include "support/source.h"
#include "support/strtab.h"

struct nc_path;

typedef struct nc_session {
    nc_source_map sources;
    nc_strtab strtab;
    nc_diag diag;
    nc_arena arena; /* tokens, AST, types: freed with the session */
    const struct nc_type *types; /* interned compound types (sema/types.c), in `arena` */
    unsigned max_mode;           /* --max-mode= (0 safe, 1 controlled, 2 kernel) */
    const char *const *defines;  /* -D: "NAME=VALUE" or "NAME" (D-050) */
    unsigned ndefines;
    const char *const *features; /* --feature: `@cfg(feature("name"))` is true (D-056) */
    unsigned nfeatures;
    bool cfg_debug;              /* `@cfg(debug)`: true at -O0 */
    const struct nc_target *target; /* --target; NULL: the host (target/target.h) */
    const struct nc_type *c_void;   /* core.ffi.c_void, created on first use */
    FILE *c_header_out;             /* --emit=c-header: sema writes the header here (D-060) */
    /* Modules (D-063). The driver's loader finds, parses and checks the
     * module `path` imported at `from` and returns its semantic state
     * (struct nc_sema), or NULL after reporting why. */
    void *(*load_module)(struct nc_session *s, const struct nc_path *path, nc_span from);
    void *loader;                   /* the loader's own state */
    void **semas;                   /* every module checked in this session (struct nc_sema *) */
    unsigned nsemas, cap_semas;
    void *unit;                     /* the module whose object is being produced (struct nc_sema *) */
    void (*free_semas)(struct nc_session *s);
    struct nc_iface *op_ifaces[9];
    struct nc_iface *fmt_display;   /* core.fmt.Display once declared (D-085) */  /* core.ops' operator interfaces once declared, by nc_op_iface (D-084) */
} nc_session;

/* `diag_out` may be NULL to count diagnostics without printing them. */
void nc_session_init(nc_session *s, FILE *diag_out);
void nc_session_free(nc_session *s);

#endif
