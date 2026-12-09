#define _POSIX_C_SOURCE 200809L /* open_memstream */
#include "driver/frontend.h"

#include <stdlib.h>

#include "analysis/analysis.h"
#include "lex/lexer.h"
#include "parse/parser.h"
#include "sema/sema.h"

bool nc_frontend_run(nc_session *s, uint32_t file, nc_action action, FILE *out, nc_nir_module **nir)
{
    if (nir) *nir = NULL;
    unsigned errors_before = s->diag.errors;
    nc_token_list toks = nc_lex(s, file);
    if (action == NC_ACT_TOKENS) {
        /* Tokens are printed even after lexical errors, to show recovery. */
        if (out) nc_lex_dump(s, toks, out);
        return s->diag.errors == errors_before;
    }

    /* Each stage runs only if the previous ones reported no errors: the lexer
     * drops invalid characters, and parsing what is left would mostly report
     * consequences of the same mistake. */
    if (s->diag.errors != errors_before) return false;
    nc_module_ast *m = nc_parse(s, file, toks);
    if (s->diag.errors != errors_before) return false;
    if (action == NC_ACT_AST) {
        if (out) nc_ast_dump(s, m, NULL, out);
        return true;
    }

    /* Semantic analysis runs only on syntactically valid modules, so it never
     * sees the parser's recovery artefacts. */
    nc_apply_cfg(s, m);
    if (s->diag.errors != errors_before) return false;
    /* --emit=c-header: sema writes the header into memory; it reaches `out`
     * only if every later check passes too. */
    char *hbuf = NULL;
    size_t hlen = 0;
    if (action == NC_ACT_C_HEADER) {
        s->c_header_out = open_memstream(&hbuf, &hlen);
        if (!s->c_header_out) nc_ice("frontend", "open_memstream failed");
    }
    bool sema_ok = nc_sema_check(s, m);
    if (s->c_header_out) {
        fclose(s->c_header_out);
        s->c_header_out = NULL;
    }
    if (!sema_ok) {
        free(hbuf);
        return false;
    }
    if (action == NC_ACT_TYPED) {
        if (out) nc_ast_dump(s, m, nc_sema_print_type, out);
        return s->diag.errors == errors_before;
    }

    nc_nir_module *nm = nc_nir_lower(s, m);
    char why[256];
    if (!nc_nir_verify(nm, why, sizeof why)) {
        /* Lowering a checked program must produce valid NIR: this is a bug. */
        nc_nir_free(nm);
        nc_ice("nir verifier", why);
    }
    bool ok = nc_check_init(s, nm) && nc_check_borrows(s, nm);
    nc_nir_strip_analysis_only(nm);
    if (ok) {
        nc_nir_elaborate_drops(s, nm);
        if (!nc_nir_verify(nm, why, sizeof why)) {
            nc_nir_free(nm);
            nc_ice("nir verifier (after drop elaboration)", why);
        }
    }
    if (ok && action == NC_ACT_NIR && out) nc_nir_dump(s, nm, out);
    if (ok && hbuf && out && s->diag.errors == errors_before) fwrite(hbuf, 1, hlen, out);
    free(hbuf);
    if (ok && nir) *nir = nm;
    else nc_nir_free(nm);
    return ok && s->diag.errors == errors_before;
}
