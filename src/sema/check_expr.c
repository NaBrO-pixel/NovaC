/* Expression type checking and constant folding (NOVAC_TYPE_SYSTEM.md §2,
 * §5, §9).
 *
 * Untyped constants: integer and float literals without a suffix have an
 * "untyped" type and an exact value. Arithmetic between untyped constants
 * is folded exactly; when an untyped constant meets a typed operand or a
 * typed context it takes that type, and it is an error (E4041) if the
 * value does not fit. Operators that need a width (wrapping arithmetic,
 * bitwise operators, shifts, `~`) give untyped operands the expected type
 * if it is an integer type, otherwise `i32`.
 *
 * Implicit conversions between typed operands happen only at coercion
 * sites (initialisation, assignment, arguments, return), never between the
 * operands of a binary operator (D-037). */
#include "sema/sema_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

static const nc_type *check_expr(nc_sema *sm, nc_expr **slot, const nc_type *expected);
static bool pointee_ok(nc_sema *sm, const nc_type *pt, nc_span span, const char *what);
static bool root_is_mutable_static(const nc_expr *e);

static const nc_type *set_type(nc_expr *e, const nc_type *t)
{
    e->type = t;
    return t;
}

static const nc_type *fail(nc_expr *e)
{
    e->cval.kind = NC_CV_NONE;
    return set_type(e, nc_ty_error());
}

static bool is_const(const nc_expr *e)
{
    return e->cval.kind != NC_CV_NONE;
}

static const char *fmt_cval(nc_cval v, char *buf, size_t n)
{
    nc_cv_format(v, buf, n);
    return buf;
}

/* ---- coercion ------------------------------------------------------------------------ */

static void round_to(nc_expr *e, const nc_type *ft)
{
    double d = nc_cv_to_double(e->cval);
    if (ft->prim == NC_PRIM_F32) d = (double)(float)d;
    e->cval = nc_cv_float(d);
}

/* Implicit address conversions (NOVAC_TYPE_SYSTEM.md §5.1): T* -> const T*,
 * T& -> const T&, and a reference to a raw pointer of the same constness
 * or more. A pointer never becomes a reference; `const` is never removed. */
/* `T[N]&` -> `slice<T>`, `const T[N]&` / `T[N]&` -> `slice<const T>`,
 * `slice<T>` -> `slice<const T>` (NOVAC_TYPE_SYSTEM.md §5.1). */
static bool slice_widens(const nc_type *from, const nc_type *to)
{
    if (!nc_ty_is_slice(to)) return false;
    if (nc_ty_is_ref(from) && nc_ty_is_array(from->elem))
        return from->elem->elem == to->elem && (to->pointee_const || !from->pointee_const);
    return nc_ty_is_slice(from) && from->elem == to->elem && to->pointee_const && !from->pointee_const;
}

static bool addr_widens(const nc_type *from, const nc_type *to)
{
    if (!nc_ty_is_addr(from) || !nc_ty_is_addr(to) || from->elem != to->elem || from == to) return false;
    if (nc_ty_is_ptr(from) && nc_ty_is_ref(to)) return false;
    return to->pointee_const || !from->pointee_const;
}

/* `R fn(P)` -> `R unsafe fn(P)`: a safe function may be called where an
 * unsafe one is expected, not the reverse (D-088). */
static bool fn_widens(const nc_type *from, const nc_type *to)
{
    if (!nc_ty_is_fn(from) || !nc_ty_is_fn(to) || from->fn_unsafe || !to->fn_unsafe) return false;
    if (from->elem != to->elem || from->nparams != to->nparams || from->c_conv != to->c_conv || from->fn_variadic != to->fn_variadic)
        return false;
    for (uint32_t i = 0; i < from->nparams; i++)
        if (from->params[i] != to->params[i]) return false;
    return true;
}

bool nc_coerce(nc_sema *sm, nc_expr **slot, const nc_type *to, const char *what)
{
    nc_expr *e = *slot;
    const nc_type *from = e->type;
    char buf[64];
    if (nc_ty_is_error(from) || nc_ty_is_error(to) || from == to) return true;

    if (nc_ty_is_optional(to) && !nc_ty_is_optional(from) && from->kind != NC_TY_NULL) {
        /* T -> optional<T>: some(v) (NOVAC_TYPE_SYSTEM.md §4.1) */
        if (!nc_coerce(sm, slot, to->elem, what)) return false;
        nc_expr *conv = nc_arena_alloc(&sm->s->arena, sizeof *conv);
        conv->kind = NC_E_IMPLICIT;
        conv->span = (*slot)->span;
        conv->u.convert.operand = *slot;
        conv->type = to;
        *slot = conv;
        return true;
    }
    if (nc_ty_is_untyped(from) && e->kind == NC_E_COND) {
        /* `c ? 1 : 2` is untyped only while both branches are: the type it
         * takes is the type of each branch, or lowering would meet an
         * untyped branch (D-091). */
        bool ok = nc_coerce(sm, &e->u.cond.then_e, to, what);
        ok &= nc_coerce(sm, &e->u.cond.else_e, to, what);
        if (!ok) {
            fail(e);
            return false;
        }
        set_type(e, to);
        return true;
    }
    if (from->kind == NC_TY_UNTYPED_INT) {
        if (nc_ty_is_integer(to)) {
            if (nc_cv_fits(e->cval, to)) {
                set_type(e, to);
                return true;
            }
            nc_diag_error(NC_DIAG(sm), e->span, "E4041", "integer constant %s does not fit in '%s' (%s)",
                          fmt_cval(e->cval, buf, sizeof buf), nc_type_name(to), what);
            fail(e);
            return false;
        }
        if (to->kind == NC_TY_PARAM && (to->param_bounds & NC_PB_INTEGER)) {
            /* `T: Integer` (D-084): a constant every integer type holds; the
             * instance checks it again against the actual type. */
            if (!e->cval.neg && e->cval.mag <= 127) {
                set_type(e, to);
                return true;
            }
            nc_diag_error(NC_DIAG(sm), e->span, "E4041", "integer constant %s may not fit in the type parameter '%s' (%s)",
                          fmt_cval(e->cval, buf, sizeof buf), nc_type_name(to), what);
            nc_diag_help(NC_DIAG(sm), "only 0 to 127 fit every integer type; take the value as a parameter of type T");
            fail(e);
            return false;
        }
        if (nc_ty_is_float(to)) {
            if (nc_cv_int_exact_in_float(e->cval, to)) {
                round_to(e, to);
                set_type(e, to);
                return true;
            }
            nc_diag_error(NC_DIAG(sm), e->span, "E4041",
                          "integer constant %s cannot be represented exactly in '%s' (%s)",
                          fmt_cval(e->cval, buf, sizeof buf), nc_type_name(to), what);
            fail(e);
            return false;
        }
        nc_diag_error(NC_DIAG(sm), e->span, "E4001", "mismatched types in %s: expected '%s', found an integer constant",
                      what, nc_type_name(to));
        fail(e);
        return false;
    }
    if (from->kind == NC_TY_UNTYPED_FLOAT) {
        if (nc_ty_is_float(to)) {
            round_to(e, to);
            set_type(e, to);
            return true;
        }
        nc_diag_error(NC_DIAG(sm), e->span, "E4001",
                      "mismatched types in %s: expected '%s', found a floating-point constant", what,
                      nc_type_name(to));
        if (nc_ty_is_integer(to))
            nc_diag_help(NC_DIAG(sm), "convert explicitly with `%s(...)`; it truncates toward zero", nc_type_name(to));
        fail(e);
        return false;
    }
    if (from->kind == NC_TY_NULL) {
        if (nc_ty_is_ptr(to)) {
            set_type(e, to);
            return true;
        }
        nc_diag_error(NC_DIAG(sm), e->span, "E4001", "mismatched types in %s: expected '%s', found `null`", what,
                      nc_type_name(to));
        if (nc_ty_is_optional(to)) nc_diag_help(NC_DIAG(sm), "an optional without a value is `none`");
        fail(e);
        return false;
    }
    if (addr_widens(from, to) || slice_widens(from, to) || nc_ty_widens(from, to) || fn_widens(from, to)) {
        nc_expr *conv = nc_arena_alloc(&sm->s->arena, sizeof *conv);
        conv->kind = NC_E_IMPLICIT;
        conv->span = e->span;
        conv->u.convert.operand = e;
        conv->type = to;
        conv->cval = e->cval; /* widening preserves the value */
        *slot = conv;
        return true;
    }
    nc_diag_error(NC_DIAG(sm), e->span, "E4001", "mismatched types in %s: expected '%s', found '%s'", what,
                  nc_type_name(to), nc_type_name(from));
    if (nc_ty_is_numeric(from) && nc_ty_is_numeric(to))
        nc_diag_help(NC_DIAG(sm), "convert explicitly with `%s(...)` (D-010)", nc_type_name(to));
    else if (nc_ty_is_ptr(from) && nc_ty_is_ptr(to) && from->pointee_const && !to->pointee_const && from->elem == to->elem)
        nc_diag_help(NC_DIAG(sm), "a pointer to const cannot become a pointer to non-const (`ptr_cast_mut` is unsafe)");
    else if (nc_ty_is_ptr(from) && nc_ty_is_ptr(to))
        nc_diag_help(NC_DIAG(sm), "convert the pointer explicitly with `ptr_cast::<%s>(...)`", nc_type_name(to));
    fail(e);
    return false;
}

void nc_default_untyped(nc_sema *sm, nc_expr **slot)
{
    const nc_type *t = (*slot)->type;
    if (nc_ty_is_null(t)) {
        nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4001", "the pointer type of `null` cannot be inferred here");
        nc_diag_help(NC_DIAG(sm), "write the type, e.g. `u8* p = null;`");
        fail(*slot);
        return;
    }
    if (t && t->kind == NC_TY_UNTYPED_INT)
        nc_coerce(sm, slot, nc_ty_prim(NC_PRIM_I32), "the default type 'i32' of an integer constant");
    else if (t && t->kind == NC_TY_UNTYPED_FLOAT)
        nc_coerce(sm, slot, nc_ty_prim(NC_PRIM_F64), "the default type 'f64' of a floating-point constant");
}

/* Untyped integer operand of an operator that needs a width. */
static void concretize(nc_sema *sm, nc_expr **slot, const nc_type *expected, const char *what)
{
    if ((*slot)->type && (*slot)->type->kind == NC_TY_UNTYPED_INT) {
        const nc_type *t = nc_ty_is_integer(expected) ? expected : nc_ty_prim(NC_PRIM_I32);
        nc_coerce(sm, slot, t, what);
    }
}

/* ---- operator helpers ------------------------------------------------------------------ */

/* Bring two checked operands to one type. Untyped constants adopt the
 * other operand's type; two typed operands must already agree (D-037). */
static const nc_type *unify(nc_sema *sm, const char *op, nc_span op_span, nc_expr **l, nc_expr **r)
{
    const nc_type *lt = (*l)->type, *rt = (*r)->type;
    char what[64];
    snprintf(what, sizeof what, "an operand of '%s'", op);
    if (nc_ty_is_error(lt) || nc_ty_is_error(rt)) return nc_ty_error();
    if (nc_ty_is_untyped(lt) && nc_ty_is_untyped(rt)) {
        if (lt->kind == NC_TY_UNTYPED_FLOAT || rt->kind == NC_TY_UNTYPED_FLOAT) {
            if (lt->kind == NC_TY_UNTYPED_INT) {
                (*l)->cval = nc_cv_float(nc_cv_to_double((*l)->cval));
                set_type(*l, nc_ty_untyped_float());
            }
            if (rt->kind == NC_TY_UNTYPED_INT) {
                (*r)->cval = nc_cv_float(nc_cv_to_double((*r)->cval));
                set_type(*r, nc_ty_untyped_float());
            }
            return nc_ty_untyped_float();
        }
        return nc_ty_untyped_int();
    }
    if (nc_ty_is_untyped(lt) || nc_ty_is_null(lt)) return nc_coerce(sm, l, rt, what) ? rt : nc_ty_error();
    if (nc_ty_is_untyped(rt) || nc_ty_is_null(rt)) return nc_coerce(sm, r, lt, what) ? lt : nc_ty_error();
    if (lt == rt) return lt;
    if (nc_ty_is_ptr(lt) && nc_ty_is_ptr(rt) && lt->elem == rt->elem) {
        /* `T*` and `const T*` meet at `const T*`. */
        const nc_type *c = nc_ty_ptr(sm->s, lt->elem, true);
        bool ok = nc_coerce(sm, l, c, what);
        ok &= nc_coerce(sm, r, c, what);
        return ok ? c : nc_ty_error();
    }
    nc_diag_error(NC_DIAG(sm), op_span, "E4010", "operands of '%s' have different types '%s' and '%s'", op,
                  nc_type_name(lt), nc_type_name(rt));
    if (nc_ty_is_numeric(lt) && nc_ty_is_numeric(rt)) {
        const nc_type *wide = nc_ty_widens(lt, rt) ? rt : nc_ty_widens(rt, lt) ? lt : NULL;
        if (wide)
            nc_diag_help(NC_DIAG(sm), "convert the other operand explicitly with `%s(...)`; operands are not "
                                      "converted implicitly (D-037)", nc_type_name(wide));
        else
            nc_diag_help(NC_DIAG(sm), "convert one operand explicitly with a conversion such as `%s(...)` (D-010)",
                         nc_type_name(lt));
    }
    return nc_ty_error();
}

static nc_span op_span(nc_expr *e)
{
    /* Point at the whole expression; the operator token is not stored. */
    return e->span;
}

static const nc_type *const_overflow(nc_sema *sm, nc_expr *e, const nc_type *t)
{
    nc_diag_error(NC_DIAG(sm), e->span, "E4040", "constant expression overflows '%s'", nc_type_name(t));
    nc_diag_help(NC_DIAG(sm), "this operation would always panic at run time; use `+%%`, `-%%` or `*%%` for "
                              "wrapping arithmetic (D-009)");
    return fail(e);
}

/* Whether `+ - *` wrap here: @overflow(wrap) on the function or module (D-016). */
static bool wraps(const nc_sema *sm)
{
    return sm->cur_fn ? sm->cur_fn->overflow_wrap : sm->module_wrap;
}

/* Fold `a op b` for integer constants of type t (typed or untyped). */
static const nc_type *fold_int_arith(nc_sema *sm, nc_expr *e, nc_binop op, nc_cval a, nc_cval b, const nc_type *t)
{
    nc_cval r = {0}, q, rem;
    bool ok = true;
    bool untyped = t->kind == NC_TY_UNTYPED_INT;
    switch (op) {
    case NC_BIN_ADD: ok = nc_cv_add(a, b, &r); break;
    case NC_BIN_SUB: ok = nc_cv_sub(a, b, &r); break;
    case NC_BIN_MUL: ok = nc_cv_mul(a, b, &r); break;
    case NC_BIN_DIV:
    case NC_BIN_MOD:
        if (b.mag == 0) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4040", "division by zero in a constant expression");
            return fail(e);
        }
        nc_cv_divmod(a, b, &q, &rem);
        r = op == NC_BIN_DIV ? q : rem;
        /* MIN % -1 panics like MIN / -1 (NOVAC_TYPE_SYSTEM.md §2.2). */
        if (op == NC_BIN_MOD && !untyped && b.neg && b.mag == 1 && !nc_cv_fits(nc_cv_neg(a), t)) ok = false;
        break;
    default: break;
    }
    if (!untyped && wraps(sm) && (op == NC_BIN_ADD || op == NC_BIN_SUB || op == NC_BIN_MUL) && (!ok || !nc_cv_fits(r, t))) {
        nc_u128 x = nc_cv_bits(a, t), y = nc_cv_bits(b, t);
        e->cval = nc_cv_from_bits(op == NC_BIN_ADD ? x + y : op == NC_BIN_SUB ? x - y : x * y, t);
        return set_type(e, t);
    }
    if (!ok) {
        if (untyped) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4040", "constant expression is too large (beyond 64 bits)");
            return fail(e);
        }
        return const_overflow(sm, e, t);
    }
    if (!untyped && !nc_cv_fits(r, t)) return const_overflow(sm, e, t);
    e->cval = r;
    return set_type(e, t);
}

static const nc_type *fold_float_arith(nc_expr *e, nc_binop op, double a, double b, const nc_type *t)
{
    double r = 0;
    switch (op) {
    case NC_BIN_ADD: r = a + b; break;
    case NC_BIN_SUB: r = a - b; break;
    case NC_BIN_MUL: r = a * b; break;
    case NC_BIN_DIV: r = a / b; break;
    default: break;
    }
    if (t->kind == NC_TY_PRIM && t->prim == NC_PRIM_F32) r = (double)(float)r;
    e->cval = nc_cv_float(r);
    return set_type(e, t);
}

/* `p + n`, `p - n` (pointer) and `p - q` (isize): unsafe (NOVAC_MEMORY_MODEL.md §6.1). */
static const nc_type *check_ptr_arith(nc_sema *sm, nc_expr *e)
{
    nc_binop op = e->u.binary.op;
    const nc_type *pt = e->u.binary.lhs->type;
    bool ok = pointee_ok(sm, pt, e->u.binary.lhs->span, "pointer arithmetic");
    nc_check_value(sm, &e->u.binary.rhs, NULL);
    nc_expr *peek = e->u.binary.rhs;
    if (op == NC_BIN_SUB && (nc_ty_is_ptr(peek->type) || nc_ty_is_null(peek->type))) {
        const nc_type *t = unify(sm, "-", e->span, &e->u.binary.lhs, &e->u.binary.rhs);
        if (nc_ty_is_error(t) || !ok) return fail(e);
        if (nc_ty_size(pt->elem) == 0) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "the difference of pointers to the zero-sized type '%s' is undefined",
                          nc_type_name(pt->elem));
            return fail(e);
        }
        if (!nc_sema_require_unsafe(sm, e->span, "pointer arithmetic")) return fail(e);
        return set_type(e, nc_ty_prim(NC_PRIM_ISIZE));
    }
    /* Re-check the offset in its own context (an untyped constant becomes isize). */
    if (nc_ty_is_untyped(peek->type)) {
        ok &= nc_coerce(sm, &e->u.binary.rhs, nc_ty_prim(NC_PRIM_ISIZE), "a pointer offset");
    } else if (!nc_ty_is_error(peek->type) && peek->type != nc_ty_prim(NC_PRIM_ISIZE) &&
               peek->type != nc_ty_prim(NC_PRIM_USIZE)) {
        nc_diag_error(NC_DIAG(sm), peek->span, "E4001", "a pointer offset must have type 'isize' or 'usize', found '%s'",
                      nc_type_name(peek->type));
        ok = false;
    }
    if (!ok || nc_ty_is_error(e->u.binary.rhs->type)) return fail(e);
    if (!nc_sema_require_unsafe(sm, e->span, "pointer arithmetic")) return fail(e);
    return set_type(e, pt);
}

/* A type parameter bounded by `Integer` (D-069): it has the integer
 * operators (D-084). */
static bool int_param(const nc_type *t)
{
    return t->kind == NC_TY_PARAM && (t->param_bounds & NC_PB_INTEGER);
}

static nc_expr *synth(nc_sema *sm, nc_expr_kind kind, nc_span span, const nc_type *t);
static nc_expr *synth_unary(nc_sema *sm, nc_unop op, nc_expr *operand, const nc_type *t);
static void check_call_borrows(nc_sema *sm, nc_expr *e, bool two_phase_receiver);
static void check_packed_borrow(nc_sema *sm, const nc_expr *e);

/* An operator on a struct, union, enum or type parameter that implements
 * its core.ops interface (D-084): the checked call `a.m(&b)` (`a.m()` for
 * one operand) of the operands, which are checked already. NULL, with
 * nothing reported, when t does not implement it. */
static nc_expr *op_call(nc_sema *sm, uint8_t op, const nc_type *t, nc_expr *a, nc_expr *b, nc_span span)
{
    nc_iface *ifc = sm->s->op_ifaces[op];
    if (!ifc || !(nc_ty_is_struct(t) || nc_ty_is_union(t) || nc_ty_is_enum(t) || t->kind == NC_TY_PARAM || nc_ty_is_slice(t)))
        return NULL; /* a slice: `str`, which core.ops implements (D-090) */
    if (!nc_sema_implements(sm, t, ifc)) return NULL;
    nc_sym name = ifc->decl->u.iface.items[0]->u.fn.name;
    nc_fn_info *fn = nc_sema_find_method_at(sm, t, name, span);
    if (!fn || nc_ty_is_error(fn->ret)) return NULL;
    const nc_type *r = nc_ty_ref(sm->s, t, true);
    uint32_t n = b ? 2 : 1;
    nc_expr **args = nc_arena_alloc(&sm->s->arena, n * sizeof *args);
    nc_expr *ops[2] = {a, b};
    for (uint32_t i = 0; i < n; i++) {
        if (root_is_mutable_static(ops[i]) && !nc_sema_require_unsafe(sm, ops[i]->span, "borrowing a mutable static"))
            return NULL;
        check_packed_borrow(sm, ops[i]);
        args[i] = synth_unary(sm, NC_UN_ADDR, ops[i], r);
    }
    nc_expr *callee = synth(sm, NC_E_NAME, span, nc_ty_error());
    callee->u.name = name;
    callee->binding_kind = NC_BIND_FN;
    callee->binding = fn;
    nc_expr *call = synth(sm, NC_E_CALL, span, fn->ret);
    call->u.call.callee = callee;
    call->u.call.args = args;
    call->u.call.nargs = n;
    check_call_borrows(sm, call, false);
    return call;
}

/* The help for an operator t lacks: the core.ops interface to implement. */
static void op_help(nc_sema *sm, const nc_type *t, const char *iface)
{
    if (nc_ty_is_struct(t) || nc_ty_is_union(t) || nc_ty_is_enum(t))
        nc_diag_help(NC_DIAG(sm), "implement `core.ops.%s` for '%s' (D-084)", iface, nc_type_name(t));
    else if (t->kind == NC_TY_PARAM && strcmp(iface, "Neg") == 0)
        nc_diag_help(NC_DIAG(sm), "bound it: `%s: ops.Neg` (import core.ops, D-084)", t->name);
    else if (t->kind == NC_TY_PARAM)
        nc_diag_help(NC_DIAG(sm), "bound it: `%s: ops.%s` (import core.ops), or `%s: Integer` (D-084)", t->name, iface, t->name);
}

static const nc_type *check_arith(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    nc_binop op = e->u.binary.op;
    const char *sp = nc_binop_spelling(op);
    nc_check_value(sm, &e->u.binary.lhs, expected);
    if (nc_ty_is_ptr(e->u.binary.lhs->type) && (op == NC_BIN_ADD || op == NC_BIN_SUB)) return check_ptr_arith(sm, e);
    nc_check_value(sm, &e->u.binary.rhs, expected);
    const nc_type *t = unify(sm, sp, op_span(e), &e->u.binary.lhs, &e->u.binary.rhs);
    if (nc_ty_is_error(t)) return fail(e);
    nc_expr *l = e->u.binary.lhs, *r = e->u.binary.rhs;
    bool is_float = t->kind == NC_TY_UNTYPED_FLOAT || nc_ty_is_float(t);
    bool is_int = t->kind == NC_TY_UNTYPED_INT || nc_ty_is_integer(t) || int_param(t);
    if (!is_float && !is_int) {
        static const uint8_t ops[] = {[NC_BIN_ADD] = NC_OP_ADD, [NC_BIN_SUB] = NC_OP_SUB, [NC_BIN_MUL] = NC_OP_MUL,
                                      [NC_BIN_DIV] = NC_OP_DIV, [NC_BIN_MOD] = NC_OP_REM};
        nc_expr *call = op_call(sm, ops[op], t, l, r, e->span);
        if (call) {
            *e = *call;
            return e->type;
        }
        static const char *const names[] = {"", "Eq", "Ord", "Add", "Sub", "Mul", "Div", "Rem", "Neg"};
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'", sp, nc_type_name(t));
        op_help(sm, t, names[ops[op]]);
        return fail(e);
    }
    if (is_float && op == NC_BIN_MOD) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%%' cannot be applied to floating-point type '%s'",
                      nc_type_name(t));
        return fail(e);
    }
    if (!(is_const(l) && is_const(r))) {
        if (is_int && (op == NC_BIN_DIV || op == NC_BIN_MOD) && is_const(r) && r->cval.mag == 0) {
            nc_diag_warning(NC_DIAG(sm), r->span, "W4002", "division by zero always panics at run time");
        }
        return set_type(e, t);
    }
    if (is_float) return fold_float_arith(e, op, nc_cv_to_double(l->cval), nc_cv_to_double(r->cval), t);
    return fold_int_arith(sm, e, op, l->cval, r->cval, t);
}

/* Wrapping arithmetic and bitwise operators: need a concrete width. */
static const nc_type *check_bits_op(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    nc_binop op = e->u.binary.op;
    const char *sp = nc_binop_spelling(op);
    bool bitwise = op == NC_BIN_BITAND || op == NC_BIN_BITOR || op == NC_BIN_BITXOR;
    nc_check_value(sm, &e->u.binary.lhs, expected);
    nc_check_value(sm, &e->u.binary.rhs, expected);
    char what[64];
    snprintf(what, sizeof what, "an operand of '%s'", sp);
    /* Two untyped operands: pick the width now; one untyped adopts the other. */
    if (nc_ty_is_untyped(e->u.binary.lhs->type) && nc_ty_is_untyped(e->u.binary.rhs->type)) {
        concretize(sm, &e->u.binary.lhs, expected, what);
        concretize(sm, &e->u.binary.rhs, expected, what);
    }
    const nc_type *t = unify(sm, sp, op_span(e), &e->u.binary.lhs, &e->u.binary.rhs);
    if (nc_ty_is_error(t)) return fail(e);
    nc_expr *l = e->u.binary.lhs, *r = e->u.binary.rhs;
    if (bitwise && nc_ty_is_bool(t)) {
        if (is_const(l) && is_const(r)) {
            bool a = l->cval.b, b = r->cval.b;
            e->cval = nc_cv_bool(op == NC_BIN_BITAND ? (a && b) : op == NC_BIN_BITOR ? (a || b) : (a != b));
        }
        return set_type(e, t);
    }
    if (!nc_ty_is_integer(t) && !int_param(t)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'", sp, nc_type_name(t));
        return fail(e);
    }
    if (is_const(l) && is_const(r)) {
        nc_u128 a = nc_cv_bits(l->cval, t), b = nc_cv_bits(r->cval, t), x = 0;
        switch (op) {
        case NC_BIN_WADD: x = a + b; break;
        case NC_BIN_WSUB: x = a - b; break;
        case NC_BIN_WMUL: x = a * b; break;
        case NC_BIN_BITAND: x = a & b; break;
        case NC_BIN_BITOR: x = a | b; break;
        case NC_BIN_BITXOR: x = a ^ b; break;
        default: break;
        }
        e->cval = nc_cv_from_bits(x, t);
    }
    return set_type(e, t);
}

/* Check the right operand of a shift: an unsigned integer (E4013). */
static bool check_shift_amount(nc_sema *sm, nc_expr **slot)
{
    nc_check_value(sm, slot, NULL);
    nc_expr *r = *slot;
    if (nc_ty_is_error(r->type)) return false;
    if (r->type->kind == NC_TY_UNTYPED_INT) {
        if (r->cval.neg) {
            nc_diag_error(NC_DIAG(sm), r->span, "E4013", "shift amount must not be negative");
            fail(r);
            return false;
        }
        return nc_coerce(sm, slot, nc_ty_prim(NC_PRIM_U32), "a shift amount");
    }
    if (!nc_ty_is_integer(r->type) || nc_ty_is_signed(r->type)) {
        nc_diag_error(NC_DIAG(sm), r->span, "E4013", "shift amount must have an unsigned integer type, found '%s'",
                      nc_type_name(r->type));
        if (nc_ty_is_integer(r->type))
            nc_diag_help(NC_DIAG(sm), "convert it with `u32(...)`, which panics if it is negative");
        fail(r);
        return false;
    }
    return true;
}

static const nc_type *check_shift(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    nc_binop op = e->u.binary.op;
    nc_check_value(sm, &e->u.binary.lhs, expected);
    concretize(sm, &e->u.binary.lhs, expected, "the left operand of a shift");
    bool amount_ok = check_shift_amount(sm, &e->u.binary.rhs);
    nc_expr *l = e->u.binary.lhs, *r = e->u.binary.rhs;
    const nc_type *t = l->type;
    if (nc_ty_is_error(t) || !amount_ok) return fail(e);
    if (int_param(t)) return set_type(e, t); /* D-084 */
    if (!nc_ty_is_integer(t)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'",
                      nc_binop_spelling(op), nc_type_name(t));
        return fail(e);
    }
    if (is_const(r) && r->cval.mag >= nc_ty_bits(t)) {
        char buf[64];
        nc_diag_error(NC_DIAG(sm), r->span, "E4040", "shift amount %s is too large for '%s' (%u bits)",
                      fmt_cval(r->cval, buf, sizeof buf), nc_type_name(t), nc_ty_bits(t));
        return fail(e);
    }
    if (is_const(l) && is_const(r)) {
        unsigned n = (unsigned)r->cval.mag;
        if (op == NC_BIN_SHL) {
            e->cval = nc_cv_from_bits(nc_cv_bits(l->cval, t) << n, t);
        } else {
            nc_u128 x = l->cval.neg ? (nc_u128)0 - l->cval.mag : l->cval.mag; /* 128-bit pattern */
            nc_u128 y = l->cval.neg ? ~((~x) >> n) : x >> n;                   /* arithmetic for negatives */
            e->cval = nc_cv_from_bits(y, t);
        }
    }
    return set_type(e, t);
}

static bool is_addr_of(const nc_expr *e)
{
    return e->kind == NC_E_UNARY && (e->u.unary.op == NC_UN_ADDR || e->u.unary.op == NC_UN_ADDR_MUT);
}

static const nc_type *check_compare(nc_sema *sm, nc_expr *e)
{
    nc_binop op = e->u.binary.op;
    const char *sp = nc_binop_spelling(op);
    /* `p == &x`: a pointer operand gives `&x` its expected type. */
    nc_expr **first = &e->u.binary.lhs, **second = &e->u.binary.rhs;
    if (is_addr_of(*first) && !is_addr_of(*second)) {
        first = &e->u.binary.rhs;
        second = &e->u.binary.lhs;
    }
    const nc_type *ft = nc_check_value(sm, first, NULL);
    nc_check_value(sm, second, nc_ty_is_ptr(ft) ? ft : NULL);
    const nc_type *t = unify(sm, sp, op_span(e), &e->u.binary.lhs, &e->u.binary.rhs);
    set_type(e, nc_ty_prim(NC_PRIM_BOOL));
    if (nc_ty_is_error(t)) return e->type;
    bool equality = op == NC_BIN_EQ || op == NC_BIN_NE;
    bool numeric = nc_ty_is_untyped(t) || nc_ty_is_numeric(t) || nc_ty_is_ptr(t) || /* pointers: address order */
                   (t->kind == NC_TY_PARAM && (t->param_bounds & NC_PB_INTEGER));          /* D-070 */
    if (!(numeric || (equality && (nc_ty_is_bool(t) || nc_ty_is_enum(t))))) {
        /* core.ops (D-084): `a == b` is `a.eq(&b)`, `a != b` is `!a.eq(&b)`,
         * `a < b` is `a.cmp(&b) < 0`. */
        nc_expr *call = op_call(sm, equality ? NC_OP_EQ : NC_OP_ORD, t, e->u.binary.lhs, e->u.binary.rhs, e->span);
        if (call && equality) {
            if (op == NC_BIN_EQ) {
                *e = *call;
            } else {
                e->kind = NC_E_UNARY;
                e->u.unary.op = NC_UN_NOT;
                e->u.unary.operand = call;
            }
            return set_type(e, nc_ty_prim(NC_PRIM_BOOL));
        }
        if (call) {
            e->u.binary.lhs = call;
            e->u.binary.rhs = synth(sm, NC_E_INT, e->span, nc_ty_prim(NC_PRIM_I32));
            e->u.binary.rhs->cval = nc_cv_int(false, 0);
            return e->type;
        }
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'", sp, nc_type_name(t));
        op_help(sm, t, equality ? "Eq" : "Ord");
        return e->type;
    }
    nc_expr *l = e->u.binary.lhs, *r = e->u.binary.rhs;
    if (!is_const(l) || !is_const(r)) return e->type;
    int c;
    bool unordered = false;
    if (nc_ty_is_bool(t)) {
        c = l->cval.b == r->cval.b ? 0 : 1;
    } else if (t->kind == NC_TY_UNTYPED_FLOAT || nc_ty_is_float(t)) {
        double a = nc_cv_to_double(l->cval), b = nc_cv_to_double(r->cval);
        unordered = isnan(a) || isnan(b);
        c = a < b ? -1 : a > b ? 1 : 0;
    } else {
        c = nc_cv_cmp(l->cval, r->cval);
    }
    bool v = false;
    switch (op) {
    case NC_BIN_LT: v = !unordered && c < 0; break;
    case NC_BIN_LE: v = !unordered && c <= 0; break;
    case NC_BIN_GT: v = !unordered && c > 0; break;
    case NC_BIN_GE: v = !unordered && c >= 0; break;
    case NC_BIN_EQ: v = !unordered && c == 0; break;
    case NC_BIN_NE: v = unordered || c != 0; break;
    default: break;
    }
    e->cval = nc_cv_bool(v);
    return e->type;
}

static bool require_bool(nc_sema *sm, nc_expr *operand, const char *op)
{
    if (nc_ty_is_error(operand->type) || nc_ty_is_bool(operand->type)) return true;
    nc_diag_error(NC_DIAG(sm), operand->span, "E4011", "operator '%s' requires 'bool' operands, found '%s'", op,
                  nc_type_name(operand->type));
    return false;
}

static const nc_type *check_logical(nc_sema *sm, nc_expr *e)
{
    const nc_type *b = nc_ty_prim(NC_PRIM_BOOL);
    const char *sp = nc_binop_spelling(e->u.binary.op);
    nc_check_value(sm, &e->u.binary.lhs, b);
    nc_check_value(sm, &e->u.binary.rhs, b);
    bool ok = require_bool(sm, e->u.binary.lhs, sp);
    ok &= require_bool(sm, e->u.binary.rhs, sp);
    if (!ok || nc_ty_is_error(e->u.binary.lhs->type) || nc_ty_is_error(e->u.binary.rhs->type)) {
        e->cval.kind = NC_CV_NONE;
        return set_type(e, ok ? b : nc_ty_error());
    }
    nc_expr *l = e->u.binary.lhs, *r = e->u.binary.rhs;
    if (is_const(l) && is_const(r))
        e->cval = nc_cv_bool(e->u.binary.op == NC_BIN_AND ? l->cval.b && r->cval.b : l->cval.b || r->cval.b);
    return set_type(e, b);
}

static const nc_type *check_binary(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    switch (e->u.binary.op) {
    case NC_BIN_ADD: case NC_BIN_SUB: case NC_BIN_MUL: case NC_BIN_DIV: case NC_BIN_MOD:
        return check_arith(sm, e, expected);
    case NC_BIN_WADD: case NC_BIN_WSUB: case NC_BIN_WMUL:
    case NC_BIN_BITAND: case NC_BIN_BITOR: case NC_BIN_BITXOR:
        return check_bits_op(sm, e, expected);
    case NC_BIN_SHL: case NC_BIN_SHR:
        return check_shift(sm, e, expected);
    case NC_BIN_LT: case NC_BIN_LE: case NC_BIN_GT: case NC_BIN_GE: case NC_BIN_EQ: case NC_BIN_NE:
        return check_compare(sm, e);
    case NC_BIN_AND: case NC_BIN_OR:
        return check_logical(sm, e);
    case NC_BIN_NONE: break;
    }
    return fail(e);
}

/* ---- names, fields, indexing --------------------------------------------------------------- */

/* Whether t holds, anywhere by value, a reference or slice to something
 * that itself holds references: through such a parameter a function could
 * store another parameter's reference (D-088). An aggregate whose fields
 * are not resolved yet is assumed to. */
static bool holds_nested_ref(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_REF:
    case NC_TY_SLICE: return nc_ty_has_ref(t->elem);
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return holds_nested_ref(t->elem);
    case NC_TY_RESULT: return holds_nested_ref(t->elem) || holds_nested_ref(t->err);
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (!nc_ty_has_ref(t)) return false;
        if (t->agg->state != NC_LAYOUT_DONE) return true;
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (holds_nested_ref(t->agg->fields[i].type)) return true;
        return false;
    default: return false;
    }
}

/* The function pointer type of function `fn` used as a value (D-049):
 * `@callconv(c)` for extern "C" functions. */
const nc_type *nc_sema_fn_value_type(nc_sema *sm, const nc_fn_info *fn, nc_span span)
{
    if (!fn->ret || nc_ty_is_error(fn->ret)) return nc_ty_error();
    for (uint32_t i = 0; i < fn->nparams; i++)
        if (nc_ty_is_error(fn->params[i])) return nc_ty_error();
    if (fn->is_generic) {
        nc_diag_error(NC_DIAG(sm), span, "E4104", "the generic function '%s' cannot be used as a value",
                      nc_sema_sym(sm, fn->decl->u.fn.name));
        nc_diag_help(NC_DIAG(sm), "call it, or wrap one instance in a non-generic function");
        return nc_ty_error();
    }
    /* A function type names no lifetimes, so it cannot say that one
     * parameter may store another's reference (D-088): a parameter may hold
     * references, but none to something that itself holds references. */
    for (uint32_t i = 0; i < fn->nparams; i++) {
        const nc_type *p = fn->params[i];
        if (!holds_nested_ref(p)) continue;
        nc_diag_error(NC_DIAG(sm), span, "E4104", "'%s' cannot be used as a value: its parameter %u, of type '%s', holds a reference to references",
                      nc_sema_sym(sm, fn->decl->u.fn.name), i + 1, nc_type_name(p));
        nc_diag_help(NC_DIAG(sm), "a function pointer type cannot relate the lifetimes of its parameters; call the function directly");
        return nc_ty_error();
    }
    /* An unsafe function, a method (its receiver is the first parameter)
     * and a variadic C function each have a pointer type (D-088). */
    return nc_ty_fn_ex(sm->s, fn->ret, fn->params, fn->nparams, fn->is_c, fn->decl->u.fn.is_unsafe, fn->variadic);
}

/* `m.name` for an imported module m (D-063): rewritten in place to the
 * NAME `name` looked up in m. An import's name cannot be shadowed by a
 * local (E3002), so `m` here is always the module. */
static nc_sema *expr_module(nc_sema *sm, const nc_expr *e)
{
    if (e->kind == NC_E_NAME) return e->module ? NULL : nc_sema_module_alias(sm, e->u.name); /* never shadowed (E3030) */
    if (e->kind != NC_E_MEMBER) return NULL;
    /* `a.b` where `a` re-exports the module `b` (D-079). */
    nc_sema *outer = expr_module(sm, e->u.member.base);
    return outer ? nc_sema_reexported_module(outer, e->u.member.name) : NULL;
}

static void qualify(nc_sema *sm, nc_expr *e)
{
    if (e->kind != NC_E_MEMBER) return;
    nc_sema *mod = expr_module(sm, e->u.member.base);
    if (!mod) return;
    nc_sym name = e->u.member.name;
    e->kind = NC_E_NAME;
    e->u.name = name;
    e->module = mod;
}

/* A NAME that is not a local variable: a module-level item. */
static const nc_type *check_module_name(nc_sema *sm, nc_expr *e)
{
    const char *name = nc_sema_sym(sm, e->u.name);
    nc_module_sym *ms = nc_sema_expr_msym(sm, e, true);
    if (!ms) {
        if (!e->module) nc_diag_error(NC_DIAG(sm), e->span, "E3001", "use of undeclared name '%s'", name);
        return fail(e);
    }
    switch (ms->kind) {
    case NC_MSYM_FN:
        e->binding_kind = NC_BIND_FN;
        e->binding = ms->info;
        return set_type(e, nc_sema_fn_value_type(sm, ms->info, e->span));
    case NC_MSYM_CONST: {
        nc_const_info *c = nc_sema_const(sm, ms);
        if (c->state != NC_LAYOUT_DONE) return fail(e);
        if (c->is_cstr) { /* D-052: the name stands for its literal */
            e->kind = NC_E_CSTRING;
            e->u.str = c->str;
            return set_type(e, c->type);
        }
        e->cval = c->value;
        return set_type(e, c->type);
    }
    case NC_MSYM_STATIC: {
        nc_static_info *st = nc_sema_static(sm, ms);
        if (!st->type || nc_ty_is_error(st->type)) return fail(e);
        if (!st->is_const && !nc_sema_require_unsafe(sm, e->span, "accessing a mutable static")) return fail(e);
        e->binding_kind = NC_BIND_STATIC;
        e->binding = st;
        return set_type(e, st->type);
    }
    case NC_MSYM_IFACE:
        nc_diag_error(NC_DIAG(sm), e->span, "E4083", "'%s' is an interface, not a value", name);
        return fail(e);
    case NC_MSYM_AGGREGATE:
    case NC_MSYM_ENUM:
    case NC_MSYM_TYPEDEF: break;
    }
    nc_diag_error(NC_DIAG(sm), e->span, "E4083", "'%s' is a type, not a value", name);
    return fail(e);
}

static const nc_type *check_name(nc_sema *sm, nc_expr *e)
{
    if (e->module) return check_module_name(sm, e);
    bool poisoned;
    nc_var *v = nc_scope_use(sm, e->u.name, e->span, &poisoned);
    if (poisoned) return fail(e);
    if (v) {
        e->binding_kind = NC_BIND_VAR;
        e->binding = v;
        return set_type(e, v->type);
    }
    /* A constant generic parameter (D-083): its value in an instance, an
     * unknown value of its type in the generic definition. */
    for (uint32_t i = 0; i < sm->ntp; i++)
        if (sm->tp_names[i] == e->u.name && nc_ty_is_const_param(sm->tp_types[i])) {
            const nc_type *p = sm->tp_types[i];
            if (p->kind == NC_TY_VALUE) {
                e->cval = p->cv;
            } else {
                e->binding_kind = NC_BIND_CPARAM;
                e->binding = (void *)p;
            }
            return set_type(e, p->elem);
        }
    return check_module_name(sm, e);
}

/* Does e use a constant generic parameter of its generic definition? */
bool nc_sema_mentions_cparam(const nc_expr *e)
{
    if (!e) return false;
    switch (e->kind) {
    case NC_E_NAME: return e->binding_kind == NC_BIND_CPARAM;
    case NC_E_UNARY: return nc_sema_mentions_cparam(e->u.unary.operand);
    case NC_E_BINARY: return nc_sema_mentions_cparam(e->u.binary.lhs) || nc_sema_mentions_cparam(e->u.binary.rhs);
    case NC_E_CONVERT:
    case NC_E_IMPLICIT: return nc_sema_mentions_cparam(e->u.convert.operand);
    case NC_E_COND:
        return nc_sema_mentions_cparam(e->u.cond.cond) || nc_sema_mentions_cparam(e->u.cond.then_e) ||
               nc_sema_mentions_cparam(e->u.cond.else_e);
    default: return false;
    }
}

/* The type a NAME denotes if it names a type rather than a value
 * (`Color.Red`, `sizeof(Point)`), else NULL. */
static const nc_type *name_as_type(nc_sema *sm, nc_expr *e)
{
    if (e->kind == NC_E_GENERIC) { /* `Cell::<i32>.new(x)`: an instance of a generic type (D-065) */
        nc_expr *b = e->u.generic.base;
        qualify(sm, b);
        nc_module_sym *ms = NULL;
        if (b->kind == NC_E_NAME && b->module) ms = nc_sema_expr_msym(sm, b, false);
        else if (b->kind == NC_E_NAME && !nc_scope_lookup(sm, b->u.name)) ms = nc_sema_find_module_sym(sm, b->u.name);
        if (!ms || ms->kind != NC_MSYM_AGGREGATE || !ms->info || !((nc_aggregate *)ms->info)->is_generic) return NULL;
        nc_type_expr te = {0};
        te.kind = NC_TE_PATH;
        te.span = e->span;
        te.u.path.args = e->u.generic.args;
        te.u.path.nargs = e->u.generic.nargs;
        return nc_sema_generic_type(sm, ms->info, &te);
    }
    qualify(sm, e);
    if (e->kind == NC_E_NAME && e->module) {
        nc_module_sym *qms = nc_sema_expr_msym(sm, e, false);
        return qms ? nc_sema_msym_type(sm, qms) : NULL;
    }
    if (e->kind != NC_E_NAME || nc_scope_lookup(sm, e->u.name)) return NULL;
    if (sm->self_type && strcmp(nc_sema_sym(sm, e->u.name), "Self") == 0) return sm->self_type;
    nc_module_sym *ms = nc_sema_find_module_sym(sm, e->u.name);
    if (ms) return nc_sema_msym_type(sm, ms);
    return nc_sema_ffi_type(sm, nc_sema_sym(sm, e->u.name)); /* c_int(x), sizeof(c_long) */
}

static const char *agg_kind(const nc_type *t)
{
    return nc_ty_is_union(t) ? "union" : "struct";
}

/* `base.name` where base has type bt. `reading`: the field's value is read
 * (union fields can only be written in safe code). */
/* Is field i of agg visible here? Fields are private to the module that
 * declares the type unless `public` (NOVAC_SPEC.md §5.2, D-063). */
static bool field_visible(nc_sema *sm, const nc_aggregate *agg, uint32_t i)
{
    return !agg->home || agg->home == sm || agg->fields[i].is_public;
}

static const nc_type *field_access(nc_sema *sm, nc_expr *e, const nc_type *bt, bool reading)
{
    const char *fname = nc_sema_sym(sm, e->u.member.name);
    if (nc_ty_is_error(bt)) return fail(e);
    if (nc_ty_is_slice(bt)) {
        if (strcmp(fname, "len") != 0) {
            nc_diag_error(NC_DIAG(sm), e->u.member.name_span, "E4084", "a slice has no member '%s'; it has `len`, "
                          "`sub(a, b)` and `as_ptr()`", fname);
            return fail(e);
        }
        e->binding_kind = NC_BIND_FIELD;
        e->binding = (void *)(uintptr_t)1; /* { ptr, len } */
        return set_type(e, nc_ty_prim(NC_PRIM_USIZE));
    }
    if (!nc_ty_is_struct(bt) && !nc_ty_is_union(bt)) {
        nc_diag_error(NC_DIAG(sm), e->u.member.name_span, "E4075", "type '%s' has no fields, so it has no field '%s'",
                      nc_type_name(bt), fname);
        return fail(e);
    }
    nc_aggregate *agg = bt->agg;
    for (uint32_t i = 0; i < agg->nfields; i++) {
        if (agg->fields[i].name != e->u.member.name) continue;
        if (!field_visible(sm, agg, i)) {
            nc_diag_error(NC_DIAG(sm), e->u.member.name_span, "E3032", "field '%s' of '%s' is private to its module", fname,
                          nc_type_name(bt));
            return fail(e);
        }
        if (agg->is_union && reading && !nc_sema_require_unsafe(sm, e->span, "reading a union field")) return fail(e);
        e->binding_kind = NC_BIND_FIELD;
        e->binding = (void *)(uintptr_t)i;
        return set_type(e, agg->fields[i].type);
    }
    nc_diag_error(NC_DIAG(sm), e->u.member.name_span, "E4084", "%s '%s' has no field named '%s'", agg_kind(bt),
                  nc_type_name(bt), fname);
    nc_diag_note(NC_DIAG(sm), agg->span, "'%s' is declared here", nc_type_name(bt));
    return fail(e);
}

/* `E.name` for an enum type E. */
static const nc_type *enumerator(nc_sema *sm, nc_expr *e, const nc_type *et)
{
    nc_expr *base = e->u.member.base;
    if (!nc_ty_is_enum(et)) {
        nc_diag_error(NC_DIAG(sm), base->span, "E4083", "'%s' is a type, not a value", nc_sema_sym(sm, base->u.name));
        return fail(e);
    }
    base->type = et;
    if (!nc_sema_complete(sm, et, base->span)) return fail(e);
    nc_enum_type *en = et->en;
    for (uint32_t i = 0; i < en->nitems; i++)
        if (en->items[i].name == e->u.member.name) {
            e->cval = en->items[i].value;
            return set_type(e, et);
        }
    nc_diag_error(NC_DIAG(sm), e->u.member.name_span, "E4084", "enum '%s' has no enumerator named '%s'", et->name,
                  nc_sema_sym(sm, e->u.member.name));
    nc_diag_note(NC_DIAG(sm), en->span, "'%s' is declared here", et->name);
    return fail(e);
}

/* The pointee of a pointer about to be accessed through: not void, and
 * complete. Reports at `span`. */
static bool pointee_ok(nc_sema *sm, const nc_type *pt, nc_span span, const char *what)
{
    if (nc_ty_is_void(pt->elem)) {
        nc_diag_error(NC_DIAG(sm), span, "E4011", "%s is not possible through '%s': the pointee has no type", what,
                      nc_type_name(pt));
        nc_diag_help(NC_DIAG(sm), "convert it first, e.g. `ptr_cast::<u8*>(p)`");
        return false;
    }
    return nc_sema_complete(sm, pt->elem, span);
}

/* A pointer offset (`p + n`, `p[n]`): `isize` or `usize`; an untyped
 * constant becomes `isize`. */
static bool check_offset(nc_sema *sm, nc_expr **slot, const char *what)
{
    const nc_type *isize = nc_ty_prim(NC_PRIM_ISIZE), *usize = nc_ty_prim(NC_PRIM_USIZE);
    nc_check_value(sm, slot, isize);
    const nc_type *t = (*slot)->type;
    if (nc_ty_is_error(t)) return false;
    if (t->kind == NC_TY_UNTYPED_INT) return nc_coerce(sm, slot, isize, what) && !nc_ty_is_error((*slot)->type);
    if (t == isize || t == usize) return true;
    nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4001", "%s must have type 'isize' or 'usize', found '%s'", what,
                  nc_type_name(t));
    if (nc_ty_is_integer(t)) nc_diag_help(NC_DIAG(sm), "convert it with `isize(...)` or `usize(...)`");
    fail(*slot);
    return false;
}

/* `p->f` where p has type pt. */
static const nc_type *arrow_access(nc_sema *sm, nc_expr *e, const nc_type *pt, bool reading)
{
    if (nc_ty_is_error(pt)) return fail(e);
    if (!nc_ty_is_addr(pt)) {
        nc_diag_error(NC_DIAG(sm), e->u.member.base->span, "E4011", "'->' needs a reference or pointer, found '%s'",
                      nc_type_name(pt));
        if (nc_ty_is_struct(pt) || nc_ty_is_union(pt)) nc_diag_help(NC_DIAG(sm), "use '.' for a value (D-006)");
        return fail(e);
    }
    if (!pointee_ok(sm, pt, e->u.member.base->span, "member access")) return fail(e);
    /* Through a reference this is safe; through a raw pointer it is not. */
    if (nc_ty_is_ptr(pt) && !nc_sema_require_unsafe(sm, e->span, "member access through a raw pointer")) return fail(e);
    return field_access(sm, e, pt->elem, reading);
}

static bool is_destructor(const nc_fn_info *fn);
static void destructor_call(nc_sema *sm, nc_span span, const nc_type *t);

/* `Point.len` as a value (D-088): the method or associated function as a
 * function pointer; a method's receiver is its first parameter. False,
 * with nothing reported, when et has no such function (an enumerator). */
static bool method_value(nc_sema *sm, nc_expr *e, const nc_type *et)
{
    if (nc_ty_is_enum(et) && et->en)
        for (uint32_t i = 0; i < et->en->nitems; i++)
            if (et->en->items[i].name == e->u.member.name) return false;
    unsigned errors = sm->s->diag.errors;
    nc_fn_info *fn = nc_sema_find_method_at(sm, et, e->u.member.name, e->u.member.name_span);
    if (!fn) {
        if (sm->s->diag.errors == errors) return false;
        fail(e); /* a generic impl's bounds unmet, reported */
        return true;
    }
    if (is_destructor(fn)) {
        destructor_call(sm, e->u.member.name_span, et);
        fail(e);
        return true;
    }
    nc_sym name = e->u.member.name;
    e->kind = NC_E_NAME;
    e->u.name = name;
    e->module = NULL;
    e->binding_kind = NC_BIND_FN;
    e->binding = fn;
    set_type(e, nc_sema_fn_value_type(sm, fn, e->span));
    return true;
}

static const nc_type *check_member(nc_sema *sm, nc_expr *e)
{
    if (e->kind == NC_E_ARROW) return arrow_access(sm, e, nc_check_value(sm, &e->u.member.base, NULL), true);
    const nc_type *et = name_as_type(sm, e->u.member.base);
    if (et && method_value(sm, e, et)) return e->type;
    if (et) return enumerator(sm, e, et);
    const nc_type *bt = nc_check_value(sm, &e->u.member.base, NULL);
    if (nc_ty_is_addr(bt)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "'.' cannot access a field through the %s type '%s'",
                      nc_ty_is_ref(bt) ? "reference" : "pointer", nc_type_name(bt));
        nc_diag_help(NC_DIAG(sm), "use '->' (D-006)");
        return fail(e);
    }
    return field_access(sm, e, bt, true);
}

/* `base[index]` where base has type bt: a bounds-checked array element, or
 * (unsafe) an element through a pointer. */
static const nc_type *index_access(nc_sema *sm, nc_expr *e, const nc_type *bt)
{
    if (nc_ty_is_ptr(bt)) {
        bool ok = check_offset(sm, &e->u.index.index, "a pointer index");
        if (!ok || !pointee_ok(sm, bt, e->u.index.base->span, "indexing")) return fail(e);
        if (!nc_sema_require_unsafe(sm, e->span, "indexing a raw pointer")) return fail(e);
        return set_type(e, bt->elem);
    }
    const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
    nc_check_value(sm, &e->u.index.index, usize);
    bool ok = nc_coerce(sm, &e->u.index.index, usize, "an array index") && !nc_ty_is_error(e->u.index.index->type);
    if (nc_ty_is_error(bt)) return fail(e);
    if (nc_ty_is_slice(bt)) return ok ? set_type(e, bt->elem) : fail(e); /* checked at run time */
    if (!nc_ty_is_array(bt)) {
        nc_diag_error(NC_DIAG(sm), e->u.index.base->span, "E4074", "cannot index a value of type '%s'", nc_type_name(bt));
        if (nc_ty_is_ref(bt) && nc_ty_is_array(bt->elem)) nc_diag_help(NC_DIAG(sm), "write `(*r)[i]`");
        return fail(e);
    }
    nc_expr *ix = e->u.index.index;
    if (ok && ix->cval.kind == NC_CV_INT && !bt->len_param && ix->cval.mag >= bt->len) {
        nc_diag_error(NC_DIAG(sm), ix->span, "E5040", "index %llu is out of bounds for an array of length %llu",
                      (unsigned long long)ix->cval.mag, (unsigned long long)bt->len);
        return fail(e);
    }
    if (!ok) return fail(e);
    return set_type(e, bt->elem);
}

/* `*p` where p has type pt. */
static const nc_type *deref(nc_sema *sm, nc_expr *e, const nc_type *pt)
{
    if (nc_ty_is_error(pt)) return fail(e);
    if (!nc_ty_is_addr(pt)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "cannot dereference a value of type '%s'", nc_type_name(pt));
        return fail(e);
    }
    if (!pointee_ok(sm, pt, e->span, "dereferencing")) return fail(e);
    if (nc_ty_is_ptr(pt) && !nc_sema_require_unsafe(sm, e->span, "dereferencing a raw pointer")) return fail(e);
    return set_type(e, pt->elem);
}

/* `self` is the receiver parameter, entered in the scope under its keyword
 * name; afterwards the expression is an ordinary NAME. */
static bool self_to_name(nc_sema *sm, nc_expr *e)
{
    e->kind = NC_E_NAME;
    e->u.name = nc_intern_cstr(&sm->s->strtab, "self");
    if (nc_scope_lookup(sm, e->u.name)) return true;
    nc_diag_error(NC_DIAG(sm), e->span, "E3001", "`self` exists only in a method with a `self` parameter");
    fail(e);
    return false;
}

/* How a place is used. Writes and read-writes need a mutable place; taking
 * an address (`&x`) does not; `&mut x` does. Only reads and writes of a
 * mutable static are unsafe, not taking its address. */
typedef enum place_use { USE_WRITE, USE_READ_WRITE, USE_ADDR, USE_ADDR_MUT } place_use;

typedef struct lvalue {
    bool is_place;
    bool immutable;
    int why;           /* immutable because of: 0 a const variable, 1 a const static, 2 a pointer to const,
                        * 3 a slice's length */
    nc_sym name;
    nc_span decl_span;
} lvalue;

static const nc_type *check_lvalue(nc_sema *sm, nc_expr **slot, place_use use, lvalue *lv)
{
    nc_expr *e = *slot;
    bool reading = use == USE_READ_WRITE;
    if (e->kind == NC_E_SELF && !self_to_name(sm, e)) return e->type;
    qualify(sm, e);
    switch (e->kind) {
    case NC_E_NAME: {
        bool poisoned = false;
        nc_var *v = e->module ? NULL : nc_scope_use(sm, e->u.name, e->span, &poisoned);
        if (poisoned) return fail(e);
        if (v) {
            e->binding_kind = NC_BIND_VAR;
            e->binding = v;
            *lv = (lvalue){true, v->is_const, 0, v->name, v->span};
            return set_type(e, v->type);
        }
        nc_module_sym *ms = nc_sema_expr_msym(sm, e, false);
        if (!ms || ms->kind != NC_MSYM_STATIC) break;
        nc_static_info *st = nc_sema_static(sm, ms);
        if (!st->type || nc_ty_is_error(st->type)) return fail(e);
        if (!st->is_const && use != USE_ADDR && use != USE_ADDR_MUT &&
            !nc_sema_require_unsafe(sm, e->span, "accessing a mutable static"))
            return fail(e);
        e->binding_kind = NC_BIND_STATIC;
        e->binding = st;
        *lv = (lvalue){true, st->is_const, 1, st->name, st->span};
        return set_type(e, st->type);
    }
    case NC_E_MEMBER: {
        if (name_as_type(sm, e->u.member.base)) break;
        const nc_type *bt = check_lvalue(sm, &e->u.member.base, use, lv);
        if (nc_ty_is_addr(bt)) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "'.' cannot access a field through the pointer type '%s'",
                          nc_type_name(bt));
            nc_diag_help(NC_DIAG(sm), "use '->' (D-006)");
            return fail(e);
        }
        if (nc_ty_is_slice(bt)) *lv = (lvalue){true, true, 3, 0, NC_NO_SPAN};
        return field_access(sm, e, bt, reading);
    }
    case NC_E_ARROW: {
        const nc_type *pt = nc_check_value(sm, &e->u.member.base, NULL);
        const nc_type *t = arrow_access(sm, e, pt, reading);
        if (nc_ty_is_addr(pt)) *lv = (lvalue){true, pt->pointee_const, 2, 0, NC_NO_SPAN};
        return t;
    }
    case NC_E_INDEX: {
        /* The base is a place for an array, a value for a pointer. */
        lvalue base_lv = {0};
        const nc_type *bt = check_lvalue(sm, &e->u.index.base, use, &base_lv);
        if (nc_ty_is_ptr(bt) || nc_ty_is_slice(bt)) *lv = (lvalue){true, bt->pointee_const, 2, 0, NC_NO_SPAN};
        else *lv = base_lv;
        return index_access(sm, e, bt);
    }
    case NC_E_UNARY:
        if (e->u.unary.op != NC_UN_DEREF) break;
        {
            const nc_type *pt = nc_check_value(sm, &e->u.unary.operand, NULL);
            const nc_type *t = deref(sm, e, pt);
            if (nc_ty_is_addr(pt)) *lv = (lvalue){true, pt->pointee_const, 2, 0, NC_NO_SPAN};
            return t;
        }
    default: break;
    }
    lv->is_place = false;
    return check_expr(sm, slot, NULL);
}

/* An assignable place: a mutable variable or static, a field or element of
 * one, or a place reached through a pointer to non-const. Returns its
 * type, or the error type (reported). */
static const nc_type *check_place(nc_sema *sm, nc_expr **slot, const char *action, place_use use)
{
    lvalue lv = {0};
    const nc_type *t = check_lvalue(sm, slot, use, &lv);
    if (nc_ty_is_error(t)) return t;
    nc_expr *e = *slot;
    if (!lv.is_place) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4004", "cannot %s this expression; it is not a variable", action);
        return fail(e);
    }
    if (use == USE_ADDR || !lv.immutable) return t;
    if (lv.why == 2) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4004", "cannot %s a place reached through a pointer, reference or slice to const",
                      action);
        return fail(e);
    }
    if (lv.why == 3) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4004", "cannot %s the length of a slice; make a shorter one with `sub`", action);
        return fail(e);
    }
    const char *name = nc_sema_sym(sm, lv.name);
    nc_diag_error(NC_DIAG(sm), e->span, "E4004", "cannot %s immutable %s '%s'", action, lv.why ? "static" : "variable", name);
    nc_diag_note(NC_DIAG(sm), lv.decl_span, "'%s' is declared `const` here", name);
    return fail(e);
}

/* `&x` of a field of a @packed struct may be misaligned (E5050). */
static void check_packed_borrow(nc_sema *sm, const nc_expr *operand)
{
    uint64_t want = nc_ty_align(operand->type);
    if (want <= 1) return;
    for (const nc_expr *e = operand;;) {
        if ((e->kind == NC_E_MEMBER || e->kind == NC_E_ARROW) && e->binding_kind == NC_BIND_FIELD) {
            const nc_type *bt = e->kind == NC_E_ARROW ? e->u.member.base->type->elem : e->u.member.base->type;
            if (nc_ty_is_struct(bt) && bt->agg->packed) {
                nc_diag_error(NC_DIAG(sm), operand->span, "E5050",
                              "a pointer to this field of @packed struct '%s' may be misaligned", nc_type_name(bt));
                nc_diag_help(NC_DIAG(sm), "copy the field to a local variable and take the address of that");
                return;
            }
            if (e->kind == NC_E_ARROW) return;
            e = e->u.member.base;
        } else if (e->kind == NC_E_INDEX && nc_ty_is_array(e->u.index.base->type)) {
            e = e->u.index.base;
        } else {
            return;
        }
    }
}

/* ---- sizes ---------------------------------------------------------------------------------- */

/* `sizeof(T)` for a type parameter T (D-086): its size in each instance;
 * in the generic definition, which is only analysed, a placeholder. */
static const nc_type *type_param_named(nc_sema *sm, const nc_expr *e)
{
    if (e->kind != NC_E_NAME || e->module || nc_scope_lookup(sm, e->u.name)) return NULL;
    for (uint32_t i = 0; i < sm->ntp; i++)
        if (sm->tp_names[i] == e->u.name && !nc_ty_is_const_param(sm->tp_types[i])) return sm->tp_types[i];
    return NULL;
}

static const nc_type *check_size(nc_sema *sm, nc_expr *e)
{
    bool is_size = e->kind == NC_E_SIZEOF;
    const char *what = is_size ? "the operand of 'sizeof'" : "the operand of 'alignof'";
    const nc_type *t;
    bool c;
    if (e->u.size.type) {
        t = nc_sema_value_type(sm, e->u.size.type, &c, false, what);
    } else if ((t = type_param_named(sm, e->u.size.expr)) != NULL) {
        e->u.size.expr->type = t;
    } else if ((t = name_as_type(sm, e->u.size.expr)) != NULL) {
        e->u.size.expr->type = t;
        if (!nc_sema_complete(sm, t, e->u.size.expr->span)) t = nc_ty_error();
    } else {
        /* The operand is type-checked but never evaluated. */
        nc_check_value(sm, &e->u.size.expr, NULL);
        nc_default_untyped(sm, &e->u.size.expr);
        t = e->u.size.expr->type;
    }
    if (nc_ty_is_error(t)) return fail(e);
    e->cval = nc_cv_int(false, is_size ? nc_ty_size(t) : nc_ty_align(t));
    return set_type(e, nc_ty_prim(NC_PRIM_USIZE));
}

static const nc_type *check_offsetof(nc_sema *sm, nc_expr *e)
{
    bool c;
    const nc_type *t = nc_sema_value_type(sm, e->u.offsetof_.type, &c, false, "the operand of 'offsetof'");
    if (nc_ty_is_error(t) || !e->u.offsetof_.field) return fail(e);
    if (!nc_ty_is_struct(t) && !nc_ty_is_union(t)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4075", "'offsetof' needs a struct or union type, found '%s'", nc_type_name(t));
        return fail(e);
    }
    for (uint32_t i = 0; i < t->agg->nfields; i++)
        if (t->agg->fields[i].name == e->u.offsetof_.field) {
            e->cval = nc_cv_int(false, t->agg->fields[i].offset);
            return set_type(e, nc_ty_prim(NC_PRIM_USIZE));
        }
    nc_diag_error(NC_DIAG(sm), e->span, "E4084", "%s '%s' has no field named '%s'", agg_kind(t), nc_type_name(t),
                  nc_sema_sym(sm, e->u.offsetof_.field));
    return fail(e);
}

/* ---- initialiser lists and struct literals (D-043) ------------------------------------------- */

/* Can a member of type t be left out of an initialiser list? It is then
 * zero-initialised, so zero must be a valid value of t. */
static bool zeroable(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_PRIM:
    case NC_TY_PTR:
    case NC_TY_UNION: return true;
    case NC_TY_ARRAY: return zeroable(t->elem);
    case NC_TY_STRUCT:
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (!zeroable(t->agg->fields[i].type)) return false;
        return true;
    case NC_TY_ENUM:
        for (uint32_t i = 0; i < t->en->nitems; i++)
            if (t->en->items[i].value.mag == 0) return true;
        return false;
    default: return false;
    }
}

static nc_expr *new_aggregate(nc_sema *sm, const nc_type *t, uint32_t n, nc_span span)
{
    nc_expr *a = nc_arena_alloc(&sm->s->arena, sizeof *a);
    a->kind = NC_E_AGGREGATE;
    a->span = span;
    a->type = t;
    a->u.agg.nelems = n;
    a->u.agg.elems = n ? nc_arena_alloc(&sm->s->arena, n * sizeof *a->u.agg.elems) : NULL;
    return a;
}

static nc_expr *check_list(nc_sema *sm, nc_init *in, const nc_type *t, const char *what);

/* One member's initialiser: an expression or a nested list. */
static nc_expr *check_member_init(nc_sema *sm, nc_init *v, const nc_type *t, const char *what)
{
    if (v->kind == NC_INIT_LIST) return check_list(sm, v, t, what);
    if (v->kind == NC_INIT_UNINIT) {
        nc_diag_error(NC_DIAG(sm), v->span, "E9001", "`uninit` is not implemented in this version (Phase 4)");
        return NULL;
    }
    nc_check_value(sm, &v->expr, t);
    if (!nc_coerce(sm, &v->expr, t, what) || nc_ty_is_error(v->expr->type)) return NULL;
    return v->expr;
}

static nc_expr *check_array_list(nc_sema *sm, nc_init *in, const nc_type *t, const char *what)
{
    if (in->nitems && t->len_param) { /* D-083 */
        nc_diag_error(NC_DIAG(sm), in->span, "E9001", "only `{}` initialises an array whose length is a constant parameter "
                      "in this version (D-083)");
        return NULL;
    }
    if (in->nitems) {
        if (t->len > NC_MAX_LIST_ELEMS - sm->list_elems) {
            nc_diag_error(NC_DIAG(sm), in->span, "E9005",
                          "initialiser lists for arrays in this module exceed the implementation limit of %llu elements",
                          (unsigned long long)NC_MAX_LIST_ELEMS);
            nc_diag_help(NC_DIAG(sm), "initialise large arrays with `{}` and assign the elements");
            sm->list_elems = NC_MAX_LIST_ELEMS;
            return NULL;
        }
        sm->list_elems += t->len;
    }
    nc_expr *agg = new_aggregate(sm, t, in->nitems ? (uint32_t)t->len : 0, in->span);
    const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
    uint64_t cursor = 0;
    bool ok = true;
    for (uint32_t i = 0; i < in->nitems; i++) {
        nc_init_item *it = &in->items[i];
        if (it->field) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4087", "a field designator cannot initialise an element of '%s'",
                          nc_type_name(t));
            ok = false;
            continue;
        }
        if (it->index) {
            nc_check_value(sm, &it->index, usize);
            if (!nc_coerce(sm, &it->index, usize, "an element designator") || nc_ty_is_error(it->index->type)) {
                ok = false;
                continue;
            }
            if (it->index->cval.kind != NC_CV_INT) {
                nc_diag_error(NC_DIAG(sm), it->index->span, "E4082", "an element designator must be a constant expression");
                ok = false;
                continue;
            }
            if (it->index->cval.mag >= t->len) {
                nc_diag_error(NC_DIAG(sm), it->index->span, "E5040", "index %llu is out of bounds for an array of length %llu",
                              (unsigned long long)it->index->cval.mag, (unsigned long long)t->len);
                ok = false;
                continue;
            }
            cursor = it->index->cval.mag;
        }
        if (cursor >= t->len) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4087", "too many elements in %s: '%s' has %llu", what, nc_type_name(t),
                          (unsigned long long)t->len);
            return NULL;
        }
        if (agg->u.agg.elems[cursor]) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4085", "element %llu is initialised more than once",
                          (unsigned long long)cursor);
            ok = false;
        }
        nc_expr *v = check_member_init(sm, it->value, t->elem, what);
        if (!v) ok = false;
        agg->u.agg.elems[cursor++] = v;
    }
    if (!ok) return NULL;
    if (!zeroable(t->elem)) {
        for (uint64_t k = 0; k < t->len; k++)
            if (!in->nitems || !agg->u.agg.elems[k]) {
                nc_diag_error(NC_DIAG(sm), in->span, "E4081", "element %llu of '%s' is not initialised", (unsigned long long)k,
                              nc_type_name(t));
                nc_diag_help(NC_DIAG(sm), "elements of type '%s' cannot be zero-initialised; give every element a value",
                             nc_type_name(t->elem));
                return NULL;
            }
    }
    return agg;
}

static nc_expr *check_struct_list(nc_sema *sm, nc_init *in, const nc_type *t, const char *what)
{
    nc_aggregate *a = t->agg;
    nc_expr *agg = new_aggregate(sm, t, a->nfields, in->span);
    bool *set = nc_arena_alloc(&sm->s->arena, (a->nfields ? a->nfields : 1) * sizeof *set);
    uint32_t cursor = 0;
    bool ok = true;
    for (uint32_t i = 0; i < in->nitems; i++) {
        nc_init_item *it = &in->items[i];
        if (it->index) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4087", "an element designator cannot initialise a field of '%s'",
                          nc_type_name(t));
            ok = false;
            continue;
        }
        if (it->field) {
            uint32_t f = 0;
            while (f < a->nfields && a->fields[f].name != it->field) f++;
            if (f == a->nfields) {
                nc_diag_error(NC_DIAG(sm), it->span, "E4084", "struct '%s' has no field named '%s'", nc_type_name(t),
                              nc_sema_sym(sm, it->field));
                ok = false;
                continue;
            }
            cursor = f;
        }
        if (cursor >= a->nfields) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4087", "too many values in %s: '%s' has %u field%s", what,
                          nc_type_name(t), a->nfields, a->nfields == 1 ? "" : "s");
            return NULL;
        }
        if (set[cursor]) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4085", "field '%s' is initialised more than once",
                          nc_sema_sym(sm, a->fields[cursor].name));
            ok = false;
        }
        set[cursor] = true;
        char fwhat[128];
        snprintf(fwhat, sizeof fwhat, "field '%s' of '%s'", nc_sema_sym(sm, a->fields[cursor].name), nc_type_name(t));
        nc_expr *v = check_member_init(sm, it->value, a->fields[cursor].type, fwhat);
        if (!v) ok = false;
        agg->u.agg.elems[cursor++] = v;
    }
    if (!ok) return NULL;
    for (uint32_t f = 0; f < a->nfields; f++) {
        if (set[f] || zeroable(a->fields[f].type)) continue;
        nc_diag_error(NC_DIAG(sm), in->span, "E4081", "field '%s' of '%s' is not initialised", nc_sema_sym(sm, a->fields[f].name),
                      nc_type_name(t));
        nc_diag_help(NC_DIAG(sm), "a field of type '%s' cannot be zero-initialised; give it a value",
                     nc_type_name(a->fields[f].type));
        return NULL;
    }
    return agg;
}

static nc_expr *check_union_list(nc_sema *sm, nc_init *in, const nc_type *t, const char *what)
{
    nc_aggregate *a = t->agg;
    if (in->nitems == 0) return new_aggregate(sm, t, 0, in->span);
    if (in->nitems > 1) {
        nc_diag_error(NC_DIAG(sm), in->items[1].span, "E4087", "an initialiser for union '%s' sets exactly one field",
                      nc_type_name(t));
        return NULL;
    }
    nc_init_item *it = &in->items[0];
    uint32_t f = 0;
    if (it->index) {
        nc_diag_error(NC_DIAG(sm), it->span, "E4087", "an element designator cannot initialise a field of '%s'", nc_type_name(t));
        return NULL;
    }
    if (it->field) {
        while (f < a->nfields && a->fields[f].name != it->field) f++;
        if (f == a->nfields) {
            nc_diag_error(NC_DIAG(sm), it->span, "E4084", "union '%s' has no field named '%s'", nc_type_name(t),
                          nc_sema_sym(sm, it->field));
            return NULL;
        }
    }
    (void)what;
    char fwhat[128];
    snprintf(fwhat, sizeof fwhat, "field '%s' of '%s'", nc_sema_sym(sm, a->fields[f].name), nc_type_name(t));
    nc_expr *v = check_member_init(sm, it->value, a->fields[f].type, fwhat);
    if (!v) return NULL;
    nc_expr *agg = new_aggregate(sm, t, 1, in->span);
    agg->u.agg.elems[0] = v;
    agg->u.agg.union_field = f;
    return agg;
}

/* Whether `{}` makes a valid t whatever its fields' visibility: core.sync's
 * types, and structs built only of them (std.sync's mutex), whose zero
 * state is valid (D-070). */
static bool zero_is_valid(const nc_type *t)
{
    if (nc_ty_is_array(t)) return zero_is_valid(t->elem);
    if (!nc_ty_is_struct(t) || t->agg->nfields == 0) return false;
    if (t->agg->sync_prim) return true;
    for (uint32_t i = 0; i < t->agg->nfields; i++)
        if (!zero_is_valid(t->agg->fields[i].type)) return false;
    return true;
}

/* Whether this module could write `{}` for t itself: zero is a valid
 * scalar or raw pointer, and every field of a struct is visible here (or
 * zero-valid by construction). A lock owning its data (mutex<T>,
 * spin_mutex<T>) is zero-valid when its data is, from here (D-078). */
static bool zero_here(nc_sema *sm, const nc_type *t)
{
    if (nc_ty_is_integer(t) || nc_ty_is_float(t) || nc_ty_is_bool(t) || nc_ty_is_ptr(t)) return true;
    if (nc_ty_is_array(t)) return zero_here(sm, t->elem);
    if (zero_is_valid(t)) return true;
    if (!nc_ty_is_struct(t) || t->agg->nfields == 0) return false;
    for (uint32_t i = 0; i < t->agg->nfields; i++) {
        const nc_type *ft = t->agg->fields[i].type;
        if (t->agg->lock_wrapper ? !(zero_is_valid(ft) || zero_here(sm, ft))
                                 : !field_visible(sm, t->agg, i) || !zero_here(sm, ft))
            return false;
    }
    return true;
}

static nc_expr *check_list(nc_sema *sm, nc_init *in, const nc_type *t, const char *what)
{
    if (nc_ty_is_error(t)) return NULL;
    /* A list sets every field, so each must be visible; but `{}` makes the
     * types whose zero state is valid (zero, false, null, unlocked; D-070),
     * and the locks owning data that is (D-078). */
    if ((nc_ty_is_struct(t) || nc_ty_is_union(t)) &&
        !(in->nitems == 0 && (zero_is_valid(t) || (t->agg->lock_wrapper && zero_here(sm, t))))) {
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (!field_visible(sm, t->agg, i)) {
                nc_diag_error(NC_DIAG(sm), in->span, "E3032",
                              "'%s' has the private field '%s', so only its own module can initialise it with braces",
                              nc_type_name(t), nc_sema_sym(sm, t->agg->fields[i].name));
                nc_diag_help(NC_DIAG(sm), "call a function of that module that makes one");
                return NULL;
            }
    }
    if (nc_ty_is_array(t)) return check_array_list(sm, in, t, what);
    if (nc_ty_is_struct(t)) return check_struct_list(sm, in, t, what);
    if (nc_ty_is_union(t)) return check_union_list(sm, in, t, what);
    nc_diag_error(NC_DIAG(sm), in->span, "E4087", "an initialiser list cannot initialise a value of type '%s' (%s)",
                  nc_type_name(t), what);
    nc_diag_help(NC_DIAG(sm), "braces initialise arrays, structs and unions; write the value without braces");
    return NULL;
}

bool nc_sema_check_init(nc_sema *sm, nc_init *in, const nc_type *t, const char *what)
{
    if (in->kind == NC_INIT_EXPR) {
        nc_check_value(sm, &in->expr, t);
        return nc_coerce(sm, &in->expr, t, what) && !nc_ty_is_error(in->expr->type);
    }
    if (in->kind == NC_INIT_UNINIT) {
        nc_diag_error(NC_DIAG(sm), in->span, "E9001", "`uninit` is not implemented in this version (Phase 4)");
        return false;
    }
    nc_expr *agg = check_list(sm, in, t, what);
    if (!agg) return false;
    in->kind = NC_INIT_EXPR;
    in->expr = agg;
    return true;
}

static const nc_type *check_struct_lit(nc_sema *sm, nc_expr **slot)
{
    nc_expr *e = *slot;
    bool c;
    const nc_type *t = nc_sema_value_type(sm, e->u.struct_lit.type, &c, false, "a struct literal");
    if (nc_ty_is_error(t)) return fail(e);
    if (!nc_ty_is_struct(t) && !nc_ty_is_union(t) && !nc_ty_is_array(t)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4087", "'%s' cannot be written as a literal with braces", nc_type_name(t));
        return fail(e);
    }
    nc_init in = {NC_INIT_LIST, e->span, NULL, e->u.struct_lit.items, e->u.struct_lit.nitems};
    char what[96];
    snprintf(what, sizeof what, "a literal of type '%s'", nc_type_name(t));
    nc_expr *agg = check_list(sm, &in, t, what);
    if (!agg) return fail(e);
    *slot = agg;
    return agg->type;
}

/* Whether constant expression e takes a function's address. */
bool nc_const_has_fn_addr(const nc_expr *e)
{
    if (!e) return false;
    if (e->kind == NC_E_NAME) return e->binding_kind == NC_BIND_FN;
    if (e->kind == NC_E_IMPLICIT) return nc_const_has_fn_addr(e->u.convert.operand);
    if (e->kind != NC_E_AGGREGATE) return false;
    for (uint32_t i = 0; i < e->u.agg.nelems; i++)
        if (nc_const_has_fn_addr(e->u.agg.elems[i])) return true;
    return false;
}

bool nc_is_constant_expr(const nc_expr *e)
{
    if (!e) return true; /* a zero-initialised member */
    if (e->cval.kind != NC_CV_NONE || e->kind == NC_E_NULL || e->kind == NC_E_CSTRING) return true;
    if (e->kind == NC_E_NAME && e->binding_kind == NC_BIND_FN) return true; /* a function's address (D-049) */
    if (e->kind == NC_E_IMPLICIT) return nc_is_constant_expr(e->u.convert.operand);
    if (e->kind != NC_E_AGGREGATE) return false;
    for (uint32_t i = 0; i < e->u.agg.nelems; i++)
        if (!nc_is_constant_expr(e->u.agg.elems[i])) return false;
    return true;
}

/* ---- unary ----------------------------------------------------------------------------- */

static const nc_type *check_try(nc_sema *sm, nc_expr *e);

static const nc_type *check_unary(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    nc_unop op = e->u.unary.op;
    nc_expr *operand = e->u.unary.operand;
    char buf[64];
    switch (op) {
    case NC_UN_DEREF: return deref(sm, e, nc_check_value(sm, &e->u.unary.operand, NULL));
    case NC_UN_ADDR:
    case NC_UN_ADDR_MUT: {
        /* `&x` is a reference, `const T&` (`&mut x`: `T&`), unless a raw
         * pointer is expected: then it is that pointer's address (D-044). */
        bool mut = op == NC_UN_ADDR_MUT;
        if (!expected || !nc_ty_is_addr(expected)) expected = NULL;
        const nc_type *t = check_place(sm, &e->u.unary.operand, mut ? "take a mutable pointer to" : "take the address of",
                                       mut ? USE_ADDR_MUT : USE_ADDR);
        if (nc_ty_is_error(t)) return fail(e);
        check_packed_borrow(sm, e->u.unary.operand);
        /* A reference to a mutable static could alias another (taking its raw address is safe). */
        bool as_ref = !expected || nc_ty_is_ref(expected);
        if (as_ref && root_is_mutable_static(e->u.unary.operand) &&
            !nc_sema_require_unsafe(sm, e->span, "borrowing a mutable static"))
            return fail(e);
        /* For a reference parameter `&x` is a borrow; for a raw pointer an address (D-044). */
        return set_type(e, as_ref ? nc_ty_ref(sm->s, t, !mut) : nc_ty_ptr(sm->s, t, !mut));
    }
    case NC_UN_TRY: return check_try(sm, e);
    case NC_UN_PREINC: case NC_UN_PREDEC: case NC_UN_POSTINC: case NC_UN_POSTDEC: {
        bool inc = op == NC_UN_PREINC || op == NC_UN_POSTINC;
        const nc_type *t = check_place(sm, &e->u.unary.operand, inc ? "increment" : "decrement", USE_READ_WRITE);
        if (nc_ty_is_error(t)) return fail(e);
        if (nc_ty_is_ptr(t)) {
            if (!pointee_ok(sm, t, e->span, "pointer arithmetic") ||
                !nc_sema_require_unsafe(sm, e->span, "pointer arithmetic"))
                return fail(e);
            return set_type(e, t);
        }
        if (!nc_ty_is_numeric(t)) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'",
                          inc ? "++" : "--", nc_type_name(t));
            return fail(e);
        }
        return set_type(e, t);
    }
    case NC_UN_NEG:
        /* `-128i8`: negate the literal before range-checking it. */
        if (operand->kind == NC_E_INT && operand->u.int_lit.suffix != NC_SUF_NONE) {
            nc_suffix suf = operand->u.int_lit.suffix;
            const nc_type *t = nc_ty_prim((nc_prim)(NC_PRIM_I8 + (suf - NC_SUF_I8)));
            nc_cval v = nc_cv_int(true, operand->u.int_lit.value);
            set_type(operand, t);
            operand->cval = nc_cv_int(false, operand->u.int_lit.value);
            if (!nc_ty_is_signed(t)) {
                nc_diag_error(NC_DIAG(sm), e->span, "E4012", "unary '-' cannot be applied to unsigned type '%s'",
                              nc_type_name(t));
                return fail(e);
            }
            if (!nc_cv_fits(v, t)) {
                nc_diag_error(NC_DIAG(sm), e->span, "E4041", "integer literal %s does not fit in '%s'",
                              fmt_cval(v, buf, sizeof buf), nc_type_name(t));
                return fail(e);
            }
            e->cval = v;
            return set_type(e, t);
        }
        {
            const nc_type *t = nc_check_value(sm, &e->u.unary.operand, expected);
            operand = e->u.unary.operand;
            if (nc_ty_is_error(t)) return fail(e);
            if (nc_ty_is_integer(t) && !nc_ty_is_signed(t)) {
                nc_diag_error(NC_DIAG(sm), e->span, "E4012", "unary '-' cannot be applied to unsigned type '%s'",
                              nc_type_name(t));
                nc_diag_help(NC_DIAG(sm), "for wrapping negation write `0 -%% x` (D-009)");
                return fail(e);
            }
            if (!nc_ty_is_untyped(t) && !nc_ty_is_numeric(t)) {
                nc_expr *call = op_call(sm, NC_OP_NEG, t, operand, NULL, e->span); /* `-a` is `a.neg()` (D-084) */
                if (call) {
                    *e = *call;
                    return e->type;
                }
                nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '-' cannot be applied to type '%s'",
                              nc_type_name(t));
                op_help(sm, t, "Neg");
                return fail(e);
            }
            if (is_const(operand)) {
                if (operand->cval.kind == NC_CV_FLOAT) {
                    e->cval = nc_cv_float(-operand->cval.f);
                } else {
                    nc_cval v = nc_cv_neg(operand->cval);
                    if (!nc_ty_is_untyped(t) && !nc_cv_fits(v, t)) {
                        if (!wraps(sm)) return const_overflow(sm, e, t);
                        v = nc_cv_from_bits(0 - nc_cv_bits(operand->cval, t), t);
                    }
                    e->cval = v;
                }
            }
            return set_type(e, t);
        }
    case NC_UN_PLUS: {
        const nc_type *t = nc_check_value(sm, &e->u.unary.operand, expected);
        if (nc_ty_is_error(t)) return fail(e);
        if (!nc_ty_is_untyped(t) && !nc_ty_is_numeric(t)) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '+' cannot be applied to type '%s'", nc_type_name(t));
            return fail(e);
        }
        e->cval = e->u.unary.operand->cval;
        return set_type(e, t);
    }
    case NC_UN_NOT: {
        const nc_type *t = nc_check_value(sm, &e->u.unary.operand, nc_ty_prim(NC_PRIM_BOOL));
        if (nc_ty_is_error(t)) return fail(e);
        if (!nc_ty_is_bool(t)) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '!' requires a 'bool' operand, found '%s'",
                          nc_type_name(t));
            if (nc_ty_is_untyped(t) || nc_ty_is_numeric(t))
                nc_diag_help(NC_DIAG(sm), "compare explicitly, e.g. `x == 0`; for bitwise complement use `~`");
            return fail(e);
        }
        if (is_const(e->u.unary.operand)) e->cval = nc_cv_bool(!e->u.unary.operand->cval.b);
        return set_type(e, t);
    }
    case NC_UN_BITNOT: {
        nc_check_value(sm, &e->u.unary.operand, expected);
        concretize(sm, &e->u.unary.operand, expected, "the operand of '~'");
        const nc_type *t = e->u.unary.operand->type;
        if (nc_ty_is_error(t)) return fail(e);
        if (!nc_ty_is_integer(t)) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '~' cannot be applied to type '%s'", nc_type_name(t));
            if (nc_ty_is_bool(t)) nc_diag_help(NC_DIAG(sm), "for logical negation use `!`");
            return fail(e);
        }
        if (is_const(e->u.unary.operand))
            e->cval = nc_cv_from_bits(~nc_cv_bits(e->u.unary.operand->cval, t), t);
        return set_type(e, t);
    }
    }
    return fail(e);
}

/* ---- assignment ---------------------------------------------------------------------------- */

static const nc_type *check_assign(nc_sema *sm, nc_expr *e)
{
    nc_binop op = e->u.binary.op;
    const char *sp = nc_assignop_spelling(op);
    set_type(e, nc_ty_prim(NC_PRIM_VOID));
    const nc_type *lt = check_place(sm, &e->u.binary.lhs, "assign to", op != NC_BIN_NONE ? USE_READ_WRITE : USE_WRITE);
    if (nc_ty_is_ref(lt) && op != NC_BIN_NONE) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to the reference type '%s'", sp,
                      nc_type_name(lt));
        nc_check_value(sm, &e->u.binary.rhs, NULL);
        return e->type;
    }
    char what[96];
    if (e->u.binary.lhs->kind == NC_E_NAME)
        snprintf(what, sizeof what, "the assignment to '%s'", nc_sema_sym(sm, e->u.binary.lhs->u.name));
    else
        snprintf(what, sizeof what, "an assignment");

    if (nc_ty_is_ptr(lt) && (op == NC_BIN_ADD || op == NC_BIN_SUB)) {
        if (check_offset(sm, &e->u.binary.rhs, "a pointer offset") && pointee_ok(sm, lt, e->span, "pointer arithmetic"))
            nc_sema_require_unsafe(sm, e->span, "pointer arithmetic");
        return e->type;
    }
    if (op == NC_BIN_SHL || op == NC_BIN_SHR) {
        bool ok = check_shift_amount(sm, &e->u.binary.rhs);
        if (ok && !nc_ty_is_error(lt) && !nc_ty_is_integer(lt) && !int_param(lt))
            nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'", sp, nc_type_name(lt));
        else if (ok && is_const(e->u.binary.rhs) && !nc_ty_is_error(lt) && !int_param(lt) &&
                 e->u.binary.rhs->cval.mag >= nc_ty_bits(lt))
            nc_diag_error(NC_DIAG(sm), e->u.binary.rhs->span, "E4040", "shift amount is too large for '%s' (%u bits)",
                          nc_type_name(lt), nc_ty_bits(lt));
        return e->type;
    }
    nc_check_value(sm, &e->u.binary.rhs, nc_ty_is_error(lt) ? NULL : lt);
    if (nc_ty_is_error(lt)) return e->type;
    if (!nc_coerce(sm, &e->u.binary.rhs, lt, what)) return e->type;
    if (op == NC_BIN_NONE) return e->type;

    bool ok;
    switch (op) {
    case NC_BIN_ADD: case NC_BIN_SUB: case NC_BIN_MUL: case NC_BIN_DIV: ok = nc_ty_is_numeric(lt) || int_param(lt); break;
    case NC_BIN_MOD: case NC_BIN_WADD: case NC_BIN_WSUB: case NC_BIN_WMUL: ok = nc_ty_is_integer(lt) || int_param(lt); break;
    case NC_BIN_BITAND: case NC_BIN_BITOR: case NC_BIN_BITXOR:
        ok = nc_ty_is_integer(lt) || nc_ty_is_bool(lt) || int_param(lt);
        break;
    default: ok = false; break;
    }
    if (!ok) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4011", "operator '%s' cannot be applied to type '%s'", sp, nc_type_name(lt));
        if (nc_ty_is_struct(lt) || nc_ty_is_union(lt) || nc_ty_is_enum(lt) || lt->kind == NC_TY_PARAM)
            nc_diag_help(NC_DIAG(sm), "compound assignment through core.ops is planned; write `a = a %.*s b` (D-084)",
                         (int)strlen(sp) - 1, sp);
    }
    return e->type;
}

/* ---- calls and conversions ----------------------------------------------------------------- */

static const nc_type *check_convert(nc_sema *sm, nc_expr *e);

/* An argument in the variadic part of a C call: C's default argument
 * promotions are written explicitly, as in Rust (NOVAC_ABI.md §11.1). */
static void check_variadic_arg(nc_sema *sm, nc_expr **slot, const char *fname)
{
    nc_expr *e = *slot;
    const nc_type *t = e->type;
    if (t && t->kind == NC_TY_UNTYPED_INT) {
        nc_coerce(sm, slot, nc_ty_prim(NC_PRIM_I32), "a variadic argument (c_int)");
        return;
    }
    if (t && t->kind == NC_TY_UNTYPED_FLOAT) {
        nc_coerce(sm, slot, nc_ty_prim(NC_PRIM_F64), "a variadic argument (f64)");
        return;
    }
    nc_default_untyped(sm, slot);
    t = (*slot)->type;
    if (nc_ty_is_error(t)) return;
    const nc_type *r = nc_ty_repr(t);
    if (nc_ty_is_aggregate(t)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E7033", "a '%s' cannot be passed to the variadic part of '%s'",
                      nc_type_name(t), fname);
        nc_diag_help(NC_DIAG(sm), "pass a pointer to it");
    } else if (nc_ty_is_float(r) && r->prim == NC_PRIM_F32) {
        nc_diag_error(NC_DIAG(sm), e->span, "E7033", "an 'f32' passed to the variadic part of '%s' must be promoted", fname);
        nc_diag_help(NC_DIAG(sm), "C promotes it to double: write `f64(x)`");
    } else if (nc_ty_is_bool(r) || (nc_ty_is_integer(r) && nc_ty_bits(r) < 32)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E7033", "a '%s' passed to the variadic part of '%s' must be promoted",
                      nc_type_name(t), fname);
        nc_diag_help(NC_DIAG(sm), "C promotes it to int: write `c_int(x)`");
    }
}

/* Is `name` a builtin here, i.e. not shadowed by a local or module item? */
static bool is_builtin_name(nc_sema *sm, const nc_expr *e, const char *name)
{
    return e->kind == NC_E_NAME && !e->module && strcmp(nc_sema_sym(sm, e->u.name), name) == 0 && !nc_scope_lookup(sm, e->u.name) &&
           !nc_sema_find_module_sym(sm, e->u.name);
}

/* volatile_load::<T>(p) and volatile_store::<T>(p, v) (D-027): one access
 * of a scalar T through p that the optimiser neither removes, merges nor
 * reorders with other volatile accesses. */
static const nc_type *check_volatile(nc_sema *sm, nc_expr *e, int kind, nc_type_expr *te)
{
    bool store = kind == NC_BUILTIN_VOLATILE_STORE || kind == NC_BUILTIN_PTR_WRITE;
    bool raw = kind == NC_BUILTIN_PTR_READ || kind == NC_BUILTIN_PTR_WRITE; /* any T (D-072) */
    const char *name = raw ? (store ? "ptr_write" : "ptr_read") : store ? "volatile_store" : "volatile_load";
    uint32_t want = store ? 2 : 1;
    if (e->u.call.nargs != want) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' takes exactly %u argument%s", name, want, want == 1 ? "" : "s");
        for (uint32_t i = 0; i < e->u.call.nargs; i++) nc_check_value(sm, &e->u.call.args[i], NULL);
        return fail(e);
    }
    bool c;
    const nc_type *t = nc_sema_resolve_type(sm, te, &c);
    if (nc_ty_is_error(t)) return fail(e);
    if (raw && nc_ty_is_void(t)) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4007", "'%s' needs a type with values, not 'void'", name);
        return fail(e);
    }
    if (!raw && !(nc_ty_is_integer(t) || nc_ty_is_bool(t) || nc_ty_is_ptr(t) || nc_ty_is_float(t) || nc_ty_is_enum(t) ||
                  (t->kind == NC_TY_PARAM && (t->param_bounds & NC_PB_INTEGER)))) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4007", "'%s' accesses a scalar, not '%s'", name, nc_type_name(t));
        nc_diag_help(NC_DIAG(sm), "access each field of an aggregate separately");
        return fail(e);
    }
    nc_expr **args = e->u.call.args;
    e->kind = NC_E_BUILTIN;
    e->u.builtin.kind = (nc_builtin)kind;
    e->u.builtin.type = te;
    e->u.builtin.operand = args[0];
    e->u.builtin.value = store ? args[1] : NULL;
    const nc_type *pt = nc_ty_ptr(sm->s, t, !store);
    nc_check_value(sm, &e->u.builtin.operand, pt);
    char what[48];
    snprintf(what, sizeof what, "the pointer of '%s'", name);
    bool ok = nc_coerce(sm, &e->u.builtin.operand, pt, what) && !nc_ty_is_error(e->u.builtin.operand->type);
    if (store) {
        snprintf(what, sizeof what, "the value of '%s'", name);
        nc_check_value(sm, &e->u.builtin.value, t);
        ok = nc_coerce(sm, &e->u.builtin.value, t, what) && ok && !nc_ty_is_error(e->u.builtin.value->type);
    }
    if (!ok) return fail(e);
    snprintf(what, sizeof what, "'%s'", name);
    if (!nc_sema_require_unsafe(sm, e->span, what)) return fail(e);
    return set_type(e, store ? nc_ty_prim(NC_PRIM_VOID) : t);
}

/* truncate::<T>(x): an integer to a narrower integer, keeping the low bits;
 * bitcast::<T>(x): the bits of an integer or float as another of the same
 * size (NOVAC_TYPE_SYSTEM.md §5.3). Both are defined for every value.
 * bitcast of arrays and structs is not implemented yet. */
static const nc_type *check_bits_conversion(nc_sema *sm, nc_expr *e, int kind, const nc_type *target, nc_type_expr *te)
{
    bool trunc = kind == NC_BUILTIN_TRUNCATE;
    const char *name = trunc ? "truncate" : "bitcast";
    nc_expr **slot = &e->u.builtin.operand;
    const nc_type *from = nc_check_value(sm, slot, NULL);
    if (nc_ty_is_error(from)) return fail(e);
    if (nc_ty_is_untyped(from)) { /* truncate::<u8>(0x1234): the constant as a 64-bit integer, or 128-bit if it needs it */
        const nc_cval *cv = &(*slot)->cval;
        bool is_int = cv->kind == NC_CV_INT;
        const nc_type *wide =
            is_int && !cv->neg && cv->mag > UINT64_MAX                       ? nc_ty_prim(NC_PRIM_U128)
            : is_int && cv->neg && cv->mag > (nc_u128)INT64_MAX + 1          ? nc_ty_prim(NC_PRIM_I128)
            : is_int && !cv->neg && cv->mag > INT64_MAX                      ? nc_ty_prim(NC_PRIM_U64)
            : nc_ty_prim(nc_ty_is_float(from) || from == nc_ty_untyped_float() ? NC_PRIM_F64 : NC_PRIM_I64);
        if (!nc_coerce(sm, slot, wide, trunc ? "the argument of 'truncate'" : "the argument of 'bitcast'")) return fail(e);
        from = wide;
    }
    if (trunc) {
        if (!nc_ty_is_integer(target) || !nc_ty_is_integer(from) || nc_ty_bits(target) >= nc_ty_bits(from)) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4007", "'truncate' converts an integer to a narrower integer, not '%s' to '%s'",
                          nc_type_name(from), nc_type_name(target));
            if (nc_ty_is_integer(target) && nc_ty_is_integer(from) && nc_ty_bits(target) == nc_ty_bits(from))
                nc_diag_help(NC_DIAG(sm), "use `bitcast::<%s>(...)` between integers of the same width", nc_type_name(target));
            return fail(e);
        }
        return set_type(e, target);
    }
    bool scalar_from = nc_ty_is_integer(from) || nc_ty_is_float(from);
    bool scalar_to = nc_ty_is_integer(target) || nc_ty_is_float(target);
    if (!scalar_from || !scalar_to || nc_ty_size(from) != nc_ty_size(target)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4007", "'%s' reinterprets an integer or float as another of the same size, not '%s' as '%s'",
                      name, nc_type_name(from), nc_type_name(target));
        (void)te;
        return fail(e);
    }
    return set_type(e, target);
}

/* An ordering argument: `relaxed`, `acquire`, `release`, `acq_rel` or
 * `seq_cst`, alone or as the last name of a path (`Ordering.acquire`). */
static int ordering_arg(nc_sema *sm, const nc_expr *a)
{
    static const char *const names[] = {"relaxed", "acquire", "release", "acq_rel", "seq_cst"};
    nc_sym n = a->kind == NC_E_NAME ? a->u.name : a->kind == NC_E_MEMBER ? a->u.member.name : 0;
    if (n)
        for (int k = 0; k < 5; k++)
            if (strcmp(nc_sema_sym(sm, n), names[k]) == 0) return k;
    nc_diag_error(NC_DIAG(sm), a->span, "E4050", "an ordering must be written as `relaxed`, `acquire`, `release`, "
                                                 "`acq_rel` or `seq_cst`");
    return -1;
}

/* The atomic builtins (F-700, D-070). `kind` indexes atomic_names. */
static const char *const atomic_names[] = {"atomic_load",      "atomic_store",     "atomic_swap",
                                           "atomic_fetch_add", "atomic_fetch_sub", "atomic_fetch_and",
                                           "atomic_fetch_or",  "atomic_fetch_xor", "atomic_cas",
                                           "fence",            "compiler_fence"};

static const nc_type *check_atomic(nc_sema *sm, nc_expr *e, int k)
{
    nc_expr *callee = e->u.call.callee;
    const char *name = atomic_names[k];
    bool is_fence = k >= 9;
    uint32_t want = k == 0 ? 2 : k == 8 ? 5 : is_fence ? 1 : 3;
    if (e->u.call.nargs != want) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' takes exactly %u argument%s", name, want, want == 1 ? "" : "s");
        return fail(e);
    }
    nc_expr **args = e->u.call.args;
    if (is_fence) {
        if (callee->kind == NC_E_GENERIC) {
            nc_diag_error(NC_DIAG(sm), callee->span, "E4002", "'%s' takes no type argument", name);
            return fail(e);
        }
        int o = ordering_arg(sm, args[0]);
        if (o < 0) return fail(e);
        if (o == NC_ORD_RELAXED) {
            nc_diag_error(NC_DIAG(sm), args[0]->span, "E4050", "a fence cannot be `relaxed`");
            return fail(e);
        }
        e->kind = NC_E_BUILTIN;
        e->u.builtin.kind = k == 9 ? NC_BUILTIN_FENCE : NC_BUILTIN_COMPILER_FENCE;
        e->u.builtin.type = NULL;
        e->u.builtin.operand = e->u.builtin.value = e->u.builtin.value2 = NULL;
        e->u.builtin.order = (uint8_t)o;
        return set_type(e, nc_ty_prim(NC_PRIM_VOID));
    }
    if (callee->kind != NC_E_GENERIC || callee->u.generic.nargs != 1 || !callee->u.generic.args[0].type) {
        nc_diag_error(NC_DIAG(sm), callee->span, "E4002", "'%s' takes one type argument: `%s::<T>(...)`", name, name);
        return fail(e);
    }
    nc_type_expr *te = callee->u.generic.args[0].type;
    bool c;
    const nc_type *t = nc_sema_resolve_type(sm, te, &c);
    if (nc_ty_is_error(t)) return fail(e);
    bool integer = nc_ty_is_integer(t) || (t->kind == NC_TY_PARAM && (t->param_bounds & NC_PB_INTEGER));
    bool arith = k >= 3 && k <= 7;
    if (!(integer || (!arith && nc_ty_is_ptr(t)))) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4007", "'%s' works on %s, not '%s'", name,
                      arith ? "integers" : "integers and raw pointers", nc_type_name(t));
        if (nc_ty_is_bool(t)) nc_diag_help(NC_DIAG(sm), "use a u8 (core.sync.atomic_bool does)");
        return fail(e);
    }
    int o = ordering_arg(sm, args[want - (k == 8 ? 2 : 1)]);
    int o2 = k == 8 ? ordering_arg(sm, args[4]) : 0;
    if (o < 0 || o2 < 0) return fail(e);
    const char *bad = NULL;
    if (k == 0 && (o == NC_ORD_RELEASE || o == NC_ORD_ACQ_REL)) bad = "a load cannot be `release` or `acq_rel`";
    if (k == 1 && (o == NC_ORD_ACQUIRE || o == NC_ORD_ACQ_REL)) bad = "a store cannot be `acquire` or `acq_rel`";
    if (k == 8 && (o2 == NC_ORD_RELEASE || o2 == NC_ORD_ACQ_REL))
        bad = "the failure ordering of a compare-exchange cannot be `release` or `acq_rel`";
    if (bad) {
        nc_diag_error(NC_DIAG(sm), args[want - 1]->span, "E4050", "%s", bad);
        return fail(e);
    }
    e->kind = NC_E_BUILTIN;
    e->u.builtin.kind = k == 0 ? NC_BUILTIN_ATOMIC_LOAD : k == 1 ? NC_BUILTIN_ATOMIC_STORE : k == 8 ? NC_BUILTIN_ATOMIC_CAS
                                                                                                : NC_BUILTIN_ATOMIC_RMW;
    e->u.builtin.type = te;
    e->u.builtin.operand = args[0];
    e->u.builtin.value = k == 0 ? NULL : args[1];
    e->u.builtin.value2 = k == 8 ? args[2] : NULL;
    e->u.builtin.order = (uint8_t)o;
    e->u.builtin.order2 = (uint8_t)o2;
    e->u.builtin.rmw = (uint8_t)(k == 2 ? NC_RMW_XCHG : k == 3 ? NC_RMW_ADD : k == 4 ? NC_RMW_SUB : k == 5 ? NC_RMW_AND
                                 : k == 6 ? NC_RMW_OR : NC_RMW_XOR);
    const nc_type *pt = nc_ty_ptr(sm->s, t, k == 0);
    nc_check_value(sm, &e->u.builtin.operand, pt);
    bool ok = nc_coerce(sm, &e->u.builtin.operand, pt, "the pointer of an atomic operation") &&
              !nc_ty_is_error(e->u.builtin.operand->type);
    nc_expr **vals[2] = {&e->u.builtin.value, &e->u.builtin.value2};
    for (int i = 0; i < 2; i++) {
        if (!*vals[i]) continue;
        nc_check_value(sm, vals[i], t);
        ok = nc_coerce(sm, vals[i], t, "the value of an atomic operation") && ok && !nc_ty_is_error((*vals[i])->type);
    }
    if (!ok) return fail(e);
    char what[48];
    snprintf(what, sizeof what, "'%s'", name);
    if (!nc_sema_require_unsafe(sm, e->span, what)) return fail(e);
    return set_type(e, k == 1 ? nc_ty_prim(NC_PRIM_VOID) : t);
}

/* addr(p), ptr_cast::<U*>(p), ptr_cast_mut::<U*>(p), ptr_from_addr::<T>(a)
 * (NOVAC_TYPE_SYSTEM.md §5.3). Returns NULL if the call is not one. */
static const nc_type *check_builtin_call(nc_sema *sm, nc_expr *e)
{
    nc_expr *callee = e->u.call.callee;
    nc_expr *base = callee->kind == NC_E_GENERIC ? callee->u.generic.base : callee;
    static const char *const names[] = {"addr", "ptr_cast", "ptr_cast_mut", "ptr_from_addr", "volatile_load",
                                        "volatile_store", "truncate", "bitcast"};
    int kind = -1;
    for (int k = 0; k < 8; k++)
        if (is_builtin_name(sm, base, names[k])) kind = k;
    for (int k = 0; k < 11; k++)
        if (is_builtin_name(sm, base, atomic_names[k])) return check_atomic(sm, e, k);
    for (int k = 0; k < 2; k++)
        if (is_builtin_name(sm, base, k ? "ptr_write" : "ptr_read")) {
            if (callee->kind != NC_E_GENERIC || callee->u.generic.nargs != 1 || !callee->u.generic.args[0].type) {
                nc_diag_error(NC_DIAG(sm), callee->span, "E4002", "'%s' takes one type argument: `%s::<T>(...)`",
                              k ? "ptr_write" : "ptr_read", k ? "ptr_write" : "ptr_read");
                return fail(e);
            }
            return check_volatile(sm, e, k ? NC_BUILTIN_PTR_WRITE : NC_BUILTIN_PTR_READ, callee->u.generic.args[0].type);
        }
    if (is_builtin_name(sm, base, "slice_from_raw")) {
        /* slice_from_raw(p, n) (D-090): the n elements at p as a slice,
         * `slice<const T>` for a `const T*`. Unsafe: nothing checks that p
         * points to n initialised elements that outlive the slice. */
        if (callee->kind == NC_E_GENERIC || e->u.call.nargs != 2) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'slice_from_raw' takes a pointer and a length: `slice_from_raw(p, n)`");
            for (uint32_t i = 0; i < e->u.call.nargs; i++) nc_check_value(sm, &e->u.call.args[i], NULL);
            return fail(e);
        }
        const nc_type *pt = nc_check_value(sm, &e->u.call.args[0], NULL);
        nc_check_value(sm, &e->u.call.args[1], nc_ty_prim(NC_PRIM_USIZE));
        if (nc_ty_is_error(pt)) return fail(e);
        if (!nc_ty_is_ptr(pt) || nc_ty_is_void(pt->elem)) {
            nc_diag_error(NC_DIAG(sm), e->u.call.args[0]->span, "E4001", "'slice_from_raw' takes a 'T*' or 'const T*', not '%s'",
                          nc_type_name(pt));
            return fail(e);
        }
        if (!nc_coerce(sm, &e->u.call.args[1], nc_ty_prim(NC_PRIM_USIZE), "the length of 'slice_from_raw'")) return fail(e);
        if (!nc_sema_require_unsafe(sm, e->span, "'slice_from_raw'")) return fail(e);
        nc_expr *p = e->u.call.args[0], *n = e->u.call.args[1];
        e->kind = NC_E_BUILTIN;
        e->u.builtin.kind = NC_BUILTIN_SLICE_FROM_RAW;
        e->u.builtin.type = NULL;
        e->u.builtin.operand = p;
        e->u.builtin.value = n;
        e->u.builtin.value2 = NULL;
        return set_type(e, nc_ty_slice(sm->s, pt->elem, pt->pointee_const));
    }
    if (is_builtin_name(sm, base, "panic")) {
        /* panic("message") (NOVAC_SPEC.md §11): a string literal, so the
         * message needs no allocation and outlives the panic. */
        if (callee->kind == NC_E_GENERIC || e->u.call.nargs != 1 || e->u.call.args[0]->kind != NC_E_STRING) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'panic' takes one string literal: `panic(\"message\")`");
            for (uint32_t i = 0; i < e->u.call.nargs; i++) nc_check_value(sm, &e->u.call.args[i], NULL);
            return fail(e);
        }
        nc_expr *msg = e->u.call.args[0];
        e->kind = NC_E_BUILTIN;
        e->u.builtin.kind = NC_BUILTIN_PANIC;
        e->u.builtin.type = NULL;
        e->u.builtin.operand = msg;
        e->u.builtin.value = e->u.builtin.value2 = NULL;
        return set_type(e, nc_ty_prim(NC_PRIM_VOID));
    }
    if (kind < 0) return NULL;
    const char *name = names[kind];
    bool generic = kind != NC_BUILTIN_ADDR;
    nc_type_expr *te = NULL;
    if (generic) {
        if (callee->kind != NC_E_GENERIC || callee->u.generic.nargs != 1 || !callee->u.generic.args[0].type) {
            nc_diag_error(NC_DIAG(sm), callee->span, "E4002", "'%s' takes one type argument: `%s::<T>(...)`", name, name);
            return fail(e);
        }
        te = callee->u.generic.args[0].type;
    } else if (callee->kind == NC_E_GENERIC) {
        nc_diag_error(NC_DIAG(sm), callee->span, "E4002", "'addr' takes no type argument");
        return fail(e);
    }
    if (kind == NC_BUILTIN_VOLATILE_LOAD || kind == NC_BUILTIN_VOLATILE_STORE) return check_volatile(sm, e, kind, te);
    if (e->u.call.nargs != 1) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' takes exactly one argument", name);
        for (uint32_t i = 0; i < e->u.call.nargs; i++) nc_check_value(sm, &e->u.call.args[i], NULL);
        return fail(e);
    }
    nc_expr *arg = e->u.call.args[0];
    const nc_type *target = NULL;
    if (te) {
        bool c;
        target = nc_sema_resolve_type(sm, te, &c);
        if (nc_ty_is_error(target)) return fail(e);
    }
    e->kind = NC_E_BUILTIN;
    e->u.builtin.kind = (nc_builtin)kind;
    e->u.builtin.type = te;
    e->u.builtin.operand = arg;
    e->u.builtin.value = NULL;
    nc_expr **slot = &e->u.builtin.operand;
    if (kind == NC_BUILTIN_TRUNCATE || kind == NC_BUILTIN_BITCAST) return check_bits_conversion(sm, e, kind, target, te);
    if (kind == NC_BUILTIN_PTR_FROM_ADDR) {
        const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
        nc_check_value(sm, slot, usize);
        if (!nc_coerce(sm, slot, usize, "the argument of 'ptr_from_addr'") || nc_ty_is_error((*slot)->type)) return fail(e);
        if (!nc_sema_require_unsafe(sm, e->span, "'ptr_from_addr'")) return fail(e);
        return set_type(e, nc_ty_ptr(sm->s, target, false));
    }
    /* `ptr_cast::<U*>(&x)`: any pointer type lets `&x` be a pointer (D-044). */
    const nc_type *any_ptr = target && nc_ty_is_ptr(target) ? target : nc_ty_ptr(sm->s, nc_ty_prim(NC_PRIM_U8), true);
    const nc_type *from = nc_check_value(sm, slot, any_ptr);
    if (nc_ty_is_error(from)) return fail(e);
    /* A C function pointer and a raw pointer convert with ptr_cast, as a C
     * cast does: C structs whose callbacks may be NULL hold them as
     * `c_void*` until `optional` exists (D-049). To a function pointer it
     * is unsafe: nothing checks the address is a function, or not null. */
    if (kind == NC_BUILTIN_PTR_CAST && nc_ty_is_fn(from) && from->c_conv && target && nc_ty_is_ptr(target))
        return set_type(e, target);
    if (kind == NC_BUILTIN_PTR_CAST && target && nc_ty_is_fn(target) && nc_ty_is_ptr(from)) {
        if (!target->c_conv) {
            nc_diag_error(NC_DIAG(sm), te->span, "E4007", "'ptr_cast' converts a pointer only to a C function pointer, not '%s'",
                          nc_type_name(target));
            return fail(e);
        }
        if (!nc_sema_require_unsafe(sm, e->span, "converting a pointer to a function pointer")) return fail(e);
        return set_type(e, target);
    }
    if (!nc_ty_is_ptr(from)) {
        nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4001", "the argument of '%s' must be a pointer, found '%s'", name,
                      nc_type_name(from));
        return fail(e);
    }
    if (kind == NC_BUILTIN_ADDR) return set_type(e, nc_ty_prim(NC_PRIM_USIZE));
    if (!nc_ty_is_ptr(target)) {
        nc_diag_error(NC_DIAG(sm), te->span, "E4007", "'%s' converts to a pointer type, not '%s'", name, nc_type_name(target));
        return fail(e);
    }
    if (kind == NC_BUILTIN_PTR_CAST && from->pointee_const && !target->pointee_const) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4007", "'ptr_cast' cannot remove `const` from '%s'", nc_type_name(from));
        nc_diag_help(NC_DIAG(sm), "`ptr_cast_mut` can, in unsafe code");
        return fail(e);
    }
    if (kind == NC_BUILTIN_PTR_CAST_MUT && !nc_sema_require_unsafe(sm, e->span, "'ptr_cast_mut'")) return fail(e);
    return set_type(e, target);
}

/* ---- methods (NOVAC_TYPE_SYSTEM.md §6) ---------------------------------------------------- */

static nc_expr *synth(nc_sema *sm, nc_expr_kind kind, nc_span span, const nc_type *t)
{
    nc_expr *x = nc_arena_alloc(&sm->s->arena, sizeof *x);
    x->kind = kind;
    x->span = span;
    x->type = t;
    return x;
}

static nc_expr *synth_unary(nc_sema *sm, nc_unop op, nc_expr *operand, const nc_type *t)
{
    nc_expr *x = synth(sm, NC_E_UNARY, operand->span, t);
    x->u.unary.op = op;
    x->u.unary.operand = operand;
    return x;
}

/* The static at the root of a place expression, if it is mutable. */
static bool root_is_mutable_static(const nc_expr *e)
{
    for (;;) {
        if (e->kind == NC_E_NAME)
            return e->binding_kind == NC_BIND_STATIC && !((const nc_static_info *)e->binding)->is_const;
        if (e->kind == NC_E_MEMBER) e = e->u.member.base;
        else if (e->kind == NC_E_INDEX && nc_ty_is_array(e->u.index.base->type)) e = e->u.index.base;
        else return false;
    }
}

/* A receiver passed by value is read: union fields and mutable statics
 * on the way need `unsafe`, as for any read. */
static bool receiver_read_ok(nc_sema *sm, const nc_expr *e)
{
    for (const nc_expr *x = e;;) {
        if (x->kind == NC_E_MEMBER) {
            if (nc_ty_is_union(x->u.member.base->type) && !nc_sema_require_unsafe(sm, x->span, "reading a union field"))
                return false;
            x = x->u.member.base;
        } else if (x->kind == NC_E_INDEX && nc_ty_is_array(x->u.index.base->type)) {
            x = x->u.index.base;
        } else {
            break;
        }
    }
    if (root_is_mutable_static(e) && !nc_sema_require_unsafe(sm, e->span, "accessing a mutable static")) return false;
    return true;
}

static void check_args_unbound(nc_sema *sm, nc_expr *e)
{
    for (uint32_t i = 0; i < e->u.call.nargs; i++) {
        nc_check_value(sm, &e->u.call.args[i], NULL);
        nc_default_untyped(sm, &e->u.call.args[i]);
    }
}

/* ---- format strings (D-066) ---------------------------------------------------------------- */

bool nc_sema_is_fmt_args(nc_sema *sm, const nc_type *t)
{
    if (!nc_ty_is_struct(t) || t->agg->generic || !t->agg->home) return false;
    const nc_sema *home = t->agg->home;
    return strcmp(nc_sema_sym(sm, t->agg->name), "Args") == 0 && home->path.count == 2 &&
           strcmp(nc_sema_sym(sm, home->path.parts[0]), "core") == 0 && strcmp(nc_sema_sym(sm, home->path.parts[1]), "fmt") == 0;
}

static int field_index(nc_sema *sm, const nc_type *t, const char *name)
{
    for (uint32_t i = 0; i < t->agg->nfields; i++)
        if (strcmp(nc_sema_sym(sm, t->agg->fields[i].name), name) == 0) return (int)i;
    return -1;
}

static nc_expr *new_expr(nc_sema *sm, nc_expr_kind kind, nc_span span)
{
    nc_expr *x = nc_arena_alloc(&sm->s->arena, sizeof *x);
    x->kind = kind;
    x->span = span;
    return x;
}

/* An integer constant of type t. */
static nc_expr *int_const(nc_sema *sm, uint64_t v, const nc_type *t, nc_span span)
{
    nc_expr *x = new_expr(sm, NC_E_INT, span);
    x->u.int_lit.value = v;
    nc_check_value(sm, &x, t);
    nc_coerce(sm, &x, t, "a format argument");
    return x;
}

/* Sets field `name` of the Arg aggregate `arg` to *x, converted to its type:
 * integers and floats are widened (lossless: i64, u64, f64) without the
 * implicit-conversion rules, which keep usize from u64 (D-010). */
static void set_field(nc_sema *sm, nc_expr *arg, const char *name, nc_expr *x)
{
    int i = field_index(sm, arg->type, name);
    if (i < 0) nc_ice("sema", "core.fmt.Arg lacks a field the compiler fills");
    const nc_type *ft = arg->type->agg->fields[i].type;
    if (x->type != ft && ((nc_ty_is_integer(x->type) && nc_ty_is_integer(ft)) || (nc_ty_is_float(x->type) && nc_ty_is_float(ft)))) {
        nc_expr *w = new_expr(sm, NC_E_IMPLICIT, x->span);
        w->u.convert.operand = x;
        w->type = ft;
        x = w;
    }
    nc_coerce(sm, &x, ft, "a format argument");
    arg->u.agg.elems[i] = x;
}

/* A format argument x of type t shown through a function of core.fmt
 * (D-085, D-089): Arg.obj is its address and Arg.show the instance
 * `core.fmt.<fn>::<targs>`, or nothing when fn is NULL (a type parameter
 * bounded by Format or Integer, in a generic definition: instances see the
 * type argument). */
static void show_arg(nc_sema *sm, nc_expr *arg, nc_expr *x, const char *fn, const nc_type **targs)
{
    const nc_type *t = x->type;
    if (root_is_mutable_static(x) && !nc_sema_require_unsafe(sm, x->span, "borrowing a mutable static")) return;
    nc_expr *addr = synth_unary(sm, NC_UN_ADDR, x, nc_ty_ref(sm->s, t, true));
    nc_expr *obj = new_expr(sm, NC_E_IMPLICIT, x->span); /* const T& -> const u8*: a raw pointer, read by show::<T> */
    obj->u.convert.operand = addr;
    obj->type = nc_ty_ptr(sm->s, nc_ty_prim(NC_PRIM_U8), true);
    set_field(sm, arg, "obj", obj);
    if (!fn) return;
    nc_sema *home = arg->type->agg->home;
    nc_module_sym *ms = nc_sema_find_module_sym(home, nc_intern_cstr(&sm->s->strtab, fn));
    if (!ms || ms->kind != NC_MSYM_FN) nc_ice("sema", "core.fmt lacks a function the compiler calls");
    const nc_type *ft = NULL;
    nc_fn_info *f = nc_sema_fn_instance_value(sm, ms->info, targs, x->span, &ft);
    if (!f) return; /* reported */
    nc_expr *fv = synth(sm, NC_E_NAME, x->span, ft);
    fv->u.name = ms->name;
    fv->binding_kind = NC_BIND_FN;
    fv->binding = f;
    set_field(sm, arg, "show", fv);
}

/* A format argument x of type t implementing core.fmt.Display (D-085).
 * False, with nothing reported, when t does not implement it. */
static bool display_arg(nc_sema *sm, nc_expr *arg, nc_expr *x, const nc_type *t)
{
    nc_iface *ifc = sm->s->fmt_display;
    if (!ifc || !(nc_ty_is_struct(t) || nc_ty_is_union(t) || nc_ty_is_enum(t) || t->kind == NC_TY_PARAM)) return false;
    if (!nc_sema_implements(sm, t, ifc)) return false;
    const nc_type *targs[1] = {t};
    show_arg(sm, arg, x, "show", targs);
    return true;
}

typedef struct fmt_piece {
    char *text;     /* the literal before the argument, unescaped */
    size_t len;
    char spec;      /* 0, 'x', 'X' or 'b' */
    bool has_arg;
    uint8_t width;  /* D-085: 0 for none */
    uint8_t align;  /* core.fmt's DEFAULT, LEFT, RIGHT, CENTER or ZERO */
    char fill;      /* 0 for ' ' */
    bool width_arg; /* `{:*}`: the width is the argument before the value (D-089) */
    bool has_prec;  /* `{:.3}` or `{:.*}` */
    bool prec_arg;  /* `{:.*}`: the precision is the argument before the value */
    uint8_t prec;
} fmt_piece;

/* A `*` width or precision argument: an unsigned integer of at most 64
 * bits, widened to usize. */
static bool star_arg(nc_sema *sm, nc_expr *arg, const char *field, nc_expr *x, const char *what)
{
    const nc_type *t = x->type;
    if (nc_ty_is_error(t)) return false;
    if (!nc_ty_is_integer(t) || nc_ty_is_signed(t) || nc_ty_bits(nc_ty_repr(t)) > 64) {
        nc_diag_error(NC_DIAG(sm), x->span, "E4112", "a `*` %s takes an unsigned integer, not '%s'", what, nc_type_name(t));
        return false;
    }
    if (x->type != nc_ty_prim(NC_PRIM_USIZE)) {
        nc_expr *w = new_expr(sm, NC_E_IMPLICIT, x->span);
        w->u.convert.operand = x;
        w->type = nc_ty_prim(NC_PRIM_USIZE);
        x = w;
    }
    set_field(sm, arg, field, x);
    return true;
}

/* A call of a @format function: `f(a, b, "x = {}", x)` becomes
 * `f(a, b, core.fmt.Args{...})`, after checking the format string and the
 * arguments against it. False after reporting an error. */
static bool format_call(nc_sema *sm, nc_expr *e, nc_fn_info *fn)
{
    const char *fname = nc_sema_sym(sm, fn->decl->u.fn.name);
    uint32_t k = fn->nparams - 1;
    if (e->u.call.nargs <= k) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' takes %u argument%s and then a format string", fname, k,
                      k == 1 ? "" : "s");
        return false;
    }
    nc_expr *lit = e->u.call.args[k];
    if (lit->kind != NC_E_STRING) {
        nc_diag_error(NC_DIAG(sm), lit->span, "E4110", "the format string of '%s' must be a string literal", fname);
        nc_diag_help(NC_DIAG(sm), "to print a string value, write `%s(\"{}\", s)`", fname);
        return false;
    }
    const char *fs = nc_sym_str(&sm->s->strtab, lit->u.str);
    size_t flen = nc_sym_len(&sm->s->strtab, lit->u.str);
    uint32_t nvals = e->u.call.nargs - k - 1;
    NC_VEC(fmt_piece) pieces = {0};
    NC_VEC(char) cur = {0};
    bool ok = true;
    for (size_t i = 0; i < flen && ok; i++) {
        char c = fs[i];
        if (c == '{' && i + 1 < flen && fs[i + 1] == '{') {
            nc_vec_push(&cur, '{');
            i++;
        } else if (c == '}' && i + 1 < flen && fs[i + 1] == '}') {
            nc_vec_push(&cur, '}');
            i++;
        } else if (c == '{') {
            size_t j = i + 1;
            char spec = 0, fill = 0;
            uint8_t align = 0;
            unsigned width = 0, prec = 0;
            bool zero = false, bad = false, width_arg = false, has_prec = false, prec_arg = false;
            /* `{:[[fill]align][0][width|*][.prec|.*][x|X|b]}` (D-085, D-089) */
            if (j < flen && fs[j] == ':') {
                j++;
                #define NC_ALIGN(c) ((c) == '<' ? 1 : (c) == '>' ? 2 : (c) == '^' ? 3 : 0)
                if (j + 1 < flen && NC_ALIGN(fs[j + 1]) && fs[j] != '}') {
                    fill = fs[j];
                    align = NC_ALIGN(fs[j + 1]);
                    bad = fill == '{' || (unsigned char)fill < 32 || (unsigned char)fill > 126;
                    j += 2;
                } else if (j < flen && NC_ALIGN(fs[j])) {
                    align = NC_ALIGN(fs[j]);
                    j++;
                }
                #undef NC_ALIGN
                if (j < flen && fs[j] == '0') {
                    zero = true;
                    j++;
                }
                if (j < flen && fs[j] == '*') {
                    width_arg = true;
                    j++;
                }
                while (!width_arg && j < flen && fs[j] >= '0' && fs[j] <= '9') {
                    width = width * 10 + (unsigned)(fs[j] - '0');
                    if (width > 255) bad = true;
                    j++;
                }
                if (j < flen && fs[j] == '.') {
                    has_prec = true;
                    j++;
                    if (j < flen && fs[j] == '*') {
                        prec_arg = true;
                        j++;
                    } else if (j >= flen || fs[j] < '0' || fs[j] > '9') {
                        bad = true;
                    }
                    while (!prec_arg && j < flen && fs[j] >= '0' && fs[j] <= '9') {
                        prec = prec * 10 + (unsigned)(fs[j] - '0');
                        if (prec > 18) bad = true;
                        j++;
                    }
                }
                if (j < flen && (fs[j] == 'x' || fs[j] == 'X' || fs[j] == 'b')) spec = fs[j++];
            }
            if (bad || j >= flen || fs[j] != '}') {
                nc_diag_error(NC_DIAG(sm), lit->span, "E4110", "invalid placeholder in the format string of '%s'", fname);
                nc_diag_help(NC_DIAG(sm), "write `{}` or `{:[[fill]align][0][width|*][.prec|.*][x|X|b]}`, as in `{:>8}`, "
                                          "`{:08x}`, `{:*^9}`, `{:.3}` or `{:>*}` (width at most 255, precision at most 18; "
                                          "`*` takes it from the argument before the value); `{{` and `}}` are literal braces");
                ok = false;
                break;
            }
            if (zero && !align) align = 4;
            fmt_piece p = {nc_xmalloc(cur.len + 1), cur.len, spec, true, (uint8_t)width, align, fill,
                           width_arg, has_prec, prec_arg, (uint8_t)prec};
            if (cur.len) memcpy(p.text, cur.data, cur.len);
            cur.len = 0;
            nc_vec_push(&pieces, p);
            i = j;
        } else if (c == '}') {
            nc_diag_error(NC_DIAG(sm), lit->span, "E4110", "unmatched '}' in the format string of '%s'", fname);
            nc_diag_help(NC_DIAG(sm), "write `}}` for a literal brace");
            ok = false;
        } else {
            nc_vec_push(&cur, c);
        }
    }
    fmt_piece tail = {nc_xmalloc(cur.len + 1), cur.len, 0, false, 0, 0, 0, false, false, false, 0};
    if (cur.len) memcpy(tail.text, cur.data, cur.len);
    nc_vec_push(&pieces, tail);
    nc_vec_free(&cur);
    uint32_t nholes = 0; /* the arguments the placeholders take */
    for (size_t p = 0; p + 1 < pieces.len; p++) nholes += 1 + pieces.data[p].width_arg + pieces.data[p].prec_arg;
    const nc_type *args_t = fn->params[k];
    int pf = field_index(sm, args_t, "pieces"), nf = field_index(sm, args_t, "n");
    if (pf < 0 || nf < 0 || !nc_ty_is_array(args_t->agg->fields[pf].type)) nc_ice("sema", "core.fmt.Args has an unexpected shape");
    const nc_type *arr_t = args_t->agg->fields[pf].type;
    const nc_type *arg_t = arr_t->elem;
    if (ok && nholes != nvals) {
        nc_diag_error(NC_DIAG(sm), lit->span, "E4111", "the format string of '%s' takes %u argument%s, but %u %s given",
                      fname, nholes, nholes == 1 ? "" : "s", nvals, nvals == 1 ? "was" : "were");
        ok = false;
    }
    if (ok && pieces.len > arr_t->len) {
        nc_diag_error(NC_DIAG(sm), lit->span, "E4111", "'%s' takes at most %llu arguments after its format string", fname,
                      (unsigned long long)(arr_t->len - 1));
        ok = false;
    }
    /* The values: each checked on its own, then by what it formats as. */
    nc_expr *args_agg = new_aggregate(sm, args_t, args_t->agg->nfields, e->span);
    nc_expr *arr = new_aggregate(sm, arr_t, (uint32_t)arr_t->len, e->span);
    /* `*` arguments expect usize, so that `{:*}` takes a literal width. */
    bool *star = nc_xcalloc(nvals + 1, sizeof *star);
    for (size_t p = 0, at = 0; p + 1 < pieces.len && at < nvals; p++) {
        if (pieces.data[p].width_arg && at < nvals) star[at++] = true;
        if (pieces.data[p].prec_arg && at < nvals) star[at++] = true;
        at++;
    }
    for (uint32_t v = 0; v < nvals; v++) {
        nc_expr **slot = &e->u.call.args[k + 1 + v];
        nc_check_value(sm, slot, star[v] ? nc_ty_prim(NC_PRIM_USIZE) : NULL);
        if (star[v] && (*slot)->type && (*slot)->type->kind == NC_TY_UNTYPED_INT)
            nc_coerce(sm, slot, nc_ty_prim(NC_PRIM_USIZE), "a `*` width or precision");
        nc_default_untyped(sm, slot);
    }
    free(star);
    uint32_t next = 0; /* the next value argument */
    for (size_t p = 0; ok && p < pieces.len; p++) {
        nc_expr *a = new_aggregate(sm, arg_t, arg_t->agg->nfields, e->span);
        nc_expr *text = new_expr(sm, NC_E_STRING, lit->span);
        text->u.str = nc_intern(&sm->s->strtab, pieces.data[p].text, pieces.data[p].len);
        nc_check_value(sm, &text, NULL);
        set_field(sm, a, "lit", text);
        uint8_t kind = 0, radix = 10;
        if (pieces.data[p].has_arg) {
            const fmt_piece *fp = &pieces.data[p];
            if (fp->width_arg && !star_arg(sm, a, "width", e->u.call.args[k + 1 + next++], "width")) ok = false;
            if (fp->prec_arg && !star_arg(sm, a, "prec", e->u.call.args[k + 1 + next++], "precision")) ok = false;
            nc_expr *x = e->u.call.args[k + 1 + next++];
            /* A reference formats as its target (D-089). */
            while (x->type && nc_ty_is_ref(x->type)) x = synth_unary(sm, NC_UN_DEREF, x, x->type->elem);
            const nc_type *t = x->type;
            char spec = pieces.data[p].spec;
            if (!ok || nc_ty_is_error(t)) {
                ok = false;
                continue;
            }
            /* A type parameter bounded by Format or Integer, in its generic
             * definition: checked here by its bounds, formatted in each
             * instance by its type argument. */
            bool param = t->kind == NC_TY_PARAM && (t->param_bounds & (NC_PB_FORMAT | NC_PB_INTEGER)) &&
                         !(sm->s->fmt_display && nc_sema_implements(sm, t, sm->s->fmt_display));
            bool param_int = param && (t->param_bounds & NC_PB_INTEGER);
            if (fp->has_prec && !nc_ty_is_float(t)) {
                nc_diag_error(NC_DIAG(sm), x->span, "E4112", "a precision formats a float, not '%s'", nc_type_name(t));
                ok = false;
                continue;
            }
            const char *field = NULL;
            if (param_int || (param && !spec)) {
                kind = 8; /* placeholder: core.fmt.USER without show */
                show_arg(sm, a, x, NULL, NULL);
            } else if (nc_ty_is_integer(t)) {
                bool wide = nc_ty_bits(nc_ty_repr(t)) == 128;
                kind = nc_ty_is_signed(t) ? (wide ? 6 : 1) : (wide ? 7 : 2);
                field = kind == 1 ? "i" : kind == 2 ? "u" : kind == 6 ? "wi" : "wu";
                radix = spec == 'x' || spec == 'X' ? 16 : spec == 'b' ? 2 : 10;
            } else if (spec) {
                nc_diag_error(NC_DIAG(sm), x->span, "E4112", "'{:%c}' formats an integer, not '%s'", spec, nc_type_name(t));
                ok = false;
                continue;
            } else if (nc_ty_is_float(t)) {
                kind = 3;
                field = "f";
            } else if (nc_ty_is_bool(t)) {
                kind = 4;
                field = "b";
            } else if (nc_ty_is_slice(t) && t->elem == nc_ty_prim(NC_PRIM_U8)) {
                kind = 5;
                field = "s";
            } else if (nc_ty_is_ptr(t)) {
                kind = 9; /* core.fmt.POINTER: its address */
                field = "u";
                nc_expr *ad = new_expr(sm, NC_E_BUILTIN, x->span);
                ad->u.builtin.kind = NC_BUILTIN_ADDR;
                ad->u.builtin.operand = x;
                ad->type = nc_ty_prim(NC_PRIM_USIZE);
                x = ad;
            } else if (display_arg(sm, a, x, t)) {
                kind = 8; /* core.fmt.USER: obj and show are set */
            } else if (nc_ty_is_enum(t)) {
                kind = 5; /* the enumerator's name */
                field = "s";
                nc_expr *nm = new_expr(sm, NC_E_BUILTIN, x->span);
                nm->u.builtin.kind = NC_BUILTIN_ENUM_NAME;
                nm->u.builtin.operand = x;
                nm->type = nc_ty_slice(sm->s, nc_ty_prim(NC_PRIM_U8), true);
                x = nm;
            } else if ((t->kind == NC_TY_OPTIONAL || t->kind == NC_TY_RESULT) && nc_sema_formattable(sm, t)) {
                kind = 8;
                const nc_type *targs[2] = {t->elem, t->err};
                show_arg(sm, a, x, t->kind == NC_TY_OPTIONAL ? "show_opt" : "show_res", targs);
            } else {
                nc_diag_error(NC_DIAG(sm), x->span, "E4112", "'%s' cannot format a value of type '%s'", fname, nc_type_name(t));
                nc_diag_help(NC_DIAG(sm), "integers, floats, bool, str, enums, raw pointers, optionals and results of those, "
                                          "types implementing `core.fmt.Display` and type parameters bounded by `Format` can be "
                                          "formatted (D-085, D-089)");
                ok = false;
                continue;
            }
            if (field) set_field(sm, a, field, x);
            if (fp->has_prec) {
                nc_expr *b = new_expr(sm, NC_E_BOOL, e->span);
                b->u.bool_lit = true;
                nc_check_value(sm, &b, NULL);
                set_field(sm, a, "has_prec", b);
                if (!fp->prec_arg) set_field(sm, a, "prec", int_const(sm, fp->prec, nc_ty_prim(NC_PRIM_USIZE), e->span));
            }
            if (fp->width_arg) {
                set_field(sm, a, "align", int_const(sm, fp->align, nc_ty_prim(NC_PRIM_U8), e->span));
                set_field(sm, a, "fill", int_const(sm, (uint8_t)fp->fill, nc_ty_prim(NC_PRIM_U8), e->span));
            } else if (pieces.data[p].width) {
                set_field(sm, a, "width", int_const(sm, pieces.data[p].width, nc_ty_prim(NC_PRIM_USIZE), e->span));
                set_field(sm, a, "align", int_const(sm, pieces.data[p].align, nc_ty_prim(NC_PRIM_U8), e->span));
                set_field(sm, a, "fill", int_const(sm, (uint8_t)pieces.data[p].fill, nc_ty_prim(NC_PRIM_U8), e->span));
            }
            if (spec == 'X') {
                nc_expr *b = new_expr(sm, NC_E_BOOL, e->span);
                b->u.bool_lit = true;
                nc_check_value(sm, &b, NULL);
                set_field(sm, a, "upper", b);
            }
        }
        set_field(sm, a, "kind", int_const(sm, kind, nc_ty_prim(NC_PRIM_U8), e->span));
        set_field(sm, a, "radix", int_const(sm, radix, nc_ty_prim(NC_PRIM_U8), e->span));
        arr->u.agg.elems[p] = a;
    }
    args_agg->u.agg.elems[pf] = arr;
    args_agg->u.agg.elems[nf] = int_const(sm, pieces.len, nc_ty_prim(NC_PRIM_USIZE), e->span);
    for (size_t p = 0; p < pieces.len; p++) free(pieces.data[p].text);
    nc_vec_free(&pieces);
    if (!ok) return false;
    e->u.call.args[k] = args_agg;
    e->u.call.nargs = k + 1;
    return true;
}

/* `x.m(...)`, `r->m(...)`, `T.f(...)`. Returns false if the call is not of
 * this form. Otherwise *out is the function (NULL after an error), the
 * receiver has been checked and prepended to the arguments, and *first is
 * the index of the first argument still to check. */
static const nc_type *check_indirect_call(nc_sema *sm, nc_expr *e, const nc_type *ft);

/* The function pointer type of field `name` of owner, or NULL. */
static const nc_type *fn_field_type(const nc_type *owner, nc_sym name)
{
    if (!(nc_ty_is_struct(owner) || nc_ty_is_union(owner)) || owner->agg->state != NC_LAYOUT_DONE) return NULL;
    for (uint32_t i = 0; i < owner->agg->nfields; i++)
        if (owner->agg->fields[i].name == name && nc_ty_is_fn(owner->agg->fields[i].type)) return owner->agg->fields[i].type;
    return NULL;
}

static bool is_destructor(const nc_fn_info *fn)
{
    return fn->owner && nc_ty_is_struct(fn->owner) && fn->owner->agg->destructor == fn;
}

/* E5030: a destructor runs exactly once, where drop elaboration puts it
 * (NOVAC_MEMORY_MODEL.md §3.3). */
static void destructor_call(nc_sema *sm, nc_span span, const nc_type *t)
{
    nc_diag_error(NC_DIAG(sm), span, "E5030", "the destructor of '%s' cannot be called directly", nc_type_name(t));
    nc_diag_help(NC_DIAG(sm), "it runs when the value goes out of scope; `core.mem.drop(x)` will end it early (Phase 6)");
}

/* `s.sub(a, b)`: the elements a to b-1, checked `a <= b <= s.len` at run
 * time; `s.as_ptr()`: the address of the first element (D-057). */
static void slice_method(nc_sema *sm, nc_expr *e, const nc_type *st)
{
    nc_expr *callee = e->u.call.callee;
    const char *mname = nc_sema_sym(sm, callee->u.member.name);
    nc_expr *base = callee->u.member.base;
    nc_expr **args = e->u.call.args;
    uint32_t nargs = e->u.call.nargs;
    const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
    bool sub = strcmp(mname, "sub") == 0;
    if (!sub && strcmp(mname, "as_ptr") != 0) {
        nc_diag_error(NC_DIAG(sm), callee->u.member.name_span, "E4084", "a slice has no method '%s'; it has `sub(a, b)` and "
                      "`as_ptr()`", mname);
        for (uint32_t i = 0; i < nargs; i++) nc_check_value(sm, &args[i], NULL);
        fail(e);
        return;
    }
    if (nargs != (sub ? 2u : 0u)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' takes %s", mname, sub ? "two indexes, `sub(start, end)`" : "no arguments");
        for (uint32_t i = 0; i < nargs; i++) nc_check_value(sm, &args[i], NULL);
        fail(e);
        return;
    }
    bool ok = true;
    for (uint32_t i = 0; i < nargs; i++) {
        nc_check_value(sm, &args[i], usize);
        if (!nc_coerce(sm, &args[i], usize, "a slice index")) ok = false;
    }
    e->kind = NC_E_BUILTIN;
    e->u.builtin.kind = sub ? NC_BUILTIN_SLICE_SUB : NC_BUILTIN_SLICE_PTR;
    e->u.builtin.operand = base;
    e->u.builtin.value = sub ? args[0] : NULL;
    e->u.builtin.value2 = sub ? args[1] : NULL;
    e->u.builtin.type = NULL;
    if (!ok) {
        fail(e);
        return;
    }
    set_type(e, sub ? st : nc_ty_ptr(sm->s, st->elem, st->pointee_const));
}

/* ---- optional and result (D-058) ------------------------------------------------------ */

static bool payload_ok(nc_sema *sm, const nc_type *t, nc_span span)
{
    if (nc_ty_needs_drop(t)) {
        nc_diag_error(NC_DIAG(sm), span, "E9001", "an optional or result of '%s', which has a destructor, is not implemented "
                      "in this version", nc_type_name(t));
        return false;
    }
    return true;
}

/* some(v): the optional type comes from the context or from v. */
static const nc_type *check_some(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    if (expected && nc_ty_is_optional(expected)) {
        nc_check_value(sm, &e->u.some, expected->elem);
        if (!nc_coerce(sm, &e->u.some, expected->elem, "the value of `some`")) return fail(e);
        return set_type(e, expected);
    }
    const nc_type *t = nc_check_value(sm, &e->u.some, NULL);
    if (nc_ty_is_error(t)) return fail(e);
    nc_default_untyped(sm, &e->u.some);
    t = e->u.some->type;
    if (nc_ty_is_void(t)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4005", "the value of an optional cannot have type 'void'");
        return fail(e);
    }
    if (!payload_ok(sm, t, e->span)) return fail(e);
    return set_type(e, nc_ty_optional(sm->s, t));
}

/* ok(v), ok(), err(e): the result type comes from the context. */
static const nc_type *check_result_ctor(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    bool is_ok = nc_sema_sym(sm, e->u.call.callee->u.name)[0] == 'o';
    nc_expr **args = e->u.call.args;
    uint32_t nargs = e->u.call.nargs;
    if (!expected || !nc_ty_is_result(expected)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4097", "the result type of `%s(...)` cannot be inferred here", is_ok ? "ok" : "err");
        nc_diag_help(NC_DIAG(sm), "use it where a result is expected, as in `return %s(...);` in a function returning one",
                     is_ok ? "ok" : "err");
        for (uint32_t i = 0; i < nargs; i++) nc_check_value(sm, &args[i], NULL);
        return fail(e);
    }
    const nc_type *pt = is_ok ? expected->elem : expected->err;
    uint32_t want = nc_ty_is_void(pt) ? 0 : 1;
    if (nargs != want) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' of '%s' takes %s", is_ok ? "ok" : "err", nc_type_name(expected),
                      want ? "one value" : "no value: `ok()`");
        for (uint32_t i = 0; i < nargs; i++) nc_check_value(sm, &args[i], NULL);
        return fail(e);
    }
    nc_expr *v = NULL;
    if (want) {
        nc_check_value(sm, &args[0], pt);
        if (!nc_coerce(sm, &args[0], pt, is_ok ? "the value of `ok`" : "the error of `err`")) return fail(e);
        v = args[0];
    }
    e->kind = NC_E_BUILTIN;
    e->u.builtin.kind = is_ok ? NC_BUILTIN_OK : NC_BUILTIN_ERR;
    e->u.builtin.operand = v;
    e->u.builtin.value = NULL;
    e->u.builtin.value2 = NULL;
    e->u.builtin.type = NULL;
    return set_type(e, expected);
}

/* x.unwrap(), x.or(d), x.is_some(), r.unwrap_err(), r.is_ok() ... */
static void variant_method(nc_sema *sm, nc_expr *e, const nc_type *t)
{
    nc_expr *callee = e->u.call.callee;
    const char *m = nc_sema_sym(sm, callee->u.member.name);
    bool res = nc_ty_is_result(t);
    nc_expr **args = e->u.call.args;
    uint32_t nargs = e->u.call.nargs;
    static const struct { const char *name; nc_builtin kind; int which; } tab[] = {
        {"unwrap", NC_BUILTIN_UNWRAP, 2}, {"or", NC_BUILTIN_OR, 2},          {"is_some", NC_BUILTIN_IS_SOME, 0},
        {"is_none", NC_BUILTIN_IS_NONE, 0}, {"unwrap_err", NC_BUILTIN_UNWRAP_ERR, 1}, {"is_ok", NC_BUILTIN_IS_OK, 1},
        {"is_err", NC_BUILTIN_IS_ERR, 1}, {"as_ref", NC_BUILTIN_AS_REF, 2},
    };
    int k = -1;
    for (int i = 0; i < (int)(sizeof tab / sizeof tab[0]); i++)
        if (strcmp(m, tab[i].name) == 0 && (tab[i].which == 2 || tab[i].which == (int)res)) k = i;
    if (k < 0) {
        nc_diag_error(NC_DIAG(sm), callee->u.member.name_span, "E4084", "'%s' has no method '%s'; it has %s", nc_type_name(t), m,
                      res ? "`unwrap`, `unwrap_err`, `or`, `is_ok`, `is_err` and `as_ref`"
                          : "`unwrap`, `or`, `is_some`, `is_none` and `as_ref`");
        for (uint32_t i = 0; i < nargs; i++) nc_check_value(sm, &args[i], NULL);
        fail(e);
        return;
    }
    nc_builtin kind = tab[k].kind;
    uint32_t want = kind == NC_BUILTIN_OR ? 1 : 0;
    if (nargs != want) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'%s' takes %s", m, want ? "one value, the default" : "no arguments");
        for (uint32_t i = 0; i < nargs; i++) nc_check_value(sm, &args[i], NULL);
        fail(e);
        return;
    }
    if (kind == NC_BUILTIN_OR && nc_ty_is_void(t->elem)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "'or' needs a value type; '%s' has none", nc_type_name(t));
        fail(e);
        return;
    }
    nc_expr *base = callee->u.member.base;
    if (kind == NC_BUILTIN_AS_REF) {
        /* A shared borrow of the payload (D-089); a reference payload is
         * copied, as is a void one's absence. */
        if (root_is_mutable_static(base) && !nc_sema_require_unsafe(sm, base->span, "borrowing a mutable static")) {
            fail(e);
            return;
        }
        const nc_type *v = nc_ty_is_void(t->elem) || nc_ty_is_ref(t->elem) ? t->elem : nc_ty_ref(sm->s, t->elem, true);
        const nc_type *rt = res ? nc_ty_result(sm->s, v, nc_ty_is_ref(t->err) ? t->err : nc_ty_ref(sm->s, t->err, true))
                                : nc_ty_optional(sm->s, v);
        e->kind = NC_E_BUILTIN;
        e->u.builtin.kind = kind;
        e->u.builtin.operand = base;
        e->u.builtin.value = e->u.builtin.value2 = NULL;
        e->u.builtin.type = NULL;
        set_type(e, rt);
        return;
    }
    if (kind == NC_BUILTIN_OR) {
        nc_check_value(sm, &args[0], t->elem);
        if (!nc_coerce(sm, &args[0], t->elem, "the default of `or`")) {
            fail(e);
            return;
        }
    }
    e->kind = NC_E_BUILTIN;
    e->u.builtin.kind = kind;
    e->u.builtin.operand = base;
    e->u.builtin.value = want ? args[0] : NULL;
    e->u.builtin.value2 = NULL;
    e->u.builtin.type = NULL;
    const nc_type *rt = kind == NC_BUILTIN_UNWRAP || kind == NC_BUILTIN_OR ? t->elem
                        : kind == NC_BUILTIN_UNWRAP_ERR                   ? t->err
                                                                          : nc_ty_prim(NC_PRIM_BOOL);
    set_type(e, rt);
}

/* try x: the value of some / ok, or return none / the error (D-026). */
static const nc_type *check_try(nc_sema *sm, nc_expr *e)
{
    const nc_type *t = nc_check_value(sm, &e->u.unary.operand, NULL);
    if (nc_ty_is_error(t)) return fail(e);
    if (!nc_ty_is_optional(t) && !nc_ty_is_result(t)) {
        nc_diag_error(NC_DIAG(sm), e->u.unary.operand->span, "E4068", "`try` needs an optional or a result, found '%s'",
                      nc_type_name(t));
        return fail(e);
    }
    if (sm->in_defer) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4066", "'try' cannot leave a deferred statement");
        return fail(e);
    }
    const nc_type *rt = sm->cur_fn ? sm->cur_fn->ret : NULL;
    bool ok = rt && (nc_ty_is_optional(t) ? nc_ty_is_optional(rt) : nc_ty_is_result(rt) && rt->err == t->err);
    if (!ok) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4068", "`try` on '%s' returns early, but the function returns '%s'", nc_type_name(t),
                      rt ? nc_type_name(rt) : "nothing");
        nc_diag_help(NC_DIAG(sm), nc_ty_is_optional(t) ? "`try` on an optional needs a function returning an optional"
                                                       : "`try` on a result needs a function returning a result with the same error "
                                                         "type");
        return fail(e);
    }
    return set_type(e, t->elem);
}

/* x is some(v) / none / ok(v) / err(e). A binding is allowed only in the
 * condition of an `if` or `while`, outside `||` and `!`: it is in scope
 * where the test is known to have succeeded. */
static const nc_type *check_is(nc_sema *sm, nc_expr *e, bool bind_ok)
{
    const nc_type *t = nc_check_value(sm, &e->u.is.operand, NULL);
    nc_pattern *pat = &e->u.is.pattern;
    if (nc_ty_is_error(t)) return fail(e);
    const nc_type *pt = NULL; /* the payload type of the pattern */
    bool good = false;
    const char *pname = pat->kind == NC_PAT_SOME ? "some" : pat->kind == NC_PAT_NONE ? "none" : nc_sema_sym(sm, pat->name);
    if (nc_ty_is_optional(t)) {
        good = pat->kind == NC_PAT_SOME || pat->kind == NC_PAT_NONE;
        pt = pat->kind == NC_PAT_SOME ? t->elem : NULL;
    } else if (nc_ty_is_result(t) && pat->kind == NC_PAT_NAMED) {
        good = strcmp(pname, "ok") == 0 || strcmp(pname, "err") == 0;
        pt = strcmp(pname, "ok") == 0 ? t->elem : t->err;
    }
    if (!good) {
        if (!nc_ty_is_optional(t) && !nc_ty_is_result(t)) {
            nc_diag_error(NC_DIAG(sm), e->u.is.operand->span, "E4098", "`is` needs an optional or a result, found '%s'",
                          nc_type_name(t));
            if (nc_ty_is_enum(t)) nc_diag_help(NC_DIAG(sm), "compare enumerators with `==`; enum patterns are planned");
        } else {
            nc_diag_error(NC_DIAG(sm), pat->span, "E4098", "'%s' is not a pattern of '%s'; use %s", pname, nc_type_name(t),
                          nc_ty_is_optional(t) ? "`some(v)` or `none`" : "`ok(v)` or `err(e)`");
        }
        return fail(e);
    }
    if (pat->binding) {
        if (!bind_ok) {
            nc_diag_error(NC_DIAG(sm), pat->span, "E4067", "a pattern can bind a name only in the condition of an `if` or `while`");
            nc_diag_help(NC_DIAG(sm), "test with `x is %s` here, or use `unwrap()`", pname);
            return fail(e);
        }
        if (!pt || nc_ty_is_void(pt)) {
            nc_diag_error(NC_DIAG(sm), pat->span, "E4067", "'%s' of '%s' has no value to bind", pname, nc_type_name(t));
            return fail(e);
        }
        if (strcmp(nc_sema_sym(sm, pat->binding), "_") != 0)
            pat->var = nc_scope_declare(sm, pat->binding, pt, false, pat->span);
    }
    return set_type(e, nc_ty_prim(NC_PRIM_BOOL));
}

static bool method_call(nc_sema *sm, nc_expr *e, nc_fn_info **out, uint32_t *first, const nc_type **mowner, nc_expr **mgen)
{
    nc_expr *callee = e->u.call.callee;
    /* `x.m::<U>(...)`: a method's own type arguments (D-080). */
    nc_expr *gen = NULL;
    if (callee->kind == NC_E_GENERIC &&
        (callee->u.generic.base->kind == NC_E_MEMBER || callee->u.generic.base->kind == NC_E_ARROW) &&
        !expr_module(sm, callee->u.generic.base->u.member.base)) {
        gen = callee;
        e->u.call.callee = callee = callee->u.generic.base;
    }
    if (callee->kind != NC_E_MEMBER && callee->kind != NC_E_ARROW) return false;
    *out = NULL;
    *first = 0;
    *mowner = NULL;
    *mgen = gen;
    nc_sym name = callee->u.member.name;
    const char *mname = nc_sema_sym(sm, name);
    bool arrow = callee->kind == NC_E_ARROW;
    const nc_type *tt = arrow ? NULL : name_as_type(sm, callee->u.member.base);
    if (tt) { /* T.f(...): an associated function, or a method with an explicit receiver */
        unsigned errors = sm->s->diag.errors;
        nc_fn_info *fn = nc_sema_find_method_at(sm, tt, name, callee->u.member.name_span);
        if (!fn && (sm->s->diag.errors != errors || nc_ty_is_error(tt))) { /* reported: bounds unmet, or a bad type */
            check_args_unbound(sm, e);
            return true;
        }
        if (!fn) {
            nc_diag_error(NC_DIAG(sm), callee->u.member.name_span, "E4084", "'%s' has no associated function named '%s'",
                          nc_type_name(tt), mname);
            check_args_unbound(sm, e);
            return true;
        }
        if (is_destructor(fn)) {
            destructor_call(sm, callee->u.member.name_span, tt);
            check_args_unbound(sm, e);
            return true;
        }
        callee->kind = NC_E_NAME;
        callee->u.name = name;
        callee->binding_kind = NC_BIND_FN;
        callee->binding = fn;
        callee->type = nc_ty_error();
        *out = fn;
        *mowner = tt;
        return true;
    }
    lvalue lv = {0};
    const nc_type *bt = arrow ? nc_check_value(sm, &callee->u.member.base, NULL)
                              : check_lvalue(sm, &callee->u.member.base, USE_ADDR, &lv);
    nc_expr *base = callee->u.member.base;
    if (nc_ty_is_error(bt)) {
        check_args_unbound(sm, e);
        return true;
    }
    const nc_type *owner = bt;
    /* A slice's own methods; others are an interface's for str (D-090). */
    if (!arrow && nc_ty_is_slice(bt) && !nc_sema_find_method(sm, bt, callee->u.member.name)) {
        slice_method(sm, e, bt);
        *first = UINT32_MAX;
        return true;
    }
    if (!arrow && (nc_ty_is_optional(bt) || nc_ty_is_result(bt))) {
        variant_method(sm, e, bt);
        *first = UINT32_MAX;
        return true;
    }
    if (arrow) {
        if (!nc_ty_is_addr(bt)) {
            nc_diag_error(NC_DIAG(sm), base->span, "E4011", "'->' needs a reference or pointer, found '%s'", nc_type_name(bt));
            check_args_unbound(sm, e);
            return true;
        }
        owner = bt->elem;
    } else if (nc_ty_is_addr(bt)) {
        nc_diag_error(NC_DIAG(sm), callee->span, "E4011", "'.' cannot call a method through the %s type '%s'",
                      nc_ty_is_ref(bt) ? "reference" : "pointer", nc_type_name(bt));
        nc_diag_help(NC_DIAG(sm), "use '->' (D-006)");
        check_args_unbound(sm, e);
        return true;
    }
    unsigned errors = sm->s->diag.errors;
    nc_fn_info *fn = nc_sema_find_method_at(sm, owner, name, callee->u.member.name_span);
    if (!fn && sm->s->diag.errors != errors) { /* a generic impl's bounds unmet, reported */
        check_args_unbound(sm, e);
        return true;
    }
    if (fn && is_destructor(fn)) {
        destructor_call(sm, callee->u.member.name_span, owner);
        check_args_unbound(sm, e);
        return true;
    }
    if (!fn && fn_field_type(owner, name)) {
        /* `s.f(x)`, `p->f(x)`: a call through a function pointer field (D-049) */
        const nc_type *t;
        if (!arrow && lv.is_place && lv.why == 1 && !lv.immutable &&
            !nc_sema_require_unsafe(sm, callee->span, "accessing a mutable static")) {
            t = nc_ty_error();
        } else {
            t = arrow ? arrow_access(sm, callee, bt, true) : field_access(sm, callee, bt, true);
        }
        if (nc_ty_is_error(t)) {
            fail(callee);
            check_args_unbound(sm, e);
            return true;
        }
        e->type = check_indirect_call(sm, e, t);
        *first = UINT32_MAX; /* checked: an indirect call */
        return true;
    }
    if (!fn) {
        nc_diag_error(NC_DIAG(sm), callee->u.member.name_span, "E4084", "'%s' has no method named '%s'", nc_type_name(owner),
                      mname);
        if ((nc_ty_is_struct(owner) || nc_ty_is_union(owner)) && owner->agg->state == NC_LAYOUT_DONE)
            for (uint32_t i = 0; i < owner->agg->nfields; i++)
                if (owner->agg->fields[i].name == name) nc_diag_help(NC_DIAG(sm), "'%s' is a field; fields cannot be called", mname);
        check_args_unbound(sm, e);
        return true;
    }
    if (fn->self_kind == NC_SELF_NONE) {
        nc_diag_error(NC_DIAG(sm), callee->span, "E4092", "'%s' is an associated function: call it as `%s.%s(...)`", mname,
                      nc_type_name(owner), mname);
        check_args_unbound(sm, e);
        return true;
    }
    if (nc_ty_is_ptr(bt) && !nc_sema_require_unsafe(sm, callee->span, "calling a method through a raw pointer")) {
        check_args_unbound(sm, e);
        return true;
    }
    /* The receiver argument. */
    nc_expr *recv = NULL;
    bool ok = true;
    const nc_type *place_ty = owner;
    if (fn->self_kind == NC_SELF_VALUE) {
        recv = arrow ? synth_unary(sm, NC_UN_DEREF, base, place_ty) : base;
        if (!arrow) ok = receiver_read_ok(sm, base);
    } else {
        bool excl = fn->self_kind == NC_SELF_EXCLUSIVE;
        if (arrow && nc_ty_is_ref(bt)) {
            recv = base; /* a reborrow of *r */
            if (excl && bt->pointee_const) {
                nc_diag_error(NC_DIAG(sm), base->span, "E4004",
                              "'%s' needs `Self& self`, but '%s' is a shared reference", mname, nc_type_name(bt));
                ok = false;
            }
        } else {
            nc_expr *target = arrow ? synth_unary(sm, NC_UN_DEREF, base, place_ty) : base;
            if (excl && (arrow ? bt->pointee_const : lv.is_place && lv.immutable)) {
                nc_diag_error(NC_DIAG(sm), base->span, "E4004", "'%s' needs `Self& self`, but this %s is immutable", mname,
                              arrow ? "pointee" : "place");
                ok = false;
            }
            if (!arrow && root_is_mutable_static(base) &&
                !nc_sema_require_unsafe(sm, base->span, "borrowing a mutable static"))
                ok = false;
            recv = synth_unary(sm, excl ? NC_UN_ADDR_MUT : NC_UN_ADDR, target, nc_ty_ref(sm->s, place_ty, !excl));
            if (!arrow) check_packed_borrow(sm, base);
        }
    }
    uint32_t n = e->u.call.nargs + 1;
    nc_expr **args = nc_arena_alloc(&sm->s->arena, n * sizeof *args);
    args[0] = recv;
    for (uint32_t i = 1; i < n; i++) args[i] = e->u.call.args[i - 1];
    e->u.call.args = args;
    e->u.call.nargs = n;
    callee->kind = NC_E_NAME;
    callee->u.name = name;
    callee->binding_kind = NC_BIND_FN;
    callee->binding = fn;
    callee->type = nc_ty_error();
    *first = 1;
    if (!ok) {
        for (uint32_t i = 1; i < n; i++) nc_check_value(sm, &e->u.call.args[i], NULL);
        return true;
    }
    *out = fn;
    *mowner = owner;
    /* A generic method's receiver is coerced once its instance is known. */
    if (!(fn->is_generic && fn->nown)) nc_coerce(sm, &e->u.call.args[0], fn->params[0], "the receiver");
    return true;
}

/* ---- the call-site borrow check (until the borrow checker, Phase 5) -------------------------- */

/* While references are parameters only, every borrow lasts exactly the
 * call it is an argument of: checking the arguments of each call against
 * each other enforces NOVAC_MEMORY_MODEL.md §4.1. */

#define PATH_MAX_ELEMS 8
typedef struct bpath {
    const void *root;   /* nc_var* or nc_static_info* */
    int elems[PATH_MAX_ELEMS]; /* field indices; -1: through the reference */
    unsigned n;
} bpath;

typedef enum use_kind { U_READ, U_WRITE, U_SHARED, U_EXCL } use_kind;

typedef struct use_item {
    bpath path;
    use_kind kind;
    nc_span span;
} use_item;

typedef NC_VEC(use_item) use_vec;

/* The checked place `e` as a path; false if it is not one we track (raw
 * pointers, temporaries). */
static bool place_path(const nc_expr *e, bpath *out)
{
    switch (e->kind) {
    case NC_E_IMPLICIT: return place_path(e->u.convert.operand, out);
    case NC_E_NAME:
        if (e->binding_kind != NC_BIND_VAR && e->binding_kind != NC_BIND_STATIC) return false;
        out->root = e->binding;
        out->n = 0;
        return true;
    case NC_E_MEMBER:
    case NC_E_ARROW:
        if (e->binding_kind != NC_BIND_FIELD) return false;
        if (e->kind == NC_E_ARROW && !nc_ty_is_ref(e->u.member.base->type)) return false;
        if (!place_path(e->u.member.base, out)) return false;
        if (e->kind == NC_E_ARROW && out->n < PATH_MAX_ELEMS) out->elems[out->n++] = -1;
        if (out->n < PATH_MAX_ELEMS) out->elems[out->n++] = (int)(uintptr_t)e->binding;
        return true;
    case NC_E_INDEX: /* elements are not told apart: the whole array */
        if (!nc_ty_is_array(e->u.index.base->type)) return false;
        return place_path(e->u.index.base, out);
    case NC_E_UNARY:
        if (e->u.unary.op != NC_UN_DEREF || !nc_ty_is_ref(e->u.unary.operand->type)) return false;
        if (!place_path(e->u.unary.operand, out)) return false;
        if (out->n < PATH_MAX_ELEMS) out->elems[out->n++] = -1;
        return true;
    default: return false;
    }
}

static bool overlaps(const bpath *a, const bpath *b)
{
    if (a->root != b->root) return false;
    unsigned n = a->n < b->n ? a->n : b->n;
    for (unsigned i = 0; i < n; i++)
        if (a->elems[i] != b->elems[i]) return false;
    return true;
}

static void collect_uses(const nc_expr *e, use_kind kind, bool nested, use_vec *out);

static void add_use(const nc_expr *e, use_kind kind, use_vec *out)
{
    use_item u;
    if (place_path(e, &u.path)) {
        u.kind = kind;
        u.span = e->span;
        nc_vec_push(out, u);
    }
}

/* Every place an expression uses, and how. Inside a nested call a borrow
 * ends before the outer call starts: it counts as a read (`&`) or a write
 * (`&mut`). */
static void collect_uses(const nc_expr *e, use_kind kind, bool nested, use_vec *out)
{
    if (!e) return;
    switch (e->kind) {
    case NC_E_NAME:
        add_use(e, kind, out);
        return;
    case NC_E_MEMBER:
    case NC_E_ARROW:
    case NC_E_INDEX:
        add_use(e, kind, out);
        if (e->kind == NC_E_INDEX) collect_uses(e->u.index.index, U_READ, nested, out);
        if (e->kind == NC_E_ARROW && !nc_ty_is_ref(e->u.member.base->type)) collect_uses(e->u.member.base, U_READ, nested, out);
        if (e->kind == NC_E_INDEX && !nc_ty_is_array(e->u.index.base->type)) collect_uses(e->u.index.base, U_READ, nested, out);
        return;
    case NC_E_UNARY:
        switch (e->u.unary.op) {
        case NC_UN_ADDR:
            collect_uses(e->u.unary.operand, nc_ty_is_ref(e->type) && !nested ? U_SHARED : U_READ, nested, out);
            return;
        case NC_UN_ADDR_MUT:
            collect_uses(e->u.unary.operand, nc_ty_is_ref(e->type) && !nested ? U_EXCL : U_WRITE, nested, out);
            return;
        case NC_UN_PREINC: case NC_UN_PREDEC: case NC_UN_POSTINC: case NC_UN_POSTDEC:
            collect_uses(e->u.unary.operand, U_WRITE, nested, out);
            return;
        case NC_UN_DEREF:
            add_use(e, kind, out);
            if (!nc_ty_is_ref(e->u.unary.operand->type)) collect_uses(e->u.unary.operand, U_READ, nested, out);
            return;
        default: collect_uses(e->u.unary.operand, U_READ, nested, out); return;
        }
    case NC_E_BINARY:
    case NC_E_ASSIGN:
        collect_uses(e->u.binary.lhs, e->kind == NC_E_ASSIGN ? U_WRITE : U_READ, nested, out);
        collect_uses(e->u.binary.rhs, U_READ, nested, out);
        return;
    case NC_E_COND:
        collect_uses(e->u.cond.cond, U_READ, nested, out);
        collect_uses(e->u.cond.then_e, U_READ, nested, out);
        collect_uses(e->u.cond.else_e, U_READ, nested, out);
        return;
    case NC_E_CALL:
        for (uint32_t i = 0; i < e->u.call.nargs; i++) {
            const nc_expr *a = e->u.call.args[i];
            while (a->kind == NC_E_IMPLICIT) a = a->u.convert.operand;
            /* a reference parameter passed on: a read (shared) or write (exclusive) of its referent */
            if (nc_ty_is_ref(a->type) && a->kind == NC_E_NAME) {
                use_item u;
                if (place_path(a, &u.path) && u.path.n < PATH_MAX_ELEMS) {
                    u.path.elems[u.path.n++] = -1;
                    u.kind = a->type->pointee_const ? U_READ : U_WRITE;
                    u.span = a->span;
                    nc_vec_push(out, u);
                }
                continue;
            }
            collect_uses(a, U_READ, true, out);
        }
        return;
    case NC_E_CONVERT:
    case NC_E_IMPLICIT: collect_uses(e->u.convert.operand, kind, nested, out); return;
    case NC_E_BUILTIN:
        if (e->u.builtin.operand) collect_uses(e->u.builtin.operand, U_READ, nested, out);
        if (e->u.builtin.value) collect_uses(e->u.builtin.value, U_READ, nested, out);
        if (e->u.builtin.value2) collect_uses(e->u.builtin.value2, U_READ, nested, out);
        return;
    case NC_E_AGGREGATE:
        for (uint32_t i = 0; i < e->u.agg.nelems; i++) collect_uses(e->u.agg.elems[i], U_READ, nested, out);
        return;
    default: return;
    }
}

static const char *path_name(nc_sema *sm, const bpath *p, bool is_static)
{
    return nc_sema_sym(sm, is_static ? ((const nc_static_info *)p->root)->name : ((const nc_var *)p->root)->name);
}

static bool root_is_static(const nc_expr *e)
{
    while (e->kind != NC_E_NAME) {
        if (e->kind == NC_E_IMPLICIT || e->kind == NC_E_CONVERT) e = e->u.convert.operand;
        else if (e->kind == NC_E_MEMBER || e->kind == NC_E_ARROW) e = e->u.member.base;
        else if (e->kind == NC_E_INDEX) e = e->u.index.base;
        else if (e->kind == NC_E_UNARY) e = e->u.unary.operand;
        else return false;
    }
    return e->binding_kind == NC_BIND_STATIC;
}

static void check_call_borrows(nc_sema *sm, nc_expr *e, bool two_phase_receiver)
{
    uint32_t n = e->u.call.nargs;
    use_vec *per = nc_xcalloc(n ? n : 1, sizeof *per);
    for (uint32_t i = 0; i < n; i++) {
        nc_expr *a = e->u.call.args[i];
        while (a->kind == NC_E_IMPLICIT) a = a->u.convert.operand;
        if (nc_ty_is_ref(a->type) && a->kind == NC_E_NAME) {
            /* passing a reference parameter on reborrows its referent */
            use_item u;
            if (place_path(a, &u.path) && u.path.n < PATH_MAX_ELEMS) {
                u.path.elems[u.path.n++] = -1;
                u.kind = a->type->pointee_const ? U_SHARED : U_EXCL;
                u.span = a->span;
                nc_vec_push(&per[i], u);
            }
        } else {
            collect_uses(a, U_READ, false, &per[i]);
        }
    }
    bool reported = false;
    for (uint32_t i = 0; i < n && !reported; i++)
        for (size_t x = 0; x < per[i].len && !reported; x++) {
            use_item *ui = &per[i].data[x];
            if (ui->kind != U_SHARED && ui->kind != U_EXCL) continue; /* only borrows last for the call */
            for (uint32_t j = i + 1; j < n && !reported; j++)
                for (size_t y = 0; y < per[j].len && !reported; y++) {
                    use_item *uj = &per[j].data[y];
                    if (!overlaps(&ui->path, &uj->path)) continue;
                    const char *nm = path_name(sm, &ui->path, root_is_static(e->u.call.args[i]));
                    if (ui->kind == U_EXCL) {
                        /* Two-phase: the receiver's `&mut` is activated after the
                         * arguments are evaluated, so reads in them are allowed. */
                        if (i == 0 && two_phase_receiver && (uj->kind == U_READ)) continue;
                        nc_diag_error(NC_DIAG(sm), uj->span, "E5012",
                                      "cannot use '%s' here: argument %u borrows it exclusively for the call", nm, i + 1);
                    } else if (uj->kind == U_EXCL || uj->kind == U_WRITE) {
                        nc_diag_error(NC_DIAG(sm), uj->span, "E5011",
                                      "cannot borrow '%s' exclusively or modify it here: argument %u borrows it for the call",
                                      nm, i + 1);
                    } else {
                        continue;
                    }
                    nc_diag_note(NC_DIAG(sm), ui->span, "the borrow is here");
                    reported = true;
                }
        }
    for (uint32_t i = 0; i < n; i++) nc_vec_free(&per[i]);
    free(per);
}

/* A call through a function pointer of type ft (D-049). Through a C one it
 * is unsafe, as calling a C function is. */
static const nc_type *check_indirect_call(nc_sema *sm, nc_expr *e, const nc_type *ft)
{
    bool count_ok = ft->fn_variadic ? e->u.call.nargs >= ft->nparams : e->u.call.nargs == ft->nparams;
    if (!count_ok) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "a '%s' takes %s%u argument%s, but %u %s given", nc_type_name(ft),
                      ft->fn_variadic ? "at least " : "", ft->nparams, ft->nparams == 1 ? "" : "s", e->u.call.nargs,
                      e->u.call.nargs == 1 ? "was" : "were");
    }
    bool ok = count_ok;
    for (uint32_t i = 0; i < e->u.call.nargs; i++) {
        const nc_type *pt = i < ft->nparams ? ft->params[i] : NULL;
        nc_check_value(sm, &e->u.call.args[i], pt);
        if (pt) {
            char what[64];
            snprintf(what, sizeof what, "argument %u of the call", i + 1);
            if (!nc_coerce(sm, &e->u.call.args[i], pt, what)) ok = false;
        } else if (ft->fn_variadic) {
            unsigned errors = sm->s->diag.errors;
            check_variadic_arg(sm, &e->u.call.args[i], nc_type_name(ft)); /* D-088 */
            if (sm->s->diag.errors != errors) ok = false;
        } else {
            nc_default_untyped(sm, &e->u.call.args[i]);
        }
    }
    if (!ok) return fail(e);
    check_call_borrows(sm, e, false);
    if (ft->c_conv && !nc_sema_require_unsafe(sm, e->span, "calling a C function pointer")) return fail(e);
    if (ft->fn_unsafe && !nc_sema_require_unsafe(sm, e->span, "calling an unsafe function pointer")) return fail(e);
    return set_type(e, ft->elem);
}

static const nc_type *check_result_ctor(nc_sema *sm, nc_expr *e, const nc_type *expected);

/* The function a NAME before `::<...>` names, or NULL. */
static nc_fn_info *generic_base_fn(nc_sema *sm, const nc_expr *base)
{
    nc_module_sym *ms = nc_sema_expr_msym(sm, base, false);
    return ms && ms->kind == NC_MSYM_FN ? ms->info : NULL;
}

static const nc_type *check_call(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    qualify(sm, e->u.call.callee);
    if (e->u.call.callee->kind == NC_E_GENERIC) qualify(sm, e->u.call.callee->u.generic.base);
    if (e->u.call.callee->kind == NC_E_NAME && !e->u.call.callee->module) {
        nc_sym nm = e->u.call.callee->u.name;
        const char *s = nc_sema_sym(sm, nm);
        if ((strcmp(s, "ok") == 0 || strcmp(s, "err") == 0) && !nc_scope_lookup(sm, nm) && !nc_sema_find_module_sym(sm, nm))
            return check_result_ctor(sm, e, expected);
    }
    nc_expr *callee = e->u.call.callee;
    nc_fn_info *fn = NULL;
    uint32_t first = 0;
    bool is_method = false;
    const nc_type *mowner = NULL;
    nc_expr *mgen = NULL;
    if (method_call(sm, e, &fn, &first, &mowner, &mgen)) {
        if (first == UINT32_MAX) return e->type; /* through a function pointer field */
        if (!fn) return fail(e);
        is_method = first == 1;
        if (fn->is_generic && fn->nown) { /* D-080 */
            const nc_type **params = NULL;
            const nc_type *gret = NULL;
            nc_span site = mgen ? mgen->span : e->u.call.callee->span;
            fn = nc_sema_generic_method_call(sm, fn, e, mowner, mgen ? mgen->u.generic.args : NULL,
                                             mgen ? mgen->u.generic.nargs : 0, mgen != NULL, site, first, &params, &gret);
            if (!fn) return fail(e);
            set_type(e, gret);
            goto generic_checked;
        }
        if (mgen) {
            nc_diag_error(NC_DIAG(sm), mgen->span, "E4101", "'%s' has no type parameters of its own",
                          nc_sema_sym(sm, fn->decl->u.fn.name));
            check_args_unbound(sm, e);
            return fail(e);
        }
        goto arguments;
    }
    const nc_type *bt = check_builtin_call(sm, e);
    if (bt) return bt;
    if (name_as_type(sm, callee)) {
        /* `Color(x)`, `Vec2(p)`: a conversion to a named type, which the
         * parser cannot tell from a call. */
        if (e->u.call.nargs != 1) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4002", "a conversion to '%s' takes exactly one value",
                          nc_sema_sym(sm, callee->u.name));
            for (uint32_t i = 0; i < e->u.call.nargs; i++) nc_check_value(sm, &e->u.call.args[i], NULL);
            return fail(e);
        }
        nc_type_expr *te = nc_arena_alloc(&sm->s->arena, sizeof *te);
        te->kind = NC_TE_PATH;
        te->span = callee->span;
        te->u.path.path.count = 1;
        te->u.path.path.parts = nc_arena_alloc(&sm->s->arena, sizeof(nc_sym));
        te->u.path.path.parts[0] = callee->u.name;
        te->u.path.path.span = callee->span;
        nc_expr *arg = e->u.call.args[0];
        e->kind = NC_E_CONVERT;
        e->u.convert.type = te;
        e->u.convert.operand = arg;
        return check_convert(sm, e);
    }
    if (callee->kind == NC_E_NAME) {
        bool poisoned = false;
        nc_var *v = callee->module ? NULL : nc_scope_use(sm, callee->u.name, callee->span, &poisoned);
        if (poisoned) {
            fail(callee);
        } else if (v) {
            callee->binding_kind = NC_BIND_VAR;
            callee->binding = v;
            set_type(callee, v->type);
            if (nc_ty_is_fn(v->type)) return check_indirect_call(sm, e, v->type);
            nc_diag_error(NC_DIAG(sm), callee->span, "E4003", "'%s' is a variable of type '%s', not a function",
                          nc_sema_sym(sm, v->name), nc_type_name(v->type));
        } else {
            nc_module_sym *ms = nc_sema_expr_msym(sm, callee, true);
            fn = ms && ms->kind == NC_MSYM_FN ? ms->info : NULL;
            if (!ms && callee->module) {
                fail(callee);
            } else if (ms && ms->kind == NC_MSYM_STATIC) { /* a static of function pointer type */
                const nc_type *t = check_expr(sm, &e->u.call.callee, NULL);
                if (nc_ty_is_fn(t)) return check_indirect_call(sm, e, t);
                if (!nc_ty_is_error(t))
                    nc_diag_error(NC_DIAG(sm), callee->span, "E4003", "'%s' is a static of type '%s', not a function",
                                  nc_sema_sym(sm, callee->u.name), nc_type_name(t));
            } else if (!fn) {
                nc_diag_error(NC_DIAG(sm), callee->span, "E3001", "use of undeclared function '%s'",
                              nc_sema_sym(sm, callee->u.name));
                fail(callee);
            } else {
                callee->binding_kind = NC_BIND_FN;
                callee->binding = fn;
                set_type(callee, nc_ty_error()); /* function values have no type until Phase 4 */
            }
        }
    } else if (callee->kind == NC_E_GENERIC && callee->u.generic.base->kind == NC_E_NAME &&
               (callee->u.generic.base->module || !nc_scope_lookup(sm, callee->u.generic.base->u.name)) &&
               generic_base_fn(sm, callee->u.generic.base)) {
        /* `f::<T>(...)` (D-061), `m.f::<T>(...)` (D-063) */
        fn = generic_base_fn(sm, callee->u.generic.base);
        if (!fn->is_generic) {
            nc_diag_error(NC_DIAG(sm), callee->span, "E4101", "'%s' is not generic; it takes no type arguments",
                          nc_sema_sym(sm, fn->decl->u.fn.name));
            check_args_unbound(sm, e);
            return fail(e);
        }
    } else {
        const nc_type *t = check_expr(sm, &e->u.call.callee, NULL);
        if (nc_ty_is_fn(t)) return check_indirect_call(sm, e, t);
        if (!nc_ty_is_error(t))
            nc_diag_error(NC_DIAG(sm), e->u.call.callee->span, "E4003",
                          "called expression is not a function (it has type '%s')", nc_type_name(t));
    }

    const nc_type *ret = fn ? fn->ret : NULL;
    /* A generic @format function (D-090): the format string and values
     * become the Args first; the type arguments come from the rest. */
    if (fn && fn->is_generic && fn->format && first == 0 && !format_call(sm, e, fn)) {
        for (uint32_t i = 0; i < e->u.call.nargs; i++)
            if (!e->u.call.args[i]->type) {
                nc_check_value(sm, &e->u.call.args[i], NULL);
                nc_default_untyped(sm, &e->u.call.args[i]);
            }
        return fail(e);
    }
    if (fn && fn->is_generic) { /* D-061 */
        const nc_type **params = NULL;
        fn = nc_sema_generic_call(sm, fn, e, &params, &ret);
        if (!fn) return fail(e);
        goto checked;
    }
    if (0) {
    generic_checked:
        ret = e->type;
        goto checked;
    }

arguments:
    ret = fn ? fn->ret : NULL;
    if (fn && fn->format && first == 0 && !format_call(sm, e, fn)) {
        for (uint32_t i = 0; i < e->u.call.nargs; i++)
            if (!e->u.call.args[i]->type) {
                nc_check_value(sm, &e->u.call.args[i], NULL);
                nc_default_untyped(sm, &e->u.call.args[i]);
            }
        return fail(e);
    }
    if (fn && (fn->variadic ? e->u.call.nargs < fn->nparams : e->u.call.nargs != fn->nparams)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4002", "function '%s' takes %s%u argument%s, but %u %s given",
                      nc_sema_sym(sm, fn->decl->u.fn.name), fn->variadic ? "at least " : "", fn->nparams,
                      fn->nparams == 1 ? "" : "s", e->u.call.nargs, e->u.call.nargs == 1 ? "was" : "were");
        nc_diag_note(NC_DIAG(sm), fn->decl->u.fn.name_span, "'%s' is declared here",
                     nc_sema_sym(sm, fn->decl->u.fn.name));
    }
    for (uint32_t i = first; i < e->u.call.nargs; i++) {
        const nc_type *pt = fn && i < fn->nparams ? fn->params[i] : NULL;
        nc_check_value(sm, &e->u.call.args[i], pt);
        if (pt) {
            char what[96];
            snprintf(what, sizeof what, "argument %u of '%s'", i + 1, nc_sema_sym(sm, fn->decl->u.fn.name));
            nc_coerce(sm, &e->u.call.args[i], pt, what);
        } else if (fn && fn->variadic) {
            check_variadic_arg(sm, &e->u.call.args[i], nc_sema_sym(sm, fn->decl->u.fn.name));
        } else {
            nc_default_untyped(sm, &e->u.call.args[i]);
        }
    }
    if (!fn) return fail(e);
checked:
    if (fn->interrupt) {
        nc_diag_error(NC_DIAG(sm), e->span, "E7042", "the '@interrupt' handler '%s' cannot be called",
                      nc_sema_sym(sm, fn->decl->u.fn.name));
        nc_diag_help(NC_DIAG(sm), "the CPU enters it; install its address in the interrupt table instead");
    }
    check_call_borrows(sm, e, is_method && fn->self_kind == NC_SELF_EXCLUSIVE);
    if (fn->is_import) {
        char what[96];
        snprintf(what, sizeof what, "calling the C function '%s'", nc_sema_sym(sm, fn->decl->u.fn.name));
        if (!nc_sema_require_unsafe(sm, e->span, what)) return fail(e);
    } else if (fn->decl->u.fn.is_unsafe) {
        char what[96];
        snprintf(what, sizeof what, "calling the unsafe function '%s'", nc_sema_sym(sm, fn->decl->u.fn.name));
        if (!nc_sema_require_unsafe(sm, e->span, what)) return fail(e);
    }
    set_type(e, ret);
    if (fn->decl->u.fn.is_constexpr && !fn->is_generic) { /* constant arguments: evaluate now (D-059) */
        bool all = true;
        for (uint32_t i = 0; i < e->u.call.nargs && all; i++) all = is_const(e->u.call.args[i]);
        if (all && nc_sema_ready_constfn(sm, fn)) {
            nc_cval *args = nc_xcalloc(e->u.call.nargs ? e->u.call.nargs : 1, sizeof *args);
            for (uint32_t i = 0; i < e->u.call.nargs; i++) args[i] = e->u.call.args[i]->cval;
            nc_cval v;
            bool ok = nc_constfn_call(sm, fn, args, e->span, &v);
            free(args);
            if (!ok) return fail(e);
            e->cval = v;
        }
    }
    return e->type;
}

static bool is_enumerator_value(const nc_type *et, nc_cval v)
{
    for (uint32_t i = 0; i < et->en->nitems; i++)
        if (nc_cv_cmp(et->en->items[i].value, v) == 0) return true;
    return false;
}

static const nc_type *check_convert(nc_sema *sm, nc_expr *e)
{
    bool is_const_ty;
    const nc_type *to = nc_sema_value_type(sm, e->u.convert.type, &is_const_ty, true, "a conversion");
    const nc_type *from = nc_check_value(sm, &e->u.convert.operand, NULL);
    nc_expr *x = e->u.convert.operand;
    if (nc_ty_is_error(to) || nc_ty_is_error(from)) return fail(e);
    char buf[64];
    if (from == to) { /* identity: allowed for every type */
        e->cval = x->cval;
        return set_type(e, to);
    }
    bool to_enum = nc_ty_is_enum(to), from_enum = nc_ty_is_enum(from);
    bool from_int = nc_ty_is_integer(from) || from->kind == NC_TY_UNTYPED_INT;
    bool from_scalar = nc_ty_is_untyped(from) || nc_ty_is_numeric(from) || nc_ty_is_bool(from) || from_enum;
    bool to_scalar = nc_ty_is_numeric(to) || to_enum;
    if (!from_scalar || !to_scalar || (to_enum && !from_int) || (from_enum && !nc_ty_is_integer(to)) ||
        (nc_ty_is_bool(from) && !nc_ty_is_integer(to))) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4007", "cannot convert '%s' to '%s'", nc_type_name(from), nc_type_name(to));
        if (nc_ty_is_bool(to)) nc_diag_help(NC_DIAG(sm), "compare instead, e.g. `x != 0`");
        else if (to_enum && from_enum) nc_diag_help(NC_DIAG(sm), "convert through the underlying integer type");
        else if (nc_ty_is_ptr(from) && nc_ty_is_integer(to)) nc_diag_help(NC_DIAG(sm), "use `addr(p)` for the address");
        else if (nc_ty_is_ptr(to)) nc_diag_help(NC_DIAG(sm), "use `ptr_cast::<%s>(p)` or `ptr_from_addr::<T>(a)`", nc_type_name(to));
        return fail(e);
    }
    if (nc_ty_is_untyped(from) && !is_const(x)) {
        /* `T(c ? 1 : 2)`: an untyped `?:` with a run-time condition (D-097).
         * Integer branches take T (the enum's underlying type for an enum),
         * so each must fit it, as in D-091; float branches take f64 and the
         * value converts at run time. Untyped, they would reach lowering. */
        const nc_type *as = from->kind == NC_TY_UNTYPED_FLOAT ? nc_ty_prim(NC_PRIM_F64)
                            : to_enum                       ? to->en->underlying
                                                            : to;
        if (!nc_coerce(sm, &e->u.convert.operand, as, "the operand of a conversion")) return fail(e);
        x = e->u.convert.operand;
        from = as;
        if (from == to) {
            e->cval = x->cval;
            return set_type(e, to);
        }
    }
    set_type(e, to);
    if (!is_const(x)) return to;

    /* An enum converts like its underlying integer type, and the result must
     * be one of its enumerators (NOVAC_TYPE_SYSTEM.md §5.2). */
    const nc_type *target = to_enum ? to->en->underlying : to;
    nc_cval v = x->cval;
    if (v.kind == NC_CV_BOOL) {
        e->cval = nc_cv_int(false, v.b ? 1 : 0);
        return to;
    }
    if (nc_ty_is_integer(target)) {
        if (v.kind == NC_CV_FLOAT) {
            double t = trunc(v.f);
            if (isnan(v.f) || fabs(t) >= 340282366920938463463374607431768211456.0) {
                nc_diag_error(NC_DIAG(sm), e->span, "E4040", "conversion of %s to '%s' always panics (value out of range)",
                              fmt_cval(v, buf, sizeof buf), nc_type_name(to));
                return fail(e);
            }
            v = nc_cv_int(t < 0, (nc_u128)fabs(t));
        }
        if (!nc_cv_fits(v, target) || (to_enum && !is_enumerator_value(to, v))) {
            nc_diag_error(NC_DIAG(sm), e->span, "E4040", "conversion of %s to '%s' always panics (%s)",
                          fmt_cval(v, buf, sizeof buf), nc_type_name(to),
                          to_enum && nc_cv_fits(v, target) ? "not a value of the enum" : "value out of range");
            return fail(e);
        }
        e->cval = v;
        return to;
    }
    /* to float */
    double d = nc_cv_to_double(v);
    if (to->prim == NC_PRIM_F32) d = (double)(float)d;
    e->cval = nc_cv_float(d);
    return to;
}

static const nc_type *check_cond(nc_sema *sm, nc_expr *e, const nc_type *expected)
{
    nc_check_condition(sm, &e->u.cond.cond);
    nc_check_value(sm, &e->u.cond.then_e, expected);
    nc_check_value(sm, &e->u.cond.else_e, expected);
    const nc_type *t;
    if (expected && !nc_ty_is_error(expected) && nc_ty_is_untyped(e->u.cond.then_e->type) &&
        nc_ty_is_untyped(e->u.cond.else_e->type) && nc_ty_is_numeric(expected)) {
        bool ok = nc_coerce(sm, &e->u.cond.then_e, expected, "a branch of '?:'");
        ok &= nc_coerce(sm, &e->u.cond.else_e, expected, "a branch of '?:'");
        t = ok ? expected : nc_ty_error();
    } else {
        t = unify(sm, "?:", e->span, &e->u.cond.then_e, &e->u.cond.else_e);
    }
    if (nc_ty_is_error(t)) return fail(e);
    nc_expr *c = e->u.cond.cond, *a = e->u.cond.then_e, *b = e->u.cond.else_e;
    if (is_const(c) && c->cval.kind == NC_CV_BOOL && is_const(a) && is_const(b)) e->cval = c->cval.b ? a->cval : b->cval;
    return set_type(e, t);
}

/* ---- dispatch -------------------------------------------------------------------------------- */

static const nc_type *check_expr(nc_sema *sm, nc_expr **slot, const nc_type *expected)
{
    nc_expr *e = *slot;
    char buf[64];
    qualify(sm, e);
    switch (e->kind) {
    case NC_E_INT:
        e->cval = nc_cv_int(false, e->u.int_lit.value);
        if (e->u.int_lit.suffix == NC_SUF_NONE) return set_type(e, nc_ty_untyped_int());
        {
            const nc_type *t = nc_ty_prim((nc_prim)(NC_PRIM_I8 + (e->u.int_lit.suffix - NC_SUF_I8)));
            if (!nc_cv_fits(e->cval, t)) {
                nc_diag_error(NC_DIAG(sm), e->span, "E4041", "integer literal %s does not fit in '%s'",
                              fmt_cval(e->cval, buf, sizeof buf), nc_type_name(t));
                return fail(e);
            }
            return set_type(e, t);
        }
    case NC_E_FLOAT:
        if (!nc_sema_fp_allowed(sm, e->span)) return fail(e);
        e->cval = nc_cv_float(e->u.float_lit.value);
        if (e->u.float_lit.suffix == NC_SUF_F32) {
            e->cval.f = (double)(float)e->cval.f;
            return set_type(e, nc_ty_prim(NC_PRIM_F32));
        }
        if (e->u.float_lit.suffix == NC_SUF_F64) return set_type(e, nc_ty_prim(NC_PRIM_F64));
        return set_type(e, nc_ty_untyped_float());
    case NC_E_BOOL:
        e->cval = nc_cv_bool(e->u.bool_lit);
        return set_type(e, nc_ty_prim(NC_PRIM_BOOL));
    case NC_E_NAME: return check_name(sm, e);
    case NC_E_UNARY: return check_unary(sm, e, expected);
    case NC_E_BINARY: return check_binary(sm, e, expected);
    case NC_E_ASSIGN: return check_assign(sm, e);
    case NC_E_COND: return check_cond(sm, e, expected);
    case NC_E_CALL: return check_call(sm, e, expected);
    case NC_E_CONVERT: return check_convert(sm, e);
    case NC_E_IMPLICIT: return e->type;
    case NC_E_ERROR: return fail(e);
    case NC_E_CHAR:
        e->cval = nc_cv_int(false, e->u.char_lit);
        return set_type(e, nc_ty_prim(NC_PRIM_U8));
    case NC_E_STRING: return set_type(e, nc_ty_slice(sm->s, nc_ty_prim(NC_PRIM_U8), true)); /* str, static storage */
    case NC_E_CSTRING: /* c"...": a NUL-terminated constant array, as `const c_char*` */
        return set_type(e, nc_ty_ptr(sm->s, nc_sema_ffi_type(sm, "c_char"), true));
    case NC_E_NULL: return set_type(e, nc_ty_null());
    case NC_E_NONE:
        if (expected && nc_ty_is_optional(expected)) return set_type(e, expected);
        nc_diag_error(NC_DIAG(sm), e->span, "E4097", "the type of `none` cannot be inferred here");
        nc_diag_help(NC_DIAG(sm), "use it where an optional is expected, as in `optional<i32> x = none;`");
        return fail(e);
    case NC_E_SOME: return check_some(sm, e, expected);
    case NC_E_SELF: return self_to_name(sm, e) ? check_name(sm, e) : e->type;
    case NC_E_INDEX: return index_access(sm, e, nc_check_value(sm, &e->u.index.base, NULL));
    case NC_E_MEMBER: return check_member(sm, e);
    case NC_E_ARROW: return check_member(sm, e);
    case NC_E_STRUCT_LIT: return check_struct_lit(sm, slot);
    case NC_E_SIZEOF:
    case NC_E_ALIGNOF: return check_size(sm, e);
    case NC_E_OFFSETOF: return check_offsetof(sm, e);
    case NC_E_AGGREGATE:
    case NC_E_BUILTIN: return e->type;
    case NC_E_GENERIC:
        /* `f::<T>` as a value (D-072): the instance's address. */
        qualify(sm, e->u.generic.base);
        if (e->u.generic.base->kind == NC_E_NAME &&
            (e->u.generic.base->module || !nc_scope_lookup(sm, e->u.generic.base->u.name)) &&
            generic_base_fn(sm, e->u.generic.base) && generic_base_fn(sm, e->u.generic.base)->is_generic) {
            const nc_type *ft = NULL;
            nc_fn_info *f = nc_sema_generic_value(sm, generic_base_fn(sm, e->u.generic.base), e, &ft);
            if (!f) return fail(e);
            nc_expr *b = e->u.generic.base;
            b->binding_kind = NC_BIND_FN;
            b->binding = f;
            *slot = b;
            return set_type(b, ft);
        }
        /* A call of a generic function was handled by check_call (D-061). */
        nc_diag_error(NC_DIAG(sm), e->span, "E4101", "type arguments are only allowed when calling a generic function");
        return fail(e);
    case NC_E_IS: return check_is(sm, e, false);
    }
    return fail(e);
}

const nc_type *nc_check_value(nc_sema *sm, nc_expr **slot, const nc_type *expected)
{
    check_expr(sm, slot, expected);
    nc_expr *e = *slot;
    if (e->kind == NC_E_ASSIGN) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4030", "an assignment cannot be used as a value");
        nc_diag_help(NC_DIAG(sm), "assignments are statements in NovaC (D-024); to compare, use `==`");
        return fail(e);
    }
    if (nc_ty_is_void(e->type)) {
        nc_diag_error(NC_DIAG(sm), e->span, "E4006", "expression of type 'void' used as a value");
        return fail(e);
    }
    return e->type;
}

void nc_check_expr_stmt(nc_sema *sm, nc_expr **slot)
{
    const nc_type *t = check_expr(sm, slot, NULL);
    nc_expr *e = *slot;
    bool effect = e->kind == NC_E_ASSIGN || e->kind == NC_E_CALL || e->kind == NC_E_ERROR ||
                  (e->kind == NC_E_BUILTIN && (e->u.builtin.kind == NC_BUILTIN_VOLATILE_LOAD ||
                                               e->u.builtin.kind == NC_BUILTIN_VOLATILE_STORE ||
                                               (e->u.builtin.kind >= NC_BUILTIN_ATOMIC_LOAD &&
                                                e->u.builtin.kind <= NC_BUILTIN_PTR_WRITE))) ||
                  (e->kind == NC_E_UNARY && (e->u.unary.op == NC_UN_PREINC || e->u.unary.op == NC_UN_PREDEC ||
                                             e->u.unary.op == NC_UN_POSTINC || e->u.unary.op == NC_UN_POSTDEC)) ||
                  /* `try f();` on a result<void, E>: it may return, and there is no value to lose (D-093). */
                  (e->kind == NC_E_UNARY && e->u.unary.op == NC_UN_TRY && nc_ty_is_void(t));
    if (!effect && !nc_ty_is_error(t))
        nc_diag_warning(NC_DIAG(sm), e->span, "W4001", "expression result is unused");
    nc_default_untyped(sm, slot);
}

static bool has_is(const nc_expr *e)
{
    if (e->kind == NC_E_IS) return true;
    return e->kind == NC_E_BINARY && e->u.binary.op == NC_BIN_AND && (has_is(e->u.binary.lhs) || has_is(e->u.binary.rhs));
}

/* The parts of a condition where `is` may bind: the condition itself and
 * the operands of `&&`, left first, so the right sees the bindings. */
static void check_binding_cond(nc_sema *sm, nc_expr *e)
{
    if (e->kind == NC_E_IS) {
        check_is(sm, e, true);
        return;
    }
    if (e->kind == NC_E_BINARY && e->u.binary.op == NC_BIN_AND && (has_is(e->u.binary.lhs) || has_is(e->u.binary.rhs))) {
        check_binding_cond(sm, e->u.binary.lhs);
        nc_coerce(sm, &e->u.binary.lhs, nc_ty_prim(NC_PRIM_BOOL), "an operand of '&&'");
        check_binding_cond(sm, e->u.binary.rhs);
        nc_coerce(sm, &e->u.binary.rhs, nc_ty_prim(NC_PRIM_BOOL), "an operand of '&&'");
        set_type(e, nc_ty_prim(NC_PRIM_BOOL));
        return;
    }
    nc_check_value(sm, &e, nc_ty_prim(NC_PRIM_BOOL));
}

void nc_check_condition(nc_sema *sm, nc_expr **slot)
{
    if (has_is(*slot)) check_binding_cond(sm, *slot);
    const nc_type *t = has_is(*slot) ? (*slot)->type : nc_check_value(sm, slot, nc_ty_prim(NC_PRIM_BOOL));
    if (nc_ty_is_error(t) || nc_ty_is_bool(t)) return;
    nc_diag_error(NC_DIAG(sm), (*slot)->span, "E4020", "condition must have type 'bool', found '%s'", nc_type_name(t));
    if (nc_ty_is_untyped(t) || nc_ty_is_numeric(t))
        nc_diag_help(NC_DIAG(sm), "compare explicitly, e.g. `x != 0`; there is no implicit conversion to 'bool'");
    fail(*slot);
}

/* ---- inline assembly (D-028) --------------------------------------------------------------- */

static bool asm_scalar(const nc_type *t)
{
    t = nc_ty_repr(t);
    return nc_ty_is_integer(t) || nc_ty_is_bool(t) || nc_ty_is_addr(t);
}

static bool asm_is_memory(const char *c)
{
    return strchr(c, 'm') != NULL;
}

void nc_check_asm(nc_sema *sm, nc_stmt *s)
{
    nc_asm *a = s->u.asm_;
    if (sm->mode != NC_MODE_KERNEL) {
        nc_diag_error(NC_DIAG(sm), s->span, "E6002", "`asm` is only allowed in a `@mode(kernel)` module");
        nc_diag_help(NC_DIAG(sm), "declare the module `@mode(kernel) module name;` (NOVAC_MEMORY_MODEL.md §2.1)");
    }
    nc_sema_require_unsafe(sm, s->span, "`asm`");
    for (uint32_t i = 0; i < a->noutputs; i++) {
        nc_asm_operand *op = &a->outputs[i];
        const char *c = nc_sema_sym(sm, op->constraint);
        bool rw = c[0] == '+';
        if (c[0] != '=' && !rw) {
            nc_diag_error(NC_DIAG(sm), op->span, "E6005", "an output constraint starts with '=' or '+', not \"%s\"", c);
            nc_check_value(sm, &op->expr, NULL);
            continue;
        }
        const nc_type *t = check_place(sm, &op->expr, "write an asm output to", rw ? USE_READ_WRITE : USE_WRITE);
        if (!nc_ty_is_error(t) && !asm_is_memory(c) && !asm_scalar(t))
            nc_diag_error(NC_DIAG(sm), op->span, "E6005", "a register output must have an integer or pointer type, not '%s'",
                          nc_type_name(t));
    }
    for (uint32_t i = 0; i < a->ninputs; i++) {
        nc_asm_operand *op = &a->inputs[i];
        const char *c = nc_sema_sym(sm, op->constraint);
        if (c[0] == '=' || c[0] == '+') {
            nc_diag_error(NC_DIAG(sm), op->span, "E6005", "an input constraint cannot start with '%c'", c[0]);
            nc_check_value(sm, &op->expr, NULL);
            continue;
        }
        if (asm_is_memory(c)) {
            lvalue lv = {0};
            const nc_type *t = check_lvalue(sm, &op->expr, USE_ADDR, &lv);
            if (!nc_ty_is_error(t) && !lv.is_place)
                nc_diag_error(NC_DIAG(sm), op->span, "E6005", "a memory input (\"m\") must be a variable or other place");
            continue;
        }
        nc_check_value(sm, &op->expr, NULL);
        if (nc_ty_is_untyped(op->expr->type)) nc_coerce(sm, &op->expr, nc_ty_prim(NC_PRIM_I64), "an asm input");
        const nc_type *t = op->expr->type;
        if (!nc_ty_is_error(t) && !asm_scalar(t))
            nc_diag_error(NC_DIAG(sm), op->span, "E6005", "a register input must have an integer or pointer type, not '%s'",
                          nc_type_name(t));
    }
    /* Template references: %N below the operand count, %[name] naming one. */
    const char *tp = nc_sema_sym(sm, a->tmpl);
    uint32_t nops = a->noutputs + a->ninputs;
    for (const char *q = tp; *q; q++) {
        if (*q != '%') continue;
        q++;
        if (*q == '%' || *q == '=' || *q == '\0') {
            if (!*q) break;
            continue;
        }
        /* one modifier letter (%k0, %b[x]) may precede the operand */
        if (strchr("bhwkqcnPaVHlz", *q) && ((q[1] >= '0' && q[1] <= '9') || q[1] == '[')) q++;
        if (*q == '[') {
            const char *end = strchr(q, ']');
            if (!end) break;
            nc_sym name = nc_intern(&sm->s->strtab, q + 1, (size_t)(end - q - 1));
            bool found = false;
            for (uint32_t i = 0; i < a->noutputs; i++) found |= a->outputs[i].name == name;
            for (uint32_t i = 0; i < a->ninputs; i++) found |= a->inputs[i].name == name;
            if (!found)
                nc_diag_error(NC_DIAG(sm), s->span, "E6005", "the template names operand '[%.*s]', which does not exist",
                              (int)(end - q - 1), q + 1);
            q = end;
        } else if (*q >= '0' && *q <= '9') {
            unsigned long k = strtoul(q, (char **)&q, 10);
            q--;
            if (k >= nops)
                nc_diag_error(NC_DIAG(sm), s->span, "E6005", "the template refers to operand %%%lu, but there are %u", k, nops);
        }
    }
}
