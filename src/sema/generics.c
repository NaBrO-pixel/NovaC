/* Generic functions, interfaces and bounds (NOVAC_TYPE_SYSTEM.md §7,
 * D-033, D-061).
 *
 * A generic function is checked once, with each type parameter an
 * NC_TY_PARAM type that allows only what its bounds provide: an
 * interface's methods are declared as methods of the parameter type. A
 * call infers or resolves the type arguments, checks the bounds, and
 * creates (or reuses) an instance: a copy of the parsed declaration,
 * declared and checked with the parameter names bound to the arguments,
 * then lowered like any function. Inside a generic body, a call whose type
 * arguments involve the body's own parameters is only type-checked. */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sema/sema_internal.h"

#define MAX_INST_DEPTH 64

static nc_iface copy_iface = {.is_copy = true, .display = "Copy"};
static nc_iface integer_iface = {.is_integer = true, .display = "Integer"};
static nc_iface send_iface = {.is_send = true, .display = "Send"};
static nc_iface sync_iface = {.is_sync = true, .display = "Sync"};
static nc_iface owned_iface = {.is_owned = true, .display = "Owned"};
static nc_iface format_iface = {.is_format = true, .display = "Format"};

nc_iface *nc_sema_bound(nc_sema *sm, const nc_path *p)
{
    const char *name = nc_sema_sym(sm, p->parts[p->count - 1]);
    nc_module_sym *ms = nc_sema_path_msym(sm, p, p->count > 1); /* `m.I` (D-063) */
    if (!ms && p->count > 1) return NULL;
    if (ms && ms->kind == NC_MSYM_IFACE) return ms->info;
    if (ms) {
        nc_diag_error(NC_DIAG(sm), p->span, "E4104", "'%s' is not an interface; a bound must name one", name);
        return NULL;
    }
    if (strcmp(name, "Copy") == 0) return &copy_iface;
    if (strcmp(name, "Integer") == 0) return &integer_iface;
    if (strcmp(name, "Send") == 0) return &send_iface;
    if (strcmp(name, "Sync") == 0) return &sync_iface;
    if (strcmp(name, "Owned") == 0) return &owned_iface;
    if (strcmp(name, "Format") == 0) return &format_iface;
    nc_diag_error(NC_DIAG(sm), p->span, "E3001", "unknown interface '%s'", name);
    return NULL;
}

/* The distinct type parameters t uses, at most 16. */
static void collect_params(const nc_type *t, const nc_type **out, uint32_t *n)
{
    switch (t->kind) {
    case NC_TY_PARAM:
        for (uint32_t i = 0; i < *n; i++)
            if (out[i] == t) return;
        if (*n < 16) out[(*n)++] = t;
        return;
    case NC_TY_ARRAY:
        if (t->len_param) collect_params(t->len_param, out, n);
        collect_params(t->elem, out, n);
        return;
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_OPTIONAL: collect_params(t->elem, out, n); return;
    case NC_TY_SLICE: collect_params(t->slice_ptr->elem, out, n); return;
    case NC_TY_RESULT:
        collect_params(t->elem, out, n);
        collect_params(t->err, out, n);
        return;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (t->agg->generic)
            for (uint32_t i = 0; i < t->agg->ntparams; i++) collect_params(t->agg->targs[i], out, n);
        return;
    default: return;
    }
}

/* `Owned` (D-082): the type holds no references, so a value of it may
 * outlive every borrow (a thread argument, say). A type parameter is
 * Owned only if bounded by it; an instance of a generic type is Owned
 * if it declares no lifetimes and its type arguments are Owned. */
static bool is_owned(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_REF:
    case NC_TY_SLICE: return false;
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return is_owned(t->elem);
    case NC_TY_RESULT: return is_owned(t->elem) && is_owned(t->err);
    case NC_TY_PARAM: return t->param_bounds & NC_PB_OWNED;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (nc_ty_has_ref(t)) return false;
        if (t->agg->generic)
            for (uint32_t i = 0; i < t->agg->ntparams; i++)
                if (!is_owned(t->agg->targs[i])) return false;
        return true;
    default: return true;
    }
}

/* `Format` (D-089): what a `{}` placeholder formats. Integers, floats,
 * bool, str, enums, raw pointers, optionals and results of such types,
 * types implementing core.fmt.Display, and type parameters bounded by
 * Format, Integer or Display. */
bool nc_sema_formattable(nc_sema *sm, const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_PRIM: return nc_ty_is_integer(t) || nc_ty_is_float(t) || nc_ty_is_bool(t);
    case NC_TY_ENUM:
    case NC_TY_PTR: return true;
    case NC_TY_SLICE: return t->elem == nc_ty_prim(NC_PRIM_U8);
    case NC_TY_REF:
    case NC_TY_OPTIONAL: return nc_sema_formattable(sm, t->elem);
    case NC_TY_RESULT: return nc_sema_formattable(sm, t->elem) && nc_sema_formattable(sm, t->err);
    case NC_TY_PARAM:
        if (t->param_bounds & (NC_PB_FORMAT | NC_PB_INTEGER)) return true;
        for (uint32_t i = 0; i < t->nbounds; i++)
            if (t->bounds[i] == sm->s->fmt_display) return true;
        return false;
    case NC_TY_STRUCT:
    case NC_TY_UNION: return sm->s->fmt_display && nc_sema_implements(sm, t, sm->s->fmt_display);
    default: return false;
    }
}

/* Does t have operator interface op's operator built in (D-084)? The
 * numeric types and `T: Integer` have the arithmetic and comparison
 * operators (`%` only for integers, unary `-` only for signed integers
 * and floats); bool and enums have `==`. */
bool nc_sema_native_op(const nc_type *t, uint8_t op)
{
    bool integer = nc_ty_is_integer(t) || (t->kind == NC_TY_PARAM && (t->param_bounds & NC_PB_INTEGER));
    bool flt = nc_ty_is_float(t);
    switch (op) {
    case NC_OP_EQ: return integer || flt || nc_ty_is_bool(t) || nc_ty_is_enum(t);
    case NC_OP_ORD:
    case NC_OP_ADD:
    case NC_OP_SUB:
    case NC_OP_MUL:
    case NC_OP_DIV: return integer || flt;
    case NC_OP_REM: return integer;
    case NC_OP_NEG: return flt || (nc_ty_is_integer(t) && nc_ty_is_signed(t));
    default: return false;
    }
}

bool nc_sema_implements(nc_sema *sm, const nc_type *t, const nc_iface *ifc)
{
    if (nc_ty_is_error(t)) return true;
    if (ifc->is_copy) return nc_ty_is_copy(t);
    if (ifc->is_integer) return nc_ty_is_integer(t) || (t->kind == NC_TY_PARAM && (t->param_bounds & NC_PB_INTEGER));
    if (ifc->is_send) return nc_ty_is_send(t);
    if (ifc->is_sync) return nc_ty_is_sync(t);
    if (ifc->is_owned) return is_owned(t);
    if (ifc->is_format) return nc_sema_formattable(sm, t);
    if (ifc->op && nc_sema_native_op(t, ifc->op)) return true;
    if (t->kind == NC_TY_PARAM) {
        for (uint32_t i = 0; i < t->nbounds; i++)
            if (t->bounds[i] == ifc) return true;
        return false;
    }
    for (size_t i = 0; i < ifc->impls.len; i++) {
        const nc_type *p = ifc->impls.data[i];
        if (p == t) return true;
        /* `impl<T: B> I for Name<T>` (D-081): any instance of Name matching
         * the impl's target whose arguments meet the impl's bounds. */
        if (!(nc_ty_is_struct(t) || nc_ty_is_union(t)) || !(nc_ty_is_struct(p) || nc_ty_is_union(p)) || !p->agg->generic ||
            p->agg->generic != t->agg->generic || !nc_ty_has_param(p))
            continue;
        const nc_type *params[16], *args[16];
        uint32_t np = 0;
        collect_params(p, params, &np);
        bool ok = nc_sema_match_target(sm, p, t, params, np, args);
        for (uint32_t k = 0; k < np && ok; k++)
            for (uint32_t b = 0; b < params[k]->nbounds && ok; b++) ok = nc_sema_implements(sm, args[k], params[k]->bounds[b]);
        if (ok) return true;
    }
    return false;
}

/* ---- substitution and inference ------------------------------------------------------------ */

static const nc_type *agg_instance(nc_sema *sm, nc_aggregate *g, const nc_type **targs);

const nc_type *nc_sema_subst(nc_sema *sm, const nc_type *t, const nc_type *const *from, const nc_type *const *to, uint32_t n)
{
    nc_session *s = sm->s;
    switch (t->kind) {
    case NC_TY_PARAM:
        for (uint32_t i = 0; i < n; i++)
            if (from[i] == t) return to[i];
        return t;
    case NC_TY_PTR: return nc_ty_ptr(s, nc_sema_subst(sm, t->elem, from, to, n), t->pointee_const);
    case NC_TY_REF: return nc_ty_ref(s, nc_sema_subst(sm, t->elem, from, to, n), t->pointee_const);
    case NC_TY_SLICE: return nc_ty_slice(s, nc_sema_subst(sm, t->elem, from, to, n), t->pointee_const);
    case NC_TY_ARRAY: {
        const nc_type *e = nc_sema_subst(sm, t->elem, from, to, n);
        if (!t->len_param) return nc_ty_array(s, e, t->len);
        const nc_type *l = nc_sema_subst(sm, t->len_param, from, to, n);
        if (nc_ty_is_error(e) || nc_ty_is_error(l)) return nc_ty_error();
        if (l->kind == NC_TY_VALUE) return nc_ty_array(s, e, (uint64_t)l->cv.mag); /* a length of 0 is reported by the instance */
        return nc_ty_array_param(s, e, l);
    }
    case NC_TY_OPTIONAL: return nc_ty_optional(s, nc_sema_subst(sm, t->elem, from, to, n));
    case NC_TY_RESULT:
        return nc_ty_result(s, nc_sema_subst(sm, t->elem, from, to, n), nc_sema_subst(sm, t->err, from, to, n));
    case NC_TY_STRUCT:
    case NC_TY_UNION: {
        if (!t->agg->generic) return t;
        nc_aggregate *a = t->agg;
        const nc_type **ts = nc_xcalloc(a->ntparams, sizeof *ts);
        bool changed = false;
        for (uint32_t i = 0; i < a->ntparams; i++) {
            ts[i] = nc_sema_subst(sm, a->targs[i], from, to, n);
            changed |= ts[i] != a->targs[i];
        }
        const nc_type *r = changed ? agg_instance(sm, a->generic, ts) : t;
        free(ts);
        return r;
    }
    case NC_TY_FN: {
        const nc_type **ps = nc_xcalloc(t->nparams ? t->nparams : 1, sizeof *ps);
        for (uint32_t i = 0; i < t->nparams; i++) ps[i] = nc_sema_subst(sm, t->params[i], from, to, n);
        const nc_type *r = nc_ty_fn_ex(s, nc_sema_subst(sm, t->elem, from, to, n), ps, t->nparams, t->c_conv, t->fn_unsafe,
                                       t->fn_variadic);
        free(ps);
        return r;
    }
    default: return t;
    }
}

/* Binds the parameters `from` that `pat` uses to the parts of `act`.
 * With `defaults`, untyped literals count as i32 / f64. */
static nc_session *unify_s; /* for unify(): the session that interns constant arguments */

static void unify(const nc_type *pat, const nc_type *act, const nc_type *const *from, const nc_type **out, uint32_t n,
                  bool defaults)
{
    if (!act || nc_ty_is_error(act)) return;
    /* `T[N]` against `i32[4]`: N is 4 (D-083). */
    if (pat->kind == NC_TY_ARRAY && pat->len_param && act->kind == NC_TY_ARRAY) {
        const nc_type *len = act->len_param;
        if (!len) {
            nc_cval v = {.kind = NC_CV_INT, .mag = act->len};
            len = nc_ty_value(unify_s, pat->len_param->elem ? pat->len_param->elem : nc_ty_prim(NC_PRIM_USIZE), v);
        }
        unify(pat->len_param, len, from, out, n, defaults);
        unify(pat->elem, act->elem, from, out, n, defaults);
        return;
    }
    if (pat->kind == NC_TY_PARAM) {
        if ((pat->elem != NULL) != nc_ty_is_const_param(act)) return; /* a value for a type, or the reverse */
        if (act->kind == NC_TY_UNTYPED_INT) act = defaults ? nc_ty_prim(NC_PRIM_I32) : NULL;
        else if (act->kind == NC_TY_UNTYPED_FLOAT) act = defaults ? nc_ty_prim(NC_PRIM_F64) : NULL;
        else if (act->kind == NC_TY_NULL) act = NULL;
        for (uint32_t i = 0; act && i < n; i++)
            if (from[i] == pat && !out[i]) out[i] = act;
        return;
    }
    /* `&arr` passed for a slice: the element type. */
    if (pat->kind == NC_TY_SLICE && act->kind == NC_TY_REF && act->elem->kind == NC_TY_ARRAY) {
        unify(pat->elem, act->elem->elem, from, out, n, defaults);
        return;
    }
    /* `&x` passed for a pointer. */
    if (pat->kind == NC_TY_PTR && act->kind == NC_TY_REF) {
        unify(pat->elem, act->elem, from, out, n, defaults);
        return;
    }
    if (pat->kind != act->kind) return;
    switch (pat->kind) {
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_SLICE:
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: unify(pat->elem, act->elem, from, out, n, defaults); return;
    case NC_TY_RESULT:
        unify(pat->elem, act->elem, from, out, n, defaults);
        unify(pat->err, act->err, from, out, n, defaults);
        return;
    case NC_TY_STRUCT:
    case NC_TY_UNION: /* Pair<A, B> against Pair<i32, u8> */
        if (pat->agg->generic && pat->agg->generic == act->agg->generic)
            for (uint32_t i = 0; i < pat->agg->ntparams; i++)
                unify(pat->agg->targs[i], act->agg->targs[i], from, out, n, defaults);
        return;
    case NC_TY_FN:
        unify(pat->elem, act->elem, from, out, n, defaults);
        if (pat->nparams == act->nparams)
            for (uint32_t i = 0; i < pat->nparams; i++) unify(pat->params[i], act->params[i], from, out, n, defaults);
        return;
    default: return;
    }
}

/* Matches t against the pattern p, an impl's target in its type
 * parameters `params` (D-081): the arguments binding them, in out[], when
 * every parameter is bound and p with them is t. */
bool nc_sema_match_target(nc_sema *sm, const nc_type *p, const nc_type *t, const nc_type *const *params, uint32_t n,
                          const nc_type **out)
{
    for (uint32_t k = 0; k < n; k++) out[k] = NULL;
    unify_s = sm->s;
    unify(p, t, params, out, n, false);
    for (uint32_t k = 0; k < n; k++)
        if (!out[k]) return false;
    return nc_sema_subst(sm, p, params, out, n) == t;
}

/* ---- names and mangling -------------------------------------------------------------------- */

typedef struct sbuf {
    char *p;
    size_t len, cap;
} sbuf;

static void put(sbuf *b, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void put(sbuf *b, const char *fmt, ...)
{
    for (;;) {
        va_list ap;
        va_start(ap, fmt);
        int n = vsnprintf(b->p ? b->p + b->len : NULL, b->p ? b->cap - b->len : 0, fmt, ap);
        va_end(ap);
        if (n >= 0 && b->p && b->len + (size_t)n < b->cap) {
            b->len += (size_t)n;
            return;
        }
        b->cap = b->cap * 2 + (size_t)(n > 0 ? n : 0) + 64;
        b->p = nc_xrealloc(b->p, b->cap);
    }
}

static nc_session *sm_strtab; /* for code(): set by instantiate() */

/* The module that declares a struct, union or enum type, or NULL. */
static const nc_sema *type_home(const nc_type *t)
{
    if (t->kind == NC_TY_STRUCT || t->kind == NC_TY_UNION) return t->agg->generic ? t->agg->generic->home : t->agg->home;
    if (t->kind == NC_TY_ENUM) return t->en->home;
    return NULL;
}

/* `N <module path> M` before a named type's code: two modules may each
 * declare a type of the same name, and instances over them must not share
 * a symbol (D-094). */
static void put_home(sbuf *b, const nc_type *t)
{
    const nc_sema *home = type_home(t);
    if (!home || !home->path.count) return;
    put(b, "N");
    for (uint32_t i = 0; i < home->path.count; i++) {
        const char *p = nc_sym_str(&sm_strtab->strtab, home->path.parts[i]);
        put(b, "%zu%s", strlen(p), p);
    }
    put(b, "M");
}

static void code_in(sbuf *b, const nc_type *t, bool qualify);

/* Type codes for mangled names (NOVAC_ABI.md §7). */
static void code(sbuf *b, const nc_type *t) { code_in(b, t, true); }

/* qualify: whether a named type carries its module (false only for the
 * owner of a method, whose module path the symbol already starts with). */
static void code_in(sbuf *b, const nc_type *t, bool qualify)
{
    if (qualify) put_home(b, t);
    switch (t->kind) {
    case NC_TY_PTR: put(b, "P%s", t->pointee_const ? "K" : ""); code(b, t->elem); return;
    case NC_TY_REF: put(b, "R%s", t->pointee_const ? "K" : ""); code(b, t->elem); return;
    case NC_TY_SLICE: put(b, "S%s", t->pointee_const ? "K" : ""); code(b, t->elem); return;
    case NC_TY_ARRAY:
        if (t->len_param) put(b, "A%s_", nc_type_name(t->len_param)); /* generic definitions only, never emitted */
        else put(b, "A%llu_", (unsigned long long)t->len);
        code(b, t->elem);
        return;
    case NC_TY_VALUE: /* a constant argument (D-083): L<type><value>E, n for negative */
        put(b, "L");
        code(b, t->elem);
        put(b, "%s%sE", t->cv.neg ? "n" : "", t->cv.kind == NC_CV_BOOL ? (t->cv.b ? "1" : "0") : nc_type_name(t) + t->cv.neg);
        return;
    case NC_TY_OPTIONAL: put(b, "O"); code(b, t->elem); return;
    case NC_TY_RESULT: put(b, "Q"); code(b, t->elem); code(b, t->err); return;
    case NC_TY_FN:
        put(b, "F%s%s%s", t->c_conv ? "C" : "", t->fn_unsafe ? "U" : "", t->fn_variadic ? "V" : "");
        code(b, t->elem);
        for (uint32_t i = 0; i < t->nparams; i++) code(b, t->params[i]);
        put(b, "E");
        return;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (t->agg->generic) { /* Pair<i32, u8>: 4PairI3i322u8E */
            const char *n = nc_sym_str(&sm_strtab->strtab, t->agg->name);
            put(b, "%zu%sI", strlen(n), n);
            for (uint32_t i = 0; i < t->agg->ntparams; i++) code(b, t->agg->targs[i]);
            put(b, "E");
            return;
        }
        /* fall through */
    default: {
        const char *n = nc_type_name(t);
        put(b, "%zu%s", strlen(n), n);
        return;
    }
    }
}

/* ---- constant parameters (D-083) ----------------------------------------------------------- */

static bool is_cparam(const nc_type *p) { return p && p->kind == NC_TY_PARAM && p->elem; }

/* An explicit generic argument for the parameter p (NULL past the end):
 * a type, or for a constant parameter a constant expression of its type,
 * a literal, `(expr)` or a name (`N`, `SIZE`, `m.SIZE`). */
static const nc_type *resolve_garg(nc_sema *sm, const nc_type *p, const nc_generic_arg *a, const char *fname)
{
    if (is_cparam(p)) {
        nc_expr *ex = a->expr;
        if (!ex) {
            const nc_type_expr *te = a->type;
            if (te->kind != NC_TE_PATH || te->u.path.nargs || te->is_const) {
                nc_diag_error(NC_DIAG(sm), a->span, "E4101", "'%s' of '%s' is a constant parameter; give it a %s value, as in `<4>`",
                              p->name, fname, nc_type_name(p->elem));
                return nc_ty_error();
            }
            const nc_path *path = &te->u.path.path;
            ex = nc_arena_alloc(&sm->s->arena, sizeof *ex);
            ex->kind = NC_E_NAME;
            ex->span = te->span;
            ex->u.name = path->parts[0];
            for (uint32_t i = 1; i < path->count; i++) {
                nc_expr *m = nc_arena_alloc(&sm->s->arena, sizeof *m);
                m->kind = NC_E_MEMBER;
                m->span = te->span;
                m->u.member.base = ex;
                m->u.member.name = path->parts[i];
                m->u.member.name_span = te->span;
                ex = m;
            }
        }
        char what[128];
        snprintf(what, sizeof what, "the constant argument '%s' of '%s'", p->name, fname);
        nc_check_value(sm, &ex, p->elem);
        if (nc_ty_is_error(ex->type) || !nc_coerce(sm, &ex, p->elem, what)) return nc_ty_error();
        const nc_expr *bare = ex->kind == NC_E_IMPLICIT ? ex->u.convert.operand : ex;
        if (bare->kind == NC_E_NAME && bare->binding_kind == NC_BIND_CPARAM) return bare->binding; /* in a generic body */
        if (ex->cval.kind != NC_CV_INT && ex->cval.kind != NC_CV_BOOL) {
            nc_diag_error(NC_DIAG(sm), ex->span, "E4089", "%s must be a constant expression", what);
            return nc_ty_error();
        }
        return nc_ty_value(sm->s, p->elem, ex->cval);
    }
    if (a->expr) {
        nc_diag_error(NC_DIAG(sm), a->span, "E4101", "'%s' takes a type here, not a value", fname);
        return nc_ty_error();
    }
    bool c, allowed = sm->allow_ref;
    sm->allow_ref = true; /* `f::<const T&>`: lifetimes are inferred, as for a local (D-082) */
    const nc_type *t = nc_sema_resolve_type(sm, a->type, &c);
    sm->allow_ref = allowed;
    return t;
}

/* An argument of the right kind for p: a value for a constant parameter,
 * a type for a type parameter. */
static bool targ_kind_ok(nc_sema *sm, const nc_type *p, const nc_type *t, const char *fname, nc_span span)
{
    if (nc_ty_is_error(t)) return false;
    if (is_cparam(p) == nc_ty_is_const_param(t)) return true;
    if (is_cparam(p))
        nc_diag_error(NC_DIAG(sm), span, "E4101", "'%s' of '%s' is a constant parameter; give it a %s value, not the type '%s'",
                      p->name, fname, nc_type_name(p->elem), nc_type_name(t));
    else
        nc_diag_error(NC_DIAG(sm), span, "E4101", "'%s' of '%s' is a type parameter, not a constant", p->name, fname);
    return false;
}

/* ---- instances ----------------------------------------------------------------------------- */

static nc_fn_info *instantiate(nc_sema *caller, nc_fn_info *g, const nc_type **targs, nc_span site)
{
    /* An instance is declared and checked in the generic's own module, so
     * its body sees that module's names, but it belongs to the object of
     * the module being compiled (session.unit), as do the instances it
     * requests (D-063). */
    nc_sema *sm = g->home;
    nc_sema *unit = sm->s->unit ? sm->s->unit : caller;
    for (size_t i = 0; i < g->instances.len; i++) {
        nc_fn_info *f = g->instances.data[i];
        if (f->inst_unit != unit) continue;
        bool same = true;
        for (uint32_t k = 0; k < g->ntparams && same; k++) same = f->targs[k] == targs[k];
        if (same) return f;
    }
    sbuf name = {0}, mcode = {0};
    sm_strtab = sm->s;
    /* A method of a generic impl (D-065): `Pair<i32>.first`, mangled
     * through its owner's code alone. */
    const nc_type *self = g->in_generic_impl ? nc_sema_subst(sm, g->owner, g->targs, targs, g->ntparams) : NULL;
    if (self || g->owner) {
        /* A method; its own type arguments (D-080) follow its name. */
        uint32_t first = g->ntparams - g->nown;
        put(&name, "%s.%s", nc_type_name(self ? self : g->owner), nc_sema_sym(sm, g->decl->u.fn.name));
        if (g->nown) {
            put(&name, "<");
            put(&mcode, "I");
            for (uint32_t k = first; k < g->ntparams; k++) {
                put(&name, "%s%s", k > first ? ", " : "", nc_type_name(targs[k]));
                code(&mcode, targs[k]);
            }
            put(&name, ">");
            put(&mcode, "E");
        }
    } else {
        put(&name, "%s<", nc_sema_sym(sm, g->decl->u.fn.name));
        put(&mcode, "I");
        for (uint32_t k = 0; k < g->ntparams; k++) {
            put(&name, "%s%s", k ? ", " : "", nc_type_name(targs[k]));
            code(&mcode, targs[k]);
        }
        put(&name, ">");
        put(&mcode, "E");
    }
    uint32_t depth = caller->cur_fn && caller->cur_fn->generic ? caller->cur_fn->inst_depth + 1 : 1;
    if (depth > MAX_INST_DEPTH) {
        nc_diag_error(NC_DIAG(sm), site, "E4103", "instantiating '%s' nests generic instances more than %d deep", name.p,
                      MAX_INST_DEPTH);
        nc_diag_help(NC_DIAG(sm), "a generic function that calls itself with ever larger type arguments never ends");
        free(name.p);
        free(mcode.p);
        return NULL;
    }

    nc_decl *d = nc_ast_clone_decl(&sm->s->arena, g->pristine);
    /* Declare it as a free function, whatever is being checked now. */
    nc_sema saved = *sm;
    /* A method, of a generic impl or with type parameters of its own (D-080). */
    bool method = self || g->owner;
    sm->self_type = self ? self : g->owner;
    sm->impl_gen = method ? &g->decl->u.fn.impl->u.impl.gen : NULL;
    sm->self_lts = method ? g->self_lts : 0;
    sm->self_elided = method && g->self_elided;
    sm->impl_tnames = self ? g->tnames : NULL;
    sm->impl_tps = self ? g->targs : NULL;
    sm->impl_ntp = self ? g->ntparams - g->nown : 0;
    sm->lt_scope = NULL;
    sm->declaring_sig = false;
    sm->no_register = true;
    sm->pending_targs = targs;
    unsigned errors = sm->s->diag.errors;
    nc_fn_info *f = nc_sema_declare_fn(sm, d);
    nc_sema now = *sm;
    *sm = saved;
    sm->fns = now.fns;
    sm->methods = now.methods;
    sm->instances = now.instances;
    sm->inst_decls = now.inst_decls;
    sm->list_elems = now.list_elems;

    f->generic = g;
    f->inst_name = nc_arena_strndup(&sm->s->arena, name.p, name.len);
    f->inst_code = mcode.p ? nc_arena_strndup(&sm->s->arena, mcode.p, mcode.len) : NULL;
    /* Requested by a generic body for its own parameters: checked, never emitted. */
    for (uint32_t k = 0; k < g->ntparams; k++) f->analysis_only |= nc_ty_has_param(targs[k]);
    f->inst_site = site;
    f->inst_depth = depth;
    free(name.p);
    free(mcode.p);
    if (sm->s->diag.errors != errors)
        nc_diag_note(NC_DIAG(sm), site, "in the instance '%s' requested here", f->inst_name);
    f->inst_unit = unit;
    nc_vec_push(&g->instances, f);
    nc_vec_push(&unit->instances, f);
    nc_vec_push(&unit->inst_decls, d);
    return f;
}

static bool check_targ(nc_sema *sm, nc_fn_info *g, uint32_t i, const nc_type *t, nc_span span)
{
    const char *pname = nc_sema_sym(sm, g->tnames[i]);
    const char *fname = nc_sema_sym(sm, g->decl->u.fn.name);
    if (!targ_kind_ok(sm, g->targs[i], t, fname, span)) return false;
    if (nc_ty_is_void(t)) {
        nc_diag_error(NC_DIAG(sm), span, "E4104", "'void' cannot be the type argument '%s' of '%s'", pname, fname);
        return false;
    }
    const nc_type *p = g->targs[i];
    bool ok = true;
    for (uint32_t b = 0; b < p->nbounds; b++)
        if (!nc_sema_implements(sm, t, p->bounds[b])) {
            nc_diag_error(NC_DIAG(sm), span, "E4100", "'%s' does not implement '%s', which '%s' of '%s' requires", nc_type_name(t),
                          p->bounds[b]->display, pname, fname);
            if (p->bounds[b]->is_copy) nc_diag_help(NC_DIAG(sm), "a Copy type has no destructor and only Copy fields (D-014)");
            else if (p->bounds[b]->is_integer) nc_diag_help(NC_DIAG(sm), "Integer is satisfied by the integer types i8 to u64, isize and usize");
            else if (p->bounds[b]->is_owned)
                nc_diag_help(NC_DIAG(sm), "an Owned type holds no references; the value may outlive any borrow it would hold (D-082)");
            else if (p->bounds[b]->is_format)
                nc_diag_help(NC_DIAG(sm), "Format is satisfied by integers, floats, bool, str, enums, raw pointers, optionals and "
                                          "results of Format types, and types implementing `core.fmt.Display` (D-089)");
            else if (p->bounds[b]->is_send || p->bounds[b]->is_sync)
                nc_diag_help(NC_DIAG(sm), "raw pointers are neither Send nor Sync, and a `const T&` is Send only if T is Sync; "
                                          "a type that is thread-safe by construction asserts it with `@unsafe_impl(%s)` (D-071)",
                             p->bounds[b]->display);
            else nc_diag_help(NC_DIAG(sm), "add `impl %s for %s { ... }`", p->bounds[b]->display, nc_type_name(t));
            ok = false;
        }
    return ok;
}

/* A call of the generic g (D-061): `fixed` gives its first `nfixed` type
 * arguments (a generic impl's, from the receiver, D-080); `gargs` the
 * rest, when explicit; otherwise they are inferred from the arguments.
 * The first `nchecked` arguments are checked already (a receiver). */
static nc_fn_info *generic_call(nc_sema *sm, nc_fn_info *g, nc_expr *e, const nc_type *const *fixed, uint32_t nfixed,
                                const nc_generic_arg *gargs, uint32_t ngargs, bool explicit_args, nc_span site,
                                uint32_t nchecked, const nc_type ***params, const nc_type **ret)
{
    nc_expr *callee = e->u.call.callee;
    const char *fname = nc_sema_sym(sm, g->decl->u.fn.name);
    uint32_t n = g->ntparams;
    const nc_type **targs = nc_xcalloc(n ? n : 1, sizeof *targs);
    for (uint32_t k = 0; k < nfixed; k++) targs[k] = fixed[k];
    bool ok = true;
    if (explicit_args) {
        uint32_t k = nfixed;
        for (uint32_t i = 0; i < ngargs; i++) {
            const nc_generic_arg *a = &gargs[i];
            if (a->lifetime) continue; /* lifetimes are inferred */
            const nc_type *t = resolve_garg(sm, k < n ? g->targs[k] : NULL, a, fname);
            if (k < n) targs[k] = t;
            if (nc_ty_is_error(t)) ok = false;
            k++;
        }
        if (k != n) {
            nc_diag_error(NC_DIAG(sm), site, "E4101", "'%s' takes %u type argument%s, but %u %s given", fname, n - nfixed,
                          n - nfixed == 1 ? "" : "s", k - nfixed, k - nfixed == 1 ? "was" : "were");
            ok = false;
        }
    }
    if (e->u.call.nargs != g->nparams) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "function '%s' takes %u argument%s, but %u %s given", fname,
                      g->nparams - nchecked, g->nparams - nchecked == 1 ? "" : "s", e->u.call.nargs - nchecked,
                      e->u.call.nargs - nchecked == 1 ? "was" : "were");
        nc_diag_note(NC_DIAG(sm), g->decl->u.fn.name_span, "'%s' is declared here", fname);
        ok = false;
    }
    /* The arguments: against the parameter type where it is known. */
    for (uint32_t i = nchecked; i < e->u.call.nargs; i++) {
        const nc_type *pt = i < g->nparams ? g->params[i] : NULL;
        if (pt && explicit_args && ok) pt = nc_sema_subst(sm, pt, g->targs, targs, n);
        else if (pt && nc_ty_has_param(pt)) pt = nfixed ? nc_sema_subst(sm, pt, g->targs, targs, nfixed) : NULL;
        if (pt && nc_ty_has_param(pt) && !explicit_args) pt = NULL;
        nc_check_value(sm, &e->u.call.args[i], pt);
    }
    if (!explicit_args) {
        unify_s = sm->s;
        for (int pass = 0; pass < 2; pass++)
            for (uint32_t i = 0; i < e->u.call.nargs && i < g->nparams; i++)
                unify(g->params[i], e->u.call.args[i]->type, g->targs, targs, n, pass == 1);
        for (uint32_t k = 0; k < n && ok; k++)
            if (!targs[k]) {
                nc_diag_error(NC_DIAG(sm), site, "E4101", "cannot infer the type argument '%s' of '%s'",
                              nc_sema_sym(sm, g->tnames[k]), fname);
                nc_diag_help(NC_DIAG(sm), g->owner ? "give it explicitly: `x.%s::<...>(...)`" : "give it explicitly: `%s::<...>(...)`",
                             fname);
                ok = false;
            }
    }
    for (uint32_t k = nfixed; k < n && ok; k++) ok = check_targ(sm, g, k, targs[k], site);
    nc_fn_info *f = NULL;
    if (ok) {
        bool in_generic = false;
        for (uint32_t k = 0; k < n; k++) in_generic |= nc_ty_has_param(targs[k]);
        if (in_generic) {
            /* Inside a generic body: type-checked only, never lowered. */
            f = g;
            const nc_type **ps = nc_arena_alloc(&sm->s->arena, (g->nparams ? g->nparams : 1) * sizeof *ps);
            for (uint32_t i = 0; i < g->nparams; i++) ps[i] = nc_sema_subst(sm, g->params[i], g->targs, targs, n);
            *params = ps;
            *ret = nc_sema_subst(sm, g->ret, g->targs, targs, n);
        } else {
            const nc_type **kept = nc_arena_memdup(&sm->s->arena, targs, (n ? n : 1) * sizeof *targs);
            f = instantiate(sm, g, kept, site);
            if (f) {
                *params = f->params;
                *ret = f->ret;
            }
        }
    }
    free(targs);
    if (f) {
        for (uint32_t i = 0; i < e->u.call.nargs; i++) {
            char what[96];
            if (i == 0 && nchecked) snprintf(what, sizeof what, "the receiver");
            else snprintf(what, sizeof what, "argument %u of '%s'", i + 1 - nchecked, f->inst_name ? f->inst_name : fname);
            nc_coerce(sm, &e->u.call.args[i], (*params)[i], what);
        }
        callee->binding_kind = NC_BIND_FN;
        callee->binding = f;
        callee->type = nc_ty_error(); /* as for any function name */
    }
    return f;
}

nc_fn_info *nc_sema_generic_call(nc_sema *sm, nc_fn_info *g, nc_expr *e, const nc_type ***params, const nc_type **ret)
{
    nc_expr *callee = e->u.call.callee;
    if (callee->kind == NC_E_GENERIC) {
        nc_expr *gen = callee;
        e->u.call.callee = gen->u.generic.base;
        return generic_call(sm, g, e, NULL, 0, gen->u.generic.args, gen->u.generic.nargs, true, gen->span, 0, params, ret);
    }
    return generic_call(sm, g, e, NULL, 0, NULL, 0, false, callee->span, 0, params, ret);
}

/* A method with type parameters of its own (D-080): `x.m(...)` or
 * `x.m::<U>(...)`, its receiver already in the arguments; `owner` gives a
 * generic impl's type arguments. */
nc_fn_info *nc_sema_generic_method_call(nc_sema *sm, nc_fn_info *g, nc_expr *e, const nc_type *owner,
                                        const nc_generic_arg *gargs, uint32_t ngargs, bool explicit_args, nc_span site,
                                        uint32_t nchecked, const nc_type ***params, const nc_type **ret)
{
    uint32_t nfixed = g->ntparams - g->nown;
    const nc_type **fixed = nc_arena_alloc(&sm->s->arena, (nfixed ? nfixed : 1) * sizeof *fixed);
    if (nfixed && !nc_sema_match_target(sm, g->owner, owner, g->targs, nfixed, fixed)) return NULL;
    return generic_call(sm, g, e, fixed, nfixed, gargs, ngargs, explicit_args, site, nchecked, params, ret);
}

nc_fn_info *nc_sema_generic_value(nc_sema *sm, nc_fn_info *g, const nc_expr *callee, const nc_type **type)
{
    const char *fname = nc_sema_sym(sm, g->decl->u.fn.name);
    uint32_t n = g->ntparams;
    const nc_type **targs = nc_xcalloc(n ? n : 1, sizeof *targs);
    bool ok = true;
    uint32_t k = 0;
    for (uint32_t i = 0; i < callee->u.generic.nargs; i++) {
        const nc_generic_arg *a = &callee->u.generic.args[i];
        if (a->lifetime) continue;
        const nc_type *t = resolve_garg(sm, k < n ? g->targs[k] : NULL, a, fname);
        if (k < n) targs[k] = t;
        if (nc_ty_is_error(t)) ok = false;
        k++;
    }
    if (ok && k != n) {
        nc_diag_error(NC_DIAG(sm), callee->span, "E4101", "'%s' takes %u type argument%s, but %u %s given", fname, n,
                      n == 1 ? "" : "s", k, k == 1 ? "was" : "were");
        ok = false;
    }
    for (uint32_t i = 0; i < n && ok; i++) ok = check_targ(sm, g, i, targs[i], callee->span);
    nc_fn_info *f = NULL;
    if (ok) {
        bool in_generic = false;
        for (uint32_t i = 0; i < n; i++) in_generic |= nc_ty_has_param(targs[i]);
        if (in_generic) {
            /* Inside a generic body: type-checked only, never lowered. */
            const nc_type **ps = nc_arena_alloc(&sm->s->arena, (g->nparams ? g->nparams : 1) * sizeof *ps);
            for (uint32_t i = 0; i < g->nparams; i++) ps[i] = nc_sema_subst(sm, g->params[i], g->targs, targs, n);
            *type = nc_ty_fn(sm->s, nc_sema_subst(sm, g->ret, g->targs, targs, n), ps, g->nparams, g->is_c);
            f = g;
        } else {
            f = instantiate(sm, g, nc_arena_memdup(&sm->s->arena, targs, n * sizeof *targs), callee->span);
            if (f) *type = nc_sema_fn_value_type(sm, f, callee->span);
            if (f && nc_ty_is_error(*type)) f = NULL;
        }
    }
    free(targs);
    return f;
}

/* The generic function g's instance for targs as a function value, its
 * type in *type (D-085: core.fmt.show::<T> for a format argument). Inside
 * a generic body (targs with parameters) g itself, typed by substitution. */
nc_fn_info *nc_sema_fn_instance_value(nc_sema *sm, nc_fn_info *g, const nc_type **targs, nc_span site, const nc_type **type)
{
    uint32_t n = g->ntparams;
    for (uint32_t i = 0; i < n; i++)
        if (!check_targ(sm, g, i, targs[i], site)) return NULL;
    bool in_generic = false;
    for (uint32_t i = 0; i < n; i++) in_generic |= nc_ty_has_param(targs[i]);
    if (in_generic) {
        const nc_type **ps = nc_arena_alloc(&sm->s->arena, (g->nparams ? g->nparams : 1) * sizeof *ps);
        for (uint32_t i = 0; i < g->nparams; i++) ps[i] = nc_sema_subst(sm, g->params[i], g->targs, targs, n);
        *type = nc_ty_fn(sm->s, nc_sema_subst(sm, g->ret, g->targs, targs, n), ps, g->nparams, g->is_c);
        return g;
    }
    nc_fn_info *f = instantiate(sm, g, nc_arena_memdup(&sm->s->arena, targs, n * sizeof *targs), site);
    if (f) *type = nc_sema_fn_value_type(sm, f, site);
    return f && !nc_ty_is_error(*type) ? f : NULL;
}

const char *nc_sema_type_code(nc_sema *sm, const nc_type *t)
{
    sbuf b = {0};
    sm_strtab = sm->s;
    code_in(&b, t, false);
    const char *r = nc_arena_strndup(&sm->s->arena, b.p, b.len);
    free(b.p);
    return r;
}

/* The method `g` of `impl<T...> Name<T...>` for `owner`, an instance of
 * Name (D-065); NULL after reporting a type argument without the bounds
 * the impl requires. */
nc_fn_info *nc_sema_impl_method(nc_sema *sm, nc_fn_info *g, const nc_type *owner, nc_span site)
{
    uint32_t n = g->ntparams - g->nown;
    const nc_type **targs = nc_arena_alloc(&sm->s->arena, (n ? n : 1) * sizeof *targs);
    /* The impl's target is a pattern: `impl<T> Pair<T, i32>` (D-081). */
    if (!nc_sema_match_target(sm, g->owner, owner, g->targs, n, targs)) return NULL;
    for (uint32_t k = 0; k < n; k++)
        if (!check_targ(sm, g, k, targs[k], site)) return NULL;
    /* A method with type parameters of its own is instantiated at the
     * call, once those are known (D-080). */
    if (g->nown) return g;
    return instantiate(sm, g, targs, site);
}

/* ---- interface implementations ------------------------------------------------------------- */

static void signature(nc_sema *sm, const nc_fn_info *f, sbuf *b)
{
    put(b, "%s %s(", nc_type_name(f->ret), nc_sema_sym(sm, f->decl->u.fn.name));
    for (uint32_t i = 0; i < f->nparams; i++) put(b, "%s%s", i ? ", " : "", nc_type_name(f->params[i]));
    put(b, ")");
}

/* An interface method's signature with Self = `self`, its types named in
 * the interface's module `ifc_home` (NULL: this one), not registered. */
static nc_fn_info *iface_sig(nc_sema *sm, nc_sema *ifc_home, nc_decl *item, const nc_type *self)
{
    nc_sema *h = ifc_home ? ifc_home : sm;
    nc_decl *d = nc_ast_clone_decl(&sm->s->arena, item);
    nc_sema saved = *h;
    h->self_type = self;
    h->impl_gen = NULL;
    h->self_lts = 0;
    h->self_elided = false;
    h->declaring_sig = true;
    h->no_register = true;
    h->pending_targs = NULL;
    nc_fn_info *f = nc_sema_declare_fn(h, d);
    nc_sema now = *h;
    *h = saved;
    h->fns = now.fns;
    h->methods = now.methods;
    h->instances = now.instances;
    h->inst_decls = now.inst_decls;
    h->list_elems = now.list_elems;
    return f;
}

void nc_sema_check_iface_impl(nc_sema *sm, nc_iface *ifc, const nc_type *t, const nc_decl *impl)
{
    if (ifc->op && nc_sema_native_op(t, ifc->op)) {
        nc_diag_error(NC_DIAG(sm), impl->u.impl.target->span, "E4104", "'%s' already has the operator of '%s'",
                      nc_type_name(t), ifc->display);
        return;
    }
    const nc_decl *idecl = ifc->decl;
    unsigned errors = sm->s->diag.errors;
    for (uint32_t i = 0; i < idecl->u.iface.nitems; i++) {
        nc_decl *item = idecl->u.iface.items[i];
        const nc_decl *mine = NULL;
        for (uint32_t k = 0; k < impl->u.impl.nitems; k++)
            if (impl->u.impl.items[k]->u.fn.name == item->u.fn.name) mine = impl->u.impl.items[k];
        const char *mname = nc_sema_sym(sm, item->u.fn.name);
        if (!mine) {
            nc_diag_error(NC_DIAG(sm), impl->u.impl.target->span, "E4102", "'impl %s for %s' lacks the method '%s'", ifc->display,
                          nc_type_name(t), mname);
            nc_diag_note(NC_DIAG(sm), item->u.fn.name_span, "'%s' is declared here", mname);
            continue;
        }
        nc_fn_info *have = mine->u.fn.info;
        if (!have) {
            errors = UINT32_MAX; /* rejected already: not an implementation */
            continue;
        }
        nc_fn_info *want = iface_sig(sm, ifc->home, item, t);
        bool same = want->nparams == have->nparams && want->ret == have->ret && want->self_kind == have->self_kind;
        for (uint32_t p = 0; same && p < want->nparams; p++) same = want->params[p] == have->params[p];
        if (!same) {
            sbuf b = {0};
            signature(sm, want, &b);
            nc_diag_error(NC_DIAG(sm), mine->u.fn.name_span, "E4102", "method '%s' does not match its declaration in '%s'", mname,
                          ifc->display);
            nc_diag_help(NC_DIAG(sm), "for '%s' it must be `%s`", nc_type_name(t), b.p);
            free(b.p);
        }
    }
    for (uint32_t k = 0; k < impl->u.impl.nitems; k++) {
        const nc_decl *mine = impl->u.impl.items[k];
        bool found = false;
        for (uint32_t i = 0; i < idecl->u.iface.nitems && !found; i++) found = idecl->u.iface.items[i]->u.fn.name == mine->u.fn.name;
        if (!found)
            nc_diag_error(NC_DIAG(sm), mine->u.fn.name_span, "E4102", "'%s' is not a method of the interface '%s'",
                          nc_sema_sym(sm, mine->u.fn.name), ifc->display);
    }
    /* Only a matching impl satisfies bounds: calls then report E4100
     * rather than errors inside an instance. */
    if (sm->s->diag.errors == errors && !nc_sema_implements(sm, t, ifc)) nc_vec_push(&ifc->impls, t);
}

/* Declares the methods of a bound's interface as methods of a type
 * parameter, so that a generic body can call them. */
void nc_sema_declare_bound_methods(nc_sema *sm, const nc_type *param, const nc_iface *ifc)
{
    if (!ifc->decl) return;
    for (uint32_t i = 0; i < ifc->decl->u.iface.nitems; i++) {
        nc_decl *d = nc_ast_clone_decl(&sm->s->arena, ifc->decl->u.iface.items[i]);
        nc_sema saved = *sm;
        sm->self_type = param;
        sm->impl_gen = NULL;
        sm->self_lts = 0;
        sm->self_elided = false;
        sm->declaring_sig = true;
        sm->no_register = false;
        sm->pending_targs = NULL;
        nc_sema *h = ifc->home;
        if (h && h != sm && !nc_sema_find_method(sm, param, d->u.fn.name)) {
            /* Its types are named in the interface's module. */
            *sm = saved;
            nc_fn_info *f = iface_sig(sm, h, ifc->decl->u.iface.items[i], param);
            f->home = sm;
            f->module = &sm->path;
            nc_vec_push(&sm->methods, f);
            nc_vec_push(&sm->inst_decls, f->decl);
            continue;
        }
        if (!nc_sema_find_method(sm, param, d->u.fn.name)) {
            nc_sema_declare_fn(sm, d);
            nc_vec_push(&sm->inst_decls, d); /* lowered, without a body, with the generic body */
        } else {
            nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E4104", "two bounds of '%s' declare a method '%s'", nc_type_name(param),
                          nc_sema_sym(sm, d->u.fn.name));
        }
        nc_sema now = *sm;
        *sm = saved;
        sm->fns = now.fns;
        sm->methods = now.methods;
        sm->inst_decls = now.inst_decls;
    }
}

/* Interface declarations: their methods need a `self`, no body, and
 * valid types (checked with Self as a parameter type). */
void nc_sema_check_ifaces(nc_sema *sm)
{
    for (size_t i = 0; i < sm->msyms.len; i++) {
        nc_module_sym *ms = &sm->msyms.data[i];
        if (ms->kind != NC_MSYM_IFACE) continue;
        nc_decl *d = ms->decl;
        nc_sema_attrs(sm, d->attrs, d->nattrs, 0);
        if (d->u.iface.gen.n) {
            nc_diag_error(NC_DIAG(sm), d->u.iface.gen.span, "E9001", "generic interfaces are not implemented in this version (Phase 6)");
            continue;
        }
        nc_type *self = nc_ty_new_param(sm->s, "Self");
        for (uint32_t k = 0; k < d->u.iface.nitems; k++) {
            nc_decl *item = d->u.iface.items[k];
            if (item->kind != NC_D_FUNCTION) continue;
            if (item->u.fn.body) {
                nc_diag_error(NC_DIAG(sm), item->u.fn.name_span, "E9001",
                              "default method bodies in interfaces are not implemented in this version (Phase 6)");
                continue;
            }
            if (item->u.fn.has_extern || item->u.fn.gen.n || item->u.fn.is_constexpr) {
                nc_diag_error(NC_DIAG(sm), item->u.fn.name_span, "E4104",
                              "an interface method cannot be extern, generic or constexpr");
                continue;
            }
            if (!item->u.fn.nparams || !item->u.fn.params[0].is_self) {
                nc_diag_error(NC_DIAG(sm), item->u.fn.name_span, "E4104", "interface method '%s' needs a `self` parameter",
                              nc_sema_sym(sm, item->u.fn.name));
                nc_diag_help(NC_DIAG(sm), "associated functions in interfaces are planned");
                continue;
            }
            for (uint32_t j = 0; j < k; j++)
                if (d->u.iface.items[j]->u.fn.name == item->u.fn.name)
                    nc_diag_error(NC_DIAG(sm), item->u.fn.name_span, "E3002", "interface '%s' already declares '%s'",
                                  nc_sema_sym(sm, d->u.iface.name), nc_sema_sym(sm, item->u.fn.name));
            iface_sig(sm, NULL, item, self);
        }
    }
}

/* ---- generic structs and unions (D-062) ---------------------------------------------------- */

/* A type parameter as an NC_TY_PARAM type with its bounds. */
const nc_type *nc_sema_new_param(nc_sema *sm, const nc_generic_param *gp)
{
    nc_type *pt = nc_ty_new_param(sm->s, nc_sema_sym(sm, gp->name));
    if (gp->kind == NC_GP_CONST) { /* `constexpr usize N` (D-083): an integer or bool */
        bool c;
        const nc_type *vt = nc_sema_resolve_type(sm, gp->type, &c);
        if (!nc_ty_is_error(vt) && !nc_ty_is_integer(vt) && !nc_ty_is_bool(vt)) {
            nc_diag_error(NC_DIAG(sm), gp->type->span, "E4104", "a constant parameter is an integer or a bool, not '%s'",
                          nc_type_name(vt));
            vt = nc_ty_error();
        }
        if (nc_ty_is_error(vt)) return nc_ty_error();
        pt->elem = vt;
        return pt;
    }
    if (gp->nbounds) {
        nc_iface **bounds = nc_arena_alloc(&sm->s->arena, gp->nbounds * sizeof *bounds);
        for (uint32_t b = 0; b < gp->nbounds; b++) {
            nc_iface *ifc = nc_sema_bound(sm, &gp->bounds[b]);
            if (!ifc) continue;
            if (ifc->is_copy || ifc->is_integer) pt->param_bounds |= NC_PB_COPY;
            if (ifc->is_integer) pt->param_bounds |= NC_PB_INTEGER;
            if (ifc->is_send) pt->param_bounds |= NC_PB_SEND;
            if (ifc->is_sync) pt->param_bounds |= NC_PB_SYNC;
            if (ifc->is_owned) pt->param_bounds |= NC_PB_OWNED;
            if (ifc->is_format) pt->param_bounds |= NC_PB_FORMAT;
            bounds[pt->nbounds++] = ifc;
        }
        pt->bounds = bounds;
    }
    return pt;
}

/* The type parameters of a generic aggregate, as NC_TY_PARAM types with
 * their bounds (resolved once every interface is known). */
static void agg_params(nc_sema *sm, nc_aggregate *g)
{
    if (g->targs) return;
    const nc_generics *gen = &g->decl->u.agg.gen;
    g->tnames = nc_arena_alloc(&sm->s->arena, (g->ntparams ? g->ntparams : 1) * sizeof *g->tnames);
    g->targs = nc_arena_alloc(&sm->s->arena, (g->ntparams ? g->ntparams : 1) * sizeof *g->targs);
    uint32_t k = 0;
    for (uint32_t i = 0; i < gen->n; i++) {
        const nc_generic_param *gp = &gen->params[i];
        if (gp->kind == NC_GP_LIFETIME) continue;
        g->tnames[k] = gp->name;
        g->targs[k++] = nc_sema_new_param(sm, gp);
    }
}

static const nc_type *agg_instance(nc_sema *sm, nc_aggregate *g, const nc_type **targs)
{
    for (size_t i = 0; i < g->instances.len; i++) {
        nc_aggregate *a = g->instances.data[i];
        bool same = true;
        for (uint32_t k = 0; k < g->ntparams && same; k++) same = a->targs[k] == targs[k];
        if (same) return a->type;
    }
    nc_aggregate *a = nc_arena_alloc(&sm->s->arena, sizeof *a);
    a->name = g->name;
    a->span = g->span;
    a->decl = nc_ast_clone_decl(&sm->s->arena, g->pristine);
    a->is_union = g->is_union;
    a->ntparams = g->ntparams;
    a->tnames = g->tnames;
    a->targs = nc_arena_memdup(&sm->s->arena, targs, g->ntparams * sizeof *targs);
    a->generic = g;
    a->home = g->home;
    nc_type *t = nc_ty_new_aggregate(sm->s, a);
    sbuf name = {0};
    put(&name, "%s<", nc_sema_sym(sm, g->name));
    for (uint32_t k = 0; k < g->ntparams; k++) put(&name, "%s%s", k ? ", " : "", nc_type_name(targs[k]));
    put(&name, ">");
    t->name = nc_arena_strndup(&sm->s->arena, name.p, name.len);
    free(name.p);
    nc_vec_push(&g->instances, a);
    return t;
}

const nc_type *nc_sema_generic_type(nc_sema *sm, nc_aggregate *g, const nc_type_expr *te)
{
    agg_params(sm, g);
    const char *gname = nc_sema_sym(sm, g->name);
    const nc_type **targs = nc_xcalloc(g->ntparams ? g->ntparams : 1, sizeof *targs);
    uint32_t k = 0;
    bool ok = true;
    /* Lifetime arguments come first, as the declaration's lifetime
     * parameters do; all of them may be elided outside fields (D-077).
     * They are checked, not kept: types stay lifetime-free (D-055). */
    uint32_t want_lts = 0;
    for (uint32_t i = 0; i < g->decl->u.agg.gen.n; i++) want_lts += g->decl->u.agg.gen.params[i].kind == NC_GP_LIFETIME;
    uint32_t nlts = 0, anylts = 0;
    while (nlts < te->u.path.nargs && te->u.path.args[nlts].lifetime) nlts++;
    for (uint32_t i = 0; i < te->u.path.nargs; i++) anylts += te->u.path.args[i].lifetime != 0;
    if (anylts > nlts) {
        ok = false; /* reported below, as misplaced */
    } else if (nlts == 0 && want_lts) {
        if (sm->lt_in_field) {
            nc_diag_error(NC_DIAG(sm), te->span, "E5023", "'%s' holds references: a field of this type needs its lifetimes", gname);
            nc_diag_help(NC_DIAG(sm), "write them first, as in `%s<'a, ...>`", gname);
            ok = false;
        }
        sm->lt_elided = true;
    } else if (nlts != want_lts) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4096", "'%s' takes %u lifetime argument%s, not %u", gname, want_lts,
                      want_lts == 1 ? "" : "s", nlts);
        ok = false;
    } else {
        for (uint32_t i = 0; i < nlts; i++)
            if (!nc_sema_lifetime(sm, te->u.path.args[i].lifetime, te->u.path.args[i].span)) ok = false;
    }
    for (uint32_t i = nlts; i < te->u.path.nargs; i++) {
        const nc_generic_arg *a = &te->u.path.args[i];
        if (a->lifetime) {
            nc_diag_error(NC_DIAG(sm), a->span, "E4101", "lifetime arguments of '%s' come before its type arguments", gname);
            ok = false;
            continue;
        }
        const nc_type *t;
        if (k < g->ntparams && is_cparam(g->targs[k])) {
            t = resolve_garg(sm, g->targs[k], a, gname);
        } else if (a->expr) {
            t = resolve_garg(sm, NULL, a, gname);
        } else {
            bool c;
            t = nc_sema_resolve_type(sm, a->type, &c);
        }
        if (k < g->ntparams) targs[k] = t;
        if (nc_ty_is_error(t)) ok = false;
        k++;
    }
    if (ok && k != g->ntparams) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4101", "'%s' takes %u type argument%s, but %u %s given", gname, g->ntparams,
                      g->ntparams == 1 ? "" : "s", k, k == 1 ? "was" : "were");
        ok = false;
    }
    for (uint32_t i = 0; ok && i < g->ntparams; i++) {
        const nc_type *t = targs[i];
        const char *pname = nc_sema_sym(sm, g->tnames[i]);
        if (!targ_kind_ok(sm, g->targs[i], t, gname, te->span)) {
            ok = false;
            break;
        }
        if (nc_ty_is_void(t)) {
            nc_diag_error(NC_DIAG(sm), te->span, "E4104", "'void' cannot be the type argument '%s' of '%s'", pname, gname);
            ok = false;
        }
        for (uint32_t b = 0; ok && b < g->targs[i]->nbounds; b++)
            if (!nc_sema_implements(sm, t, g->targs[i]->bounds[b])) {
                nc_diag_error(NC_DIAG(sm), te->span, "E4100", "'%s' does not implement '%s', which '%s' of '%s' requires",
                              nc_type_name(t), g->targs[i]->bounds[b]->display, pname, gname);
                ok = false;
            }
    }
    const nc_type *r = ok ? agg_instance(sm, g, targs) : nc_ty_error();
    if (ok && !r->agg->inst_site.hi) r->agg->inst_site = te->span;
    free(targs);
    return r;
}

/* A generic aggregate's definition: its fields checked once, with its
 * type parameters as NC_TY_PARAM types. */
void nc_sema_check_generic_agg(nc_sema *sm, nc_aggregate *g)
{
    agg_params(sm, g);
    const nc_type *t = agg_instance(sm, g, g->targs);
    nc_sema_complete(sm, t, g->span);
}
