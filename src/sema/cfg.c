/* Conditional compilation (NOVAC_SPEC.md §10, D-056).
 *
 * `@cfg(cond)` keeps or removes the declaration, field or statement it
 * precedes. This pass runs between parsing and semantic analysis: removed
 * code has been parsed but is never name-resolved or type-checked.
 *
 * A condition is built from `target.arch`, `target.os`,
 * `target.freestanding`, `target.pointer_width`, `debug`, `feature("name")`,
 * string, integer and boolean literals, `==`, `!=`, `&&`, `||`, `!` and
 * parentheses. Anything else is E3045. */
#include "sema/sema.h"
#include "target/target.h"

#include <string.h>

typedef enum { V_ERR, V_BOOL, V_INT, V_STR } vkind;

typedef struct cval {
    vkind kind;
    bool b;
    uint64_t i;
    const char *s;
} cval;

typedef struct cfg_ctx {
    nc_session *s;
    const nc_target *t;
} cfg_ctx;

static cval err(cfg_ctx *c, nc_span span, const char *msg)
{
    nc_diag_error(&c->s->diag, span, "E3045", "invalid `@cfg` condition: %s", msg);
    nc_diag_help(&c->s->diag, "use target.arch, target.os, target.freestanding, target.pointer_width, debug or feature(\"name\")");
    return (cval){V_ERR, false, 0, NULL};
}

static const char *target_os(const nc_target *t)
{
    if (strstr(t->name, "-linux")) return "linux";
    if (strstr(t->name, "novaris")) return "novaris";
    return "none";
}

static const char *target_arch(const nc_target *t)
{
    if (strncmp(t->name, "x86_64", 6) == 0) return "x86_64";
    if (strncmp(t->name, "aarch64", 7) == 0) return "aarch64";
    if (strncmp(t->name, "riscv64", 7) == 0) return "riscv64";
    return "unknown";
}

bool nc_target_freestanding(const nc_target *t)
{
    return t->kernel || strcmp(target_os(t), "none") == 0;
}

static cval eval(cfg_ctx *c, const nc_expr *e)
{
    const char *str = NULL;
    switch (e->kind) {
    case NC_E_BOOL: return (cval){V_BOOL, e->u.bool_lit, 0, NULL};
    case NC_E_INT: return (cval){V_INT, false, e->u.int_lit.value, NULL};
    case NC_E_STRING: return (cval){V_STR, false, 0, nc_sym_str(&c->s->strtab, e->u.str)};
    case NC_E_NAME:
        str = nc_sym_str(&c->s->strtab, e->u.name);
        if (strcmp(str, "debug") == 0) return (cval){V_BOOL, c->s->cfg_debug, 0, NULL};
        return err(c, e->span, "unknown name");
    case NC_E_MEMBER: {
        const nc_expr *b = e->u.member.base;
        if (b->kind != NC_E_NAME || strcmp(nc_sym_str(&c->s->strtab, b->u.name), "target") != 0)
            return err(c, e->span, "unknown name");
        const char *m = nc_sym_str(&c->s->strtab, e->u.member.name);
        if (strcmp(m, "arch") == 0) return (cval){V_STR, false, 0, target_arch(c->t)};
        if (strcmp(m, "os") == 0) return (cval){V_STR, false, 0, target_os(c->t)};
        if (strcmp(m, "freestanding") == 0) return (cval){V_BOOL, nc_target_freestanding(c->t), 0, NULL};
        if (strcmp(m, "pointer_width") == 0) return (cval){V_INT, false, 64, NULL};
        return err(c, e->span, "unknown target property");
    }
    case NC_E_CALL: {
        const nc_expr *f = e->u.call.callee;
        if (f->kind != NC_E_NAME || strcmp(nc_sym_str(&c->s->strtab, f->u.name), "feature") != 0 || e->u.call.nargs != 1 ||
            e->u.call.args[0]->kind != NC_E_STRING)
            return err(c, e->span, "the only call is feature(\"name\")");
        const char *want = nc_sym_str(&c->s->strtab, e->u.call.args[0]->u.str);
        bool on = false;
        for (unsigned i = 0; i < c->s->nfeatures; i++)
            if (strcmp(c->s->features[i], want) == 0) on = true;
        return (cval){V_BOOL, on, 0, NULL};
    }
    case NC_E_UNARY: {
        if (e->u.unary.op != NC_UN_NOT) return err(c, e->span, "unsupported operator");
        cval v = eval(c, e->u.unary.operand);
        if (v.kind == V_ERR) return v;
        if (v.kind != V_BOOL) return err(c, e->span, "'!' needs a bool");
        return (cval){V_BOOL, !v.b, 0, NULL};
    }
    case NC_E_BINARY: {
        nc_binop op = e->u.binary.op;
        if (op != NC_BIN_AND && op != NC_BIN_OR && op != NC_BIN_EQ && op != NC_BIN_NE)
            return err(c, e->span, "unsupported operator");
        cval l = eval(c, e->u.binary.lhs);
        if (l.kind == V_ERR) return l;
        cval r = eval(c, e->u.binary.rhs);
        if (r.kind == V_ERR) return r;
        if (op == NC_BIN_AND || op == NC_BIN_OR) {
            if (l.kind != V_BOOL || r.kind != V_BOOL) return err(c, e->span, "'&&' and '||' need bools");
            return (cval){V_BOOL, op == NC_BIN_AND ? (l.b && r.b) : (l.b || r.b), 0, NULL};
        }
        if (l.kind != r.kind) return err(c, e->span, "comparing values of different kinds");
        bool eq = l.kind == V_BOOL ? l.b == r.b : l.kind == V_INT ? l.i == r.i : strcmp(l.s, r.s) == 0;
        return (cval){V_BOOL, op == NC_BIN_EQ ? eq : !eq, 0, NULL};
    }
    default: return err(c, e->span, "unsupported expression");
    }
}

/* Whether the attributes keep their item; on an invalid condition, the item
 * is removed (the error is reported). */
static bool keep(cfg_ctx *c, const nc_attr *a, uint32_t n)
{
    bool k = true;
    for (uint32_t i = 0; i < n; i++) {
        if (strcmp(nc_sym_str(&c->s->strtab, a[i].name), "cfg") != 0) continue;
        if (a[i].nargs != 1 || a[i].args[0].name) {
            err(c, a[i].span, "`@cfg` takes one condition");
            k = false;
            continue;
        }
        cval v = eval(c, a[i].args[0].value);
        if (v.kind == V_ERR) k = false;
        else if (v.kind != V_BOOL) {
            err(c, a[i].span, "the condition must be a bool");
            k = false;
        } else if (!v.b) k = false;
    }
    return k;
}

static void stmt(cfg_ctx *c, nc_stmt *s);

static void stmts(cfg_ctx *c, nc_stmt **ss, uint32_t n)
{
    for (uint32_t i = 0; i < n; i++) stmt(c, ss[i]);
}

static void stmt(cfg_ctx *c, nc_stmt *s)
{
    if (!s) return;
    for (uint32_t i = 0; i < s->nattrs; i++)
        if (strcmp(nc_sym_str(&c->s->strtab, s->attrs[i].name), "cfg") != 0)
            nc_diag_error(&c->s->diag, s->attrs[i].span, "E3041", "only `@cfg` can be applied to a statement");
    if (s->nattrs && !keep(c, s->attrs, s->nattrs)) {
        s->kind = NC_S_EMPTY;
        return;
    }
    switch (s->kind) {
    case NC_S_BLOCK: stmts(c, s->u.block.stmts, s->u.block.count); break;
    case NC_S_IF:
        stmt(c, s->u.if_.then_s);
        stmt(c, s->u.if_.else_s);
        break;
    case NC_S_WHILE:
    case NC_S_DO: stmt(c, s->u.while_.body); break;
    case NC_S_FOR: stmt(c, s->u.for_.body); break;
    case NC_S_SWITCH:
        for (uint32_t i = 0; i < s->u.switch_.ncases; i++) stmts(c, s->u.switch_.cases[i].stmts, s->u.switch_.cases[i].nstmts);
        break;
    case NC_S_UNSAFE: stmt(c, s->u.unsafe_body); break;
    case NC_S_DEFER: stmt(c, s->u.defer_body); break;
    default: break;
    }
}

static void decl(cfg_ctx *c, nc_decl *d)
{
    switch (d->kind) {
    case NC_D_FUNCTION:
        if (d->u.fn.body) stmt(c, d->u.fn.body);
        break;
    case NC_D_STRUCT:
    case NC_D_UNION: {
        uint32_t k = 0;
        for (uint32_t i = 0; i < d->u.agg.nfields; i++)
            if (keep(c, d->u.agg.fields[i].attrs, d->u.agg.fields[i].nattrs)) d->u.agg.fields[k++] = d->u.agg.fields[i];
        d->u.agg.nfields = k;
        break;
    }
    case NC_D_IMPL: {
        uint32_t k = 0;
        for (uint32_t i = 0; i < d->u.impl.nitems; i++) {
            nc_decl *m = d->u.impl.items[i];
            if (!keep(c, m->attrs, m->nattrs)) continue;
            decl(c, m);
            d->u.impl.items[k++] = m;
        }
        d->u.impl.nitems = k;
        break;
    }
    case NC_D_INTERFACE: {
        uint32_t k = 0;
        for (uint32_t i = 0; i < d->u.iface.nitems; i++)
            if (keep(c, d->u.iface.items[i]->attrs, d->u.iface.items[i]->nattrs))
                d->u.iface.items[k++] = d->u.iface.items[i];
        d->u.iface.nitems = k;
        break;
    }
    default: break;
    }
}

void nc_apply_cfg(nc_session *s, nc_module_ast *m)
{
    cfg_ctx c = {s, s->target ? s->target : nc_target_host()};
    uint32_t k = 0;
    for (uint32_t i = 0; i < m->ndecls; i++) {
        nc_decl *d = m->decls[i];
        if (!keep(&c, d->attrs, d->nattrs)) continue;
        decl(&c, d);
        m->decls[k++] = d;
    }
    m->ndecls = k;
}
