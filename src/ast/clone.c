/* Deep copies of declarations for instantiating generics (D-061). Every
 * node is copied; fields that semantic analysis fills in (types, constant
 * values, bindings, variables, symbol info) are cleared so that the copy
 * can be checked afresh with other type arguments. Attributes are shared:
 * they are only read. */
#include "ast/ast.h"

#include <string.h>

#include "support/arena.h"

typedef struct cl {
    nc_arena *a;
} cl;

static void *dup(cl *c, const void *p, size_t n) { return p && n ? nc_arena_memdup(c->a, p, n) : NULL; }

static nc_expr *expr(cl *c, const nc_expr *e);
static nc_stmt *stmt(cl *c, const nc_stmt *s);
static nc_type_expr *texpr(cl *c, const nc_type_expr *t);
static nc_init *init(cl *c, const nc_init *in);

static nc_expr **exprs(cl *c, nc_expr *const *v, uint32_t n)
{
    if (!v || !n) return NULL;
    nc_expr **out = nc_arena_alloc(c->a, n * sizeof *out);
    for (uint32_t i = 0; i < n; i++) out[i] = expr(c, v[i]);
    return out;
}

static nc_generic_arg *gargs(cl *c, const nc_generic_arg *v, uint32_t n)
{
    nc_generic_arg *out = dup(c, v, n * sizeof *v);
    for (uint32_t i = 0; out && i < n; i++) {
        out[i].type = texpr(c, v[i].type);
        out[i].expr = expr(c, v[i].expr);
    }
    return out;
}

static void generics(cl *c, nc_generics *g)
{
    g->params = dup(c, g->params, g->n * sizeof *g->params);
    for (uint32_t i = 0; i < g->n; i++) g->params[i].type = texpr(c, g->params[i].type);
}

static nc_type_expr *texpr(cl *c, const nc_type_expr *t)
{
    if (!t) return NULL;
    nc_type_expr *o = dup(c, t, sizeof *t);
    switch (t->kind) {
    case NC_TE_PATH: o->u.path.args = gargs(c, t->u.path.args, t->u.path.nargs); break;
    case NC_TE_PTR:
    case NC_TE_REF: o->u.inner = texpr(c, t->u.inner); break;
    case NC_TE_ARRAY:
        o->u.array.elem = texpr(c, t->u.array.elem);
        o->u.array.len = expr(c, t->u.array.len);
        break;
    case NC_TE_FN:
        o->u.fn.ret = texpr(c, t->u.fn.ret);
        if (t->u.fn.nparams) {
            o->u.fn.params = nc_arena_alloc(c->a, t->u.fn.nparams * sizeof *o->u.fn.params);
            for (uint32_t i = 0; i < t->u.fn.nparams; i++) o->u.fn.params[i] = texpr(c, t->u.fn.params[i]);
        }
        break;
    default: break;
    }
    return o;
}

static nc_init *init(cl *c, const nc_init *in)
{
    if (!in) return NULL;
    nc_init *o = dup(c, in, sizeof *in);
    o->expr = expr(c, in->expr);
    o->items = dup(c, in->items, in->nitems * sizeof *in->items);
    for (uint32_t i = 0; o->items && i < in->nitems; i++) {
        o->items[i].index = expr(c, in->items[i].index);
        o->items[i].value = init(c, in->items[i].value);
    }
    return o;
}

static nc_expr *expr(cl *c, const nc_expr *e)
{
    if (!e) return NULL;
    nc_expr *o = dup(c, e, sizeof *e);
    o->type = NULL;
    memset(&o->cval, 0, sizeof o->cval);
    o->binding_kind = NC_BIND_NONE;
    o->binding = NULL;
    switch (e->kind) {
    case NC_E_UNARY: o->u.unary.operand = expr(c, e->u.unary.operand); break;
    case NC_E_BINARY:
    case NC_E_ASSIGN:
        o->u.binary.lhs = expr(c, e->u.binary.lhs);
        o->u.binary.rhs = expr(c, e->u.binary.rhs);
        break;
    case NC_E_COND:
        o->u.cond.cond = expr(c, e->u.cond.cond);
        o->u.cond.then_e = expr(c, e->u.cond.then_e);
        o->u.cond.else_e = expr(c, e->u.cond.else_e);
        break;
    case NC_E_CALL:
        o->u.call.callee = expr(c, e->u.call.callee);
        o->u.call.args = exprs(c, e->u.call.args, e->u.call.nargs);
        break;
    case NC_E_INDEX:
        o->u.index.base = expr(c, e->u.index.base);
        o->u.index.index = expr(c, e->u.index.index);
        break;
    case NC_E_MEMBER:
    case NC_E_ARROW: o->u.member.base = expr(c, e->u.member.base); break;
    case NC_E_CONVERT:
    case NC_E_IMPLICIT:
        o->u.convert.type = texpr(c, e->u.convert.type);
        o->u.convert.operand = expr(c, e->u.convert.operand);
        break;
    case NC_E_STRUCT_LIT: {
        o->u.struct_lit.type = texpr(c, e->u.struct_lit.type);
        nc_init tmp = {.kind = NC_INIT_LIST, .items = e->u.struct_lit.items, .nitems = e->u.struct_lit.nitems};
        o->u.struct_lit.items = init(c, &tmp)->items;
        break;
    }
    case NC_E_SOME: o->u.some = expr(c, e->u.some); break;
    case NC_E_SIZEOF:
    case NC_E_ALIGNOF:
        o->u.size.type = texpr(c, e->u.size.type);
        o->u.size.expr = expr(c, e->u.size.expr);
        break;
    case NC_E_OFFSETOF: o->u.offsetof_.type = texpr(c, e->u.offsetof_.type); break;
    case NC_E_GENERIC:
        o->u.generic.base = expr(c, e->u.generic.base);
        o->u.generic.args = gargs(c, e->u.generic.args, e->u.generic.nargs);
        break;
    case NC_E_IS:
        o->u.is.operand = expr(c, e->u.is.operand);
        o->u.is.pattern.var = NULL;
        break;
    case NC_E_AGGREGATE: o->u.agg.elems = exprs(c, e->u.agg.elems, e->u.agg.nelems); break;
    case NC_E_BUILTIN:
        o->u.builtin.operand = expr(c, e->u.builtin.operand);
        o->u.builtin.value = expr(c, e->u.builtin.value);
        o->u.builtin.value2 = expr(c, e->u.builtin.value2);
        o->u.builtin.type = texpr(c, e->u.builtin.type);
        break;
    default: break;
    }
    return o;
}

static nc_stmt **stmts(cl *c, nc_stmt *const *v, uint32_t n)
{
    if (!v || !n) return NULL;
    nc_stmt **out = nc_arena_alloc(c->a, n * sizeof *out);
    for (uint32_t i = 0; i < n; i++) out[i] = stmt(c, v[i]);
    return out;
}

static void var_decl(cl *c, nc_var_decl *d)
{
    d->type = texpr(c, d->type);
    d->decls = dup(c, d->decls, d->ndecls * sizeof *d->decls);
    for (uint32_t i = 0; d->decls && i < d->ndecls; i++) {
        d->decls[i].init = init(c, d->decls[i].init);
        d->decls[i].var = NULL;
    }
}

static nc_asm_operand *asm_ops(cl *c, const nc_asm_operand *v, uint32_t n)
{
    nc_asm_operand *out = dup(c, v, n * sizeof *v);
    for (uint32_t i = 0; out && i < n; i++) out[i].expr = expr(c, v[i].expr);
    return out;
}

static nc_stmt *stmt(cl *c, const nc_stmt *s)
{
    if (!s) return NULL;
    nc_stmt *o = dup(c, s, sizeof *s);
    switch (s->kind) {
    case NC_S_BLOCK: o->u.block.stmts = stmts(c, s->u.block.stmts, s->u.block.count); break;
    case NC_S_DECL: var_decl(c, &o->u.decl); break;
    case NC_S_IF:
        o->u.if_.cond = expr(c, s->u.if_.cond);
        o->u.if_.then_s = stmt(c, s->u.if_.then_s);
        o->u.if_.else_s = stmt(c, s->u.if_.else_s);
        break;
    case NC_S_WHILE:
    case NC_S_DO:
        o->u.while_.cond = expr(c, s->u.while_.cond);
        o->u.while_.body = stmt(c, s->u.while_.body);
        break;
    case NC_S_FOR:
        o->u.for_.init_decl = stmt(c, s->u.for_.init_decl);
        o->u.for_.init_exprs = exprs(c, s->u.for_.init_exprs, s->u.for_.ninit);
        o->u.for_.cond = expr(c, s->u.for_.cond);
        o->u.for_.step = exprs(c, s->u.for_.step, s->u.for_.nstep);
        o->u.for_.body = stmt(c, s->u.for_.body);
        break;
    case NC_S_SWITCH:
        o->u.switch_.expr = expr(c, s->u.switch_.expr);
        o->u.switch_.cases = dup(c, s->u.switch_.cases, s->u.switch_.ncases * sizeof *s->u.switch_.cases);
        for (uint32_t i = 0; o->u.switch_.cases && i < s->u.switch_.ncases; i++) {
            nc_case *k = &o->u.switch_.cases[i];
            k->values = exprs(c, k->values, k->nvalues);
            k->stmts = stmts(c, k->stmts, k->nstmts);
        }
        break;
    case NC_S_UNSAFE: o->u.unsafe_body = stmt(c, s->u.unsafe_body); break;
    case NC_S_DEFER: o->u.defer_body = stmt(c, s->u.defer_body); break;
    case NC_S_ASM:
        o->u.asm_ = dup(c, s->u.asm_, sizeof *s->u.asm_);
        o->u.asm_->outputs = asm_ops(c, s->u.asm_->outputs, s->u.asm_->noutputs);
        o->u.asm_->inputs = asm_ops(c, s->u.asm_->inputs, s->u.asm_->ninputs);
        break;
    case NC_S_RETURN: o->u.ret = expr(c, s->u.ret); break;
    case NC_S_EXPR: o->u.expr = expr(c, s->u.expr); break;
    default: break;
    }
    return o;
}

nc_decl *nc_ast_clone_decl(nc_arena *arena, const nc_decl *d)
{
    cl c = {arena};
    nc_decl *o = dup(&c, d, sizeof *d);
    o->sema = NULL;
    switch (d->kind) {
    case NC_D_FUNCTION:
        o->u.fn.ret = texpr(&c, d->u.fn.ret);
        generics(&c, &o->u.fn.gen);
        o->u.fn.params = dup(&c, d->u.fn.params, d->u.fn.nparams * sizeof *d->u.fn.params);
        for (uint32_t i = 0; o->u.fn.params && i < d->u.fn.nparams; i++) {
            o->u.fn.params[i].type = texpr(&c, d->u.fn.params[i].type);
            o->u.fn.params[i].var = NULL;
        }
        o->u.fn.body = stmt(&c, d->u.fn.body);
        o->u.fn.info = NULL;
        break;
    case NC_D_STRUCT:
    case NC_D_UNION:
        generics(&c, &o->u.agg.gen);
        o->u.agg.fields = dup(&c, d->u.agg.fields, d->u.agg.nfields * sizeof *d->u.agg.fields);
        for (uint32_t i = 0; o->u.agg.fields && i < d->u.agg.nfields; i++)
            o->u.agg.fields[i].type = texpr(&c, d->u.agg.fields[i].type);
        break;
    case NC_D_INTERFACE:
        generics(&c, &o->u.iface.gen);
        if (d->u.iface.nitems) {
            o->u.iface.items = nc_arena_alloc(arena, d->u.iface.nitems * sizeof *o->u.iface.items);
            for (uint32_t i = 0; i < d->u.iface.nitems; i++) o->u.iface.items[i] = nc_ast_clone_decl(arena, d->u.iface.items[i]);
        }
        break;
    default: break; /* other declarations are not generic */
    }
    return o;
}
