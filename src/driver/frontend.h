/* The pipeline for one source file up to NIR: lex, parse, semantic
 * analysis, lowering, NIR verification and the NIR analyses. Shared by
 * `ncc` and the fuzzing harness. */
#ifndef NC_DRIVER_FRONTEND_H
#define NC_DRIVER_FRONTEND_H

#include "driver/options.h"
#include "nir/nir.h"
#include "session/session.h"

/* Runs `action` on the already-loaded file. Dumps (tokens, AST, typed AST,
 * NIR) go to `out` (NULL discards them). For actions that need NIR and
 * succeed, the module is stored in *nir (when non-NULL; the caller frees it
 * with nc_nir_free) for code generation. Returns true if no errors were
 * reported. */
bool nc_frontend_run(nc_session *s, uint32_t file, nc_action action, FILE *out, nc_nir_module **nir);

/* Modules (D-063). Installs the loader that `import` uses: a module
 * `a.b` is the file a/b.nc under an input's source root or one of `dirs`
 * (-I). Without it, `import` is E3030. */
void nc_frontend_init_modules(nc_session *s, const char *const *dirs, int ndirs);
void nc_frontend_free_modules(nc_session *s);
/* A module found through an import, checked cleanly, and not compiled yet
 * (for linking an executable from its sources); false when none is left. */
bool nc_frontend_next_pending(nc_session *s, uint32_t *file);

#endif
