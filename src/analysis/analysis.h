/* Analyses on NIR (NOVAC_COMPILER_ARCHITECTURE.md §9.2). */
#ifndef NC_ANALYSIS_ANALYSIS_H
#define NC_ANALYSIS_ANALYSIS_H

#include "nir/nir.h"

/* Definite initialisation (NOVAC_MEMORY_MODEL.md §5.2): every read of a
 * declared variable must be preceded, on every path, by an assignment.
 * Reports E5031 once per variable. Returns false if anything was reported. */
bool nc_check_init(nc_session *s, const nc_nir_module *m);

/* Borrow checking (NOVAC_MEMORY_MODEL.md §4, §5.1; D-054): non-lexical
 * loans against later accesses (E5010, E5011, E5012), borrowed locals
 * outliving their storage (E5020) and returned references to locals
 * (E5021). Runs after nc_check_init succeeded and before drop elaboration,
 * whose scope-end DROPs it reads. Returns false if anything was reported. */
bool nc_check_borrows(nc_session *s, const nc_nir_module *m);

#endif
