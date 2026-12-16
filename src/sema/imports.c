/* Modules and imports (D-019, D-063): binding the names an `import`
 * declares, and looking names up in other modules. The driver's loader
 * (session.load_module) finds, parses and checks each imported module
 * first; its semantic state stays alive for the whole session, so an
 * importer uses its resolved signatures, layouts and values directly. */
#include "sema/sema_internal.h"

#include <stdlib.h>
#include <string.h>

const char *nc_sema_module_name(nc_sema *sm)
{
    static char buf[4][256];
    static int next;
    char *out = buf[next++ & 3];
    size_t k = 0;
    out[0] = 0;
    for (uint32_t i = 0; i < sm->path.count && k < 255; i++)
        k += (size_t)snprintf(out + k, 256 - k, "%s%s", i ? "." : "", nc_sema_sym(sm, sm->path.parts[i]));
    return out;
}

static nc_module_sym *local_msym(nc_sema *mod, nc_sym name)
{
    for (size_t i = 0; i < mod->msyms.len; i++)
        if (mod->msyms.data[i].name == name) return &mod->msyms.data[i];
    return NULL;
}

static const char *path_str(nc_sema *sm, const nc_path *p)
{
    static char out[256];
    size_t k = 0;
    out[0] = 0;
    for (uint32_t i = 0; i < p->count && k < 255; i++)
        k += (size_t)snprintf(out + k, sizeof out - k, "%s%s", i ? "." : "", nc_sema_sym(sm, p->parts[i]));
    return out;
}

static nc_import_binding *binding(nc_sema *sm, nc_sym name);

nc_module_sym *nc_sema_lookup_in(nc_sema *sm, nc_sema *mod, nc_sym name, nc_span span, bool report)
{
    nc_module_sym *ms = local_msym(mod, name);
    if (!ms) {
        /* An item `public import` re-exports (D-079): the item itself, from
         * its own module. */
        nc_import_binding *b = binding(mod, name);
        if (b && b->item && b->is_public) return b->item;
        if (b && report) {
            nc_diag_error(NC_DIAG(sm), span, "E3032", "'%s' is imported privately by module '%s'%s", nc_sema_sym(sm, name),
                          nc_sema_module_name(mod), b->item ? "" : ", and is a module");
            nc_diag_help(NC_DIAG(sm), b->is_public ? "import a re-exported module by name: `import %s.{%s};`"
                                                   : "re-export it with `public import`, or import it from its own module",
                         nc_sema_module_name(mod), nc_sema_sym(sm, name));
            return NULL;
        }
        if (report)
            nc_diag_error(NC_DIAG(sm), span, "E3001", "module '%s' has no item named '%s'", nc_sema_module_name(mod),
                          nc_sema_sym(sm, name));
        return NULL;
    }
    if (!ms->decl->is_public) {
        if (report) {
            nc_diag_error(NC_DIAG(sm), span, "E3032", "'%s' is private to module '%s'", nc_sema_sym(sm, name),
                          nc_sema_module_name(mod));
            nc_diag_help(NC_DIAG(sm), "declare it `public` to use it from other modules");
        }
        return NULL;
    }
    return ms;
}

static nc_import_binding *binding(nc_sema *sm, nc_sym name)
{
    for (size_t i = 0; i < sm->imports.len; i++)
        if (sm->imports.data[i].name == name) return &sm->imports.data[i];
    return NULL;
}

nc_sema *nc_sema_module_alias(nc_sema *sm, nc_sym name)
{
    nc_import_binding *b = binding(sm, name);
    return b && !b->item ? b->module : NULL;
}

/* The module `mod` re-exports as `name` with `public import` (D-079). */
nc_sema *nc_sema_reexported_module(nc_sema *mod, nc_sym name)
{
    if (local_msym(mod, name)) return NULL;
    nc_import_binding *b = binding(mod, name);
    return b && !b->item && b->is_public ? b->module : NULL;
}

/* Only an imported item: the module's own names come first. */
nc_module_sym *nc_sema_imported_item(nc_sema *sm, nc_sym name)
{
    nc_import_binding *b = binding(sm, name);
    return b ? b->item : NULL;
}

nc_module_sym *nc_sema_expr_msym(nc_sema *sm, const nc_expr *e, bool report)
{
    if (e->module) return nc_sema_lookup_in(sm, e->module, e->u.name, e->span, report);
    return nc_sema_find_module_sym(sm, e->u.name);
}

nc_module_sym *nc_sema_path_msym(nc_sema *sm, const nc_path *p, bool report)
{
    if (p->count == 1) return nc_sema_find_module_sym(sm, p->parts[0]);
    /* `a.f`, or `a.b.f` through modules `a` re-exports (D-079). */
    nc_sema *mod = nc_sema_module_alias(sm, p->parts[0]);
    for (uint32_t i = 1; mod && i + 1 < p->count; i++) mod = nc_sema_reexported_module(mod, p->parts[i]);
    if (!mod) {
        if (report) {
            nc_diag_error(NC_DIAG(sm), p->span, "E3001", "'%s' does not name an imported module", path_str(sm, &(nc_path){
                              .parts = p->parts, .count = p->count - 1}));
            nc_path mod_path = *p;
            mod_path.count--;
            nc_diag_help(NC_DIAG(sm), "import it first: `import %s;`", path_str(sm, &mod_path));
        }
        return NULL;
    }
    return nc_sema_lookup_in(sm, mod, p->parts[p->count - 1], p->span, report);
}

static bool same_path(const nc_path *a, const nc_path *b)
{
    if (a->count != b->count) return false;
    for (uint32_t i = 0; i < a->count; i++)
        if (a->parts[i] != b->parts[i]) return false;
    return true;
}

static void bind(nc_sema *sm, nc_sym name, nc_sema *mod, nc_module_sym *item, nc_span span, bool is_public)
{
    nc_import_binding *prev = binding(sm, name);
    if (prev) {
        nc_diag_error(NC_DIAG(sm), span, "E3030", "'%s' is imported twice", nc_sema_sym(sm, name));
        nc_diag_note(NC_DIAG(sm), prev->span, "it is first imported here");
        return;
    }
    nc_import_binding b = {name, mod, item, span, is_public};
    nc_vec_push(&sm->imports, b);
}

bool nc_sema_imports(nc_sema *sm)
{
    bool ok = true;
    for (uint32_t i = 0; i < sm->m->ndecls; i++) {
        nc_decl *d = sm->m->decls[i];
        if (d->kind != NC_D_IMPORT) continue;
        const nc_path *p = &d->u.import.path;
        if (same_path(p, &sm->path)) {
            nc_diag_error(NC_DIAG(sm), p->span, "E3031", "module '%s' imports itself", path_str(sm, p));
            ok = false;
            continue;
        }
        nc_sema *mod = NULL;
        if (!sm->s->load_module) {
            nc_diag_error(NC_DIAG(sm), p->span, "E3034", "cannot import '%s': no module search path in this context",
                          path_str(sm, p));
        } else {
            mod = sm->s->load_module(sm->s, p, p->span);
        }
        if (!mod) {
            ok = false;
            continue;
        }
        d->u.import.module = mod;
        if (!d->u.import.has_items) {
            nc_sym name = d->u.import.alias ? d->u.import.alias : p->parts[p->count - 1];
            bind(sm, name, mod, NULL, d->u.import.alias ? d->u.import.alias_span : p->span, d->is_public);
            continue;
        }
        for (uint32_t k = 0; k < d->u.import.nitems; k++) {
            const nc_import_item *it = &d->u.import.items[k];
            /* A module that `mod` re-exports binds a module name (D-079). */
            nc_import_binding *re = local_msym(mod, it->name) ? NULL : binding(mod, it->name);
            if (re && !re->item && re->is_public) {
                bind(sm, it->alias ? it->alias : it->name, re->module, NULL, it->span, d->is_public);
                continue;
            }
            nc_module_sym *ms = nc_sema_lookup_in(sm, mod, it->name, it->span, true);
            if (!ms) {
                ok = false;
                continue;
            }
            /* Bound with the module that declares it, so that it is the
             * same item however it was reached. */
            nc_sema *home = re && re->item == ms ? re->module : mod;
            bind(sm, it->alias ? it->alias : it->name, home, ms, it->span, d->is_public);
        }
    }
    return ok;
}

static void free_all(nc_session *s);

void nc_sema_register(nc_sema *sm)
{
    nc_session *s = sm->s;
    if (s->nsemas == s->cap_semas) {
        s->cap_semas = s->cap_semas ? 2 * s->cap_semas : 8;
        s->semas = nc_xrealloc(s->semas, s->cap_semas * sizeof *s->semas);
    }
    s->semas[s->nsemas++] = sm;
    s->free_semas = free_all;
}

void nc_sema_free(nc_sema *sm);

static void free_all(nc_session *s)
{
    for (unsigned i = 0; i < s->nsemas; i++) nc_sema_free(s->semas[i]);
    free(s->semas);
    s->semas = NULL;
    s->nsemas = s->cap_semas = 0;
}
