#define _XOPEN_SOURCE 700 /* open_memstream, realpath */
#include "driver/frontend.h"

#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "analysis/analysis.h"
#include "driver/interface.h"
#include "lex/lexer.h"
#include "parse/parser.h"
#include "sema/sema.h"
#include "support/vec.h"

/* ---- modules (D-063) ------------------------------------------------------------------- */

typedef enum unit_state { UNIT_LOADING, UNIT_OK, UNIT_FAILED } unit_state;

/* One module of the program: an input, or a module an import found. */
typedef struct unit {
    char *real;          /* its file's canonical path */
    uint32_t file;
    nc_module_ast *m;
    void *sema;          /* struct nc_sema *, once checked */
    nc_path path;
    unit_state state;
    bool compiled;       /* lowered for code generation */
    bool imported;       /* found through an import, not named on the command line */
} unit;

typedef struct loader {
    NC_VEC(unit *) units;
    NC_VEC(char *) roots; /* the inputs' source roots, then -I directories */
} loader;

static loader *loader_of(nc_session *s) { return s->loader; }

static bool path_eq(const nc_path *a, const nc_path *b)
{
    if (a->count != b->count) return false;
    for (uint32_t i = 0; i < a->count; i++)
        if (a->parts[i] != b->parts[i]) return false;
    return true;
}

static void path_text(nc_session *s, const nc_path *p, char sep, char *buf, size_t n)
{
    size_t k = 0;
    buf[0] = 0;
    for (uint32_t i = 0; i < p->count && k < n; i++)
        k += (size_t)snprintf(buf + k, n - k, "%s%s", i ? (sep == '.' ? "." : "/") : "", nc_sym_str(&s->strtab, p->parts[i]));
}

static void add_root(loader *L, const char *dir)
{
    for (size_t i = 0; i < L->roots.len; i++)
        if (strcmp(L->roots.data[i], dir) == 0) return;
    nc_vec_push(&L->roots, strdup(dir));
}

/* The source root of an input: its directory, less one directory per
 * leading component of its module path (`src/a/b.nc` declaring `a.b`
 * gives `src`). */
static void add_input_root(nc_session *s, loader *L, const unit *u)
{
    char *dir = strdup(u->real);
    char *slash = strrchr(dir, '/');
    if (slash) *slash = 0;
    for (uint32_t i = u->path.count - 1; i-- > 0;) {
        slash = strrchr(dir, '/');
        if (!slash || strcmp(slash + 1, nc_sym_str(&s->strtab, u->path.parts[i])) != 0) break;
        *slash = 0;
    }
    add_root(L, *dir ? dir : "/");
    free(dir);
}

static unit *unit_by_real(loader *L, const char *real)
{
    for (size_t i = 0; i < L->units.len; i++)
        if (strcmp(L->units.data[i]->real, real) == 0) return L->units.data[i];
    return NULL;
}

static unit *unit_by_file(nc_session *s, loader *L, uint32_t file)
{
    char real[PATH_MAX];
    const char *name = nc_source_get(&s->sources, file)->name;
    for (size_t i = 0; i < L->units.len; i++)
        if (L->units.data[i]->file == file) return L->units.data[i];
    return realpath(name, real) ? unit_by_real(L, real) : NULL;
}

/* Lexes and parses `file` and applies @cfg; NULL after errors. */
static nc_module_ast *parse_file(nc_session *s, uint32_t file)
{
    unsigned errors = s->diag.errors;
    nc_token_list toks = nc_lex(s, file);
    if (s->diag.errors != errors) return NULL;
    nc_module_ast *m = nc_parse(s, file, toks);
    if (s->diag.errors != errors) return NULL;
    nc_apply_cfg(s, m);
    return s->diag.errors == errors ? m : NULL;
}

/* The module path a file without a module declaration has: its stem. */
static void stem_path(nc_session *s, nc_module_ast *m, nc_path *out)
{
    const char *path = nc_source_get(&s->sources, m->file)->name;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    const char *dot = strrchr(base, '.');
    size_t len = dot ? (size_t)(dot - base) : strlen(base);
    out->count = 1;
    out->parts = nc_arena_alloc(&s->arena, sizeof *out->parts);
    out->parts[0] = nc_intern(&s->strtab, base, len);
    out->span = NC_NO_SPAN;
}

static bool check_unit(nc_session *s, unit *u)
{
    unsigned idx = s->nsemas;
    u->state = UNIT_LOADING;
    bool ok = nc_sema_check(s, u->m);
    u->sema = idx < s->nsemas ? s->semas[idx] : NULL;
    if (ok && !u->m->is_interface) { /* an interface's hash is its file's (load_module) */
        size_t len;
        char *text = nc_interface_text(s, u->m, &len);
        u->m->iface_hash = nc_interface_hash(text, len);
        u->m->has_iface_hash = true;
        free(text);
    }
    u->state = ok ? UNIT_OK : UNIT_FAILED;
    return ok;
}

static void *load_module(nc_session *s, const nc_path *path, nc_span from)
{
    loader *L = loader_of(s);
    char name[256];
    path_text(s, path, '.', name, sizeof name);
    for (size_t i = 0; i < L->units.len; i++) {
        unit *u = L->units.data[i];
        if (!path_eq(&u->path, path)) continue;
        if (u->state == UNIT_LOADING) {
            nc_diag_error(&s->diag, from, "E3031", "import cycle: module '%s' imports itself", name);
            for (size_t k = 0; k < L->units.len; k++)
                if (L->units.data[k]->state == UNIT_LOADING) {
                    char other[256];
                    path_text(s, &L->units.data[k]->path, '.', other, sizeof other);
                    nc_diag_note(&s->diag, NC_NO_SPAN, "'%s' is being checked when the import is reached", other);
                }
            nc_diag_help(&s->diag, "move what both modules need into a third module that both import");
            return NULL;
        }
        return u->state == UNIT_OK ? u->sema : NULL;
    }
    /* In each directory the source, else its interface (D-064). */
    char rel[PATH_MAX], full[PATH_MAX + 256];
    path_text(s, path, '/', rel, sizeof rel - 5);
    strcat(rel, ".nc");
    const char *found = NULL;
    bool interface = false;
    for (size_t i = 0; i < L->roots.len && !found; i++) {
        snprintf(full, sizeof full, "%s/%s", L->roots.data[i], rel);
        if (access(full, R_OK) == 0) {
            found = full;
            break;
        }
        snprintf(full, sizeof full, "%s/%si", L->roots.data[i], rel);
        if (access(full, R_OK) == 0) {
            found = full;
            interface = true;
        }
    }
    if (!found) {
        nc_diag_error(&s->diag, from, "E3034", "cannot find module '%s'", name);
        if (L->roots.len) {
            nc_diag_help(&s->diag, "looked for '%s' and '%si' in %zu director%s, the first '%s'; add one with --module-path <dir> (-I<dir>)", rel, rel,
                         L->roots.len, L->roots.len == 1 ? "y" : "ies", L->roots.data[0]);
        }
        return NULL;
    }
    char real[PATH_MAX + 256];
    if (!realpath(found, real)) memcpy(real, found, strlen(found) + 1);
    unit *same = unit_by_real(L, real);
    if (same) { /* an input, under another module name */
        char other[256];
        path_text(s, &same->path, '.', other, sizeof other);
        nc_diag_error(&s->diag, from, "E3033", "'%s' declares module '%s', but it is imported as '%s'", found, other, name);
        return NULL;
    }
    uint32_t file;
    if (nc_source_load(&s->sources, found, &file) != NC_LOAD_OK) {
        nc_diag_error(&s->diag, from, "E0001", "cannot read module file '%s'", found);
        return NULL;
    }
    unit *u = nc_xcalloc(1, sizeof *u);
    u->real = strdup(real);
    u->file = file;
    u->path = *path;
    u->imported = true;
    u->state = UNIT_FAILED;
    nc_vec_push(&L->units, u);
    uint64_t hash = 0;
    if (interface) {
        const nc_source_file *sf = nc_source_get(&s->sources, file);
        size_t body_len;
        const char *body = nc_interface_body(sf->data, sf->len, &body_len);
        if (!body) {
            nc_diag_error(&s->diag, from, "E3035", "'%s' is not an interface file of this compiler (it must begin with `%s`)",
                          found, NC_INTERFACE_HEADER);
            nc_diag_help(&s->diag, "write it again with `ncc --emit=nci` from the module's source");
            return NULL;
        }
        hash = nc_interface_hash(body, body_len);
        u->compiled = true; /* its object comes from elsewhere */
    }
    u->m = parse_file(s, file);
    if (!u->m) return NULL;
    if (interface) {
        u->m->is_interface = true;
        u->m->iface_hash = hash;
        u->m->has_iface_hash = true;
    }
    if (u->m->has_module_decl && !path_eq(&u->m->name, path)) {
        char other[256];
        path_text(s, &u->m->name, '.', other, sizeof other);
        nc_diag_error(&s->diag, u->m->name.span, "E3033", "this file declares module '%s', but it is imported as '%s'",
                      other, name);
        nc_diag_note(&s->diag, from, "imported here");
        return NULL;
    }
    if (!u->m->has_module_decl && path->count > 1) {
        /* Compiled on its own, its file stem would name it: the objects
         * would disagree on its symbols. */
        nc_diag_error(&s->diag, NC_NO_SPAN, "E3033", "'%s' has no module declaration; a module imported as '%s' must begin "
                      "with `module %s;`", found, name, name);
        nc_diag_note(&s->diag, from, "imported here");
        return NULL;
    }
    return check_unit(s, u) ? u->sema : NULL;
}

/* The library directory holding core/ and std/ (D-066): $NOVAC_LIB, else
 * lib/ of the source tree ncc was built in (<tree>/build/<dir>/ncc), else
 * <prefix>/lib/novac for an installed <prefix>/bin/ncc. */
static void add_library_root(loader *L)
{
    const char *env = getenv("NOVAC_LIB");
    if (env && *env) {
        add_root(L, env);
        return;
    }
    char exe[PATH_MAX];
    ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
    if (n <= 0) return;
    exe[n] = 0;
    char *slash = strrchr(exe, '/');
    if (!slash) return;
    *slash = 0;
    static const char *const rel[] = {"/../../lib", "/../lib/novac"};
    for (size_t i = 0; i < sizeof rel / sizeof rel[0]; i++) {
        char cand[PATH_MAX + 32], probe[PATH_MAX + 64], real[PATH_MAX];
        snprintf(cand, sizeof cand, "%s%s", exe, rel[i]);
        snprintf(probe, sizeof probe, "%s/core/fmt.nc", cand);
        if (access(probe, R_OK) == 0 && realpath(cand, real)) {
            add_root(L, real);
            return;
        }
    }
}

void nc_frontend_init_modules(nc_session *s, const char *const *dirs, int ndirs)
{
    loader *L = nc_xcalloc(1, sizeof *L);
    s->loader = L;
    s->load_module = load_module;
    for (int i = 0; i < ndirs; i++) add_root(L, dirs[i]);
    add_library_root(L);
}

void nc_frontend_free_modules(nc_session *s)
{
    loader *L = loader_of(s);
    if (!L) return;
    for (size_t i = 0; i < L->units.len; i++) {
        free(L->units.data[i]->real);
        free(L->units.data[i]);
    }
    for (size_t i = 0; i < L->roots.len; i++) free(L->roots.data[i]);
    nc_vec_free(&L->units);
    nc_vec_free(&L->roots);
    free(L);
    s->loader = NULL;
    s->load_module = NULL;
}

bool nc_frontend_next_pending(nc_session *s, uint32_t *file)
{
    loader *L = loader_of(s);
    for (size_t i = 0; L && i < L->units.len; i++) {
        unit *u = L->units.data[i];
        if (u->imported && u->state == UNIT_OK && !u->compiled) {
            *file = u->file;
            return true;
        }
    }
    return false;
}

/* Parses and checks an input (or finds it among the modules already
 * loaded through imports). NULL after errors. */
static nc_module_ast *checked_input(nc_session *s, uint32_t file, unit **out)
{
    *out = NULL;
    loader *L = loader_of(s);
    if (!L) { /* no module loading (tests, fuzzing): one module alone */
        nc_module_ast *m = parse_file(s, file);
        return m && nc_sema_check(s, m) ? m : NULL;
    }
    unit *u = unit_by_file(s, L, file);
    if (u) {
        *out = u;
        return u->state == UNIT_OK ? u->m : NULL;
    }
    nc_module_ast *m = parse_file(s, file);
    if (!m) return NULL;
    u = nc_xcalloc(1, sizeof *u);
    char real[PATH_MAX];
    const char *name = nc_source_get(&s->sources, file)->name;
    u->real = strdup(realpath(name, real) ? real : name);
    u->file = file;
    u->m = m;
    if (m->has_module_decl) u->path = m->name;
    else stem_path(s, m, &u->path);
    nc_vec_push(&L->units, u);
    add_input_root(s, L, u);
    *out = u;
    return check_unit(s, u) ? m : NULL;
}

bool nc_frontend_run(nc_session *s, uint32_t file, nc_action action, FILE *out, nc_nir_module **nir)
{
    if (nir) *nir = NULL;
    unsigned errors_before = s->diag.errors;
    if (action == NC_ACT_TOKENS || action == NC_ACT_AST) {
        nc_token_list toks = nc_lex(s, file);
        if (action == NC_ACT_TOKENS) {
            /* Tokens are printed even after lexical errors, to show recovery. */
            if (out) nc_lex_dump(s, toks, out);
            return s->diag.errors == errors_before;
        }
        /* Parsing what the lexer left after an error would mostly report
         * consequences of the same mistake. */
        if (s->diag.errors != errors_before) return false;
        nc_module_ast *m = nc_parse(s, file, toks);
        if (s->diag.errors != errors_before) return false;
        if (out) nc_ast_dump(s, m, NULL, out);
        return true;
    }

    /* Semantic analysis runs only on syntactically valid modules, so it never
     * sees the parser's recovery artefacts. --emit=c-header: sema writes the
     * header into memory; it reaches `out` only if every later check passes. */
    const char *fname = nc_source_get(&s->sources, file)->name;
    size_t flen = strlen(fname);
    if (flen > 4 && strcmp(fname + flen - 4, ".nci") == 0) {
        nc_diag_error(&s->diag, NC_NO_SPAN, "E3035", "'%s' is an interface file: it cannot be compiled", fname);
        nc_diag_help(&s->diag, "compile the module's source; importers find the interface with --module-path");
        return false;
    }
    char *hbuf = NULL;
    size_t hlen = 0;
    if (action == NC_ACT_C_HEADER) {
        s->c_header_out = open_memstream(&hbuf, &hlen);
        if (!s->c_header_out) nc_ice("frontend", "open_memstream failed");
    }
    unit *u;
    nc_module_ast *m = checked_input(s, file, &u);
    if (s->c_header_out) {
        fclose(s->c_header_out);
        s->c_header_out = NULL;
    }
    if (!m || s->diag.errors != errors_before) {
        free(hbuf);
        return false;
    }

    if (action == NC_ACT_TYPED) {
        if (out) nc_ast_dump(s, m, nc_sema_print_type, out);
        return s->diag.errors == errors_before;
    }

    if (u) u->compiled = true;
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
    if (ok && action == NC_ACT_NCI && out && s->diag.errors == errors_before) {
        size_t len;
        char *text = nc_interface_text(s, m, &len);
        fprintf(out, "%s; generated by ncc from %s; edits break the interface hash\n", NC_INTERFACE_HEADER,
                nc_source_get(&s->sources, file)->name);
        fwrite(text, 1, len, out);
        free(text);
    }
    if (ok && u && m->has_iface_hash) { /* D-064 */
        nm->has_iface = true;
        nm->iface_hash = m->iface_hash;
        uint32_t n = nc_sema_imported_modules(u->sema, NULL, 0);
        const struct nc_sema **imp = nc_xcalloc(n ? n : 1, sizeof *imp);
        nc_sema_imported_modules(u->sema, imp, n);
        nm->iface_refs = nc_xcalloc(n ? n : 1, sizeof *nm->iface_refs);
        for (uint32_t i = 0; i < n; i++) {
            const nc_module_ast *im = nc_sema_ast(imp[i]);
            if (!im->has_iface_hash) continue;
            nc_nir_iface_ref r = {*nc_sema_module_path(imp[i]), im->iface_hash};
            nm->iface_refs[nm->niface_refs++] = r;
        }
        free(imp);
    }
    free(hbuf);
    if (ok && nir) *nir = nm;
    else nc_nir_free(nm);
    return ok && s->diag.errors == errors_before;
}
