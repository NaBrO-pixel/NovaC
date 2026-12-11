/* Semantic analysis (NOVAC_COMPILER_ARCHITECTURE.md §7.4): name
 * resolution, type checking and constant evaluation. Annotates the AST in
 * place. Returns false if any error was reported for the module. */
#ifndef NC_SEMA_SEMA_H
#define NC_SEMA_SEMA_H

#include "ast/ast.h"

bool nc_sema_check(nc_session *s, nc_module_ast *m);
/* The semantic state of a checked module (struct nc_sema), kept by the
 * session until it is freed: importers look names up in it (D-063). */
struct nc_sema;
void nc_sema_free(struct nc_sema *sm);
/* The modules `sm` imports directly, each once, in import order; returns
 * how many there are and stores up to `max` of them. */
uint32_t nc_sema_imported_modules(const struct nc_sema *sm, const struct nc_sema **out, uint32_t max);
nc_module_ast *nc_sema_ast(const struct nc_sema *sm);
const nc_path *nc_sema_module_path(const struct nc_sema *sm);

/* `@cfg` (D-056): removes the declarations, fields and statements whose
 * condition is false. Runs before nc_sema_check; reports E3045. */
void nc_apply_cfg(nc_session *s, nc_module_ast *m);

/* Type printer for nc_ast_dump (--emit=typed). */
void nc_sema_print_type(FILE *out, const nc_type *t);

#endif
