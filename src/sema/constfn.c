/* `constexpr` functions (D-059): a check that a body uses only what the
 * compile-time evaluator supports, and the evaluator itself, an
 * interpreter over the typed AST. Values are scalars (integers, `bool`,
 * floating point, enums); a panic during evaluation is a compile error
 * (NOVAC_TYPE_SYSTEM.md §9). */
#include "sema/sema_internal.h"
#include "sema/consteval.h"

#include <math.h>
#include <string.h>

#define STEP_LIMIT 10000000u /* statements and expressions per top-level evaluation */
#define DEPTH_LIMIT 256u     /* nested calls */

static bool scalar(const nc_type *t)
{
    t = nc_ty_repr(t);
    return nc_ty_is_integer(t) || nc_ty_is_bool(t) || nc_ty_is_float(t);
}

/* ---- the definition check (E4099) ---------------------------------------------------- */

typedef struct vcheck {
    nc_sema *sm;
    const nc_fn_info *fn;
    bool ok;
} vcheck;

static void reject(vcheck *v, nc_span span, const char *what)
{
    if (!v->ok) return; /* one report per function */
    nc_diag_error(NC_DIAG(v->sm), span, "E4099", "a constexpr function cannot contain %s", what);
    nc_diag_help(NC_DIAG(v->sm), "constexpr functions use scalar locals, arithmetic, `if`, loops and calls to constexpr "
                                 "functions (D-059)");
    v->ok = false;
}

static void v_expr(vcheck *v, const nc_expr *e);

static void v_exprs(vcheck *v, nc_expr *const *es, uint32_t n)
{
    for (uint32_t i = 0; i < n; i++) v_expr(v, es[i]);
}

static void v_expr(vcheck *v, const nc_expr *e)
{
    if (!e || !v->ok) return;
    if (e->cval.kind != NC_CV_NONE) return; /* folded already */
    if (e->type && !nc_ty_is_void(e->type) && !nc_ty_is_error(e->type) && !scalar(e->type)) {
        char buf[160];
        snprintf(buf, sizeof buf, "a value of type '%s'", nc_type_name(e->type));
        reject(v, e->span, buf);
        return;
    }
    switch (e->kind) {
    case NC_E_NAME:
        if (e->binding_kind != NC_BIND_VAR) reject(v, e->span, "a reference to a static or a function value");
        return;
    case NC_E_UNARY:
        if (e->u.unary.op == NC_UN_DEREF || e->u.unary.op == NC_UN_ADDR || e->u.unary.op == NC_UN_ADDR_MUT ||
            e->u.unary.op == NC_UN_TRY) {
            reject(v, e->span, "pointers, references or `try`");
            return;
        }
        if (e->u.unary.op >= NC_UN_PREINC && e->u.unary.operand->kind != NC_E_NAME)
            reject(v, e->span, "an increment of anything but a local");
        v_expr(v, e->u.unary.operand);
        return;
    case NC_E_BINARY:
        v_expr(v, e->u.binary.lhs);
        v_expr(v, e->u.binary.rhs);
        return;
    case NC_E_ASSIGN:
        if (e->u.binary.lhs->kind != NC_E_NAME) reject(v, e->span, "an assignment to anything but a local");
        v_expr(v, e->u.binary.rhs);
        return;
    case NC_E_COND:
        v_expr(v, e->u.cond.cond);
        v_expr(v, e->u.cond.then_e);
        v_expr(v, e->u.cond.else_e);
        return;
    case NC_E_CALL: {
        const nc_expr *c = e->u.call.callee;
        if (c->kind != NC_E_NAME || c->binding_kind != NC_BIND_FN || !((const nc_fn_info *)c->binding)->decl->u.fn.is_constexpr) {
            reject(v, e->span, "a call to a function that is not constexpr");
            return;
        }
        v_exprs(v, e->u.call.args, e->u.call.nargs);
        return;
    }
    case NC_E_CONVERT:
    case NC_E_IMPLICIT:
        if (!scalar(e->u.convert.operand->type)) {
            reject(v, e->span, "a conversion from a non-scalar type");
            return;
        }
        if (nc_ty_is_enum(e->type) && !nc_ty_is_enum(e->u.convert.operand->type)) {
            reject(v, e->span, "a conversion to an enum");
            return;
        }
        v_expr(v, e->u.convert.operand);
        return;
    case NC_E_BUILTIN:
        if (e->u.builtin.kind != NC_BUILTIN_TRUNCATE) {
            reject(v, e->span, "this builtin");
            return;
        }
        v_expr(v, e->u.builtin.operand);
        return;
    default: reject(v, e->span, "this kind of expression"); return;
    }
}

static void v_stmt(vcheck *v, const nc_stmt *s)
{
    if (!s || !v->ok) return;
    switch (s->kind) {
    case NC_S_BLOCK:
        for (uint32_t i = 0; i < s->u.block.count; i++) v_stmt(v, s->u.block.stmts[i]);
        return;
    case NC_S_DECL:
        if (s->u.decl.is_static) {
            reject(v, s->span, "a static variable");
            return;
        }
        for (uint32_t i = 0; i < s->u.decl.ndecls; i++) {
            const nc_declarator *d = &s->u.decl.decls[i];
            if (d->var && !scalar(d->var->type)) {
                char buf[160];
                snprintf(buf, sizeof buf, "a variable of type '%s'", nc_type_name(d->var->type));
                reject(v, d->span, buf);
                return;
            }
            if (!d->init || d->init->kind != NC_INIT_EXPR) {
                reject(v, d->span, "a variable without an initialiser");
                return;
            }
            v_expr(v, d->init->expr);
        }
        return;
    case NC_S_IF:
        v_expr(v, s->u.if_.cond);
        v_stmt(v, s->u.if_.then_s);
        v_stmt(v, s->u.if_.else_s);
        return;
    case NC_S_WHILE:
    case NC_S_DO:
        v_expr(v, s->u.while_.cond);
        v_stmt(v, s->u.while_.body);
        return;
    case NC_S_FOR:
        v_stmt(v, s->u.for_.init_decl);
        v_exprs(v, s->u.for_.init_exprs, s->u.for_.ninit);
        v_expr(v, s->u.for_.cond);
        v_exprs(v, s->u.for_.step, s->u.for_.nstep);
        v_stmt(v, s->u.for_.body);
        return;
    case NC_S_RETURN: v_expr(v, s->u.ret); return;
    case NC_S_EXPR: v_expr(v, s->u.expr); return;
    case NC_S_BREAK:
    case NC_S_CONTINUE:
    case NC_S_EMPTY: return;
    case NC_S_SWITCH: reject(v, s->span, "a `switch` (planned)"); return;
    case NC_S_DEFER: reject(v, s->span, "`defer`"); return;
    case NC_S_ASM: reject(v, s->span, "`asm`"); return;
    case NC_S_UNSAFE: reject(v, s->span, "an `unsafe` block"); return;
    default: reject(v, s->span, "this statement"); return;
    }
}

bool nc_constfn_validate(nc_sema *sm, nc_fn_info *fn)
{
    vcheck v = {sm, fn, true};
    nc_decl *d = fn->decl;
    if (!nc_ty_is_error(fn->ret) && !scalar(fn->ret)) {
        char buf[160];
        snprintf(buf, sizeof buf, "a result of type '%s'", nc_type_name(fn->ret));
        reject(&v, d->u.fn.name_span, buf);
    }
    for (uint32_t i = 0; i < fn->nparams && v.ok; i++)
        if (!nc_ty_is_error(fn->params[i]) && !scalar(fn->params[i])) {
            char buf[160];
            snprintf(buf, sizeof buf, "a parameter of type '%s'", nc_type_name(fn->params[i]));
            reject(&v, d->u.fn.params[i].span, buf);
        }
    if (v.ok && (fn->is_c || d->u.fn.is_unsafe || fn->owner)) reject(&v, d->u.fn.name_span, "`extern`, `unsafe` or a method");
    if (v.ok) v_stmt(&v, d->u.fn.body);
    return v.ok;
}

/* ---- the evaluator ---------------------------------------------------------------- */

typedef struct slot {
    const nc_var *var;
    nc_cval val;
} slot;

typedef struct ceval {
    nc_sema *sm;
    NC_VEC(slot) slots;     /* every live local of every active call, innermost last */
    uint64_t steps;
    unsigned depth;
    bool failed;
    nc_span call_span;      /* the call being folded, for the first error */
} ceval;

typedef enum flow { FLOW_NORMAL, FLOW_BREAK, FLOW_CONTINUE, FLOW_RETURN, FLOW_FAIL } flow;

typedef struct frame {
    size_t base;            /* slots.len on entry */
    const nc_fn_info *fn;
    nc_cval ret;
} frame;

static bool fail_at(ceval *ev, nc_span span, const char *msg)
{
    if (!ev->failed) {
        nc_diag_error(NC_DIAG(ev->sm), ev->call_span, "E4040", "constant evaluation fails: %s", msg);
        nc_diag_note(NC_DIAG(ev->sm), span, "here, in a constexpr function");
    }
    ev->failed = true;
    return false;
}

static bool step(ceval *ev, nc_span span)
{
    if (++ev->steps <= STEP_LIMIT) return true;
    if (!ev->failed) {
        nc_diag_error(NC_DIAG(ev->sm), ev->call_span, "E4099", "constant evaluation takes more than %u steps", STEP_LIMIT);
        nc_diag_note(NC_DIAG(ev->sm), span, "still running here");
    }
    ev->failed = true;
    return false;
}

static nc_cval *lookup(ceval *ev, const frame *fr, const nc_var *var)
{
    for (size_t i = ev->slots.len; i-- > fr->base;)
        if (ev->slots.data[i].var == var) return &ev->slots.data[i].val;
    return NULL;
}

static bool eval(ceval *ev, frame *fr, const nc_expr *e, nc_cval *out);

/* Integer operation `a op b` of type t, with run-time semantics. */
static bool int_op(ceval *ev, nc_binop op, nc_cval a, nc_cval b, const nc_type *t, bool wrap, nc_span span, nc_cval *out)
{
    t = nc_ty_repr(t);
    unsigned bits = nc_ty_bits(t);
    nc_u128 x = nc_cv_bits(a, t), y = nc_cv_bits(b, t);
    nc_cval r = {0}, q, rem;
    bool ok = true;
    switch (op) {
    case NC_BIN_WADD: *out = nc_cv_from_bits(x + y, t); return true;
    case NC_BIN_WSUB: *out = nc_cv_from_bits(x - y, t); return true;
    case NC_BIN_WMUL: *out = nc_cv_from_bits(x * y, t); return true;
    case NC_BIN_BITAND: *out = nc_cv_from_bits(x & y, t); return true;
    case NC_BIN_BITOR: *out = nc_cv_from_bits(x | y, t); return true;
    case NC_BIN_BITXOR: *out = nc_cv_from_bits(x ^ y, t); return true;
    case NC_BIN_SHL:
    case NC_BIN_SHR:
        if (b.neg || b.mag >= bits) return fail_at(ev, span, "shift amount out of range");
        if (op == NC_BIN_SHL) *out = nc_cv_from_bits(x << b.mag, t);
        else if (nc_ty_is_signed(t) && a.neg) *out = nc_cv_from_bits(~(~x >> b.mag), t);
        else *out = nc_cv_from_bits(x >> b.mag, t);
        return true;
    case NC_BIN_ADD: ok = nc_cv_add(a, b, &r); break;
    case NC_BIN_SUB: ok = nc_cv_sub(a, b, &r); break;
    case NC_BIN_MUL: ok = nc_cv_mul(a, b, &r); break;
    case NC_BIN_DIV:
    case NC_BIN_MOD:
        if (b.mag == 0) return fail_at(ev, span, op == NC_BIN_DIV ? "division by zero" : "remainder by zero");
        nc_cv_divmod(a, b, &q, &rem);
        r = op == NC_BIN_DIV ? q : rem;
        if (op == NC_BIN_MOD && b.neg && b.mag == 1 && !nc_cv_fits(nc_cv_neg(a), t)) ok = false;
        break;
    default: return fail_at(ev, span, "unsupported operator");
    }
    if (ok && nc_cv_fits(r, t)) {
        *out = r;
        return true;
    }
    if (wrap && (op == NC_BIN_ADD || op == NC_BIN_SUB || op == NC_BIN_MUL)) {
        *out = nc_cv_from_bits(op == NC_BIN_ADD ? x + y : op == NC_BIN_SUB ? x - y : x * y, t);
        return true;
    }
    return fail_at(ev, span, "integer overflow");
}

static bool binop(ceval *ev, frame *fr, nc_binop op, nc_cval a, nc_cval b, const nc_type *t, nc_span span, nc_cval *out)
{
    const nc_type *r = nc_ty_repr(t);
    if (op >= NC_BIN_LT && op <= NC_BIN_NE) {
        int c;
        if (nc_ty_is_float(r)) {
            double x = a.f, y = b.f;
            bool res = op == NC_BIN_LT ? x < y : op == NC_BIN_LE ? x <= y : op == NC_BIN_GT ? x > y : op == NC_BIN_GE ? x >= y
                     : op == NC_BIN_EQ ? x == y : x != y;
            *out = nc_cv_bool(res);
            return true;
        }
        if (nc_ty_is_bool(r)) c = (int)a.b - (int)b.b;
        else c = nc_cv_cmp(a, b);
        bool res = op == NC_BIN_LT ? c < 0 : op == NC_BIN_LE ? c <= 0 : op == NC_BIN_GT ? c > 0 : op == NC_BIN_GE ? c >= 0
                 : op == NC_BIN_EQ ? c == 0 : c != 0;
        *out = nc_cv_bool(res);
        return true;
    }
    if (nc_ty_is_bool(r)) {
        *out = nc_cv_bool(op == NC_BIN_BITAND ? (a.b && b.b) : op == NC_BIN_BITOR ? (a.b || b.b) : (a.b != b.b));
        return true;
    }
    if (nc_ty_is_float(r)) {
        double x = a.f, y = b.f, z = 0;
        switch (op) {
        case NC_BIN_ADD: z = x + y; break;
        case NC_BIN_SUB: z = x - y; break;
        case NC_BIN_MUL: z = x * y; break;
        case NC_BIN_DIV: z = x / y; break;
        default: return fail_at(ev, span, "unsupported operator");
        }
        if (r->prim == NC_PRIM_F32) z = (double)(float)z;
        *out = nc_cv_float(z);
        return true;
    }
    return int_op(ev, op, a, b, t, fr->fn->overflow_wrap, span, out);
}

/* x converted to t: as at run time, with checked narrowing for `T(x)`. */
static bool convert(ceval *ev, nc_cval x, const nc_type *from, const nc_type *to, nc_span span, nc_cval *out)
{
    const nc_type *f = nc_ty_repr(from), *t = nc_ty_repr(to);
    if (nc_ty_is_float(t)) {
        double d = nc_ty_is_float(f) ? x.f : nc_ty_is_bool(f) ? (double)x.b : nc_cv_to_double(x);
        if (t->prim == NC_PRIM_F32) d = (double)(float)d;
        *out = nc_cv_float(d);
        return true;
    }
    if (nc_ty_is_bool(t)) {
        *out = x;
        return true;
    }
    if (nc_ty_is_bool(f)) {
        *out = nc_cv_int(false, x.b ? 1 : 0);
        return true;
    }
    if (nc_ty_is_float(f)) {
        double d = trunc(x.f);
        if (isnan(d) || fabs(d) >= 340282366920938463463374607431768211456.0) return fail_at(ev, span, "float to integer conversion out of range");
        nc_cval v = nc_cv_int(d < 0, (nc_u128)fabs(d));
        if (!nc_cv_fits(v, t)) return fail_at(ev, span, "float to integer conversion out of range");
        *out = v;
        return true;
    }
    if (!nc_cv_fits(x, t)) return fail_at(ev, span, "integer conversion out of range");
    *out = x;
    return true;
}

static bool call(ceval *ev, const nc_fn_info *fn, const nc_cval *args, nc_span span, nc_cval *out);

static bool eval(ceval *ev, frame *fr, const nc_expr *e, nc_cval *out)
{
    if (!step(ev, e->span)) return false;
    if (e->cval.kind != NC_CV_NONE) {
        *out = e->cval;
        if (out->kind == NC_CV_INT && nc_ty_is_float(nc_ty_repr(e->type))) *out = nc_cv_float(nc_cv_to_double(*out));
        return true;
    }
    switch (e->kind) {
    case NC_E_NAME: {
        nc_cval *v = lookup(ev, fr, e->binding);
        if (!v) return fail_at(ev, e->span, "a variable without a value");
        *out = *v;
        return true;
    }
    case NC_E_UNARY: {
        nc_unop op = e->u.unary.op;
        if (op >= NC_UN_PREINC) {
            nc_cval *v = lookup(ev, fr, e->u.unary.operand->binding);
            if (!v) return fail_at(ev, e->span, "a variable without a value");
            bool inc = op == NC_UN_PREINC || op == NC_UN_POSTINC;
            nc_cval old = *v, nv;
            if (nc_ty_is_float(nc_ty_repr(e->type))) {
                nv = nc_cv_float(old.f + (inc ? 1.0 : -1.0));
            } else if (!int_op(ev, inc ? NC_BIN_ADD : NC_BIN_SUB, old, nc_cv_int(false, 1), e->type, fr->fn->overflow_wrap,
                               e->span, &nv)) {
                return false;
            }
            *v = nv;
            *out = op == NC_UN_POSTINC || op == NC_UN_POSTDEC ? old : nv;
            return true;
        }
        nc_cval x;
        if (!eval(ev, fr, e->u.unary.operand, &x)) return false;
        const nc_type *t = nc_ty_repr(e->type);
        switch (op) {
        case NC_UN_PLUS: *out = x; return true;
        case NC_UN_NOT: *out = nc_cv_bool(!x.b); return true;
        case NC_UN_BITNOT: *out = nc_cv_from_bits(~nc_cv_bits(x, t), t); return true;
        case NC_UN_NEG:
            if (nc_ty_is_float(t)) {
                *out = nc_cv_float(-x.f);
                return true;
            }
            return int_op(ev, NC_BIN_SUB, nc_cv_int(false, 0), x, t, fr->fn->overflow_wrap, e->span, out);
        default: return fail_at(ev, e->span, "unsupported operator");
        }
    }
    case NC_E_BINARY: {
        nc_binop op = e->u.binary.op;
        nc_cval a, b;
        if (!eval(ev, fr, e->u.binary.lhs, &a)) return false;
        if (op == NC_BIN_AND || op == NC_BIN_OR) {
            if (a.b == (op == NC_BIN_OR)) {
                *out = a;
                return true;
            }
            return eval(ev, fr, e->u.binary.rhs, out);
        }
        if (!eval(ev, fr, e->u.binary.rhs, &b)) return false;
        return binop(ev, fr, op, a, b, e->u.binary.lhs->type, e->span, out);
    }
    case NC_E_ASSIGN: {
        nc_cval r;
        if (!eval(ev, fr, e->u.binary.rhs, &r)) return false;
        nc_cval *v = lookup(ev, fr, e->u.binary.lhs->binding);
        if (!v) return fail_at(ev, e->span, "a variable without a value");
        if (e->u.binary.op != NC_BIN_NONE && !binop(ev, fr, e->u.binary.op, *v, r, e->u.binary.lhs->type, e->span, &r))
            return false;
        *v = r;
        *out = nc_cv_bool(false); /* assignments have type void */
        return true;
    }
    case NC_E_COND: {
        nc_cval c;
        if (!eval(ev, fr, e->u.cond.cond, &c)) return false;
        return eval(ev, fr, c.b ? e->u.cond.then_e : e->u.cond.else_e, out);
    }
    case NC_E_CALL: {
        const nc_fn_info *fn = e->u.call.callee->binding;
        nc_cval *args = nc_xcalloc(e->u.call.nargs ? e->u.call.nargs : 1, sizeof *args);
        bool ok = true;
        for (uint32_t i = 0; i < e->u.call.nargs && ok; i++) ok = eval(ev, fr, e->u.call.args[i], &args[i]);
        ok = ok && call(ev, fn, args, e->span, out);
        free(args);
        return ok;
    }
    case NC_E_CONVERT:
    case NC_E_IMPLICIT: {
        nc_cval x;
        if (!eval(ev, fr, e->u.convert.operand, &x)) return false;
        return convert(ev, x, e->u.convert.operand->type, e->type, e->span, out);
    }
    case NC_E_BUILTIN: { /* truncate */
        nc_cval x;
        if (!eval(ev, fr, e->u.builtin.operand, &x)) return false;
        *out = nc_cv_from_bits(nc_cv_bits(x, nc_ty_repr(e->u.builtin.operand->type)), nc_ty_repr(e->type));
        return true;
    }
    default: return fail_at(ev, e->span, "an unsupported expression");
    }
}

static flow exec(ceval *ev, frame *fr, const nc_stmt *s);

static flow exec_loop_body(ceval *ev, frame *fr, const nc_stmt *body, bool *stop)
{
    flow f = exec(ev, fr, body);
    *stop = f == FLOW_BREAK || f == FLOW_RETURN || f == FLOW_FAIL;
    return f;
}

static flow exec(ceval *ev, frame *fr, const nc_stmt *s)
{
    if (!s) return FLOW_NORMAL;
    if (!step(ev, s->span)) return FLOW_FAIL;
    nc_cval v;
    switch (s->kind) {
    case NC_S_BLOCK: {
        size_t mark = ev->slots.len;
        flow f = FLOW_NORMAL;
        for (uint32_t i = 0; i < s->u.block.count && f == FLOW_NORMAL; i++) f = exec(ev, fr, s->u.block.stmts[i]);
        ev->slots.len = mark;
        return f;
    }
    case NC_S_DECL:
        for (uint32_t i = 0; i < s->u.decl.ndecls; i++) {
            const nc_declarator *d = &s->u.decl.decls[i];
            if (!eval(ev, fr, d->init->expr, &v)) return FLOW_FAIL;
            slot sl = {d->var, v};
            nc_vec_push(&ev->slots, sl);
        }
        return FLOW_NORMAL;
    case NC_S_IF:
        if (!eval(ev, fr, s->u.if_.cond, &v)) return FLOW_FAIL;
        return exec(ev, fr, v.b ? s->u.if_.then_s : s->u.if_.else_s);
    case NC_S_WHILE:
    case NC_S_DO: {
        bool first = s->kind == NC_S_DO;
        for (;;) {
            if (!first) {
                if (!eval(ev, fr, s->u.while_.cond, &v)) return FLOW_FAIL;
                if (!v.b) return FLOW_NORMAL;
            }
            first = false;
            bool stop;
            flow f = exec_loop_body(ev, fr, s->u.while_.body, &stop);
            if (stop) return f == FLOW_BREAK ? FLOW_NORMAL : f;
        }
    }
    case NC_S_FOR: {
        size_t mark = ev->slots.len;
        flow res = FLOW_NORMAL;
        if (s->u.for_.init_decl && exec(ev, fr, s->u.for_.init_decl) == FLOW_FAIL) return FLOW_FAIL;
        for (uint32_t i = 0; i < s->u.for_.ninit; i++)
            if (!eval(ev, fr, s->u.for_.init_exprs[i], &v)) return FLOW_FAIL;
        for (;;) {
            if (s->u.for_.cond) {
                if (!eval(ev, fr, s->u.for_.cond, &v)) return FLOW_FAIL;
                if (!v.b) break;
            }
            bool stop;
            flow f = exec_loop_body(ev, fr, s->u.for_.body, &stop);
            if (stop) {
                res = f == FLOW_BREAK ? FLOW_NORMAL : f;
                break;
            }
            for (uint32_t i = 0; i < s->u.for_.nstep; i++)
                if (!eval(ev, fr, s->u.for_.step[i], &v)) return FLOW_FAIL;
        }
        ev->slots.len = mark;
        return res;
    }
    case NC_S_RETURN:
        if (s->u.ret && !eval(ev, fr, s->u.ret, &fr->ret)) return FLOW_FAIL;
        return FLOW_RETURN;
    case NC_S_EXPR: return eval(ev, fr, s->u.expr, &v) ? FLOW_NORMAL : FLOW_FAIL;
    case NC_S_BREAK: return FLOW_BREAK;
    case NC_S_CONTINUE: return FLOW_CONTINUE;
    case NC_S_EMPTY: return FLOW_NORMAL;
    default: fail_at(ev, s->span, "an unsupported statement"); return FLOW_FAIL;
    }
}

static bool call(ceval *ev, const nc_fn_info *fn, const nc_cval *args, nc_span span, nc_cval *out)
{
    if (!fn->const_ok) return fail_at(ev, span, "a call to a constexpr function that cannot be evaluated");
    if (ev->depth >= DEPTH_LIMIT) return fail_at(ev, span, "constexpr calls nested more than 256 deep");
    ev->depth++;
    frame fr = {ev->slots.len, fn, {0}};
    const nc_decl *d = fn->decl;
    for (uint32_t i = 0; i < fn->nparams; i++) {
        slot sl = {d->u.fn.params[i].var, args[i]};
        nc_vec_push(&ev->slots, sl);
    }
    flow f = exec(ev, &fr, d->u.fn.body);
    ev->slots.len = fr.base;
    ev->depth--;
    if (f == FLOW_FAIL) return false;
    if (f != FLOW_RETURN) return fail_at(ev, d->u.fn.name_span, "the function ended without returning a value");
    *out = fr.ret;
    if (out->kind == NC_CV_INT && nc_ty_is_float(nc_ty_repr(fn->ret))) *out = nc_cv_float(nc_cv_to_double(*out));
    return true;
}

bool nc_constfn_call(nc_sema *sm, const nc_fn_info *fn, const nc_cval *args, nc_span call_span, nc_cval *out)
{
    ceval ev;
    memset(&ev, 0, sizeof ev);
    ev.sm = sm;
    ev.call_span = call_span;
    bool ok = call(&ev, fn, args, call_span, out);
    nc_vec_free(&ev.slots);
    return ok;
}
