/* Module-level declarations: the module namespace, attributes, written
 * types, struct/union layout (NOVAC_ABI.md §4), enums, typedefs,
 * constexprs and statics.
 *
 * Everything is resolved lazily, on first use, so declarations may appear
 * in any order. Resolution marks a declaration BUSY while it runs; reaching
 * a BUSY declaration again is a cycle: a struct that contains itself by
 * value (E4080) or a typedef / constexpr defined in terms of itself
 * (E3005). */
#include "sema/sema_internal.h"
#include "target/target.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

/* ---- attributes (NOVAC_SPEC.md §9) -------------------------------------------------- */

static const char *const known_attrs[] = {
    "mode", "cfg", "export", "link_name", "callconv", "interrupt", "naked", "section", "used", "align",
    "packed", "repr", "nocopy", "inline", "cold", "noreturn", "must_use", "deprecated", "thread_local",
    "overflow", "panic_handler", "asm_syntax", "unsafe_impl", "config", "format",
};

unsigned nc_sema_attrs(nc_sema *sm, const nc_attr *a, uint32_t n, unsigned allowed)
{
    unsigned flags = 0;
    for (uint32_t i = 0; i < n; i++) {
        const char *name = nc_sema_sym(sm, a[i].name);
        bool known = false;
        for (size_t k = 0; k < sizeof known_attrs / sizeof known_attrs[0]; k++)
            if (strcmp(known_attrs[k], name) == 0) known = true;
        if (!known) {
            nc_diag_error(NC_DIAG(sm), a[i].span, "E3040", "unknown attribute '@%s'", name);
            continue;
        }
        if (strcmp(name, "cfg") == 0) continue; /* applied before semantic analysis (cfg.c) */
        unsigned flag = strcmp(name, "packed") == 0  ? NC_ATTR_PACKED
                        : strcmp(name, "repr") == 0  ? NC_ATTR_REPR
                        : strcmp(name, "mode") == 0  ? NC_ATTR_MODE
                        : strcmp(name, "export") == 0  ? NC_ATTR_EXPORT
                        : strcmp(name, "link_name") == 0 ? NC_ATTR_LINK_NAME
                        : strcmp(name, "panic_handler") == 0 ? NC_ATTR_PANIC_HANDLER
                        : strcmp(name, "align") == 0 ? NC_ATTR_ALIGN
                        : strcmp(name, "noreturn") == 0 ? NC_ATTR_NORETURN
                        : strcmp(name, "config") == 0 ? NC_ATTR_CONFIG
                        : strcmp(name, "nocopy") == 0 ? NC_ATTR_NOCOPY
                        : strcmp(name, "overflow") == 0 ? NC_ATTR_OVERFLOW
                        : strcmp(name, "format") == 0 ? NC_ATTR_FORMAT
                        : strcmp(name, "section") == 0 ? NC_ATTR_SECTION
                        : strcmp(name, "used") == 0 ? NC_ATTR_USED
                        : strcmp(name, "naked") == 0 ? NC_ATTR_NAKED
                        : strcmp(name, "interrupt") == 0 ? NC_ATTR_INTERRUPT
                        : strcmp(name, "unsafe_impl") == 0 ? NC_ATTR_UNSAFE_IMPL
                        : strcmp(name, "thread_local") == 0 ? NC_ATTR_THREAD_LOCAL
                                                     : 0;
        if (!flag) {
            nc_diag_error(NC_DIAG(sm), a[i].span, "E9001", "attribute '@%s' is not implemented in this version", name);
            continue;
        }
        if (!(allowed & flag)) {
            nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "attribute '@%s' cannot be applied here", name);
            continue;
        }
        if ((flag == NC_ATTR_PACKED || flag == NC_ATTR_PANIC_HANDLER || flag == NC_ATTR_NORETURN || flag == NC_ATTR_CONFIG ||
             flag == NC_ATTR_NOCOPY || flag == NC_ATTR_FORMAT || flag == NC_ATTR_USED || flag == NC_ATTR_NAKED ||
             flag == NC_ATTR_THREAD_LOCAL) &&
            a[i].has_parens) {
            nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@%s' takes no arguments", name);
            continue;
        }
        if ((flag == NC_ATTR_SECTION || flag == NC_ATTR_USED) && sm->mode == NC_MODE_SAFE) {
            nc_diag_error(NC_DIAG(sm), a[i].span, "E6001", "'@%s' is not allowed in a safe module", name);
            nc_diag_help(NC_DIAG(sm), "declare the module `@mode(controlled) module name;` (NOVAC_MEMORY_MODEL.md §2)");
            continue;
        }
        if ((flag == NC_ATTR_NAKED || flag == NC_ATTR_INTERRUPT) && sm->mode != NC_MODE_KERNEL) {
            nc_diag_error(NC_DIAG(sm), a[i].span, "E6002", "'@%s' is only allowed in a `@mode(kernel)` module", name);
            nc_diag_help(NC_DIAG(sm), "declare the module `@mode(kernel) module name;` (NOVAC_MEMORY_MODEL.md §2.1)");
            continue;
        }
        if (flag == NC_ATTR_EXPORT || flag == NC_ATTR_LINK_NAME || flag == NC_ATTR_SECTION) {
            const nc_expr *arg = a[i].nargs == 1 ? a[i].args[0].value : NULL;
            if (!arg || arg->kind != NC_E_STRING || nc_sym_len(&sm->s->strtab, arg->u.str) == 0) {
                nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@%s' takes one argument, the %s name as a string",
                              name, flag == NC_ATTR_SECTION ? "section" : "symbol");
                continue;
            }
        }
        if (flag == NC_ATTR_MODE) {
            const nc_expr *arg = a[i].nargs == 1 ? a[i].args[0].value : NULL;
            const char *m = arg && arg->kind == NC_E_NAME ? nc_sema_sym(sm, arg->u.name) : "";
            if (strcmp(m, "safe") == 0) sm->mode = NC_MODE_SAFE;
            else if (strcmp(m, "controlled") == 0) sm->mode = NC_MODE_CONTROLLED;
            else if (strcmp(m, "kernel") == 0) sm->mode = NC_MODE_KERNEL;
            else {
                nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@mode' takes one argument: `safe`, `controlled` or `kernel`");
                continue;
            }
        }
        if (flag == NC_ATTR_OVERFLOW) {
            const nc_expr *arg = a[i].nargs == 1 ? a[i].args[0].value : NULL;
            const char *m = arg && arg->kind == NC_E_NAME ? nc_sema_sym(sm, arg->u.name) : "";
            if (strcmp(m, "wrap") == 0) sm->attr_overflow = 1;
            else if (strcmp(m, "trap") == 0) sm->attr_overflow = 2;
            else {
                nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@overflow' takes one argument: `wrap` or `trap`");
                continue;
            }
        }
        if (flag == NC_ATTR_ALIGN) {
            /* @align(N): a power of two up to 2^29, LLVM's limit. */
            const nc_expr *arg = a[i].nargs == 1 ? a[i].args[0].value : NULL;
            uint64_t v = arg && arg->kind == NC_E_INT && !arg->u.int_lit.suffix ? arg->u.int_lit.value : 0;
            if (v == 0 || (v & (v - 1)) != 0 || v > (1u << 29)) {
                nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@align' takes one argument, a power of two such as `@align(4096)`");
                continue;
            }
        }
        if (flag == NC_ATTR_UNSAFE_IMPL) {
            /* @unsafe_impl(Send), (Sync) or (Send, Sync) (D-071). */
            bool ok = a[i].nargs == 1 || a[i].nargs == 2;
            for (uint32_t k = 0; ok && k < a[i].nargs; k++) {
                const nc_expr *arg = a[i].args[k].value;
                const char *m = arg && arg->kind == NC_E_NAME ? nc_sema_sym(sm, arg->u.name) : "";
                ok = strcmp(m, "Send") == 0 || strcmp(m, "Sync") == 0;
            }
            if (!ok) {
                nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@unsafe_impl' takes `Send`, `Sync` or both");
                continue;
            }
        }
        if (flag == NC_ATTR_REPR) {
            /* @repr(C): C layout is already the default (D-017). */
            const nc_expr *arg = a[i].nargs == 1 ? a[i].args[0].value : NULL;
            if (!arg || arg->kind != NC_E_NAME || strcmp(nc_sema_sym(sm, arg->u.name), "C") != 0) {
                nc_diag_error(NC_DIAG(sm), a[i].span, "E3041", "'@repr' takes one argument, `C`");
                continue;
            }
        }
        flags |= flag;
    }
    return flags;
}

nc_sym nc_sema_attr_string(nc_sema *sm, const nc_attr *a, uint32_t n, const char *name)
{
    for (uint32_t i = 0; i < n; i++) {
        if (strcmp(nc_sema_sym(sm, a[i].name), name) != 0 || a[i].nargs != 1) continue;
        const nc_expr *arg = a[i].args[0].value;
        if (arg && arg->kind == NC_E_STRING) return arg->u.str;
    }
    return 0;
}

/* ---- core.ffi (D-045) ---------------------------------------------------------------- */

const nc_type *nc_sema_ffi_type(nc_sema *sm, const char *name)
{
    static const struct {
        const char *name;
        nc_prim prim;
    } ints[] = {
        {"c_schar", NC_PRIM_I8},      {"c_uchar", NC_PRIM_U8},    {"c_short", NC_PRIM_I16},
        {"c_ushort", NC_PRIM_U16},    {"c_int", NC_PRIM_I32},     {"c_uint", NC_PRIM_U32},
        {"c_long", NC_PRIM_I64},      {"c_ulong", NC_PRIM_U64},   {"c_longlong", NC_PRIM_I64},
        {"c_ulonglong", NC_PRIM_U64}, {"c_size_t", NC_PRIM_USIZE}, {"c_ssize_t", NC_PRIM_ISIZE},
    };
    if (strncmp(name, "c_", 2) != 0) return NULL;
    for (size_t i = 0; i < sizeof ints / sizeof ints[0]; i++)
        if (strcmp(ints[i].name, name) == 0) return nc_ty_prim(ints[i].prim); /* LP64: every version-1 target */
    if (strcmp(name, "c_char") == 0) {
        bool sgn = sm->s->target ? sm->s->target->char_signed : true;
        return nc_ty_prim(sgn ? NC_PRIM_I8 : NC_PRIM_U8);
    }
    if (strcmp(name, "c_void") == 0) {
        if (!sm->s->c_void) {
            /* An opaque struct: usable only behind a pointer (NOVAC_TYPE_SYSTEM.md §2.5). */
            nc_aggregate *agg = nc_arena_alloc(&sm->s->arena, sizeof *agg);
            agg->name = nc_intern_cstr(&sm->s->strtab, "c_void");
            agg->span = NC_NO_SPAN;
            agg->opaque = true;
            sm->s->c_void = nc_ty_new_aggregate(sm->s, agg);
        }
        return sm->s->c_void;
    }
    return NULL;
}

/* Why t cannot cross a C boundary, or NULL. `top`: a parameter or result
 * itself rather than a field. */
static const char *ffi_problem(nc_sema *sm, const nc_type *t, bool top, const nc_type **culprit)
{
    *culprit = t;
    switch (t->kind) {
    case NC_TY_PRIM:
    case NC_TY_PTR:
    case NC_TY_REF: return NULL; /* a reference crosses as a non-null pointer (NOVAC_ABI.md §11.3) */
    case NC_TY_FN:
        return t->c_conv ? NULL : "C can call only `@callconv(c)` function pointers; NovaC functions use NovaC's convention";
    case NC_TY_ENUM:
        return t->en->decl->u.en.underlying ? NULL : "an enum needs an explicit underlying type, such as `: c_int`, to match C";
    case NC_TY_SLICE: return "a slice has no C equivalent; pass `s.as_ptr()` and `s.len`";
    case NC_TY_OPTIONAL: /* a nullable C callback: the niche makes it a pointer (D-058) */
        if (t->elem->kind == NC_TY_FN) return ffi_problem(sm, t->elem, top, culprit);
        return "only an optional C function pointer crosses a C boundary; pass a raw pointer, which may be null";
    case NC_TY_RESULT: return "a result has no C equivalent; return an error code";
    case NC_TY_ARRAY:
        if (top) return "C passes arrays as pointers; pass a pointer to the first element";
        return ffi_problem(sm, t->elem, false, culprit);
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (t->agg->packed) return "a @packed struct has no C calling convention; pass a pointer to it";
        if (t->agg->nfields == 0) return "an empty struct has no C equivalent";
        for (uint32_t i = 0; i < t->agg->nfields; i++) {
            const char *why = ffi_problem(sm, t->agg->fields[i].type, false, culprit);
            if (why) return why;
        }
        return NULL;
    default: return NULL;
    }
}

bool nc_sema_check_ffi(nc_sema *sm, const nc_type *t, nc_span span, const char *what)
{
    if (nc_ty_is_error(t) || nc_ty_is_void(t)) return true;
    const nc_type *culprit;
    const char *why = ffi_problem(sm, t, true, &culprit);
    if (why) {
        nc_diag_error(NC_DIAG(sm), span, "E7030", "%s has type '%s', which cannot cross a C boundary", what, nc_type_name(t));
        if (culprit != t) nc_diag_note(NC_DIAG(sm), span, "because it contains '%s'", nc_type_name(culprit));
        nc_diag_help(NC_DIAG(sm), "%s", why);
        return false;
    }
    const nc_target *tg = sm->s->target;
    if (nc_ty_is_aggregate(t) && tg && !tg->abi_verified) {
        nc_diag_error(NC_DIAG(sm), span, "E7032",
                      "%s passes '%s' by value, but the C ABI lowering for %s is not verified yet", what, nc_type_name(t),
                      tg->name);
        nc_diag_help(NC_DIAG(sm), "pass a pointer instead (NOVAC_ABI.md §5)");
        return false;
    }
    return true;
}

/* ---- the module namespace ---------------------------------------------------------- */

static nc_module_sym *find_local(nc_sema *sm, nc_sym name)
{
    for (size_t i = 0; i < sm->msyms.len; i++)
        if (sm->msyms.data[i].name == name) return &sm->msyms.data[i];
    return NULL;
}

/* The module's own items, then the items its imports bind (D-063). */
nc_module_sym *nc_sema_find_module_sym(nc_sema *sm, nc_sym name)
{
    nc_module_sym *ms = find_local(sm, name);
    return ms ? ms : nc_sema_imported_item(sm, name);
}

static nc_sym decl_name(const nc_decl *d, nc_span *span)
{
    switch (d->kind) {
    case NC_D_FUNCTION: *span = d->u.fn.name_span; return d->u.fn.name;
    case NC_D_STRUCT:
    case NC_D_UNION: *span = d->u.agg.name_span; return d->u.agg.name;
    case NC_D_ENUM: *span = d->u.en.name_span; return d->u.en.name;
    case NC_D_TYPEDEF:
    case NC_D_STATIC:
    case NC_D_CONSTEXPR: *span = d->u.var.name_span; return d->u.var.name;
    case NC_D_INTERFACE: *span = d->u.iface.name_span; return d->u.iface.name;
    case NC_D_IMPL:
    case NC_D_IMPORT:
    case NC_D_ASM:
    case NC_D_UNSUPPORTED: break;
    }
    return 0;
}

/* Enter every module-level declaration into the namespace (E3002 on a
 * duplicate; the duplicate is then ignored). Types get their nominal type
 * object now; everything else is resolved on first use. */
void nc_sema_collect(nc_sema *sm)
{
    for (uint32_t i = 0; i < sm->m->ndecls; i++) {
        nc_decl *d = sm->m->decls[i];
        nc_span span;
        nc_sym name = decl_name(d, &span);
        if (!name) continue;
        nc_module_sym *prev = find_local(sm, name);
        bool imported = false;
        for (size_t k = 0; !prev && k < sm->imports.len && !imported; k++)
            if (sm->imports.data[k].name == name) {
                nc_diag_error(NC_DIAG(sm), span, "E3030", "'%s' is already the name of an import", nc_sema_sym(sm, name));
                nc_diag_note(NC_DIAG(sm), sm->imports.data[k].span, "it is imported here");
                imported = true;
            }
        if (imported) continue;
        if (prev) {
            nc_span pspan;
            decl_name(prev->decl, &pspan);
            nc_diag_error(NC_DIAG(sm), span, "E3002", "redefinition of '%s'", nc_sema_sym(sm, name));
            nc_diag_note(NC_DIAG(sm), pspan, "previous definition is here");
            continue;
        }
        nc_module_sym ms = {name, NC_MSYM_FN, d, NULL};
        switch (d->kind) {
        case NC_D_FUNCTION: ms.kind = NC_MSYM_FN; break;
        case NC_D_STRUCT:
        case NC_D_UNION: {
            nc_aggregate *agg = nc_arena_alloc(&sm->s->arena, sizeof *agg);
            agg->name = name;
            agg->span = span;
            agg->decl = d;
            agg->is_union = d->kind == NC_D_UNION;
            agg->home = sm;
            agg->opaque = d->u.agg.opaque;
            for (uint32_t k = 0; k < d->u.agg.gen.n; k++) agg->ntparams += d->u.agg.gen.params[k].kind != NC_GP_LIFETIME;
            if (agg->ntparams) { /* D-062 */
                agg->is_generic = true;
                agg->pristine = nc_ast_clone_decl(&sm->s->arena, d);
            }
            nc_ty_new_aggregate(sm->s, agg);
            ms.kind = NC_MSYM_AGGREGATE;
            ms.info = agg;
            break;
        }
        case NC_D_ENUM: {
            nc_enum_type *en = nc_arena_alloc(&sm->s->arena, sizeof *en);
            en->name = name;
            en->span = span;
            en->decl = d;
            en->home = sm;
            nc_ty_new_enum(sm->s, en);
            ms.kind = NC_MSYM_ENUM;
            ms.info = en;
            break;
        }
        case NC_D_TYPEDEF: {
            nc_typedef_info *td = nc_arena_alloc(&sm->s->arena, sizeof *td);
            td->decl = d;
            ms.kind = NC_MSYM_TYPEDEF;
            ms.info = td;
            break;
        }
        case NC_D_STATIC: {
            nc_static_info *st = nc_arena_alloc(&sm->s->arena, sizeof *st);
            st->decl = d;
            st->name = name;
            st->span = span;
            st->is_public = d->is_public;
            st->module = &sm->path;
            st->home = sm;
            ms.kind = NC_MSYM_STATIC;
            ms.info = st;
            break;
        }
        case NC_D_CONSTEXPR: {
            nc_const_info *c = nc_arena_alloc(&sm->s->arena, sizeof *c);
            c->decl = d;
            ms.kind = NC_MSYM_CONST;
            ms.info = c;
            break;
        }
        case NC_D_INTERFACE: {
            nc_iface *ifc = nc_arena_alloc(&sm->s->arena, sizeof *ifc);
            ifc->name = name;
            ifc->span = span;
            ifc->decl = d;
            ifc->home = sm;
            ifc->display = nc_sema_sym(sm, name);
            if (strcmp(nc_sema_module_name(sm), "core.ops") == 0) { /* D-084 */
                static const char *const ops[] = {"", "Eq", "Ord", "Add", "Sub", "Mul", "Div", "Rem", "Neg"};
                for (uint8_t k = 1; k < 9; k++)
                    if (strcmp(ifc->display, ops[k]) == 0) {
                        ifc->op = k;
                        sm->s->op_ifaces[k] = ifc;
                    }
            }
            if (strcmp(nc_sema_module_name(sm), "core.fmt") == 0 && strcmp(ifc->display, "Display") == 0)
                sm->s->fmt_display = ifc; /* D-085 */
            ms.kind = NC_MSYM_IFACE;
            ms.info = ifc;
            break;
        }
        case NC_D_IMPL:
        case NC_D_IMPORT:
        case NC_D_ASM:
        case NC_D_UNSUPPORTED: continue;
        }
        d->sema = ms.info;
        nc_vec_push(&sm->msyms, ms);
    }
}

bool nc_sema_fp_allowed(nc_sema *sm, nc_span span)
{
    const nc_target *tg = sm->s->target;
    if (!tg || !tg->no_fpu) return true;
    nc_diag_error(NC_DIAG(sm), span, "E7010", "floating point is not available on %s, which has no FPU registers", tg->name);
    nc_diag_help(NC_DIAG(sm), "the target is built without SSE (NOVAC_ABI.md §2); use integers or fixed point");
    return false;
}

/* ---- written types ------------------------------------------------------------------- */

static const nc_type *resolve_typedef(nc_sema *sm, nc_typedef_info *td)
{
    if (td->state == NC_LAYOUT_DONE) return td->type;
    if (td->state == NC_LAYOUT_FAILED) return nc_ty_error();
    if (td->state == NC_LAYOUT_BUSY) {
        nc_diag_error(NC_DIAG(sm), td->decl->u.var.name_span, "E3005", "type alias '%s' is defined in terms of itself",
                      nc_sema_sym(sm, td->decl->u.var.name));
        td->state = NC_LAYOUT_FAILED;
        return nc_ty_error();
    }
    td->state = NC_LAYOUT_BUSY;
    nc_sema_attrs(sm, td->decl->attrs, td->decl->nattrs, 0);
    bool c;
    const nc_type *t = nc_sema_resolve_type(sm, td->decl->u.var.type, &c);
    if (td->state == NC_LAYOUT_FAILED) return nc_ty_error();
    td->type = t;
    td->state = nc_ty_is_error(t) ? NC_LAYOUT_FAILED : NC_LAYOUT_DONE;
    return t;
}

static const nc_type *array_type(nc_sema *sm, const nc_type_expr *te, bool *is_const)
{
    bool c;
    const nc_type *elem = nc_sema_value_type(sm, te->u.array.elem, &c, false, "an array element");
    *is_const = *is_const || c; /* `const i32[4]`: the elements, hence the array, are immutable */
    nc_expr *len = te->u.array.len;
    const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
    nc_check_value(sm, &len, usize);
    bool ok = nc_coerce(sm, &len, usize, "an array length");
    if (nc_ty_is_error(elem) || !ok || nc_ty_is_error(len->type)) return nc_ty_error();
    /* `T[N]` in a generic definition (D-083): N a constant parameter. */
    const nc_expr *bare = len->kind == NC_E_IMPLICIT ? len->u.convert.operand : len;
    if (bare->kind == NC_E_NAME && bare->binding_kind == NC_BIND_CPARAM) return nc_ty_array_param(sm->s, elem, bare->binding);
    if (len->cval.kind != NC_CV_INT && nc_sema_mentions_cparam(len)) {
        nc_diag_error(NC_DIAG(sm), len->span, "E9001", "an array length computed from a constant parameter is not "
                      "implemented in this version; use the parameter itself, as in `T[N]` (D-083)");
        return nc_ty_error();
    }
    if (len->cval.kind != NC_CV_INT) {
        nc_diag_error(NC_DIAG(sm), len->span, "E4089", "an array length must be a constant expression");
        return nc_ty_error();
    }
    if (len->cval.mag == 0) {
        nc_diag_error(NC_DIAG(sm), len->span, "E4089", "an array length must be at least 1");
        return nc_ty_error();
    }
    uint64_t esize = nc_ty_size(elem);
    if (esize && len->cval.mag > NC_MAX_OBJECT_SIZE / esize) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4089", "array type is too large (more than 2^47 bytes)");
        return nc_ty_error();
    }
    return nc_ty_array(sm->s, elem, len->cval.mag);
}

static const nc_type *fn_type_inner(nc_sema *sm, const nc_type_expr *te, bool *is_const);

/* `R fn(P...)` (D-049): never null; nullable ones wait for optional<>. */
static const nc_type *fn_type(nc_sema *sm, const nc_type_expr *te, bool *is_const)
{
    sm->allow_ref = false;
    const nc_generics *outer = sm->lt_scope;
    bool in_field = sm->lt_in_field;
    sm->lt_scope = NULL; /* a function type's references are not tied to the enclosing ones */
    sm->lt_in_field = false;
    const nc_type *t = fn_type_inner(sm, te, is_const);
    sm->lt_scope = outer;
    sm->lt_in_field = in_field;
    return t;
}

static const nc_type *fn_type_inner(nc_sema *sm, const nc_type_expr *te, bool *is_const)
{
    bool c;
    /* References in a function type are elided (D-088): the pointer works
     * for any lifetimes, and a call's result borrows from every argument. */
    sm->allow_ref = true;
    const nc_type *ret = nc_sema_value_type(sm, te->u.fn.ret, &c, true, "a return value");
    /* `const R fn(P)`: a result is a value, so the `const` makes the pointer immutable */
    *is_const = *is_const || c;
    bool ok = !nc_ty_is_error(ret);
    const nc_type *ps[64];
    if (te->u.fn.nparams > 64) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4089", "a function type has at most 64 parameters");
        return nc_ty_error();
    }
    for (uint32_t i = 0; i < te->u.fn.nparams; i++) {
        sm->allow_ref = true;
        ps[i] = nc_sema_value_type(sm, te->u.fn.params[i], &c, false, "a parameter");
        if (nc_ty_is_error(ps[i])) ok = false;
    }
    if (te->u.fn.variadic && (!te->u.fn.c_conv || !te->u.fn.nparams)) { /* D-088 */
        nc_diag_error(NC_DIAG(sm), te->span, "E7035",
                      te->u.fn.c_conv ? "a variadic C function type needs at least one parameter before `...`"
                                      : "only C function types (`@callconv(c)`) can be variadic");
        if (!te->u.fn.c_conv) nc_diag_help(NC_DIAG(sm), "NovaC functions cannot be variadic; pass a slice instead");
        return nc_ty_error();
    }
    if (!ok) return nc_ty_error();
    const nc_type *t = nc_ty_fn_ex(sm->s, ret, ps, te->u.fn.nparams, te->u.fn.c_conv, te->u.fn.is_unsafe, te->u.fn.variadic);
    if (t->c_conv) {
        for (uint32_t i = 0; i < t->nparams; i++) nc_sema_check_ffi(sm, ps[i], te->u.fn.params[i]->span, "a parameter of a C function type");
        nc_sema_check_ffi(sm, ret, te->u.fn.ret->span, "the result of a C function type");
    }
    return t;
}

/* ---- lifetimes (D-055) ---------------------------------------------------------------- */

uint32_t nc_sema_agg_lifetimes(const nc_aggregate *agg)
{
    uint32_t n = 0;
    if (agg->decl && agg->decl->kind != NC_D_TYPEDEF)
        for (uint32_t i = 0; i < agg->decl->u.agg.gen.n; i++)
            if (agg->decl->u.agg.gen.params[i].kind == NC_GP_LIFETIME) n++;
    return n;
}

bool nc_sema_lifetime(nc_sema *sm, nc_sym name, nc_span span)
{
    if (strcmp(nc_sema_sym(sm, name), "static") == 0) return true;
    const nc_generics *g = sm->lt_scope;
    for (uint32_t i = 0; g && i < g->n; i++)
        if (g->params[i].kind == NC_GP_LIFETIME && g->params[i].name == name) {
            if (i < 64) sm->lt_used |= (uint64_t)1 << i;
            return true;
        }
    nc_diag_error(NC_DIAG(sm), span, "E3044", "undeclared lifetime '%s", nc_sema_sym(sm, name));
    nc_diag_help(NC_DIAG(sm), "declare it with the function's or the type's generic parameters: `<'%s>`", nc_sema_sym(sm, name));
    return false;
}

bool nc_sema_check_generics(nc_sema *sm, const nc_generics *g, const char *what, bool types_ok)
{
    for (uint32_t i = 0; i < g->n; i++) {
        const nc_generic_param *gp = &g->params[i];
        if (gp->kind != NC_GP_LIFETIME && types_ok) {
            for (uint32_t k = 0; k < i; k++)
                if (g->params[k].kind != NC_GP_LIFETIME && g->params[k].name == gp->name) {
                    nc_diag_error(NC_DIAG(sm), gp->span, "E3002", "duplicate generic parameter '%s'", nc_sema_sym(sm, gp->name));
                    return false;
                }
            continue;
        }
        if (gp->kind != NC_GP_LIFETIME) {
            nc_diag_error(NC_DIAG(sm), gp->span, "E9001", "%s are not implemented in this version (Phase 6)",
                          gp->kind == NC_GP_CONST ? "constant generic parameters" : what);
            return false;
        }
        if (strcmp(nc_sema_sym(sm, gp->name), "static") == 0) {
            nc_diag_error(NC_DIAG(sm), gp->span, "E3002", "'static is not a lifetime parameter; it is always in scope");
            return false;
        }
        for (uint32_t k = 0; k < i; k++)
            if (g->params[k].name == gp->name) {
                nc_diag_error(NC_DIAG(sm), gp->span, "E3002", "duplicate lifetime parameter '%s", nc_sema_sym(sm, gp->name));
                return false;
            }
    }
    if (g->n > 64) {
        nc_diag_error(NC_DIAG(sm), g->span, "E4089", "at most 64 lifetime parameters");
        return false;
    }
    return true;
}

/* `View<'a>` (or `View`, eliding them) for a type with lifetime parameters. */
static bool lifetime_args(nc_sema *sm, const nc_type_expr *te, const nc_type *t)
{
    uint32_t want = (t->kind == NC_TY_STRUCT || t->kind == NC_TY_UNION) ? nc_sema_agg_lifetimes(t->agg) : 0;
    uint32_t got = te->u.path.nargs;
    if (got == 0) {
        if (!want) return true;
        if (sm->lt_in_field) {
            nc_diag_error(NC_DIAG(sm), te->span, "E5023", "'%s' holds references: a field of this type needs its lifetimes",
                          nc_type_name(t));
            nc_diag_help(NC_DIAG(sm), "write them, as in `%s<'a>`", nc_type_name(t));
            return false;
        }
        sm->lt_elided = true;
        return true;
    }
    if (got != want) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4096", "'%s' takes %u lifetime argument%s, not %u", nc_type_name(t), want,
                      want == 1 ? "" : "s", got);
        return false;
    }
    bool ok = true;
    for (uint32_t i = 0; i < got; i++)
        if (!nc_sema_lifetime(sm, te->u.path.args[i].lifetime, te->u.path.args[i].span)) ok = false;
    return ok;
}

/* `slice<T>`, `slice<const T>`, `slice<const T, 'a>`, `str` (NOVAC_TYPE_SYSTEM.md
 * §3.8). A slice is a borrow: without a lifetime its lifetime is elided, in
 * fields too (D-057). */
static const nc_type *slice_type(nc_sema *sm, const nc_type_expr *te, bool is_str)
{
    uint32_t n = te->u.path.nargs;
    const nc_generic_arg *args = te->u.path.args;
    const nc_type *elem;
    bool shared;
    uint32_t lt = n;
    if (is_str) {
        elem = nc_ty_prim(NC_PRIM_U8);
        shared = true;
        lt = 0;
        if (n > 1 || (n == 1 && !args[0].lifetime)) {
            nc_diag_error(NC_DIAG(sm), te->span, "E4096", "'str' takes at most a lifetime argument");
            return nc_ty_error();
        }
    } else {
        if (n < 1 || n > 2 || !args[0].type || (n == 2 && !args[1].lifetime)) {
            nc_diag_error(NC_DIAG(sm), te->span, "E4096", "'slice' takes an element type and optionally a lifetime: `slice<const T, 'a>`");
            return nc_ty_error();
        }
        bool allowed = sm->allow_ref;
        sm->allow_ref = false;
        elem = nc_sema_value_type(sm, args[0].type, &shared, false, "a slice element");
        sm->allow_ref = allowed;
        if (nc_ty_is_error(elem)) return elem;
        lt = 1;
    }
    if (lt < n) {
        if (!nc_sema_lifetime(sm, args[lt].lifetime, args[lt].span)) return nc_ty_error();
    } else {
        sm->lt_elided = true;
    }
    return nc_ty_slice(sm->s, elem, shared);
}

/* `optional<T>`, `result<T, E>` (D-058). T of a result may be void. A
 * payload with a destructor is not supported yet: dropping one needs a
 * check of which variant is present. */
static const nc_type *variant_type(nc_sema *sm, const nc_type_expr *te, bool is_result)
{
    uint32_t n = te->u.path.nargs;
    const nc_generic_arg *args = te->u.path.args;
    uint32_t want = is_result ? 2 : 1;
    if (n != want) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4096", is_result ? "'result' takes two types: `result<T, E>`"
                                                                 : "'optional' takes one type: `optional<T>`");
        return nc_ty_error();
    }
    const nc_type *ts[2] = {NULL, NULL};
    for (uint32_t i = 0; i < n; i++) {
        if (!args[i].type) {
            nc_diag_error(NC_DIAG(sm), args[i].span, "E4096", "expected a type argument");
            return nc_ty_error();
        }
        bool c;
        ts[i] = nc_sema_value_type(sm, args[i].type, &c, is_result && i == 0,
                                   is_result ? (i ? "the error of a result" : "the value of a result") : "the value of an optional");
        if (nc_ty_is_error(ts[i])) return ts[i];
    }
    return is_result ? nc_ty_result(sm->s, ts[0], ts[1]) : nc_ty_optional(sm->s, ts[0]);
}

const nc_type *nc_sema_resolve_type(nc_sema *sm, const nc_type_expr *te, bool *is_const)
{
    *is_const = te->is_const;
    switch (te->kind) {
    case NC_TE_PRIM:
        if ((te->u.prim == NC_PRIM_F32 || te->u.prim == NC_PRIM_F64) && !nc_sema_fp_allowed(sm, te->span))
            return nc_ty_error();
        return nc_ty_prim(te->u.prim);
    case NC_TE_ERROR: return nc_ty_error();
    case NC_TE_ARRAY: return array_type(sm, te, is_const);
    case NC_TE_SELF:
        if (sm->self_type) {
            sm->lt_used |= sm->self_lts;
            if (sm->self_elided) sm->lt_elided = true;
            return sm->self_type;
        }
        nc_diag_error(NC_DIAG(sm), te->span, "E3001", "`Self` names the type of an impl block; there is none here");
        return nc_ty_error();
    case NC_TE_PTR: {
        /* The pointee need not be complete: `struct Node { Node* next; }`. */
        sm->allow_ref = false;
        bool pointee_const;
        const nc_type *inner = nc_sema_resolve_type(sm, te->u.inner, &pointee_const);
        if (nc_ty_is_error(inner)) return inner;
        return nc_ty_ptr(sm->s, inner, pointee_const);
    }
    case NC_TE_REF: {
        /* A reference with an elided lifetime is the type of a parameter, a
         * local or a result (D-054); anywhere else it names its lifetime
         * (D-055): `const T&'a`. */
        bool allowed = sm->allow_ref;
        sm->allow_ref = false;
        bool shared;
        const nc_type *inner = nc_sema_resolve_type(sm, te->u.inner, &shared);
        if (nc_ty_is_error(inner)) return inner;
        if (te->lifetime) {
            if (!nc_sema_lifetime(sm, te->lifetime, te->lt_span)) return nc_ty_error();
        } else if (!allowed) {
            if (sm->lt_in_field) {
                nc_diag_error(NC_DIAG(sm), te->span, "E5023", "a reference stored in a field needs a lifetime");
                nc_diag_help(NC_DIAG(sm), "declare one on the type and use it: `struct View<'a> { const i32&'a p; }`");
            } else {
                nc_diag_error(NC_DIAG(sm), te->span, "E5023", "a reference here needs a lifetime");
                nc_diag_help(NC_DIAG(sm), "name a lifetime parameter, as in `const i32&'a`, or 'static");
            }
            return nc_ty_error();
        } else {
            sm->lt_elided = true;
        }
        if (nc_ty_is_void(inner)) {
            nc_diag_error(NC_DIAG(sm), te->span, "E4005", "a reference to 'void' is not a type");
            return nc_ty_error();
        }
        return nc_ty_ref(sm->s, inner, shared);
    }
    case NC_TE_FN: return fn_type(sm, te, is_const);
    case NC_TE_PATH: {
        const nc_path *p = &te->u.path.path;
        const char *first = nc_sema_sym(sm, p->parts[0]);
        if (p->count > 1) { /* `m.T`: a type of an imported module (D-063) */
            /* `ffi.c_int`: core.ffi's C types are the predeclared ones (D-045, D-090). */
            nc_sema *fm = p->count == 2 ? nc_sema_module_alias(sm, p->parts[0]) : NULL;
            if (fm && fm->path.count == 2 && strcmp(nc_sema_sym(sm, fm->path.parts[0]), "core") == 0 &&
                strcmp(nc_sema_sym(sm, fm->path.parts[1]), "ffi") == 0 && !nc_sema_find_module_sym(fm, p->parts[1])) {
                const nc_type *ffi = nc_sema_ffi_type(sm, nc_sema_sym(sm, p->parts[1]));
                if (ffi) return ffi;
            }
            nc_module_sym *qms = nc_sema_path_msym(sm, p, true);
            if (!qms) return nc_ty_error();
            if (qms->kind == NC_MSYM_AGGREGATE && ((nc_aggregate *)qms->info)->is_generic) {
                if (!te->u.path.nargs) {
                    nc_diag_error(NC_DIAG(sm), te->span, "E4101", "the generic type '%s' needs type arguments: `%s<...>`",
                                  nc_sema_sym(sm, p->parts[1]), nc_sema_sym(sm, p->parts[1]));
                    return nc_ty_error();
                }
                return nc_sema_generic_type(sm, qms->info, te);
            }
            const nc_type *qt = nc_sema_msym_type(sm, qms);
            if (!qt) {
                nc_diag_error(NC_DIAG(sm), te->span, "E3006", "'%s' is not a type", nc_sema_sym(sm, p->parts[1]));
                return nc_ty_error();
            }
            for (uint32_t i = 0; i < te->u.path.nargs; i++)
                if (!te->u.path.args[i].lifetime) {
                    nc_diag_error(NC_DIAG(sm), te->span, "E4101", "'%s' is not generic, so it takes no type arguments",
                                  nc_sema_sym(sm, p->parts[1]));
                    return nc_ty_error();
                }
            return lifetime_args(sm, te, qt) ? qt : nc_ty_error();
        }
        if ((strcmp(first, "slice") == 0 || strcmp(first, "str") == 0) && !nc_sema_find_module_sym(sm, p->parts[0]))
            return slice_type(sm, te, strcmp(first, "str") == 0);
        if ((strcmp(first, "optional") == 0 || strcmp(first, "result") == 0) && !nc_sema_find_module_sym(sm, p->parts[0]))
            return variant_type(sm, te, first[0] == 'r');
        nc_module_sym *gms = nc_sema_find_module_sym(sm, p->parts[0]);
        bool is_tparam = false;
        for (uint32_t i = 0; i < sm->ntp; i++) is_tparam |= sm->tp_names[i] == p->parts[0];
        if (!is_tparam && gms && gms->kind == NC_MSYM_AGGREGATE && ((nc_aggregate *)gms->info)->is_generic) {
            if (!te->u.path.nargs) {
                nc_diag_error(NC_DIAG(sm), te->span, "E4101", "the generic type '%s' needs type arguments: `%s<...>`", first, first);
                return nc_ty_error();
            }
            return nc_sema_generic_type(sm, gms->info, te);
        }
        bool only_lifetimes = true;
        for (uint32_t i = 0; i < te->u.path.nargs; i++)
            if (!te->u.path.args[i].lifetime) only_lifetimes = false;
        for (uint32_t i = 0; i < sm->ntp; i++)
            if (sm->tp_names[i] == p->parts[0]) {
                if (nc_ty_is_const_param(sm->tp_types[i])) {
                    nc_diag_error(NC_DIAG(sm), te->span, "E4083", "'%s' is a constant parameter, not a type", first);
                    return nc_ty_error();
                }
                if (te->u.path.nargs) {
                    nc_diag_error(NC_DIAG(sm), te->span, "E4104", "type parameter '%s' takes no arguments", first);
                    return nc_ty_error();
                }
                return sm->tp_types[i];
            }
        nc_module_sym *ms = nc_sema_find_module_sym(sm, p->parts[0]);
        if (ms) {
            const nc_type *t = nc_sema_msym_type(sm, ms);
            if (t && !only_lifetimes) {
                nc_diag_error(NC_DIAG(sm), te->span, "E4101", "'%s' is not generic, so it takes no type arguments", first);
                return nc_ty_error();
            }
            if (t) return lifetime_args(sm, te, t) ? t : nc_ty_error();
            nc_diag_error(NC_DIAG(sm), te->span, "E3006", "'%s' is not a type", first);
            return nc_ty_error();
        }
        const nc_type *ffi = nc_sema_ffi_type(sm, first);
        if (ffi) return ffi;
        nc_diag_error(NC_DIAG(sm), te->span, "E3001", "unknown type '%s'", first);
        if (strcmp(first, "mmio") == 0) nc_diag_help(NC_DIAG(sm), "`mmio<T>` is in the library: `import core.mmio.{mmio};` (D-069)");
        if (strcmp(first, "atomic") == 0 || strcmp(first, "atomic_bool") == 0 || strcmp(first, "atomic_ptr") == 0)
            nc_diag_help(NC_DIAG(sm), "`%s` is in the library: `import core.sync.{%s};` (D-070)", first, first);
        return nc_ty_error();
    }
    }
    return nc_ty_error();
}

const nc_type *nc_sema_value_type(nc_sema *sm, const nc_type_expr *te, bool *is_const, bool allow_void, const char *what)
{
    const nc_type *t = nc_sema_resolve_type(sm, te, is_const);
    if (nc_ty_is_error(t)) return t;
    if (nc_ty_is_void(t)) {
        if (allow_void) return t;
        nc_diag_error(NC_DIAG(sm), te->span, "E4005", "%s cannot have type 'void'", what);
        return nc_ty_error();
    }
    return nc_sema_complete(sm, t, te->span) ? t : nc_ty_error();
}

/* ---- aggregates and enums ------------------------------------------------------------ */

static uint64_t align_up(uint64_t n, uint64_t a)
{
    return (n + a - 1) / a * a;
}

static void complete_aggregate(nc_sema *sm, nc_aggregate *agg)
{
    agg->state = NC_LAYOUT_BUSY;
    nc_decl *d = agg->decl;
    unsigned flags =
        nc_sema_attrs(sm, d->attrs, d->nattrs,
                      NC_ATTR_UNSAFE_IMPL | (agg->is_union ? NC_ATTR_REPR : NC_ATTR_PACKED | NC_ATTR_REPR | NC_ATTR_NOCOPY));
    agg->packed = flags & NC_ATTR_PACKED;
    agg->nocopy = flags & NC_ATTR_NOCOPY;
    if (flags & NC_ATTR_UNSAFE_IMPL) {
        /* An instance takes the generic declaration's assertion, which its
         * own module's mode admitted. */
        if (!agg->generic && sm->mode == NC_MODE_SAFE) {
            nc_diag_error(NC_DIAG(sm), agg->span, "E6001", "'@unsafe_impl' is not allowed in a safe module");
            nc_diag_help(NC_DIAG(sm), "declare the module `@mode(controlled) module name;` (NOVAC_MEMORY_MODEL.md §2)");
        } else {
            for (uint32_t i = 0; i < d->nattrs; i++)
                if (strcmp(nc_sema_sym(sm, d->attrs[i].name), "unsafe_impl") == 0)
                    for (uint32_t k = 0; k < d->attrs[i].nargs; k++) {
                        const char *m = nc_sema_sym(sm, d->attrs[i].args[k].value->u.name);
                        if (strcmp(m, "Send") == 0) agg->unsafe_send = true;
                        else agg->unsafe_sync = true;
                    }
        }
    }
    /* The interior-mutable types are compiler-known, as the `Integer` bound
     * is (D-070): core.sync's atomics and spin_lock, modified through
     * `const Self&` with atomic operations. */
    {
        nc_sema *home = agg->home ? agg->home : agg->generic && agg->generic->home ? agg->generic->home : sm;
        const char *an = nc_sema_sym(sm, agg->name);
        if (strcmp(nc_sema_module_name(home), "core.sync") == 0 &&
            (strcmp(an, "atomic") == 0 || strcmp(an, "atomic_bool") == 0 || strcmp(an, "atomic_ptr") == 0 ||
             strcmp(an, "spin_lock") == 0))
            agg->interior = agg->sync_prim = true;
        if ((strcmp(nc_sema_module_name(home), "core.sync") == 0 && strcmp(an, "spin_mutex") == 0) ||
            (strcmp(nc_sema_module_name(home), "std.sync") == 0 && strcmp(an, "mutex") == 0 && (agg->generic || d->u.agg.gen.n)))
            agg->lock_wrapper = true;
    }
    bool failed = false;
    if (!nc_sema_check_generics(sm, &d->u.agg.gen, "generic types", agg->generic != NULL)) failed = true;
    /* Unimplemented type parameters stand for the error type, so that their
     * uses are not reported again. */
    const nc_sym *outer_tn = sm->tp_names;
    const nc_type *const *outer_tt = sm->tp_types;
    uint32_t outer_ntp = sm->ntp;
    nc_sym errnames[16];
    const nc_type *errtypes[16];
    uint32_t nerr = 0;
    for (uint32_t i = 0; i < d->u.agg.gen.n && nerr < 16; i++)
        if (d->u.agg.gen.params[i].kind != NC_GP_LIFETIME) {
            errnames[nerr] = d->u.agg.gen.params[i].name;
            errtypes[nerr++] = nc_ty_error();
        }
    if (agg->generic) {
        sm->tp_names = agg->tnames;
        sm->tp_types = agg->targs;
        sm->ntp = agg->ntparams;
    } else if (nerr) {
        sm->tp_names = errnames;
        sm->tp_types = errtypes;
        sm->ntp = nerr;
    }
    const nc_generics *outer = sm->lt_scope;
    bool in_field = sm->lt_in_field;
    uint64_t outer_used = sm->lt_used; /* completing a type in the middle of resolving another */
    bool outer_elided = sm->lt_elided;
    sm->lt_scope = &d->u.agg.gen;
    agg->nfields = d->u.agg.nfields;
    agg->fields = nc_arena_alloc(&sm->s->arena, (agg->nfields ? agg->nfields : 1) * sizeof *agg->fields);
    for (uint32_t i = 0; i < agg->nfields; i++) {
        nc_field_decl *fd = &d->u.agg.fields[i];
        nc_field *f = &agg->fields[i];
        f->name = fd->name;
        f->span = fd->span;
        f->is_public = fd->is_public;
        for (uint32_t k = 0; k < i; k++)
            if (agg->fields[k].name == fd->name) {
                nc_diag_error(NC_DIAG(sm), fd->span, "E3002", "duplicate field '%s'", nc_sema_sym(sm, fd->name));
                nc_diag_note(NC_DIAG(sm), agg->fields[k].span, "previous field is here");
            }
        nc_sema_attrs(sm, fd->attrs, fd->nattrs, 0);
        bool c;
        sm->lt_in_field = true;
        sm->lt_used = 0;
        const nc_type *t = nc_sema_resolve_type(sm, fd->type, &c);
        sm->lt_in_field = false;
        if (!nc_ty_is_error(t) && nc_ty_is_void(t)) {
            nc_diag_error(NC_DIAG(sm), fd->span, "E4005", "field '%s' cannot have type 'void'", nc_sema_sym(sm, fd->name));
            t = nc_ty_error();
        }
        if (!nc_ty_is_error(t) && !nc_sema_complete(sm, t, fd->span)) t = nc_ty_error();
        if (!nc_ty_is_error(t) && nc_ty_is_interior(t)) agg->interior = true; /* known once t is complete */
        if (!nc_ty_is_error(t) && nc_ty_has_ref(t)) agg->has_refs = true; /* so is this, for an instance */
        if (nc_ty_is_error(t)) failed = true;
        f->type = t;
    }
    sm->lt_scope = outer;
    sm->lt_in_field = in_field;
    sm->lt_used = outer_used;
    sm->lt_elided = outer_elided;
    sm->tp_names = outer_tn;
    sm->tp_types = outer_tt;
    sm->ntp = outer_ntp;
    if (failed) {
        agg->state = NC_LAYOUT_FAILED;
        if (agg->generic && agg->inst_site.hi && !nc_ty_has_param(agg->type))
            nc_diag_note(NC_DIAG(sm), agg->inst_site, "in the instance '%s' requested here", nc_type_name(agg->type));
        return;
    }
    uint64_t offset = 0, align = 1;
    for (uint32_t i = 0; i < agg->nfields; i++) {
        nc_field *f = &agg->fields[i];
        uint64_t a = agg->packed ? 1 : nc_ty_align(f->type);
        uint64_t sz = nc_ty_size(f->type);
        if (a > align) align = a;
        if (agg->is_union) {
            f->offset = 0;
            if (sz > offset) offset = sz;
        } else {
            offset = align_up(offset, a);
            f->offset = offset;
            offset += sz;
        }
    }
    if (offset > NC_MAX_OBJECT_SIZE) {
        nc_diag_error(NC_DIAG(sm), agg->span, "E4089", "'%s' is too large (more than 2^47 bytes)", nc_sema_sym(sm, agg->name));
        agg->state = NC_LAYOUT_FAILED;
        return;
    }
    agg->align = align;
    agg->size = align_up(offset, align);
    agg->state = NC_LAYOUT_DONE;
}

static void complete_enum(nc_sema *sm, nc_enum_type *en)
{
    en->state = NC_LAYOUT_BUSY;
    nc_decl *d = en->decl;
    nc_sema_attrs(sm, d->attrs, d->nattrs, NC_ATTR_REPR);
    const nc_type *u = nc_ty_prim(NC_PRIM_I32); /* matches C on every version-1 target */
    if (d->u.en.underlying) {
        bool c;
        u = nc_sema_resolve_type(sm, d->u.en.underlying, &c);
        if (nc_ty_is_error(u)) {
            en->state = NC_LAYOUT_FAILED;
            return;
        }
        if (!nc_ty_is_integer(u)) {
            nc_diag_error(NC_DIAG(sm), d->u.en.underlying->span, "E4090",
                          "the underlying type of an enum must be an integer type, not '%s'", nc_type_name(u));
            en->state = NC_LAYOUT_FAILED;
            return;
        }
    }
    en->underlying = u;
    en->nitems = d->u.en.nitems;
    en->items = nc_arena_alloc(&sm->s->arena, (en->nitems ? en->nitems : 1) * sizeof *en->items);
    nc_cval next = nc_cv_int(false, 0);
    bool next_ok = true;
    bool failed = false;
    for (uint32_t i = 0; i < en->nitems; i++) {
        nc_enumerator_decl *it = &d->u.en.items[i];
        nc_enumerator *e = &en->items[i];
        e->name = it->name;
        e->span = it->span;
        for (uint32_t k = 0; k < i; k++)
            if (en->items[k].name == it->name) {
                nc_diag_error(NC_DIAG(sm), it->span, "E3002", "duplicate enumerator '%s'", nc_sema_sym(sm, it->name));
                nc_diag_note(NC_DIAG(sm), en->items[k].span, "previous enumerator is here");
            }
        if (it->value) {
            nc_expr *v = it->value;
            nc_check_value(sm, &v, u);
            if (!nc_coerce(sm, &v, u, "an enumerator value") || nc_ty_is_error(v->type)) {
                failed = true;
                continue;
            }
            if (v->cval.kind != NC_CV_INT) {
                nc_diag_error(NC_DIAG(sm), v->span, "E4082", "an enumerator value must be a constant expression");
                failed = true;
                continue;
            }
            e->value = v->cval;
        } else {
            if (!next_ok || !nc_cv_fits(next, u)) {
                nc_diag_error(NC_DIAG(sm), it->span, "E4040", "enumerator '%s' would have a value that does not fit '%s'",
                              nc_sema_sym(sm, it->name), nc_type_name(u));
                failed = true;
                continue;
            }
            e->value = next;
        }
        next_ok = nc_cv_add(e->value, nc_cv_int(false, 1), &next);
    }
    en->state = failed ? NC_LAYOUT_FAILED : NC_LAYOUT_DONE;
}

bool nc_sema_complete(nc_sema *sm, const nc_type *t, nc_span span)
{
    if (nc_ty_is_error(t)) return false;
    if (t->kind == NC_TY_ARRAY) return nc_sema_complete(sm, t->elem, span);
    if (t->kind == NC_TY_ENUM) {
        nc_enum_type *en = t->en;
        if (en->state == NC_LAYOUT_NONE) complete_enum(sm, en);
        else if (en->state == NC_LAYOUT_BUSY) {
            nc_diag_error(NC_DIAG(sm), span, "E3005", "enum '%s' is used in its own definition", t->name);
            return false;
        }
        return en->state == NC_LAYOUT_DONE;
    }
    if (t->kind != NC_TY_STRUCT && t->kind != NC_TY_UNION) return true;
    nc_aggregate *agg = t->agg;
    if (agg->opaque) {
        nc_diag_error(NC_DIAG(sm), span, "E4088", "'%s' is an opaque type: its size is unknown, so it cannot be used by value",
                      t->name);
        return false;
    }
    switch (agg->state) {
    case NC_LAYOUT_DONE: return true;
    case NC_LAYOUT_FAILED: return false;
    case NC_LAYOUT_BUSY:
        nc_diag_error(NC_DIAG(sm), span, "E4080", "'%s' contains itself by value, so its size would be infinite", t->name);
        nc_diag_note(NC_DIAG(sm), agg->span, "'%s' is declared here", t->name);
        agg->state = NC_LAYOUT_FAILED;
        return false;
    case NC_LAYOUT_NONE:
        /* An instance of another module's generic type is laid out with
         * that module's names (D-063). */
        complete_aggregate(agg->home ? agg->home : sm, agg);
        return agg->state == NC_LAYOUT_DONE;
    }
    return false;
}

/* ---- constexpr and static ------------------------------------------------------------- */

/* Parses the VALUE of -DNAME=VALUE: an integer (decimal, 0x hex, 0b
 * binary, with C suffixes u/l ignored) or true/false. */
static bool parse_define(const char *v, nc_cval *out)
{
    if (strcmp(v, "true") == 0 || strcmp(v, "false") == 0) {
        *out = nc_cv_bool(v[0] == 't');
        return true;
    }
    bool neg = *v == '-';
    if (neg || *v == '+') v++;
    unsigned base = 10;
    if (v[0] == '0' && (v[1] == 'x' || v[1] == 'X')) base = 16, v += 2;
    else if (v[0] == '0' && (v[1] == 'b' || v[1] == 'B')) base = 2, v += 2;
    uint64_t mag = 0;
    bool any = false;
    for (; *v; v++) {
        unsigned dgt;
        if (*v >= '0' && *v <= '9') dgt = (unsigned)(*v - '0');
        else if (*v >= 'a' && *v <= 'f') dgt = (unsigned)(*v - 'a' + 10);
        else if (*v >= 'A' && *v <= 'F') dgt = (unsigned)(*v - 'A' + 10);
        else break;
        if (dgt >= base) break;
        if (mag > (UINT64_MAX - dgt) / base) return false;
        mag = mag * base + dgt;
        any = true;
    }
    while (*v == 'u' || *v == 'U' || *v == 'l' || *v == 'L') v++;
    if (!any || *v) return false;
    *out = nc_cv_int(neg && mag, mag);
    return true;
}

/* A -D value for a C string @config: a C string literal, quotes included,
 * with C's simple, octal and \x escapes. A NUL is refused as in c"...". */
static bool parse_define_string(nc_sema *sm, const char *v, nc_sym *out)
{
    size_t n = strlen(v);
    if (n < 2 || v[0] != '"' || v[n - 1] != '"') return false;
    char *buf = malloc(n);
    if (!buf) return false;
    size_t len = 0;
    bool ok = true;
    for (size_t i = 1; i + 1 < n && ok; i++) {
        char ch = v[i];
        if (ch == '"') {
            ok = false;
        } else if (ch != '\\') {
            buf[len++] = ch;
        } else if (i + 2 >= n) {
            ok = false;
        } else {
            char e = v[++i];
            unsigned val = 0;
            switch (e) {
            case 'n': val = '\n'; break;
            case 't': val = '\t'; break;
            case 'r': val = '\r'; break;
            case 'a': val = 7; break;
            case 'b': val = 8; break;
            case 'f': val = 12; break;
            case 'v': val = 11; break;
            case '\\': case '"': case '\'': case '?': val = (unsigned char)e; break;
            case 'x': {
                int nd = 0;
                while (i + 2 < n && isxdigit((unsigned char)v[i + 1]) && nd < 2) {
                    char h = v[++i];
                    val = val * 16 + (unsigned)(isdigit((unsigned char)h) ? h - '0' : (tolower((unsigned char)h) - 'a' + 10));
                    nd++;
                }
                ok = nd > 0;
                break;
            }
            default:
                if (e >= '0' && e <= '7') {
                    val = (unsigned)(e - '0');
                    for (int nd = 1; nd < 3 && i + 2 < n && v[i + 1] >= '0' && v[i + 1] <= '7'; nd++)
                        val = val * 8 + (unsigned)(v[++i] - '0');
                    ok = val <= 0xFF;
                } else {
                    ok = false;
                }
            }
            if (ok && val == 0) ok = false;
            buf[len++] = (char)val;
        }
    }
    if (ok) *out = nc_intern(&sm->s->strtab, buf, len);
    free(buf);
    return ok;
}

/* `@config constexpr T NAME = default;`: -DNAME=VALUE replaces the
 * default (D-050). The last -D of a name wins, as in C compilers. */
static void config_value(nc_sema *sm, nc_const_info *c, const nc_decl *d, const nc_type *t)
{
    if (!nc_ty_is_integer(t) && !nc_ty_is_bool(t) && !c->is_cstr) {
        nc_diag_error(NC_DIAG(sm), d->u.var.type->span, "E3043",
                      "a '@config' constexpr must have an integer, bool or `const c_char*` type");
        return;
    }
    const char *name = nc_sema_sym(sm, d->u.var.name);
    size_t len = strlen(name);
    const char *value = NULL;
    for (unsigned i = 0; i < sm->s->ndefines; i++) {
        const char *def = sm->s->defines[i];
        if (strncmp(def, name, len) == 0 && (def[len] == '=' || def[len] == '\0')) value = def[len] ? def + len + 1 : "1";
    }
    if (!value) return;
    if (c->is_cstr) { /* -DNAME=\"text\", as a C build passes a string macro (D-052) */
        if (!parse_define_string(sm, value, &c->str))
            nc_diag_error(NC_DIAG(sm), d->u.var.name_span, "E3043",
                          "-D%s=%s is not a C string literal without NUL bytes (write -D%s=\\\"text\\\")", name, value,
                          name);
        return;
    }
    nc_cval v;
    bool ok = parse_define(value, &v);
    if (ok && nc_ty_is_bool(t) && v.kind == NC_CV_INT) { /* -DFLAG, -DFLAG=0 */
        ok = v.mag <= 1 && !v.neg;
        v = nc_cv_bool(v.mag == 1);
    }
    if (ok && nc_ty_is_integer(t)) ok = v.kind == NC_CV_INT && nc_cv_fits(v, t);
    if (!ok) {
        nc_diag_error(NC_DIAG(sm), d->u.var.name_span, "E3043", "-D%s=%s is not a valid value of type '%s'", name, value,
                      nc_type_name(t));
        return;
    }
    c->value = v;
}

nc_const_info *nc_sema_const(nc_sema *sm, nc_module_sym *ms)
{
    nc_const_info *c = ms->info;
    if (c->state == NC_LAYOUT_DONE || c->state == NC_LAYOUT_FAILED) return c;
    nc_decl *d = c->decl;
    if (c->state == NC_LAYOUT_BUSY) {
        nc_diag_error(NC_DIAG(sm), d->u.var.name_span, "E3005", "constant '%s' is defined in terms of itself",
                      nc_sema_sym(sm, d->u.var.name));
        c->state = NC_LAYOUT_FAILED;
        return c;
    }
    c->state = NC_LAYOUT_BUSY;
    bool config = nc_sema_attrs(sm, d->attrs, d->nattrs, NC_ATTR_CONFIG) & NC_ATTR_CONFIG;
    bool k;
    const nc_type *t = nc_sema_resolve_type(sm, d->u.var.type, &k);
    bool cstr = !nc_ty_is_error(t) && t == nc_ty_ptr(sm->s, nc_sema_ffi_type(sm, "c_char"), true);
    if (!nc_ty_is_error(t) && !cstr && !nc_ty_is_integer(t) && !nc_ty_is_float(t) && !nc_ty_is_bool(t) &&
        !nc_ty_is_enum(t)) {
        nc_diag_error(NC_DIAG(sm), d->u.var.type->span, "E9001",
                      "constexpr values of type '%s' are not implemented in this version (Phase 6)", nc_type_name(t));
        t = nc_ty_error();
    }
    if (nc_ty_is_error(t) || (nc_ty_is_enum(t) && !nc_sema_complete(sm, t, d->u.var.type->span))) {
        c->state = NC_LAYOUT_FAILED;
        return c;
    }
    char what[96];
    snprintf(what, sizeof what, "the value of '%s'", nc_sema_sym(sm, d->u.var.name));
    nc_expr **slot = &d->u.var.init->expr;
    nc_check_value(sm, slot, t);
    if (c->state == NC_LAYOUT_FAILED) return c; /* a cycle was reported while checking */
    if (!nc_coerce(sm, slot, t, what) || nc_ty_is_error((*slot)->type)) {
        c->state = NC_LAYOUT_FAILED;
        return c;
    }
    if (cstr) { /* D-052: a C string literal, or another such constexpr */
        if ((*slot)->kind != NC_E_CSTRING) {
            nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4082",
                          "the value of a `const c_char*` constexpr must be a C string literal `c\"...\"`");
            c->state = NC_LAYOUT_FAILED;
            return c;
        }
        c->is_cstr = true;
        c->str = (*slot)->u.str;
        c->type = t;
        c->state = NC_LAYOUT_DONE;
        if (config) config_value(sm, c, d, t);
        return c;
    }
    if ((*slot)->cval.kind == NC_CV_NONE) {
        nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4082", "the value of a constexpr must be a constant expression");
        c->state = NC_LAYOUT_FAILED;
        return c;
    }
    c->type = t;
    c->value = (*slot)->cval;
    c->state = NC_LAYOUT_DONE;
    if (config) config_value(sm, c, d, t);
    return c;
}

static bool type_has_union(const nc_type *t)
{
    if (nc_ty_is_union(t)) return true;
    if (nc_ty_is_array(t)) return type_has_union(t->elem);
    if (nc_ty_is_struct(t))
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (type_has_union(t->agg->fields[i].type)) return true;
    return false;
}

/* Why C storage of type t cannot be read as t, or NULL. Unlike a parameter,
 * data has no calling convention: arrays and @packed structs are fine. */
static const char *data_ffi_problem(const nc_type *t, const nc_type **culprit)
{
    *culprit = t;
    switch (t->kind) {
    case NC_TY_REF: return "C may store a null pointer; declare it as a raw pointer";
    case NC_TY_FN:
        return t->c_conv ? "C may store a null pointer; declare it as `c_void*` and convert with `ptr_cast` after a null check"
                         : "C stores only `@callconv(c)` function pointers; NovaC functions use NovaC's convention";
    case NC_TY_ENUM:
        return t->en->decl->u.en.underlying ? NULL : "an enum needs an explicit underlying type, such as `: c_int`, to match C";
    case NC_TY_ARRAY: return data_ffi_problem(t->elem, culprit);
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (t->agg->nfields == 0) return "an empty struct has no C equivalent";
        for (uint32_t i = 0; i < t->agg->nfields; i++) {
            const char *why = data_ffi_problem(t->agg->fields[i].type, culprit);
            if (why) return why;
        }
        return NULL;
    default: return NULL;
    }
}

/* `extern "C" { static T name; }` (D-051): storage C defines. It has no
 * initialiser here; reading a mutable one is unsafe like any mutable static,
 * and its type must be one C can share (E7030). */
static nc_static_info *import_static(nc_sema *sm, nc_static_info *st)
{
    nc_decl *d = st->decl;
    unsigned attrs = nc_sema_attrs(sm, d->attrs, d->nattrs, NC_ATTR_LINK_NAME);
    st->is_import = true;
    st->is_public = true;
    nc_sym sym = attrs & NC_ATTR_LINK_NAME ? nc_sema_attr_string(sm, d->attrs, d->nattrs, "link_name") : 0;
    st->symbol = sym ? sym : st->name;
    if (d->u.var.extern_abi && strcmp(nc_sema_sym(sm, d->u.var.extern_abi), "C") != 0)
        nc_diag_error(NC_DIAG(sm), d->span, "E7034", "unsupported ABI \"%s\": only `extern \"C\"` exists",
                      nc_sema_sym(sm, d->u.var.extern_abi));
    const nc_type *t = nc_sema_value_type(sm, d->u.var.type, &st->is_const, false, "a static");
    st->type = t;
    if (nc_ty_is_error(t) || !nc_sema_complete(sm, t, d->u.var.type->span)) {
        st->type = nc_ty_error();
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    const nc_type *culprit;
    const char *why = data_ffi_problem(t, &culprit);
    if (why) {
        nc_diag_error(NC_DIAG(sm), d->u.var.type->span, "E7030", "imported static '%s' has type '%s', which C cannot share",
                      nc_sema_sym(sm, st->name), nc_type_name(t));
        if (culprit != t) nc_diag_note(NC_DIAG(sm), d->u.var.type->span, "because it contains '%s'", nc_type_name(culprit));
        nc_diag_help(NC_DIAG(sm), "%s", why);
        st->type = nc_ty_error();
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    st->state = NC_LAYOUT_DONE;
    return st;
}

nc_static_info *nc_sema_static(nc_sema *sm, nc_module_sym *ms)
{
    nc_static_info *st = ms->info;
    if (st->state != NC_LAYOUT_NONE) return st;
    st->state = NC_LAYOUT_BUSY;
    nc_decl *d = st->decl;
    if (d->u.var.in_extern_block) return import_static(sm, st);
    unsigned attrs = nc_sema_attrs(sm, d->attrs, d->nattrs,
                                   NC_ATTR_EXPORT | NC_ATTR_ALIGN | NC_ATTR_SECTION | NC_ATTR_USED | NC_ATTR_THREAD_LOCAL);
    if (attrs & NC_ATTR_THREAD_LOCAL) {
        /* D-092: per-thread storage needs the hosted C runtime's TLS. */
        const nc_target *tg = sm->s->target ? sm->s->target : nc_target_host();
        if (nc_target_freestanding(tg)) {
            nc_diag_error(NC_DIAG(sm), d->u.var.name_span, "E7020",
                          "'@thread_local' static '%s' needs a hosted target; this target is freestanding",
                          nc_sema_sym(sm, st->name));
            nc_diag_help(NC_DIAG(sm), "keep per-CPU data in a structure the kernel indexes itself");
        } else if (attrs & NC_ATTR_SECTION) {
            nc_diag_error(NC_DIAG(sm), d->u.var.name_span, "E3041",
                          "'@thread_local' and '@section' cannot be combined; thread-local data has its own sections");
        } else {
            st->thread_local = true;
        }
    }
    if (attrs & NC_ATTR_EXPORT) st->export_symbol = nc_sema_attr_string(sm, d->attrs, d->nattrs, "export");
    if (attrs & NC_ATTR_SECTION) st->section = nc_sema_attr_string(sm, d->attrs, d->nattrs, "section");
    st->used = attrs & NC_ATTR_USED;
    if (attrs & NC_ATTR_ALIGN) {
        for (uint32_t i = 0; i < d->nattrs; i++)
            if (strcmp(nc_sema_sym(sm, d->attrs[i].name), "align") == 0) st->align = d->attrs[i].args[0].value->u.int_lit.value;
    }
    const nc_type *t = nc_sema_value_type(sm, d->u.var.type, &st->is_const, false, "a static");
    st->type = t;
    if (nc_ty_is_error(t)) {
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    if (!d->u.var.init) {
        nc_diag_error(NC_DIAG(sm), d->u.var.name_span, "E4086", "static '%s' needs an initialiser",
                      nc_sema_sym(sm, st->name));
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    char what[96];
    snprintf(what, sizeof what, "the initialiser of '%s'", nc_sema_sym(sm, st->name));
    if (!nc_sema_check_init(sm, d->u.var.init, t, what)) {
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    if (!nc_is_constant_expr(d->u.var.init->expr)) {
        nc_diag_error(NC_DIAG(sm), d->u.var.init->span, "E4082", "the initialiser of a static must be a constant expression");
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    if (type_has_union(t) && nc_const_has_fn_addr(d->u.var.init->expr)) {
        /* Its bytes are emitted directly, and an address has none until linking. */
        nc_diag_error(NC_DIAG(sm), d->u.var.init->span, "E9001",
                      "a function address in the initialiser of a static containing a union is not implemented in this version");
        st->state = NC_LAYOUT_FAILED;
        return st;
    }
    st->init = d->u.var.init->expr;
    st->state = NC_LAYOUT_DONE;
    return st;
}

const nc_type *nc_sema_typedef(nc_sema *sm, nc_module_sym *ms)
{
    return resolve_typedef(sm, ms->info);
}

const nc_type *nc_sema_msym_type(nc_sema *sm, nc_module_sym *ms)
{
    switch (ms->kind) {
    case NC_MSYM_AGGREGATE: return ((nc_aggregate *)ms->info)->type;
    case NC_MSYM_ENUM: return ((nc_enum_type *)ms->info)->type;
    case NC_MSYM_TYPEDEF: return resolve_typedef(sm, ms->info);
    default: return NULL;
    }
}

/* ---- whole-module resolution ------------------------------------------------------------ */

void nc_sema_resolve_decls(nc_sema *sm)
{
    for (size_t i = 0; i < sm->msyms.len; i++) {
        nc_module_sym *ms = &sm->msyms.data[i];
        switch (ms->kind) {
        case NC_MSYM_FN:
        case NC_MSYM_IFACE: break;
        case NC_MSYM_AGGREGATE: {
            nc_aggregate *agg = ms->info;
            if (agg->is_generic) nc_sema_check_generic_agg(sm, agg);
            else if (agg->opaque) nc_sema_attrs(sm, agg->decl->attrs, agg->decl->nattrs, 0);
            else nc_sema_complete(sm, agg->type, agg->span);
            break;
        }
        case NC_MSYM_ENUM: nc_sema_complete(sm, ((nc_enum_type *)ms->info)->type, ((nc_enum_type *)ms->info)->span); break;
        case NC_MSYM_TYPEDEF: resolve_typedef(sm, ms->info); break;
        case NC_MSYM_STATIC: nc_sema_static(sm, ms); break;
        case NC_MSYM_CONST: nc_sema_const(sm, ms); break;
        }
    }
}
