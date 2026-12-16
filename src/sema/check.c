/* Declarations, statements, scopes and the semantic-analysis entry point. */
#include "target/target.h"
#include "sema/sema_internal.h"

#include <string.h>

const char *nc_sema_sym(nc_sema *sm, nc_sym s)
{
    return nc_sym_str(&sm->s->strtab, s);
}

void nc_sema_print_type(FILE *out, const nc_type *t)
{
    nc_type_print(out, t);
}

bool nc_sema_require_unsafe(nc_sema *sm, nc_span span, const char *what)
{
    if (sm->unsafe_depth || (sm->cur_fn && sm->cur_fn->decl->u.fn.is_unsafe)) return true;
    nc_diag_error(NC_DIAG(sm), span, "E6003", "%s requires an `unsafe` block or function", what);
    if (sm->mode == NC_MODE_SAFE)
        nc_diag_help(NC_DIAG(sm), "unsafe code needs a `@mode(controlled)` module (NOVAC_MEMORY_MODEL.md §2)");
    return false;
}

/* ---- scopes -------------------------------------------------------------------------------- */

void nc_scope_push(nc_sema *sm)
{
    nc_vec_push(&sm->marks, sm->scope.len);
}

void nc_scope_pop(nc_sema *sm)
{
    sm->scope.len = sm->marks.data[--sm->marks.len];
}

nc_var *nc_scope_lookup(nc_sema *sm, nc_sym name)
{
    for (size_t i = sm->scope.len; i-- > 0;)
        if (sm->scope.data[i].name == name) return sm->scope.data[i].var;
    return NULL;
}

nc_var *nc_scope_use(nc_sema *sm, nc_sym name, nc_span span, bool *poisoned)
{
    nc_var *v = nc_scope_lookup(sm, name);
    *poisoned = false;
    if (v && v->initializing) {
        /* In C the new variable is already in scope here and reading it is
         * undefined; in NovaC it would silently mean an outer variable.
         * Neither is acceptable (D-011). */
        nc_diag_error(NC_DIAG(sm), span, "E3003", "'%s' is used in its own initialiser", nc_sema_sym(sm, name));
        *poisoned = true;
    }
    return v;
}

nc_var *nc_scope_declare(nc_sema *sm, nc_sym name, const nc_type *type, bool is_const, nc_span span)
{
    if (nc_sema_module_alias(sm, name)) {
        /* `m.f` must always mean the module's f (D-063). */
        nc_diag_error(NC_DIAG(sm), span, "E3030", "'%s' is the name of an imported module", nc_sema_sym(sm, name));
        nc_diag_help(NC_DIAG(sm), "rename the variable, or import the module under another name: `import a.%s as x;`",
                     nc_sema_sym(sm, name));
    }
    size_t start = sm->marks.len ? sm->marks.data[sm->marks.len - 1] : 0;
    for (size_t i = start; i < sm->scope.len; i++) {
        if (sm->scope.data[i].name == name) {
            nc_diag_error(NC_DIAG(sm), span, "E3002", "redefinition of '%s' in the same scope", nc_sema_sym(sm, name));
            nc_diag_note(NC_DIAG(sm), sm->scope.data[i].var->span, "previous definition is here");
            break;
        }
    }
    nc_var *v = nc_arena_alloc(&sm->s->arena, sizeof *v);
    v->name = name;
    v->type = type;
    v->is_const = is_const;
    v->span = span;
    nc_scope_entry entry = {name, v};
    nc_vec_push(&sm->scope, entry);
    return v;
}

nc_fn_info *nc_sema_find_fn(nc_sema *sm, nc_sym name)
{
    for (size_t i = 0; i < sm->fns.len; i++)
        if (sm->fns.data[i]->decl->u.fn.name == name) return sm->fns.data[i];
    return NULL;
}

/* ---- statements ------------------------------------------------------------------------------ */

static bool is_true_const(const nc_expr *e)
{
    return e && e->cval.kind == NC_CV_BOOL && e->cval.b;
}

static void check_var_decl(nc_sema *sm, nc_stmt *s)
{
    nc_var_decl *v = &s->u.decl;
    if (v->is_static) {
        nc_diag_error(NC_DIAG(sm), s->span, "E9001",
                      "`static` local variables are not implemented in this version; declare the static at module level");
        return;
    }
    const nc_type *declared = NULL;
    bool is_const = v->auto_const;
    if (!v->is_auto) {
        sm->allow_ref = true; /* a local may be a reference (D-054) */
        declared = nc_sema_resolve_type(sm, v->type, &is_const);
        sm->allow_ref = false;
        if (!nc_ty_is_error(declared) && !nc_ty_is_void(declared) && !nc_sema_complete(sm, declared, v->type->span))
            declared = nc_ty_error();
    }

    for (uint32_t i = 0; i < v->ndecls; i++) {
        nc_declarator *d = &v->decls[i];
        const char *name = nc_sema_sym(sm, d->name);
        const nc_type *t = declared;
        if (t && nc_ty_is_void(t)) {
            nc_diag_error(NC_DIAG(sm), d->span, "E4005", "variable '%s' cannot have type 'void'", name);
            t = nc_ty_error();
        }
        /* The variable is in scope from its declarator on, as in C, but using
         * it inside its own initialiser is an error (E3003). */
        nc_var *var = nc_scope_declare(sm, d->name, t ? t : nc_ty_error(), is_const, d->span);
        var->initializing = true;
        char what[96];
        snprintf(what, sizeof what, "the initialiser of '%s'", name);
        if (d->init && d->init->kind == NC_INIT_UNINIT) {
            /* Storage the analysis treats as initialised (NOVAC_MEMORY_MODEL.md §5). */
            nc_sema_require_unsafe(sm, d->init->span, "`uninit`");
            if (!t) {
                nc_diag_error(NC_DIAG(sm), d->span, "E4064", "'auto' variable '%s' needs an initialiser to infer its type", name);
                t = nc_ty_error();
            }
        } else if (d->init && t) {
            nc_sema_check_init(sm, d->init, t, what);
        } else if (d->init && d->init->kind == NC_INIT_LIST) {
            nc_diag_error(NC_DIAG(sm), d->init->span, "E4087",
                          "the type of 'auto' variable '%s' cannot be inferred from an initialiser list", name);
            t = nc_ty_error();
        } else if (d->init) {
            nc_check_value(sm, &d->init->expr, NULL);
            nc_default_untyped(sm, &d->init->expr);
            t = d->init->expr->type;
        } else if (v->is_auto) {
            nc_diag_error(NC_DIAG(sm), d->span, "E4064", "'auto' variable '%s' needs an initialiser to infer its type", name);
        } else if (is_const) {
            nc_diag_error(NC_DIAG(sm), d->span, "E4065", "immutable variable '%s' needs an initialiser", name);
        }
        var->initializing = false;
        var->type = t ? t : nc_ty_error();
        d->var = var;
    }
}

static bool check_sub(nc_sema *sm, nc_stmt *s)
{
    nc_scope_push(sm);
    bool term = nc_check_stmt(sm, s);
    nc_scope_pop(sm);
    return term;
}

/* Returns whether the body cannot complete normally *other than* through
 * `continue` (which proceeds to the loop condition). */
static bool check_loop_body(nc_sema *sm, nc_stmt *body, bool *has_break)
{
    nc_loop_ctx ctx = {false, false, false};
    nc_vec_push(&sm->loops, ctx);
    bool term = check_sub(sm, body);
    nc_loop_ctx done = sm->loops.data[sm->loops.len - 1];
    *has_break = done.has_break;
    sm->loops.len--;
    return term && !done.has_continue;
}

static bool check_return(nc_sema *sm, nc_stmt *s)
{
    nc_fn_info *fn = sm->cur_fn;
    const char *name = nc_sema_sym(sm, fn->decl->u.fn.name);
    if (fn->noreturn) nc_diag_error(NC_DIAG(sm), s->span, "E4061", "'@noreturn' function '%s' returns", name);
    if (!s->u.ret) {
        if (!nc_ty_is_void(fn->ret) && !nc_ty_is_error(fn->ret))
            nc_diag_error(NC_DIAG(sm), s->span, "E4008", "function '%s' must return a value of type '%s'", name,
                          nc_type_name(fn->ret));
        return true;
    }
    if (nc_ty_is_void(fn->ret)) {
        nc_check_value(sm, &s->u.ret, NULL);
        nc_diag_error(NC_DIAG(sm), s->u.ret->span, "E4009", "function '%s' returns 'void'; `return` must not have a value",
                      name);
        return true;
    }
    char what[96];
    snprintf(what, sizeof what, "the return value of '%s'", name);
    nc_check_value(sm, &s->u.ret, fn->ret);
    nc_coerce(sm, &s->u.ret, fn->ret, what);
    return true;
}

/* ---- switch (D-025) ------------------------------------------------------------------------ */

static bool same_case_value(nc_cval a, nc_cval b)
{
    if (a.kind == NC_CV_BOOL) return a.b == b.b;
    return nc_cv_cmp(a, b) == 0;
}

/* Is every value of `t` covered by a case? Reports the missing enumerators
 * of an enum (E4071) when `report`. */
static bool switch_exhaustive(nc_sema *sm, nc_stmt *s, const nc_type *t, bool report)
{
    nc_case *cs = s->u.switch_.cases;
    uint32_t nc = s->u.switch_.ncases;
    if (nc_ty_is_bool(t)) {
        bool seen[2] = {false, false};
        for (uint32_t i = 0; i < nc; i++)
            for (uint32_t k = 0; k < cs[i].nvalues; k++)
                if (cs[i].values[k]->cval.kind == NC_CV_BOOL) seen[cs[i].values[k]->cval.b] = true;
        return seen[0] && seen[1];
    }
    if (!nc_ty_is_enum(t)) return false;
    nc_enum_type *en = t->en;
    char missing[256];
    size_t len = 0;
    unsigned nmissing = 0;
    missing[0] = 0;
    for (uint32_t e = 0; e < en->nitems; e++) {
        bool found = false;
        for (uint32_t i = 0; i < nc && !found; i++)
            for (uint32_t k = 0; k < cs[i].nvalues && !found; k++)
                if (cs[i].values[k]->cval.kind == NC_CV_INT && same_case_value(cs[i].values[k]->cval, en->items[e].value))
                    found = true;
        /* An enumerator with the same value as an earlier one is covered with it. */
        for (uint32_t p = 0; p < e && !found; p++)
            if (same_case_value(en->items[p].value, en->items[e].value)) found = true;
        if (found) continue;
        if (nmissing < 4 && len < sizeof missing - 64)
            len += (size_t)snprintf(missing + len, sizeof missing - len, "%s'%s'", nmissing ? ", " : "",
                                    nc_sema_sym(sm, en->items[e].name));
        nmissing++;
    }
    if (nmissing == 0) return true;
    if (report) {
        nc_diag_error(NC_DIAG(sm), s->u.switch_.expr->span, "E4071",
                      "switch over enum '%s' does not handle %s%s", t->name, missing, nmissing > 4 ? ", ..." : "");
        nc_diag_help(NC_DIAG(sm), "add the missing cases or a `default:` case (D-025)");
    }
    return false;
}

static bool check_switch(nc_sema *sm, nc_stmt *s)
{
    const nc_type *t = nc_check_value(sm, &s->u.switch_.expr, NULL);
    nc_default_untyped(sm, &s->u.switch_.expr);
    t = s->u.switch_.expr->type;
    bool ok_type = !nc_ty_is_error(t);
    if (ok_type && !nc_ty_is_integer(t) && !nc_ty_is_enum(t) && !nc_ty_is_bool(t)) {
        nc_diag_error(NC_DIAG(sm), s->u.switch_.expr->span, "E4073",
                      "switch operand must have an integer, enum or 'bool' type, found '%s'", nc_type_name(t));
        ok_type = false;
    }
    nc_case *cs = s->u.switch_.cases;
    uint32_t ncases = s->u.switch_.ncases;
    bool has_default = false;
    nc_span default_span = NC_NO_SPAN;
    for (uint32_t i = 0; i < ncases; i++) {
        nc_case *c = &cs[i];
        if (c->is_default) {
            if (has_default) {
                nc_diag_error(NC_DIAG(sm), c->span, "E4070", "duplicate `default` case");
                nc_diag_note(NC_DIAG(sm), default_span, "the first `default` is here");
            }
            has_default = true;
            default_span = c->span;
        }
        for (uint32_t k = 0; k < c->nvalues; k++) {
            nc_expr **slot = &c->values[k];
            nc_check_value(sm, slot, ok_type ? t : NULL);
            if (!ok_type) continue;
            if (!nc_coerce(sm, slot, t, "a case value") || nc_ty_is_error((*slot)->type)) continue;
            if ((*slot)->cval.kind == NC_CV_NONE) {
                nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4082", "a case value must be a constant expression");
                (*slot)->type = nc_ty_error();
                continue;
            }
            for (uint32_t pi = 0; pi <= i; pi++) {
                uint32_t pk_end = pi == i ? k : cs[pi].nvalues;
                for (uint32_t pk = 0; pk < pk_end; pk++) {
                    nc_expr *prev = cs[pi].values[pk];
                    if (prev->cval.kind != NC_CV_NONE && !nc_ty_is_error(prev->type) &&
                        same_case_value(prev->cval, (*slot)->cval)) {
                        char buf[64];
                        if ((*slot)->cval.kind == NC_CV_BOOL) snprintf(buf, sizeof buf, "%s", (*slot)->cval.b ? "true" : "false");
                        else nc_cv_format((*slot)->cval, buf, sizeof buf);
                        nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4070", "duplicate case value %s", buf);
                        nc_diag_note(NC_DIAG(sm), prev->span, "the value is first handled here");
                        goto next_value;
                    }
                }
            }
        next_value:;
        }
    }

    nc_loop_ctx ctx = {true, false, false};
    nc_vec_push(&sm->loops, ctx);
    bool last_term = false;
    for (uint32_t i = 0; i < ncases; i++) {
        nc_case *c = &cs[i];
        bool final_case = i + 1 == ncases;
        bool term = false;
        nc_scope_push(sm);
        for (uint32_t k = 0; k < c->nstmts; k++) {
            sm->fallthrough_ok = !final_case && k + 1 == c->nstmts;
            if (nc_check_stmt(sm, c->stmts[k])) term = true;
        }
        sm->fallthrough_ok = false;
        nc_scope_pop(sm);
        if (!final_case && c->nstmts && !term) {
            nc_diag_error(NC_DIAG(sm), c->span, "E2050", "this case falls through to the next one");
            nc_diag_help(NC_DIAG(sm), "end it with `break;`, or write `fallthrough;` if falling through is intended (D-025)");
        }
        if (final_case) last_term = term;
    }
    nc_loop_ctx done = sm->loops.data[--sm->loops.len];
    if (done.has_continue) {
        /* `continue` inside a switch continues the enclosing loop. */
        for (size_t i = sm->loops.len; i-- > 0;)
            if (!sm->loops.data[i].is_switch) {
                sm->loops.data[i].has_continue = true;
                break;
            }
    }

    bool exhaustive = has_default;
    if (!has_default && ok_type) exhaustive = switch_exhaustive(sm, s, t, nc_ty_is_enum(t));
    return exhaustive && !done.has_break && last_term && ncases > 0;
}

/* E4066: a deferred statement runs while its block is being left; it
 * cannot leave anything itself (D-034). */
static bool leaves_defer(nc_sema *sm, const nc_stmt *s, const char *what)
{
    nc_diag_error(NC_DIAG(sm), s->span, "E4066", "'%s' cannot leave a deferred statement", what);
    return false;
}

bool nc_check_stmt(nc_sema *sm, nc_stmt *s)
{
    if (!s) return false;
    bool fallthrough_ok = sm->fallthrough_ok;
    sm->fallthrough_ok = false; /* nested statements are never the last statement of a case */
    switch (s->kind) {
    case NC_S_BLOCK: {
        bool term = false;
        nc_scope_push(sm);
        for (uint32_t i = 0; i < s->u.block.count; i++)
            if (nc_check_stmt(sm, s->u.block.stmts[i])) term = true;
        nc_scope_pop(sm);
        return term;
    }
    case NC_S_DECL:
        check_var_decl(sm, s);
        return false;
    case NC_S_IF: {
        nc_scope_push(sm); /* the condition's `is` bindings (D-058) */
        nc_check_condition(sm, &s->u.if_.cond);
        bool t1 = check_sub(sm, s->u.if_.then_s);
        nc_scope_pop(sm);
        bool t2 = s->u.if_.else_s ? check_sub(sm, s->u.if_.else_s) : false;
        return t1 && t2;
    }
    case NC_S_WHILE: {
        nc_scope_push(sm);
        nc_check_condition(sm, &s->u.while_.cond);
        bool has_break;
        check_loop_body(sm, s->u.while_.body, &has_break);
        nc_scope_pop(sm);
        return is_true_const(s->u.while_.cond) && !has_break;
    }
    case NC_S_DO: {
        bool has_break;
        bool body_term = check_loop_body(sm, s->u.while_.body, &has_break);
        nc_check_condition(sm, &s->u.while_.cond);
        return (body_term || is_true_const(s->u.while_.cond)) && !has_break;
    }
    case NC_S_FOR: {
        nc_scope_push(sm);
        if (s->u.for_.init_decl) check_var_decl(sm, s->u.for_.init_decl);
        for (uint32_t i = 0; i < s->u.for_.ninit; i++) nc_check_expr_stmt(sm, &s->u.for_.init_exprs[i]);
        if (s->u.for_.cond) nc_check_condition(sm, &s->u.for_.cond);
        bool has_break;
        check_loop_body(sm, s->u.for_.body, &has_break);
        for (uint32_t i = 0; i < s->u.for_.nstep; i++) nc_check_expr_stmt(sm, &s->u.for_.step[i]);
        nc_scope_pop(sm);
        return (!s->u.for_.cond || is_true_const(s->u.for_.cond)) && !has_break;
    }
    case NC_S_SWITCH:
        return check_switch(sm, s);
    case NC_S_ASM:
        nc_check_asm(sm, s);
        return false;
    case NC_S_UNSAFE: {
        if (sm->mode == NC_MODE_SAFE) {
            nc_diag_error(NC_DIAG(sm), s->span, "E6001", "`unsafe` blocks are not allowed in a safe module");
            nc_diag_help(NC_DIAG(sm), "declare the module `@mode(controlled) module name;` (NOVAC_MEMORY_MODEL.md §2)");
        }
        sm->unsafe_depth++; /* checked as unsafe even after E6001, to avoid follow-on errors */
        bool term = check_sub(sm, s->u.unsafe_body);
        sm->unsafe_depth--;
        return term;
    }
    case NC_S_FALLTHROUGH:
        if (!fallthrough_ok) {
            nc_diag_error(NC_DIAG(sm), s->span, "E2051",
                          "`fallthrough` must be the last statement of a case that has a following case");
            return false;
        }
        return true;
    case NC_S_BREAK:
        if (sm->loops.len == 0) {
            nc_diag_error(NC_DIAG(sm), s->span, "E4062", "'break' outside of a loop or switch");
            return false;
        }
        if (sm->in_defer && sm->loops.len <= sm->defer_loop_base) return leaves_defer(sm, s, "break");
        sm->loops.data[sm->loops.len - 1].has_break = true;
        return true; /* control does not reach the next statement */
    case NC_S_CONTINUE: {
        size_t i = sm->loops.len;
        while (i > 0 && sm->loops.data[i - 1].is_switch) i--;
        if (i == 0) {
            nc_diag_error(NC_DIAG(sm), s->span, "E4062", "'continue' outside of a loop");
            return false;
        }
        if (sm->in_defer && i <= sm->defer_loop_base) return leaves_defer(sm, s, "continue");
        /* Recorded on the innermost construct; a switch passes it outward. */
        sm->loops.data[sm->loops.len - 1].has_continue = true;
        return true;
    }
    case NC_S_RETURN:
        if (sm->in_defer) {
            check_return(sm, s);
            return leaves_defer(sm, s, "return");
        }
        return check_return(sm, s);
    case NC_S_DEFER: {
        nc_stmt *b = s->u.defer_body;
        if (b->kind == NC_S_DECL) {
            nc_diag_error(NC_DIAG(sm), b->span, "E4066", "a deferred statement cannot declare a variable");
            nc_diag_help(NC_DIAG(sm), "declare it before the `defer`, or defer a block: `defer { ... }`");
            return false;
        }
        bool in = sm->in_defer;
        size_t base = sm->defer_loop_base;
        sm->in_defer = true;
        sm->defer_loop_base = sm->loops.len;
        check_sub(sm, b);
        sm->in_defer = in;
        sm->defer_loop_base = base;
        return false;
    }
    case NC_S_EXPR: {
        nc_check_expr_stmt(sm, &s->u.expr);
        /* A call of a @noreturn function ends the path. */
        const nc_expr *e = s->u.expr;
        return (e->kind == NC_E_CALL && e->u.call.callee->binding_kind == NC_BIND_FN &&
                ((const nc_fn_info *)e->u.call.callee->binding)->noreturn) ||
               (e->kind == NC_E_BUILTIN && e->u.builtin.kind == NC_BUILTIN_PANIC);
    }
    case NC_S_EMPTY:
    case NC_S_UNSUPPORTED:
        return false;
    }
    return false;
}

/* ---- declarations ---------------------------------------------------------------------------- */

/* @panic_handler (NOVAC_ABI.md §9.1): the function that __nova_panic calls
 * with the fields of its __nova_panic_info. Code generation defines
 * __nova_panic in this module; if the handler returns, it halts. */
static void check_panic_handler(nc_sema *sm, nc_fn_info *fn)
{
    nc_decl *d = fn->decl;
    if (sm->panic_handler) {
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E3042", "a module has at most one '@panic_handler'");
        nc_diag_note(NC_DIAG(sm), sm->panic_handler->decl->u.fn.name_span, "the first one is here");
        return;
    }
    static const nc_prim want[6] = {NC_PRIM_U8, NC_PRIM_USIZE, NC_PRIM_U8, NC_PRIM_USIZE, NC_PRIM_U32, NC_PRIM_U32};
    bool ok = fn->nparams == 6 && nc_ty_is_void(fn->ret);
    for (uint32_t i = 0; ok && i < 6; i++) {
        const nc_type *t = fn->params[i];
        if (i == 0 || i == 2) ok = nc_ty_is_ptr(t) && t->elem == nc_ty_prim(want[i]);
        else ok = t == nc_ty_prim(want[i]);
    }
    if (!ok) {
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E3042", "a '@panic_handler' has the wrong signature");
        nc_diag_help(NC_DIAG(sm), "write `void %s(const u8* msg, usize msg_len, const u8* file, usize file_len, u32 line, "
                                  "u32 column)`",
                     nc_sema_sym(sm, d->u.fn.name));
        return;
    }
    fn->panic_handler = true;
    sm->panic_handler = fn;
}

/* The @overflow just read (D-016): wrapping needs a controlled or kernel
 * module; `trap`, the default, is allowed anywhere. */
static bool overflow_policy(nc_sema *sm, nc_span span, bool inherited)
{
    int a = sm->attr_overflow;
    sm->attr_overflow = 0;
    if (a == 0) return inherited;
    if (a == 1 && sm->mode == NC_MODE_SAFE) {
        nc_diag_error(NC_DIAG(sm), span, "E6001", "`@overflow(wrap)` is not allowed in a safe module");
        nc_diag_help(NC_DIAG(sm), "use `+%%`, `-%%` and `*%%` for wrapping arithmetic, or a `@mode(controlled)` module");
        return false;
    }
    return a == 1;
}

/* An impl block's lifetime parameters followed by its method's (D-055). */
static const nc_generics *merge_generics(nc_sema *sm, const nc_generics *outer, const nc_generics *own)
{
    if (!outer || !outer->n) return own;
    if (!own->n) return outer;
    nc_generics *g = nc_arena_alloc(&sm->s->arena, sizeof *g);
    g->n = outer->n + own->n;
    g->params = nc_arena_alloc(&sm->s->arena, g->n * sizeof *g->params);
    memcpy(g->params, outer->params, outer->n * sizeof *g->params);
    memcpy(g->params + outer->n, own->params, own->n * sizeof *g->params);
    g->span = own->span;
    for (uint32_t i = 0; i < own->n; i++)
        for (uint32_t k = 0; k < outer->n; k++)
            if (own->params[i].kind == NC_GP_LIFETIME && own->params[i].name == outer->params[k].name)
                nc_diag_error(NC_DIAG(sm), own->params[i].span, "E3002", "lifetime '%s is already declared by the impl block",
                              nc_sema_sym(sm, own->params[i].name));
    return g;
}

/* Which parameters a result holding references may borrow from (NOVAC_MEMORY_MODEL.md
 * §5.1, D-055): those naming one of its lifetimes; for an elided one, the
 * `self` reference, or else the one parameter holding references (E5022). */
static void result_lifetimes(nc_sema *sm, nc_fn_info *fn, uint64_t ret_lts, bool ret_elided, const uint64_t *param_lts)
{
    nc_decl *d = fn->decl;
    fn->ret_borrows = nc_arena_alloc(&sm->s->arena, (fn->nparams ? fn->nparams : 1) * sizeof *fn->ret_borrows);
    memset(fn->ret_borrows, 0, (fn->nparams ? fn->nparams : 1) * sizeof *fn->ret_borrows);
    for (uint32_t i = 0; i < fn->nparams; i++)
        if (param_lts[i] & ret_lts) fn->ret_borrows[i] = true;
    if (!ret_elided) return;
    if (fn->self_kind == NC_SELF_SHARED || fn->self_kind == NC_SELF_EXCLUSIVE) {
        fn->ret_borrows[0] = true;
        return;
    }
    uint32_t nref = 0, which = 0;
    for (uint32_t i = 0; i < fn->nparams; i++)
        if (!nc_ty_is_error(fn->params[i]) && nc_ty_has_ref(fn->params[i])) {
            nref++;
            which = i;
        }
    if (nref == 1) {
        fn->ret_borrows[which] = true;
        return;
    }
    nc_diag_error(NC_DIAG(sm), d->u.fn.ret->span, "E5022",
                  "the lifetime of the returned reference cannot be inferred: '%s' has %u reference parameters",
                  nc_sema_sym(sm, d->u.fn.name), nref);
    if (!nref && nc_ty_is_slice(fn->ret) && fn->ret->pointee_const)
        nc_diag_help(NC_DIAG(sm), "a string literal lives for the whole program: `str<'static>` (or `slice<const T, 'static>`)");
    else
        nc_diag_help(NC_DIAG(sm), nref ? "name the lifetime it borrows from: `const T&'a f<'a>(const T&'a x, const T& y)`"
                                       : "return the value itself; a reference needs something to borrow from");
}

/* @format (D-066): the last parameter is a core.fmt.Args, which each call
 * builds from a format string and the arguments after it. */
static void check_format_fn(nc_sema *sm, nc_fn_info *fn)
{
    const nc_type *last = fn->nparams ? fn->params[fn->nparams - 1] : NULL;
    bool ok = last && nc_ty_is_struct(last) && nc_sema_is_fmt_args(sm, last);
    if (!ok) {
        nc_diag_error(NC_DIAG(sm), fn->decl->u.fn.name_span, "E3041",
                      "a '@format' function takes a `core.fmt.Args` as its last parameter");
        return;
    }
    fn->format = true;
}

static const char *interrupt_arch(const nc_sema *sm)
{
    const nc_target *t = sm->s->target ? sm->s->target : nc_target_host();
    if (strncmp(t->name, "x86_64", 6) == 0) return "x86_64";
    if (strncmp(t->name, "riscv64", 7) == 0) return "riscv64";
    return t->name;
}

/* @interrupt (F-603, NOVAC_ABI.md §6.1): the target's interrupt convention
 * and the signature it requires. */
static void check_interrupt(nc_sema *sm, nc_fn_info *fn, unsigned attrs)
{
    nc_decl *d = fn->decl;
    const nc_attr *a = NULL;
    for (uint32_t i = 0; i < d->nattrs; i++)
        if (strcmp(nc_sema_sym(sm, d->attrs[i].name), "interrupt") == 0) a = &d->attrs[i];
    const char *arch = interrupt_arch(sm);
    if (attrs & NC_ATTR_NAKED) {
        nc_diag_error(NC_DIAG(sm), a->span, "E3041", "a function cannot be both '@interrupt' and '@naked'");
        return;
    }
    const nc_expr *arg = a->nargs == 1 ? a->args[0].value : NULL;
    const char *level = arg && arg->kind == NC_E_NAME ? nc_sema_sym(sm, arg->u.name) : NULL;
    bool riscv = strcmp(arch, "riscv64") == 0;
    if (strcmp(arch, "x86_64") != 0 && !riscv) {
        nc_diag_error(NC_DIAG(sm), a->span, "E7040", "'@interrupt' is not available on target '%s'", arch);
        nc_diag_help(NC_DIAG(sm), "write the exception vectors in `asm` and `@naked` functions that call ordinary "
                                  "functions (NOVAC_ABI.md §6.1)");
        return;
    }
    if (riscv ? a->nargs > 1 || (a->nargs == 1 && (!level || (strcmp(level, "supervisor") != 0 &&
                                                              strcmp(level, "machine") != 0)))
              : a->has_parens) {
        nc_diag_error(NC_DIAG(sm), a->span, "E3041", riscv ? "'@interrupt' takes `supervisor` or `machine`, or no argument"
                                                           : "'@interrupt' takes no arguments on x86-64");
        return;
    }
    bool ok = nc_ty_is_void(fn->ret) || nc_ty_is_error(fn->ret);
    if (riscv) {
        ok = ok && fn->nparams == 0;
        if (!ok) {
            nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E7041",
                          "a RISC-V '@interrupt' handler takes no parameters and returns `void`");
            return;
        }
        fn->interrupt = level && strcmp(level, "supervisor") == 0 ? NC_INTR_RISCV_S : NC_INTR_RISCV_M;
        return;
    }
    const nc_type *frame = fn->nparams ? fn->params[0] : NULL;
    ok = ok && (fn->nparams == 1 || fn->nparams == 2) && frame && (nc_ty_is_ref(frame) || nc_ty_is_ptr(frame)) &&
         nc_ty_is_struct(frame->elem);
    if (ok && fn->nparams == 2)
        ok = fn->params[1]->kind == NC_TY_PRIM && fn->params[1]->prim == NC_PRIM_U64;
    if (!ok) {
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E7041",
                      "an x86-64 '@interrupt' handler is `void h(const Frame& f)` or `void h(const Frame& f, u64 error)`");
        nc_diag_help(NC_DIAG(sm), "`Frame` is a struct of the five words the CPU pushes: rip, cs, rflags, rsp, ss");
        return;
    }
    fn->interrupt = NC_INTR_X86;
}

static nc_fn_info *declare_function(nc_sema *sm, nc_decl *d)
{
    const char *name = nc_sema_sym(sm, d->u.fn.name);
    bool is_c = d->u.fn.has_extern;
    bool is_import = is_c && !d->u.fn.body;
    unsigned allowed = NC_ATTR_NORETURN | (is_import ? 0 : NC_ATTR_OVERFLOW | NC_ATTR_SECTION | NC_ATTR_USED) |
                       (is_import || d->u.fn.impl || d->u.fn.gen.n || d->u.fn.is_constexpr ? 0
                                                                                            : NC_ATTR_NAKED | NC_ATTR_INTERRUPT) |
                       (is_c || d->u.fn.impl ? 0 : NC_ATTR_FORMAT) |
                       (!is_c ? (d->u.fn.impl ? 0 : NC_ATTR_PANIC_HANDLER) : is_import ? NC_ATTR_LINK_NAME : NC_ATTR_EXPORT);
    sm->attr_overflow = 0;
    unsigned attrs = nc_sema_attrs(sm, d->attrs, d->nattrs, allowed);
    bool wrap = overflow_policy(sm, d->u.fn.name_span, sm->module_wrap);
    if (is_c && d->u.fn.extern_abi && strcmp(nc_sema_sym(sm, d->u.fn.extern_abi), "C") != 0) {
        nc_diag_error(NC_DIAG(sm), d->span, "E7034", "unsupported ABI \"%s\": only `extern \"C\"` exists",
                      nc_sema_sym(sm, d->u.fn.extern_abi));
        is_c = false;
    }
    if (d->u.fn.is_unsafe && sm->mode == NC_MODE_SAFE) {
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E6001", "`unsafe` functions are not allowed in a safe module");
        nc_diag_help(NC_DIAG(sm), "declare the module `@mode(controlled) module name;` (NOVAC_MEMORY_MODEL.md §2)");
    }
    bool gen_ok = nc_sema_check_generics(sm, &d->u.fn.gen, d->u.fn.impl ? "generic methods" : "generic functions", true);
    /* Type parameters (D-061): NC_TY_PARAM types for the generic function,
     * the type arguments for an instance. A method of a generic impl is
     * generic in the impl's parameters (D-065), followed by its own
     * (D-080). */
    const nc_type *const *targs = sm->pending_targs;
    sm->pending_targs = NULL;
    uint32_t own = 0;
    for (uint32_t i = 0; i < d->u.fn.gen.n; i++) own += d->u.fn.gen.params[i].kind != NC_GP_LIFETIME;
    /* Invalid: the parameters stand for the error type, so that their uses
     * are not reported again. */
    bool tp_error = own && !gen_ok;
    uint32_t impl_ntp = d->u.fn.impl ? sm->impl_ntp : 0;
    uint32_t ntp = impl_ntp + own;
    nc_sym *tnames = NULL;
    const nc_type **tps = NULL;
    if (ntp) {
        tnames = nc_arena_alloc(&sm->s->arena, ntp * sizeof *tnames);
        tps = nc_arena_alloc(&sm->s->arena, ntp * sizeof *tps);
        for (uint32_t i = 0; i < impl_ntp; i++) {
            tnames[i] = sm->impl_tnames[i];
            tps[i] = targs ? targs[i] : sm->impl_tps[i];
        }
        uint32_t k = impl_ntp;
        for (uint32_t i = 0; i < d->u.fn.gen.n; i++) {
            const nc_generic_param *gp = &d->u.fn.gen.params[i];
            if (gp->kind == NC_GP_LIFETIME) continue;
            tnames[k] = gp->name;
            tps[k] = tp_error ? nc_ty_error() : targs ? targs[k] : nc_sema_new_param(sm, gp);
            k++;
        }
        if (is_c && own && !tp_error) {
            nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E4104", "a C function cannot be generic");
            nc_diag_help(NC_DIAG(sm), "export a non-generic wrapper that calls an instance");
        }
    }
    const nc_sym *outer_tn = sm->tp_names;
    const nc_type *const *outer_tt = sm->tp_types;
    uint32_t outer_ntp = sm->ntp;
    if (ntp) {
        sm->tp_names = tnames;
        sm->tp_types = tps;
        sm->ntp = ntp;
    }
    if (d->u.fn.variadic && !is_import) {
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E7035",
                      "only C functions declared with `extern \"C\"` can be variadic; NovaC cannot define one");
        nc_diag_help(NC_DIAG(sm), "pass a pointer and a count, or a slice once they exist (Phase 6)");
    }
    /* An interface (.nci) declares what another object defines (D-064). */
    if (!d->u.fn.body && !d->u.fn.has_extern && !sm->declaring_sig && !sm->m->is_interface)
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E9001",
                      "function declarations without a body are not implemented in this version (Phase 4)");

    nc_fn_info *fn = nc_arena_alloc(&sm->s->arena, sizeof *fn);
    fn->decl = d;
    fn->home = sm;
    fn->module = &sm->path;
    fn->owner = d->u.fn.impl ? sm->self_type : NULL;
    if (fn->owner && fn->owner->kind != NC_TY_PARAM) fn->owner_code = nc_sema_type_code(sm, fn->owner);
    fn->is_c = is_c;
    fn->is_import = is_c && is_import;
    fn->overflow_wrap = wrap;
    fn->variadic = d->u.fn.variadic && fn->is_import;
    fn->ntparams = ntp;
    fn->tnames = tnames;
    fn->targs = tps;
    fn->is_generic = ntp && !targs && !tp_error;
    fn->in_generic_impl = impl_ntp > 0;
    fn->nown = own;
    fn->self_lts = sm->self_lts;
    fn->self_elided = sm->self_elided;
    if (fn->is_generic) fn->pristine = nc_ast_clone_decl(&sm->s->arena, d);
    fn->analysis_only = fn->is_generic || (fn->owner && fn->owner->kind == NC_TY_PARAM);
    if (is_c) {
        nc_sym sym = attrs & NC_ATTR_LINK_NAME ? nc_sema_attr_string(sm, d->attrs, d->nattrs, "link_name")
                     : attrs & NC_ATTR_EXPORT  ? nc_sema_attr_string(sm, d->attrs, d->nattrs, "export")
                                               : 0;
        fn->symbol = sym ? sym : d->u.fn.name;
    }
    fn->lifetimes = merge_generics(sm, sm->self_type ? sm->impl_gen : NULL, &d->u.fn.gen);
    const nc_generics *outer_lts = sm->lt_scope;
    sm->lt_scope = fn->lifetimes;
    bool c;
    sm->allow_ref = true; /* so may a result, borrowing from the one reference parameter (D-054) */
    sm->lt_used = 0;
    sm->lt_elided = false;
    fn->ret = nc_sema_value_type(sm, d->u.fn.ret, &c, true, "a return value");
    uint64_t ret_lts = sm->lt_used;
    bool ret_elided = sm->lt_elided;
    sm->allow_ref = false;
    uint64_t *param_lts = nc_xcalloc(d->u.fn.nparams ? d->u.fn.nparams : 1, sizeof *param_lts);
    fn->nparams = d->u.fn.nparams;
    fn->params = nc_arena_alloc(&sm->s->arena, (fn->nparams ? fn->nparams : 1) * sizeof *fn->params);
    fn->param_const = nc_arena_alloc(&sm->s->arena, (fn->nparams ? fn->nparams : 1) * sizeof *fn->param_const);
    for (uint32_t i = 0; i < fn->nparams; i++) {
        nc_param *p = &d->u.fn.params[i];
        sm->allow_ref = true; /* a parameter may be a reference */
        sm->lt_used = 0;
        const nc_type *t = nc_sema_resolve_type(sm, p->type, &fn->param_const[i]);
        param_lts[i] = sm->lt_used;
        sm->allow_ref = false;
        if (p->is_self) {
            /* The receiver: first, of type Self, const Self& or Self& (NOVAC_TYPE_SYSTEM.md §6). */
            const nc_type *owner = fn->owner;
            nc_self_kind k = NC_SELF_NONE;
            if (owner && t == owner) k = NC_SELF_VALUE;
            else if (owner && nc_ty_is_ref(t) && t->elem == owner) k = t->pointee_const ? NC_SELF_SHARED : NC_SELF_EXCLUSIVE;
            if (!owner) {
                nc_diag_error(NC_DIAG(sm), p->span, "E4091", "only a method in an impl block has a `self` parameter");
                t = nc_ty_error();
            } else if (i != 0) {
                nc_diag_error(NC_DIAG(sm), p->span, "E4091", "`self` must be the first parameter");
                t = nc_ty_error();
            } else if (k == NC_SELF_NONE && !nc_ty_is_error(t)) {
                nc_diag_error(NC_DIAG(sm), p->span, "E4091", "`self` must have type `Self`, `const Self&` or `Self&`, not '%s'",
                              nc_type_name(t));
                t = nc_ty_error();
            } else {
                fn->self_kind = k;
            }
        } else if (nc_ty_is_void(t)) {
            nc_diag_error(NC_DIAG(sm), p->span, "E4005", "parameter '%s' cannot have type 'void'", nc_sema_sym(sm, p->name));
            t = nc_ty_error();
        } else if (!nc_ty_is_error(t) && !nc_sema_complete(sm, t, p->type->span)) {
            t = nc_ty_error();
        }
        fn->params[i] = t;
    }
    if (is_c) {
        char what[160];
        for (uint32_t i = 0; i < fn->nparams; i++) {
            snprintf(what, sizeof what, "parameter '%s' of '%s'", nc_sema_sym(sm, d->u.fn.params[i].name), name);
            nc_sema_check_ffi(sm, fn->params[i], d->u.fn.params[i].span, what);
        }
        snprintf(what, sizeof what, "the result of '%s'", name);
        nc_sema_check_ffi(sm, fn->ret, d->u.fn.ret->span, what);
    }
    sm->lt_scope = outer_lts;
    sm->tp_names = outer_tn;
    sm->tp_types = outer_tt;
    sm->ntp = outer_ntp;
    /* An instance whose type arguments hold references (D-082): its result
     * may borrow from every parameter holding references, whatever the
     * generic signature says, since the references came in through T. */
    bool ref_targs = false;
    for (uint32_t i = 0; targs && i < ntp; i++) ref_targs |= !nc_ty_is_error(tps[i]) && nc_ty_has_ref(tps[i]);
    if (!nc_ty_is_error(fn->ret) && nc_ty_has_ref(fn->ret)) {
        if (ref_targs) {
            fn->ret_borrows = nc_arena_alloc(&sm->s->arena, (fn->nparams ? fn->nparams : 1) * sizeof *fn->ret_borrows);
            for (uint32_t i = 0; i < fn->nparams; i++) fn->ret_borrows[i] = !nc_ty_is_error(fn->params[i]) && nc_ty_has_ref(fn->params[i]);
        } else {
            result_lifetimes(sm, fn, ret_lts, ret_elided, param_lts);
        }
    }
    free(param_lts);
    if (attrs & NC_ATTR_PANIC_HANDLER) check_panic_handler(sm, fn);
    if (attrs & NC_ATTR_FORMAT) check_format_fn(sm, fn);
    if (attrs & NC_ATTR_SECTION) fn->section = nc_sema_attr_string(sm, d->attrs, d->nattrs, "section");
    fn->used = attrs & NC_ATTR_USED;
    fn->naked = attrs & NC_ATTR_NAKED;
    if (attrs & NC_ATTR_INTERRUPT) check_interrupt(sm, fn, attrs);
    if (attrs & NC_ATTR_NORETURN) {
        if (!nc_ty_is_void(fn->ret) && !nc_ty_is_error(fn->ret))
            nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E3041", "a '@noreturn' function must have result type 'void'");
        else fn->noreturn = true;
    }
    if (sm->no_register) {
        /* an instance or an interface method's signature */
    } else if (fn->owner) {
        nc_vec_push(&sm->methods, fn); /* found through the type, not by name */
    } else {
        nc_vec_push(&sm->fns, fn);
    }
    d->u.fn.info = fn;
    d->sema = fn;
    if (fn->is_generic && !impl_ntp) /* what the bounds promise, as methods of the parameters (declare_impl: the impl's) */
        for (uint32_t i = 0; i < ntp; i++)
            for (uint32_t b = 0; b < tps[i]->nbounds; b++) nc_sema_declare_bound_methods(sm, tps[i], tps[i]->bounds[b]);
    return fn;
}

nc_fn_info *nc_sema_declare_fn(nc_sema *sm, nc_decl *d) { return declare_function(sm, d); }

/* The body of a @naked function (F-606): `asm` statements without
 * operands, possibly inside `unsafe` blocks. There is no frame, so nothing
 * else (not even reading a parameter) can be compiled. */
static bool naked_body_ok(nc_sema *sm, const nc_stmt *s)
{
    switch (s->kind) {
    case NC_S_ASM:
        if (s->u.asm_->noutputs || s->u.asm_->ninputs) {
            nc_diag_error(NC_DIAG(sm), s->span, "E6006", "an `asm` statement in a '@naked' function cannot have operands");
            nc_diag_help(NC_DIAG(sm), "the arguments are in the registers the calling convention assigns them");
            return false;
        }
        return true;
    case NC_S_UNSAFE: return naked_body_ok(sm, s->u.unsafe_body);
    case NC_S_BLOCK: {
        bool ok = true;
        for (uint32_t i = 0; i < s->u.block.count; i++) ok = naked_body_ok(sm, s->u.block.stmts[i]) && ok;
        return ok;
    }
    default:
        nc_diag_error(NC_DIAG(sm), s->span, "E6006", "a '@naked' function can contain only `asm` statements");
        return false;
    }
}

static void check_function(nc_sema *sm, nc_fn_info *fn)
{
    nc_decl *d = fn->decl;
    if (fn->check_state) return; /* checked already, on demand (D-059) */
    fn->check_state = 1;
    unsigned errors = sm->s->diag.errors;
    sm->cur_fn = fn;
    sm->self_type = fn->owner;
    sm->lt_scope = fn->lifetimes;
    sm->tp_names = fn->tnames;
    sm->tp_types = fn->targs;
    sm->ntp = fn->ntparams;
    nc_scope_push(sm);
    for (uint32_t i = 0; i < d->u.fn.nparams; i++) {
        nc_param *p = &d->u.fn.params[i];
        /* `self` is a keyword, so its scope entry cannot clash with a user name. */
        nc_sym name = p->is_self ? nc_intern_cstr(&sm->s->strtab, "self") : p->name;
        p->var = nc_scope_declare(sm, name, fn->params[i], fn->param_const[i], p->span);
    }
    /* Parameters and the body's outermost block share one scope, as in C. */
    bool term = false;
    nc_stmt *body = d->u.fn.body;
    /* A @naked body is assembly only, which is unsafe by nature: its `asm`
     * statements need no `unsafe` block. It never falls off its end. */
    if (fn->naked) {
        naked_body_ok(sm, body);
        sm->unsafe_depth++;
    }
    for (uint32_t i = 0; i < body->u.block.count; i++)
        if (nc_check_stmt(sm, body->u.block.stmts[i])) term = true;
    if (fn->naked) {
        sm->unsafe_depth--;
        term = true;
    }
    if (!term && fn->noreturn)
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E4061", "'@noreturn' function '%s' can reach its end",
                      nc_sema_sym(sm, d->u.fn.name));
    if (!term && !nc_ty_is_void(fn->ret) && !nc_ty_is_error(fn->ret)) {
        nc_diag_error(NC_DIAG(sm), d->u.fn.name_span, "E4060",
                      "function '%s' does not return a value on every path", nc_sema_sym(sm, d->u.fn.name));
        nc_diag_help(NC_DIAG(sm), "add a `return` of type '%s' at the end of the function", nc_type_name(fn->ret));
    }
    nc_scope_pop(sm);
    sm->cur_fn = NULL;
    sm->self_type = NULL;
    sm->lt_scope = NULL;
    sm->tp_names = NULL;
    sm->tp_types = NULL;
    sm->ntp = 0;
    fn->check_state = 2;
    if (fn->is_generic && sm->s->diag.errors != errors) fn->body_failed = true;
    /* A generic constexpr function is validated per instance (D-061). */
    if (d->u.fn.is_constexpr && !fn->is_generic) fn->const_ok = nc_constfn_validate(sm, fn);
}

static void check_isolated(nc_sema *sm, nc_fn_info *fn);

bool nc_sema_ready_constfn(nc_sema *sm, nc_fn_info *fn)
{
    if (!fn->decl->u.fn.is_constexpr || !fn->decl->u.fn.body || fn->check_state == 1) return false;
    if (fn->check_state == 0) check_isolated(sm, fn);
    return fn->const_ok;
}

/* Checks fn's body from inside another body or a declaration: with a clean
 * state, giving the caller its own back afterwards. */
static void check_isolated(nc_sema *sm, nc_fn_info *fn)
{
    {
        nc_sema saved = *sm;
        memset(&sm->scope, 0, sizeof sm->scope);
        memset(&sm->marks, 0, sizeof sm->marks);
        memset(&sm->loops, 0, sizeof sm->loops);
        sm->fallthrough_ok = false;
        sm->unsafe_depth = 0;
        sm->in_defer = false;
        sm->defer_loop_base = 0;
        sm->allow_ref = false;
        sm->lt_used = 0;
        sm->lt_elided = false;
        sm->lt_in_field = false;
        sm->impl_gen = NULL;
        sm->self_lts = 0;
        sm->self_elided = false;
        check_function(sm, fn);
        nc_vec_free(&sm->scope);
        nc_vec_free(&sm->marks);
        nc_vec_free(&sm->loops);
        nc_sema now = *sm;
        *sm = saved;
        sm->fns = now.fns;
        sm->methods = now.methods;
        sm->msyms = now.msyms;
        sm->list_elems = now.list_elems;
        sm->panic_handler = now.panic_handler;
        sm->instances = now.instances;
        sm->inst_decls = now.inst_decls;
    }
}

static void check_instance_bodies(nc_sema *sm);

void nc_sema_check_instances(nc_sema *sm)
{
    for (bool again = true; again;) {
        again = false;
        check_instance_bodies(sm);
        /* The destructor of each instance of a generic type whose generic
         * impl has one (D-065); instantiating it may create more instances. */
        for (unsigned m = 0; m < sm->s->nsemas; m++) {
            nc_sema *mod = sm->s->semas[m];
            for (size_t i = 0; i < mod->msyms.len; i++) {
                if (mod->msyms.data[i].kind != NC_MSYM_AGGREGATE) continue;
                nc_aggregate *g = mod->msyms.data[i].info;
                if (!g || !g->is_generic || !g->destructor) continue;
                for (size_t k = 0; k < g->instances.len; k++) {
                    nc_aggregate *a = g->instances.data[k];
                    if (a->drop_done || nc_ty_has_param(a->type)) continue;
                    a->drop_done = true;
                    a->destructor = nc_sema_impl_method(sm, g->destructor, a->type, a->span);
                    again = true;
                }
            }
        }
    }
}

static void check_instance_bodies(nc_sema *sm)
{
    for (size_t i = 0; i < sm->instances.len; i++) {
        nc_fn_info *f = sm->instances.data[i];
        if (f->check_state) continue;
        /* A generic body with errors has reported them once; its
         * instances would repeat each one. */
        if (f->generic && f->generic->body_failed) {
            f->check_state = 2;
            continue;
        }
        unsigned errors = sm->s->diag.errors;
        check_isolated(f->home, f); /* in its own module's names (D-063) */
        if (sm->s->diag.errors != errors)
            nc_diag_note(NC_DIAG(sm), f->inst_site, "in the instance '%s' requested here", f->inst_name);
    }
    /* Every instance of a generic aggregate is laid out, even one that is
     * only named behind a pointer: code generation and --emit=c-header
     * need its fields. Completing one may create more, so repeat. */
    for (bool more = true; more;) {
        more = false;
        for (size_t i = 0; i < sm->msyms.len; i++) {
            if (sm->msyms.data[i].kind != NC_MSYM_AGGREGATE) continue;
            nc_aggregate *g = sm->msyms.data[i].info;
            if (!g->is_generic) continue;
            for (size_t k = 0; k < g->instances.len; k++) {
                nc_aggregate *a = g->instances.data[k];
                if (a->state == NC_LAYOUT_NONE && !nc_ty_has_param(a->type)) {
                    nc_sema_complete(sm, a->type, a->span);
                    more = true;
                }
            }
        }
    }
}

/* A method of an `impl I for T` in `home`: as visible as a public interface
 * I of any module that T implements and that declares the method. */
static bool via_public_iface(const nc_sema *sm, const nc_fn_info *f)
{
    const nc_decl *impl = f->decl->u.fn.impl;
    if (!impl || impl->kind != NC_D_IMPL || !impl->u.impl.iface) return false;
    for (unsigned k = 0; k < sm->s->nsemas; k++) {
        const nc_sema *mod = sm->s->semas[k];
        for (size_t i = 0; i < mod->msyms.len; i++) {
            if (mod->msyms.data[i].kind != NC_MSYM_IFACE) continue;
            const nc_iface *ifc = mod->msyms.data[i].info;
            if (!ifc || !ifc->decl || !ifc->decl->is_public) continue;
            bool has = false;
            for (uint32_t m = 0; m < ifc->decl->u.iface.nitems && !has; m++)
                has = ifc->decl->u.iface.items[m]->u.fn.name == f->decl->u.fn.name;
            for (size_t t = 0; has && t < ifc->impls.len; t++)
                if (ifc->impls.data[t] == f->owner) return true;
        }
    }
    return false;
}

static nc_fn_info *find_concrete_method(nc_sema *sm, const nc_type *owner, nc_sym name);

static bool method_visible(nc_sema *sm, const nc_fn_info *f)
{
    if (f->home == sm) return true;
    /* In an instance, the methods called are those its bounds promise,
     * which the generic's definition checked. */
    bool in_instance = sm->cur_fn && sm->cur_fn->generic;
    return f->decl->is_public || in_instance || via_public_iface(sm, f);
}

nc_fn_info *nc_sema_find_method(nc_sema *sm, const nc_type *owner, nc_sym name)
{
    return nc_sema_find_method_at(sm, owner, name, NC_NO_SPAN);
}

/* The method `name` of a generic impl of the generic type `g` (D-065). */
static nc_fn_info *generic_method_named(nc_sema *sm, const nc_aggregate *g, nc_sym name)
{
    for (unsigned k = 0; k < sm->s->nsemas; k++) {
        nc_sema *mod = sm->s->semas[k];
        for (size_t i = 0; i < mod->methods.len; i++) {
            nc_fn_info *f = mod->methods.data[i];
            if (f->in_generic_impl && f->is_generic && f->decl->u.fn.name == name && f->owner->agg->generic == g) return f;
        }
    }
    return NULL;
}

nc_fn_info *nc_sema_find_method_at(nc_sema *sm, const nc_type *owner, nc_sym name, nc_span site)
{
    nc_fn_info *f = find_concrete_method(sm, owner, name);
    if (f || !(nc_ty_is_struct(owner) || nc_ty_is_union(owner)) || !owner->agg->generic) return f;
    /* A method of `impl<T> Name<T>`, instantiated for this Name (D-065). */
    nc_fn_info *g = generic_method_named(sm, owner->agg->generic, name);
    return g && method_visible(sm, g) ? nc_sema_impl_method(sm, g, owner, site) : NULL;
}

static nc_fn_info *find_concrete_method(nc_sema *sm, const nc_type *owner, nc_sym name)
{
    for (size_t i = 0; i < sm->methods.len; i++)
        if (sm->methods.data[i]->owner == owner && sm->methods.data[i]->decl->u.fn.name == name) return sm->methods.data[i];
    /* A type of another module has its methods there (D-063). */
    for (unsigned k = 0; k < sm->s->nsemas; k++) {
        nc_sema *other = sm->s->semas[k];
        if (other == sm) continue;
        for (size_t i = 0; i < other->methods.len; i++) {
            nc_fn_info *f = other->methods.data[i];
            /* In an instance, the methods called are those its bounds
             * promise, which the generic's definition checked. */
            bool in_instance = sm->cur_fn && sm->cur_fn->generic;
            if (f->owner == owner && f->decl->u.fn.name == name &&
                (f->decl->is_public || in_instance || via_public_iface(sm, f)))
                return f;
        }
    }
    return NULL;
}

/* `void drop(Self& self)`: T's destructor (NOVAC_TYPE_SYSTEM.md §6). A
 * struct may have one; it is called through drop elaboration, never by
 * name (E5030). */
static void declare_destructor(nc_sema *sm, const nc_type *t, nc_fn_info *fn)
{
    nc_span span = fn->decl->u.fn.name_span;
    if (!nc_ty_is_struct(t)) {
        nc_diag_error(NC_DIAG(sm), span, "E4094", "only a struct can have a destructor, not '%s'", nc_type_name(t));
        return;
    }
    if (fn->self_kind != NC_SELF_EXCLUSIVE || fn->nparams != 1 || !nc_ty_is_void(fn->ret) || fn->noreturn) {
        nc_diag_error(NC_DIAG(sm), span, "E4094", "a destructor must be declared `void drop(Self& self)`");
        return;
    }
    t->agg->destructor = fn;
}

/* impl T { ... }: declares T's methods and associated functions. */
typedef NC_VEC(nc_fn_info *) fn_vec;

static void declare_impl(nc_sema *sm, nc_decl *d, fn_vec *to_check)
{
    nc_sema_attrs(sm, d->attrs, d->nattrs, 0);
    nc_iface *ifc = NULL;
    if (d->u.impl.iface) {
        const nc_type_expr *ite = d->u.impl.iface;
        if (ite->kind != NC_TE_PATH || ite->u.path.nargs) {
            nc_diag_error(NC_DIAG(sm), ite->span, "E4104", "`impl I for T` needs an interface name for I");
            return;
        }
        ifc = nc_sema_bound(sm, &ite->u.path.path);
        if (!ifc) return;
        if (ifc->is_copy || ifc->is_integer || ifc->is_send || ifc->is_sync || ifc->is_owned || ifc->is_format) {
            nc_diag_error(NC_DIAG(sm), ite->span, "E4104", "'%s' is implemented by the compiler, not by an impl block (D-014, D-069)",
                          ifc->display);
            if (ifc->is_send || ifc->is_sync)
                nc_diag_help(NC_DIAG(sm), "a type that is thread-safe by construction asserts it with `@unsafe_impl(%s)` "
                                          "on its declaration (D-071)", ifc->display);
            return;
        }
    }
    if (!nc_sema_check_generics(sm, &d->u.impl.gen, "generic impl blocks", true)) return;
    /* `impl<T: B> Name<T>` (D-065): the type parameters, in scope for the
     * target and every method. */
    uint32_t ntp = 0;
    for (uint32_t i = 0; i < d->u.impl.gen.n; i++) ntp += d->u.impl.gen.params[i].kind != NC_GP_LIFETIME;
    nc_sym *tnames = NULL;
    const nc_type **tps = NULL;
    if (ntp) {
        tnames = nc_arena_alloc(&sm->s->arena, ntp * sizeof *tnames);
        tps = nc_arena_alloc(&sm->s->arena, ntp * sizeof *tps);
        uint32_t k = 0;
        for (uint32_t i = 0; i < d->u.impl.gen.n; i++) {
            const nc_generic_param *gp = &d->u.impl.gen.params[i];
            if (gp->kind == NC_GP_LIFETIME) continue;
            tnames[k] = gp->name;
            tps[k++] = nc_sema_new_param(sm, gp);
        }
        sm->tp_names = tnames;
        sm->tp_types = tps;
        sm->ntp = ntp;
    }
    bool c;
    sm->lt_scope = &d->u.impl.gen;
    sm->lt_used = 0;
    sm->lt_elided = false;
    const nc_type *t = nc_sema_resolve_type(sm, d->u.impl.target, &c);
    sm->lt_scope = NULL;
    uint64_t self_lts = sm->lt_used;
    bool self_elided = sm->lt_elided;
    sm->tp_names = NULL;
    sm->tp_types = NULL;
    sm->ntp = 0;
    if (nc_ty_is_error(t)) return;
    if (ntp) {
        /* The target is an instance of a generic type naming every type
         * parameter: `Name<T, U>`, `Name<U, T>`, `Name<T, i32>`,
         * `Name<Box<T>>` (D-081). It is matched against each instance. */
        if (!(nc_ty_is_struct(t) || nc_ty_is_union(t)) || !t->agg->generic) {
            nc_diag_error(NC_DIAG(sm), d->u.impl.target->span, "E4104",
                          "a generic impl block must be for an instance of a generic type, not '%s'", nc_type_name(t));
            nc_diag_help(NC_DIAG(sm), "every type parameter must appear in the target, as in `impl<T> Name<T>`");
            return;
        }
        const nc_type **bound = nc_xcalloc(ntp, sizeof *bound);
        nc_sema_match_target(sm, t, t, tps, ntp, bound);
        for (uint32_t i = 0; i < ntp; i++)
            if (!bound[i]) {
                nc_diag_error(NC_DIAG(sm), d->u.impl.target->span, "E4104",
                              "the type parameter '%s' does not appear in the impl's target '%s'", nc_sema_sym(sm, tnames[i]),
                              nc_type_name(t));
                free(bound);
                return;
            }
        free(bound);
        if (t->agg->home != sm) {
            nc_diag_error(NC_DIAG(sm), d->u.impl.target->span, "E4093",
                          "methods can only be given to a struct, union or enum declared in this module, not '%s'",
                          nc_type_name(t));
            return;
        }
        for (uint32_t i = 0; i < ntp; i++)
            for (uint32_t b = 0; b < tps[i]->nbounds; b++) nc_sema_declare_bound_methods(sm, tps[i], tps[i]->bounds[b]);
    }
    /* A built-in type (a primitive, str or slice, a raw pointer) may
     * implement an interface in the module that declares the interface,
     * so that each pair has one impl (D-090). */
    bool builtin_target = ifc && ifc->home == sm && !ntp &&
                          (t->kind == NC_TY_PRIM || nc_ty_is_slice(t) || nc_ty_is_ptr(t)) && !nc_ty_is_void(t);
    if (!nc_ty_is_struct(t) && !nc_ty_is_union(t) && !nc_ty_is_enum(t) && !builtin_target) {
        nc_diag_error(NC_DIAG(sm), d->u.impl.target->span, "E4093",
                      "methods can only be given to a struct, union or enum declared in this module, not '%s'",
                      nc_type_name(t));
        if (ifc && (t->kind == NC_TY_PRIM || nc_ty_is_slice(t) || nc_ty_is_ptr(t)))
            nc_diag_help(NC_DIAG(sm), "a built-in type can implement '%s' only in the module that declares it (D-090)",
                         ifc->display);
        return;
    }
    if (t == sm->s->c_void) {
        nc_diag_error(NC_DIAG(sm), d->u.impl.target->span, "E4093", "'c_void' is not declared in this module");
        return;
    }
    sm->self_type = t;
    sm->impl_gen = &d->u.impl.gen;
    sm->self_lts = self_lts;
    sm->self_elided = self_elided;
    sm->impl_tnames = tnames;
    sm->impl_tps = tps;
    sm->impl_ntp = ntp;
    for (uint32_t i = 0; i < d->u.impl.nitems; i++) {
        nc_decl *m = d->u.impl.items[i];
        if (m->u.fn.has_extern) {
            nc_diag_error(NC_DIAG(sm), m->u.fn.name_span, "E9001",
                          "extern \"C\" methods are not implemented in this version; declare a free function");
            continue;
        }
        /* Also one of every instance's: a generic impl's (D-065). */
        nc_fn_info *prev = find_concrete_method(sm, t, m->u.fn.name);
        if (!prev && (nc_ty_is_struct(t) || nc_ty_is_union(t)) && t->agg->generic)
            prev = generic_method_named(sm, t->agg->generic, m->u.fn.name);
        if (prev) {
            nc_diag_error(NC_DIAG(sm), m->u.fn.name_span, "E3002", "'%s' already has a method named '%s'", nc_type_name(t),
                          nc_sema_sym(sm, m->u.fn.name));
            nc_diag_note(NC_DIAG(sm), prev->decl->u.fn.name_span, "previous definition is here");
            continue;
        }
        nc_fn_info *fn = declare_function(sm, m);
        if (strcmp(nc_sema_sym(sm, m->u.fn.name), "drop") == 0) {
            declare_destructor(sm, t, fn);
            /* Every instance of the type has one: an instance of it (D-065).
             * So it must be the impl for every instance (D-081). */
            bool all = ntp && t->agg && ntp == t->agg->ntparams;
            for (uint32_t k = 0; all && k < ntp; k++) {
                all = t->agg->targs[k] == tps[k];
                /* Bounds the type itself requires restrict no instance. */
                const nc_type *own = t->agg->generic->targs[k];
                for (uint32_t b = 0; all && b < tps[k]->nbounds; b++) {
                    bool has = false;
                    for (uint32_t j = 0; j < own->nbounds && !has; j++) has = own->bounds[j] == tps[k]->bounds[b];
                    all = has;
                }
            }
            if (ntp && t->agg->destructor == fn && !all) {
                nc_diag_error(NC_DIAG(sm), m->u.fn.name_span, "E4094",
                              "a generic type's destructor must be in an impl for all of its instances, `impl<T> %s<T>`, "
                              "with no bounds beyond the type's own", nc_sema_sym(sm, t->agg->name));
                t->agg->destructor = NULL;
            } else if (ntp && t->agg->destructor == fn) {
                t->agg->generic->destructor = fn;
            }
        }
        if (m->u.fn.body) nc_vec_push(to_check, fn);
    }
    sm->impl_tnames = NULL;
    sm->impl_tps = NULL;
    sm->impl_ntp = 0;
    sm->self_type = NULL;
    sm->impl_gen = NULL;
    sm->self_lts = 0;
    sm->self_elided = false;
    if (ifc) nc_sema_check_iface_impl(sm, ifc, t, d);
}

/* Unmangled symbols (extern "C" functions, @export statics) must be unique
 * and must not use the implementation's reserved prefixes. */
/* A union's fields are Copy: nothing could tell which one to destroy or
 * move (D-014). Checked once every destructor is known. */
static void check_union_fields(nc_sema *sm)
{
    for (size_t i = 0; i < sm->msyms.len; i++) {
        nc_module_sym *ms = &sm->msyms.data[i];
        if (ms->kind != NC_MSYM_AGGREGATE || !ms->info) continue;
        const nc_aggregate *agg = ms->info;
        if (!agg->is_union || agg->state != NC_LAYOUT_DONE) continue;
        for (uint32_t k = 0; k < agg->nfields; k++)
            if (!nc_ty_is_copy(agg->fields[k].type))
                nc_diag_error(NC_DIAG(sm), agg->fields[k].span, "E4095",
                              "union field '%s' has type '%s', which is not Copy; a union cannot own a value that moves",
                              nc_sema_sym(sm, agg->fields[k].name), nc_type_name(agg->fields[k].type));
    }
}

static void check_symbols(nc_sema *sm)
{
    NC_VEC(nc_sym) syms = {0};
    NC_VEC(nc_span) spans = {0};
    /* A NovaC `main` gets a C `main` wrapper (NOVAC_ABI.md §7). */
    nc_fn_info *main_fn = nc_sema_find_fn(sm, nc_intern_cstr(&sm->s->strtab, "main"));
    if (main_fn && !main_fn->is_c) {
        nc_vec_push(&syms, nc_intern_cstr(&sm->s->strtab, "main"));
        nc_vec_push(&spans, main_fn->decl->u.fn.name_span);
    }
    for (size_t i = 0; i < sm->msyms.len; i++) {
        nc_module_sym *ms = &sm->msyms.data[i];
        nc_sym sym = 0;
        nc_span span = NC_NO_SPAN;
        if (ms->kind == NC_MSYM_FN && ms->info && ((nc_fn_info *)ms->info)->is_c) {
            sym = ((nc_fn_info *)ms->info)->symbol;
            span = ms->decl->u.fn.name_span;
        } else if (ms->kind == NC_MSYM_STATIC && ((nc_static_info *)ms->info)->export_symbol) {
            sym = ((nc_static_info *)ms->info)->export_symbol;
            span = ms->decl->u.var.name_span;
        } else if (ms->kind == NC_MSYM_STATIC && ((nc_static_info *)ms->info)->is_import) {
            sym = ((nc_static_info *)ms->info)->symbol;
            span = ms->decl->u.var.name_span;
        }
        if (!sym) continue;
        const char *str = nc_sema_sym(sm, sym);
        /* The standard library may bind the implementation's own symbols:
         * LibNovaC's __novac_errno_location, main's __novac_argv (D-090). */
        const char *root = sm->path.count ? nc_sema_sym(sm, sm->path.parts[0]) : "";
        bool lib = strcmp(root, "core") == 0 || strcmp(root, "alloc") == 0 || strcmp(root, "std") == 0;
        if ((strncmp(str, "__nova", 6) == 0 && !lib) || strncmp(str, "_NC", 3) == 0) {
            nc_diag_error(NC_DIAG(sm), span, "E3020", "the symbol '%s' is reserved for the implementation", str);
            continue;
        }
        bool dup = false;
        for (size_t k = 0; k < syms.len && !dup; k++)
            if (syms.data[k] == sym) {
                nc_diag_error(NC_DIAG(sm), span, "E3002", "the symbol '%s' is defined twice", str);
                nc_diag_note(NC_DIAG(sm), spans.data[k], "it is first defined here");
                dup = true;
            }
        if (dup) continue;
        nc_vec_push(&syms, sym);
        nc_vec_push(&spans, span);
    }
    nc_vec_free(&syms);
    nc_vec_free(&spans);
}

/* The module path: declared, or the file stem (NOVAC_SPEC.md §3). */
static void module_path(nc_sema *sm)
{
    if (sm->m->has_module_decl) {
        sm->path = sm->m->name;
        return;
    }
    const char *path = nc_source_get(&sm->s->sources, sm->m->file)->name;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    const char *dot = strrchr(base, '.');
    size_t len = dot ? (size_t)(dot - base) : strlen(base);
    sm->path.count = 1;
    sm->path.parts = nc_arena_alloc(&sm->s->arena, sizeof *sm->path.parts);
    sm->path.parts[0] = nc_intern(&sm->s->strtab, base, len);
    sm->path.span = NC_NO_SPAN;
}

bool nc_sema_check(nc_session *s, nc_module_ast *m)
{
    nc_sema *sm = nc_xcalloc(1, sizeof *sm);
    sm->s = s;
    sm->m = m;
    if (!m->nsource_decls) m->nsource_decls = m->ndecls;
    nc_sema_register(sm);
    unsigned errors_before = s->diag.errors;
    void *outer_unit = s->unit;
    s->unit = sm;
    module_path(sm);

    sm->attr_overflow = 0;
    nc_sema_attrs(sm, m->attrs, m->nattrs, NC_ATTR_MODE | NC_ATTR_OVERFLOW);
    sm->module_wrap = overflow_policy(sm, m->name.span, false);
    if ((unsigned)sm->mode > s->max_mode) {
        static const char *const names[] = {"safe", "controlled", "kernel"};
        nc_diag_error(&s->diag, m->name.span, "E6004", "module mode '%s' exceeds the limit --max-mode=%s", names[sm->mode],
                      names[s->max_mode]);
    }
    if (!nc_sema_imports(sm)) { /* the imported modules' errors are reported */
        s->unit = outer_unit;
        sm->checked = true;
        return false;
    }
    nc_sema_collect(sm);
    nc_sema_check_ifaces(sm);

    /* Signatures first, so that every function can be called from anywhere;
     * then every other declaration, so that errors in unused ones are
     * reported; then the bodies. */
    fn_vec to_check = {0};
    for (size_t i = 0; i < sm->msyms.len; i++) {
        if (sm->msyms.data[i].kind != NC_MSYM_FN) continue;
        nc_fn_info *fn = declare_function(sm, sm->msyms.data[i].decl);
        sm->msyms.data[i].info = fn;
        if (fn->decl->u.fn.body) nc_vec_push(&to_check, fn);
    }
    for (uint32_t i = 0; i < m->ndecls; i++)
        if (m->decls[i]->kind == NC_D_IMPL) declare_impl(sm, m->decls[i], &to_check);
    for (uint32_t i = 0; i < m->ndecls; i++) {
        nc_decl *d = m->decls[i];
        if (d->kind != NC_D_ASM) continue;
        nc_sema_attrs(sm, d->attrs, d->nattrs, 0);
        if (sm->mode != NC_MODE_KERNEL) {
            nc_diag_error(NC_DIAG(sm), d->span, "E6002", "module-level `asm` is only allowed in a `@mode(kernel)` module");
            nc_diag_help(NC_DIAG(sm), "declare the module `@mode(kernel) module name;` (NOVAC_MEMORY_MODEL.md §2.1)");
        }
    }
    nc_sema_resolve_decls(sm);
    check_union_fields(sm);
    check_symbols(sm);
    for (size_t i = 0; i < to_check.len; i++) check_function(sm, to_check.data[i]);
    nc_sema_check_instances(sm);
    if (sm->inst_decls.len) { /* lowered with the module's own functions */
        nc_decl **all = nc_arena_alloc(&s->arena, (m->ndecls + sm->inst_decls.len) * sizeof *all);
        memcpy(all, m->decls, m->ndecls * sizeof *all);
        memcpy(all + m->ndecls, sm->inst_decls.data, sm->inst_decls.len * sizeof *all);
        m->decls = all;
        m->ndecls += (uint32_t)sm->inst_decls.len;
    }
    /* The header is the input's, not an imported module's. */
    if (s->c_header_out && !outer_unit && s->diag.errors == errors_before) nc_sema_emit_c_header(sm, s->c_header_out);

    nc_vec_free(&to_check);
    sm->checked = true;
    s->unit = outer_unit;
    return s->diag.errors == errors_before;
}

nc_module_ast *nc_sema_ast(const nc_sema *sm) { return sm->m; }
const nc_path *nc_sema_module_path(const nc_sema *sm) { return &sm->path; }

/* The modules sm uses: those it imports, and those they re-export with
 * `public import`, transitively (D-079), each once. */
uint32_t nc_sema_imported_modules(const nc_sema *sm, const nc_sema **out, uint32_t max)
{
    NC_VEC(const nc_sema *) seen = {0};
    NC_VEC(const nc_sema *) work = {0};
    nc_vec_push(&work, sm);
    while (work.len) {
        const nc_sema *m = work.data[--work.len];
        for (size_t i = 0; i < m->imports.len; i++) {
            if (m != sm && !m->imports.data[i].is_public) continue;
            const nc_sema *mod = m->imports.data[i].module;
            bool dup = mod == sm;
            for (size_t k = 0; k < seen.len && !dup; k++) dup = seen.data[k] == mod;
            if (dup) continue;
            nc_vec_push(&seen, mod);
            nc_vec_push(&work, mod);
        }
    }
    uint32_t n = (uint32_t)seen.len;
    for (uint32_t i = 0; i < n && i < max; i++) out[i] = seen.data[i];
    nc_vec_free(&seen);
    nc_vec_free(&work);
    return n;
}

/* Frees what a module's semantic state owns (the AST and types live in
 * the session's arena). */
void nc_sema_free(nc_sema *sm)
{
    for (size_t i = 0; i < sm->fns.len; i++) nc_vec_free(&sm->fns.data[i]->instances);
    for (size_t i = 0; i < sm->methods.len; i++) nc_vec_free(&sm->methods.data[i]->instances);
    nc_vec_free(&sm->instances);
    nc_vec_free(&sm->inst_decls);
    for (size_t i = 0; i < sm->msyms.len; i++)
        if (sm->msyms.data[i].kind == NC_MSYM_IFACE) nc_vec_free(&((nc_iface *)sm->msyms.data[i].info)->impls);
        else if (sm->msyms.data[i].kind == NC_MSYM_AGGREGATE) nc_vec_free(&((nc_aggregate *)sm->msyms.data[i].info)->instances);
    nc_vec_free(&sm->fns);
    nc_vec_free(&sm->methods);
    nc_vec_free(&sm->msyms);
    nc_vec_free(&sm->scope);
    nc_vec_free(&sm->marks);
    nc_vec_free(&sm->loops);
    nc_vec_free(&sm->imports);
    free(sm);
}
