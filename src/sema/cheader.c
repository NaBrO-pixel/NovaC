/* `--emit=c-header` (F-802, D-060): a C header declaring a module's
 * exported functions and statics, and the FFI-safe types they use
 * (NOVAC_ABI.md §11.2–11.3). The types come from sema; the C spelling of
 * `core.ffi` aliases (`c_char`, `c_int`, ...) from the declarations as
 * written, so a `const c_char*` parameter becomes `const char *`. */
#include "sema/sema_internal.h"

#include <ctype.h>
#include <string.h>

typedef NC_VEC(const nc_type *) type_vec;

typedef struct hgen {
    nc_sema *sm;
    FILE *out;
    type_vec types;  /* structs, unions and enums, in definition order */
    type_vec later;  /* aggregates reached through pointers, defined afterwards */
    type_vec fnptrs; /* function pointer types, typedef'd as <prefix>_fn<i> */
    char prefix[128];  /* the module name with '.' as '_' */
    char buf[1024];
} hgen;

static const char *sym(hgen *h, nc_sym s) { return nc_sym_str(&h->sm->s->strtab, s); }

/* Appends a C identifier fragment naming t. An instance of a generic
 * aggregate (D-062) is spelled `Pair_i32_u8`: its name and the fragments
 * of its type arguments joined by '_'. */
static void ident(hgen *h, const nc_type *t, char *s, size_t n)
{
    size_t k = strlen(s);
    switch (t->kind) {
    case NC_TY_PRIM: snprintf(s + k, n - k, "%s", nc_type_name(t)); return;
    case NC_TY_PTR:
    case NC_TY_REF:
        ident(h, t->elem, s, n);
        k = strlen(s);
        snprintf(s + k, n - k, "%s%s", t->pointee_const ? "_c" : "_", t->kind == NC_TY_PTR ? "ptr" : "ref");
        return;
    case NC_TY_ARRAY:
        ident(h, t->elem, s, n);
        k = strlen(s);
        snprintf(s + k, n - k, "_arr%llu", (unsigned long long)t->len);
        return;
    case NC_TY_OPTIONAL:
        snprintf(s + k, n - k, "opt_");
        ident(h, t->elem, s, n);
        return;
    case NC_TY_ENUM: snprintf(s + k, n - k, "%s", sym(h, t->en->name)); return;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        snprintf(s + k, n - k, "%s", sym(h, t->agg->name));
        if (t->agg->generic)
            for (uint32_t i = 0; i < t->agg->ntparams; i++) {
                k = strlen(s);
                snprintf(s + k, n - k, "_");
                ident(h, t->agg->targs[i], s, n);
            }
        return;
    default: snprintf(s + k, n - k, "T"); return;
    }
}

/* The C name of an aggregate type. */
static const char *aname(hgen *h, const nc_type *t)
{
    static char name[512];
    name[0] = 0;
    ident(h, t, name, sizeof name);
    return name;
}

/* The C name of a `core.ffi` alias written in the source, or NULL. */
static const char *ffi_name(hgen *h, const nc_type_expr *te)
{
    if (!te || te->kind != NC_TE_PATH || te->u.path.path.count != 1) return NULL;
    static const char *const map[][2] = {
        {"c_char", "char"},        {"c_schar", "signed char"},   {"c_uchar", "unsigned char"},
        {"c_short", "short"},      {"c_ushort", "unsigned short"}, {"c_int", "int"},
        {"c_uint", "unsigned int"}, {"c_long", "long"},           {"c_ulong", "unsigned long"},
        {"c_longlong", "long long"}, {"c_ulonglong", "unsigned long long"}, {"c_size_t", "size_t"},
        {"c_ssize_t", "ptrdiff_t"}, {"c_void", "void"},
    };
    const char *n = sym(h, te->u.path.path.parts[0]);
    for (size_t i = 0; i < sizeof map / sizeof map[0]; i++)
        if (strcmp(n, map[i][0]) == 0) return map[i][1];
    return NULL;
}

static bool seen(const nc_type *const *v, size_t n, const nc_type *t)
{
    for (size_t i = 0; i < n; i++)
        if (v[i] == t) return true;
    return false;
}

static const nc_type *fn_of(const nc_type *t)
{
    if (t->kind == NC_TY_FN) return t;
    if (nc_ty_is_optional(t) && t->elem->kind == NC_TY_FN) return t->elem;
    return NULL;
}

/* Collects what `t` needs defined first: by-value aggregates (members
 * before the aggregate), enums and function pointer types. An aggregate
 * reached through a pointer needs only its forward declaration there; it is
 * defined later (C callers often allocate what they pass by pointer), and
 * the forward declarations make pointer cycles work. */
static void need(hgen *h, const nc_type *t, bool by_value)
{
    switch (t->kind) {
    case NC_TY_PTR:
    case NC_TY_REF:
        if (nc_ty_is_struct(t->elem) || t->elem->kind == NC_TY_UNION) {
            if (!seen(h->later.data, h->later.len, t->elem)) nc_vec_push(&h->later, t->elem);
            return;
        }
        need(h, t->elem, false);
        return;
    case NC_TY_ARRAY: need(h, t->elem, by_value); return;
    case NC_TY_OPTIONAL: need(h, t->elem, by_value); return;
    case NC_TY_FN:
        if (seen(h->fnptrs.data, h->fnptrs.len, t)) return;
        need(h, t->elem, true);
        for (uint32_t i = 0; i < t->nparams; i++) need(h, t->params[i], true);
        nc_vec_push(&h->fnptrs, t);
        return;
    case NC_TY_ENUM:
        if (!seen(h->types.data, h->types.len, t)) nc_vec_push(&h->types, t);
        return;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (seen(h->types.data, h->types.len, t)) return;
        if (strcmp(sym(h, t->agg->name), "c_void") == 0) return;
        if (!by_value || t->agg->opaque) return; /* forward declaration only */
        for (uint32_t i = 0; i < t->agg->nfields; i++) need(h, t->agg->fields[i].type, true);
        nc_vec_push(&h->types, t);
        return;
    default: return;
    }
}

/* Every aggregate named anywhere, for forward declarations. */
static void names(hgen *h, const nc_type *t, type_vec *aggs)
{
    switch (t->kind) {
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: names(h, t->elem, aggs); return;
    case NC_TY_FN:
        names(h, t->elem, aggs);
        for (uint32_t i = 0; i < t->nparams; i++) names(h, t->params[i], aggs);
        return;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (strcmp(sym(h, t->agg->name), "c_void") == 0 || seen(aggs->data, aggs->len, t)) return;
        nc_vec_push(aggs, t);
        for (uint32_t i = 0; i < t->agg->nfields; i++) names(h, t->agg->fields[i].type, aggs);
        return;
    default: return;
    }
}

static const nc_type_expr *inner_te(const nc_type_expr *te)
{
    return te && (te->kind == NC_TE_PTR || te->kind == NC_TE_REF) ? te->u.inner : NULL;
}

/* Appends the C type of t (without a declarator) to s. */
static void ctype(hgen *h, const nc_type *t, const nc_type_expr *te, char *s, size_t n)
{
    size_t k = strlen(s);
    const char *alias = ffi_name(h, te);
    if (alias && (t->kind == NC_TY_PRIM || nc_ty_is_struct(t))) {
        snprintf(s + k, n - k, "%s", alias);
        return;
    }
    const nc_type *f = fn_of(t);
    if (f) {
        for (size_t i = 0; i < h->fnptrs.len; i++)
            if (h->fnptrs.data[i] == f) snprintf(s + k, n - k, "%s_fn%zu", h->prefix, i);
        return;
    }
    switch (t->kind) {
    case NC_TY_PRIM: {
        static const char *const prims[NC_PRIM_COUNT] = {
            "int8_t",   "int16_t",  "int32_t",           "int64_t", "__int128", "ptrdiff_t", "uint8_t", "uint16_t",
            "uint32_t", "uint64_t", "unsigned __int128", "size_t",  "float",    "double",    "bool",    "void"};
        snprintf(s + k, n - k, "%s", prims[t->prim]);
        return;
    }
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_OPTIONAL: { /* an optional reference: a pointer that may be NULL */
        const nc_type *e = nc_ty_is_optional(t) ? t->elem->elem : t->elem;
        bool cst = nc_ty_is_optional(t) ? t->elem->pointee_const : t->pointee_const;
        const nc_type_expr *ite = inner_te(nc_ty_is_optional(t) ? NULL : te);
        bool ptr_pointee = e->kind == NC_TY_PTR || e->kind == NC_TY_REF;
        if (cst && !ptr_pointee) snprintf(s + k, n - k, "const ");
        ctype(h, e, ite, s, n);
        k = strlen(s);
        bool after_star = k && s[k - 1] == '*';
        snprintf(s + k, n - k, cst && ptr_pointee ? " const *" : after_star ? "*" : " *");
        return;
    }
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        snprintf(s + k, n - k, "%s", strcmp(sym(h, t->agg->name), "c_void") == 0 ? "void" : aname(h, t));
        return;
    case NC_TY_ENUM: snprintf(s + k, n - k, "%s", sym(h, t->en->name)); return;
    default: snprintf(s + k, n - k, "/* %s */ void", nc_type_name(t)); return;
    }
}

/* `T name` (with array dimensions), into h->buf. */
static const char *decl(hgen *h, const nc_type *t, const nc_type_expr *te, const char *name)
{
    h->buf[0] = 0;
    const nc_type *base = t;
    const nc_type_expr *bte = te;
    while (base->kind == NC_TY_ARRAY) {
        base = base->elem;
        bte = bte && bte->kind == NC_TE_ARRAY ? bte->u.array.elem : NULL;
    }
    ctype(h, base, bte, h->buf, sizeof h->buf);
    size_t k = strlen(h->buf);
    bool star = h->buf[k ? k - 1 : 0] == '*';
    snprintf(h->buf + k, sizeof h->buf - k, "%s%s", star || !*name ? "" : " ", name);
    for (const nc_type *a = t; a->kind == NC_TY_ARRAY; a = a->elem) {
        k = strlen(h->buf);
        snprintf(h->buf + k, sizeof h->buf - k, "[%llu]", (unsigned long long)a->len);
    }
    return h->buf;
}

static void emit_types(hgen *h)
{
    FILE *o = h->out;
    for (size_t i = 0; i < h->fnptrs.len; i++) {
        const nc_type *f = h->fnptrs.data[i];
        char ret[512] = "";
        ctype(h, f->elem, NULL, ret, sizeof ret);
        fprintf(o, "typedef %s (*%s_fn%zu)(", ret, h->prefix, i);
        if (!f->nparams) fputs("void", o);
        for (uint32_t p = 0; p < f->nparams; p++) {
            char pt[512] = "";
            ctype(h, f->params[p], NULL, pt, sizeof pt);
            fprintf(o, "%s%s", p ? ", " : "", pt);
        }
        if (f->fn_variadic) fputs(", ...", o);
        fputs(");\n", o);
    }
    if (h->fnptrs.len) fputc('\n', o);
    for (size_t i = 0; i < h->types.len; i++) {
        const nc_type *t = h->types.data[i];
        if (t->kind == NC_TY_ENUM) {
            const char *en = sym(h, t->en->name);
            char ut[64] = "";
            ctype(h, t->en->underlying, NULL, ut, sizeof ut);
            fprintf(o, "typedef %s %s;\n", ut, en);
            for (uint32_t j = 0; j < t->en->nitems; j++) {
                char v[64];
                nc_cv_format(t->en->items[j].value, v, sizeof v);
                fprintf(o, "#define %s_%s ((%s)%s)\n", en, sym(h, t->en->items[j].name), en, v);
            }
            fputc('\n', o);
            continue;
        }
        const nc_aggregate *a = t->agg;
        fprintf(o, "%s %s {\n", a->is_union ? "union" : "struct", aname(h, t));
        const nc_decl *d = a->decl;
        for (uint32_t j = 0; j < a->nfields; j++) {
            const nc_type_expr *te = d && j < d->u.agg.nfields ? d->u.agg.fields[j].type : NULL;
            fprintf(o, "    %s;\n", decl(h, a->fields[j].type, te, sym(h, a->fields[j].name)));
        }
        fputs("};\n\n", o);
    }
}

void nc_sema_emit_c_header(nc_sema *sm, FILE *out)
{
    hgen h;
    memset(&h, 0, sizeof h);
    h.sm = sm;
    h.out = out;
    type_vec aggs = {0};
    for (uint32_t i = 0; i < sm->m->name.count; i++) {
        size_t k = strlen(h.prefix);
        snprintf(h.prefix + k, sizeof h.prefix - k, "%s%s", i ? "_" : "", sym(&h, sm->m->name.parts[i]));
    }
    if (!h.prefix[0]) { /* no module declaration: the file's stem */
        const char *path = nc_source_get(&sm->s->sources, sm->m->file)->name;
        const char *base = strrchr(path, '/');
        base = base ? base + 1 : path;
        size_t k = 0;
        for (; base[k] && base[k] != '.' && k + 1 < sizeof h.prefix; k++)
            h.prefix[k] = isalnum((unsigned char)base[k]) ? base[k] : '_';
        h.prefix[k] = 0;
        if (!k || isdigit((unsigned char)h.prefix[0])) snprintf(h.prefix, sizeof h.prefix, "module");
    }
    /* exported functions and statics, in source order */
    for (size_t i = 0; i < sm->msyms.len; i++) {
        nc_module_sym *ms = &sm->msyms.data[i];
        if (ms->kind == NC_MSYM_FN) {
            nc_fn_info *fn = ms->info;
            if (!fn || !fn->is_c || fn->is_import || !fn->decl->u.fn.body) continue;
            need(&h, fn->ret, true);
            names(&h, fn->ret, &aggs);
            for (uint32_t p = 0; p < fn->nparams; p++) {
                need(&h, fn->params[p], true);
                names(&h, fn->params[p], &aggs);
            }
        } else if (ms->kind == NC_MSYM_STATIC) {
            nc_static_info *st = nc_sema_static(sm, ms);
            if (!st || !st->export_symbol) continue;
            need(&h, st->type, true);
            names(&h, st->type, &aggs);
        }
    }
    for (size_t i = 0; i < h.later.len; i++) need(&h, h.later.data[i], true);
    char guard[160];
    snprintf(guard, sizeof guard, "NOVA_%s_H", h.prefix);
    for (char *c = guard; *c; c++) *c = (char)toupper((unsigned char)*c);
    fprintf(out, "/* Generated by ncc --emit=c-header. Do not edit. */\n#ifndef %s\n#define %s\n\n", guard, guard);
    fputs("#include <stdbool.h>\n#include <stddef.h>\n#include <stdint.h>\n\n", out);
    fputs("#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n", out);
    for (size_t i = 0; i < aggs.len; i++) {
        const char *an = aname(&h, aggs.data[i]);
        fprintf(out, "typedef %s %s %s;\n", aggs.data[i]->agg->is_union ? "union" : "struct", an, an);
    }
    if (aggs.len) fputc('\n', out);
    emit_types(&h);
    for (size_t i = 0; i < sm->msyms.len; i++) {
        nc_module_sym *ms = &sm->msyms.data[i];
        if (ms->kind == NC_MSYM_FN) {
            nc_fn_info *fn = ms->info;
            if (!fn || !fn->is_c || fn->is_import || !fn->decl->u.fn.body) continue;
            const nc_decl *d = fn->decl;
            char ret[512] = "";
            ctype(&h, fn->ret, d->u.fn.ret, ret, sizeof ret);
            fprintf(out, "%s%s%s(", ret, ret[strlen(ret) - 1] == '*' ? "" : " ", sym(&h, fn->symbol));
            if (!fn->nparams) fputs("void", out);
            for (uint32_t p = 0; p < fn->nparams; p++)
                fprintf(out, "%s%s", p ? ", " : "", decl(&h, fn->params[p], d->u.fn.params[p].type, sym(&h, d->u.fn.params[p].name)));
            fputs(");\n", out);
        } else if (ms->kind == NC_MSYM_STATIC) {
            nc_static_info *st = nc_sema_static(sm, ms);
            if (!st || !st->export_symbol) continue;
            const char *dc = decl(&h, st->type, ms->decl->u.var.type, sym(&h, st->export_symbol));
            fprintf(out, "extern %s%s;\n", st->is_const ? "const " : "", dc);
        }
    }
    fprintf(out, "\n#ifdef __cplusplus\n}\n#endif\n\n#endif /* %s */\n", guard);
    nc_vec_free(&aggs);
    nc_vec_free(&h.types);
    nc_vec_free(&h.fnptrs);
    nc_vec_free(&h.later);
}
