/* Lowering of the type-checked AST to NIR.
 *
 * Every check NOVAC_TYPE_SYSTEM.md requires at run time becomes an
 * explicit `assert` terminator:
 *   - `+ - *` on integers, unary `-`, `++`, `--`: checked arithmetic;
 *   - `/` and `%`: divisor non-zero, and not MIN / -1 for signed types;
 *   - `<<`, `>>`: shift amount below the bit width;
 *   - `T(x)`: the value is representable in T (NaN for floats), and an
 *     integer converted to an enum is one of its enumerators;
 *   - `a[i]`: the index is below the array length.
 * Expressions that semantic analysis folded to constants are emitted as
 * constants; their subexpressions have no side effects. */
#include "nir/nir.h"

#include "sema/consteval.h"

#include "support/vec.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* A variable in scope, or a pending `defer` (var NULL): both end, last
 * first, where their block is left (D-034). */
typedef struct var_map {
    const nc_var *var;
    nc_local_id local;
    nc_stmt *defer;
} var_map;

typedef struct loop_targets {
    nc_block_id brk, cont;
    size_t brk_mark, cont_mark; /* the variables live at the targets: those above are dropped on the way */
} loop_targets;

typedef struct lowerer {
    nc_session *s;
    nc_nir_module *m;
    nc_nir_fn *fn;
    nc_block_id cur;
    NC_VEC(var_map) vars;
    NC_VEC(loop_targets) loops;  /* loops and switches; a switch's `cont` is the enclosing loop's */
    nc_block_id fallthrough;     /* the next case's block, inside a switch */
    bool wrap;                   /* @overflow(wrap): `+ - *`, `++ --` and `-x` wrap (D-016) */
    uint32_t stmt_tmark;         /* the first temporary of the statement being lowered (for `try`) */
} lowerer;

/* ---- construction helpers ---------------------------------------------------------- */

static nc_local_id new_local(lowerer *lx, const nc_type *type, nc_sym name, nc_span span, bool user)
{
    nc_nir_fn *f = lx->fn;
    if (f->nlocals == f->cap_locals) {
        f->cap_locals = f->cap_locals ? f->cap_locals * 2 : 16;
        f->locals = nc_xrealloc(f->locals, f->cap_locals * sizeof *f->locals);
    }
    nc_nir_local *l = &f->locals[f->nlocals];
    memset(l, 0, sizeof *l);
    l->type = type;
    l->name = name;
    l->span = span;
    l->is_user = user;
    return f->nlocals++;
}

static nc_block_id new_block(lowerer *lx)
{
    nc_nir_fn *f = lx->fn;
    if (f->nblocks == f->cap_blocks) {
        f->cap_blocks = f->cap_blocks ? f->cap_blocks * 2 : 8;
        f->blocks = nc_xrealloc(f->blocks, f->cap_blocks * sizeof *f->blocks);
    }
    memset(&f->blocks[f->nblocks], 0, sizeof f->blocks[0]);
    return f->nblocks++;
}

/* The current block, opening a fresh (unreachable) one if the current
 * block is already terminated, e.g. after `return`. */
static nc_nir_block *open_block(lowerer *lx)
{
    if (lx->fn->blocks[lx->cur].term.kind != NC_TERM_NONE) lx->cur = new_block(lx);
    return &lx->fn->blocks[lx->cur];
}

static void push_stmt(lowerer *lx, nc_nir_stmt st)
{
    nc_nir_block *b = open_block(lx);
    if (b->nstmts == b->cap) {
        b->cap = b->cap ? b->cap * 2 : 8;
        b->stmts = nc_xrealloc(b->stmts, b->cap * sizeof *b->stmts);
    }
    b->stmts[b->nstmts++] = st;
}

static void terminate(lowerer *lx, nc_terminator t)
{
    nc_nir_block *b = open_block(lx);
    b->term = t;
}

static void goto_block(lowerer *lx, nc_block_id target, nc_span span)
{
    nc_terminator t = {0};
    t.kind = NC_TERM_GOTO;
    t.target = target;
    t.span = span;
    terminate(lx, t);
}

static void switch_to(lowerer *lx, nc_block_id b)
{
    lx->cur = b;
}

static nc_place place_local(lowerer *lx, nc_local_id id)
{
    nc_place p = {0};
    p.base = NC_PLACE_LOCAL;
    p.id = id;
    p.type = lx->fn->locals[id].type;
    return p;
}

static nc_operand op_place(nc_place p, nc_span span)
{
    nc_operand o = {0};
    o.kind = NC_OP_COPY;
    o.place = p;
    o.type = p.type;
    o.span = span;
    return o;
}

static nc_operand op_local(lowerer *lx, nc_local_id id, nc_span span)
{
    return op_place(place_local(lx, id), span);
}

static nc_operand op_zero(const nc_type *type, nc_span span)
{
    nc_operand o = {0};
    o.kind = NC_OP_ZERO;
    o.type = type;
    o.span = span;
    return o;
}

static nc_operand op_const(nc_cval v, const nc_type *type, nc_span span)
{
    nc_operand o = {0};
    o.kind = NC_OP_CONST;
    o.cval = v;
    o.type = type;
    o.span = span;
    return o;
}

static nc_operand op_int(int64_t v, const nc_type *type, nc_span span)
{
    nc_cval c = {0};
    c.kind = NC_CV_INT;
    c.neg = v < 0;
    c.mag = v < 0 ? (uint64_t)0 - (uint64_t)v : (uint64_t)v;
    return op_const(c, type, span);
}

static nc_operand op_bool(bool b, nc_span span)
{
    nc_cval c = {0};
    c.kind = NC_CV_BOOL;
    c.b = b;
    return op_const(c, nc_ty_prim(NC_PRIM_BOOL), span);
}

static void assign_place(lowerer *lx, nc_place dest, nc_rvalue rv, nc_span span)
{
    nc_nir_stmt st = {0};
    st.kind = NC_ST_ASSIGN;
    st.dest = dest;
    st.rv = rv;
    st.span = span;
    push_stmt(lx, st);
}

static void assign(lowerer *lx, nc_local_id dest, nc_rvalue rv, nc_span span)
{
    assign_place(lx, place_local(lx, dest), rv, span);
}

static void copy_to(lowerer *lx, nc_place dest, nc_operand v, nc_span span)
{
    nc_rvalue use = {0};
    use.kind = NC_RV_USE;
    use.a = v;
    assign_place(lx, dest, use, span);
}

/* ---- ownership (NOVAC_MEMORY_MODEL.md §3) --------------------------------------------
 *
 * Lowering puts an NC_ST_DROP wherever a value may stop being owned: at
 * the end of each variable's scope (and on every `break`, `continue` and
 * `return` that leaves it), before an assignment replaces a value, and at
 * the end of the statement that created a temporary. Most of them name a
 * place whose value has been moved out by then; drop elaboration removes
 * those (D-053). */

static void push_drop(lowerer *lx, nc_place p, bool scope_end, nc_span span)
{
    nc_nir_stmt st = {0};
    st.kind = NC_ST_DROP;
    st.dest = p;
    st.scope_end = scope_end;
    st.span = span;
    push_stmt(lx, st);
}

/* Whether a local's scope end gets a DROP: to destroy its value, or for the
 * borrow checker, when it has been borrowed (E5020). Drop elaboration
 * removes the second kind. */
static bool ends_visibly(const nc_nir_local *l)
{
    return nc_ty_needs_drop(l->type) || l->borrowed;
}

static bool terminated(lowerer *lx)
{
    return lx->fn->blocks[lx->cur].term.kind != NC_TERM_NONE;
}

/* Drops the temporaries created since local `mark` (the start of a
 * statement), last first. Returns whether there were any. */
static bool drop_temps_below(lowerer *lx, uint32_t mark, uint32_t end, nc_span span)
{
    bool any = false;
    if (terminated(lx)) return false;
    for (uint32_t l = end; l-- > mark;) {
        const nc_nir_local *loc = &lx->fn->locals[l];
        if (loc->is_user || !ends_visibly(loc)) continue;
        push_drop(lx, place_local(lx, l), true, span);
        any = true;
    }
    return any;
}

static bool drop_temps(lowerer *lx, uint32_t mark, nc_span span)
{
    return drop_temps_below(lx, mark, lx->fn->nlocals, span);
}

static void lower_stmt(lowerer *lx, nc_stmt *s);

/* Drops the variables declared since `mark`, and runs the statements
 * deferred since then, last first. */
static void drop_vars(lowerer *lx, size_t mark, nc_span span)
{
    for (size_t i = lx->vars.len; i-- > mark;) {
        if (terminated(lx)) return; /* after return, break or continue: dead */
        var_map vm = lx->vars.data[i];
        if (vm.defer) {
            /* Lowered again at each exit, with only what was in scope at the
             * `defer` (its own variables come and go above that). */
            size_t len = lx->vars.len;
            lx->vars.len = i;
            uint32_t tmark = lx->fn->nlocals;
            lower_stmt(lx, vm.defer);
            drop_temps(lx, tmark, vm.defer->span);
            lx->vars.len = len;
            continue;
        }
        if (ends_visibly(&lx->fn->locals[vm.local])) push_drop(lx, place_local(lx, vm.local), true, span);
    }
}

static bool any_drop_vars(lowerer *lx)
{
    for (size_t i = 0; i < lx->vars.len; i++)
        if (lx->vars.data[i].defer || nc_ty_needs_drop(lx->fn->locals[lx->vars.data[i].local].type)) return true;
    return false;
}

static bool has_drop_temps(lowerer *lx, uint32_t mark)
{
    for (uint32_t l = mark; l < lx->fn->nlocals; l++)
        if (!lx->fn->locals[l].is_user && nc_ty_needs_drop(lx->fn->locals[l].type)) return true;
    return false;
}

/* Whether a returned value must be read before the scope-end DROPs that
 * precede the return: it names a place, other than a whole temporary that
 * nothing borrows, and something in scope was borrowed (D-054). */
static bool reads_after_markers(lowerer *lx, nc_operand v)
{
    if (v.kind != NC_OP_COPY || v.place.base != NC_PLACE_LOCAL) return false;
    const nc_nir_local *l = &lx->fn->locals[v.place.id];
    if (!v.place.nprojs && !l->is_user && !l->borrowed) return false;
    for (size_t i = 0; i < lx->vars.len; i++)
        if (!lx->vars.data[i].defer && lx->fn->locals[lx->vars.data[i].local].borrowed) return true;
    for (uint32_t i = 0; i < lx->fn->nlocals; i++)
        if (!lx->fn->locals[i].is_user && lx->fn->locals[i].borrowed) return true;
    return false;
}

/* temp = rvalue; returns the temp as an operand. */
static nc_operand emit_rv(lowerer *lx, const nc_type *type, nc_rvalue rv, nc_span span)
{
    nc_local_id t = new_local(lx, type, 0, span, false);
    assign(lx, t, rv, span);
    return op_local(lx, t, span);
}

/* v, copied (or moved) into a new temporary if it names a place. */
static nc_operand materialize(lowerer *lx, nc_operand v, nc_span span)
{
    if (v.kind != NC_OP_COPY) return v;
    nc_rvalue use = {0};
    use.kind = NC_RV_USE;
    use.a = v;
    return emit_rv(lx, v.type, use, span);
}

static nc_operand emit_binary(lowerer *lx, nc_nir_binop op, nc_operand a, nc_operand b, const nc_type *type, nc_span span)
{
    nc_rvalue rv = {0};
    rv.kind = NC_RV_BINARY;
    rv.binop = op;
    rv.a = a;
    rv.b = b;
    return emit_rv(lx, type, rv, span);
}

static nc_operand emit_unary(lowerer *lx, nc_nir_unop op, nc_operand a, const nc_type *type, nc_span span)
{
    nc_rvalue rv = {0};
    rv.kind = NC_RV_UNARY;
    rv.unop = op;
    rv.a = a;
    return emit_rv(lx, type, rv, span);
}

static nc_operand emit_cast(lowerer *lx, nc_cast_kind kind, nc_operand a, const nc_type *to, nc_span span)
{
    nc_rvalue rv = {0};
    rv.kind = NC_RV_CAST;
    rv.cast = kind;
    rv.a = a;
    return emit_rv(lx, to, rv, span);
}

/* if cond == expected continue, else panic with `message`. */
static void emit_assert(lowerer *lx, nc_operand cond, bool expected, const char *message, nc_span span)
{
    nc_block_id next = new_block(lx);
    nc_terminator t = {0};
    t.kind = NC_TERM_ASSERT;
    t.cond = cond;
    t.expected = expected;
    t.message = message;
    t.target = next;
    t.span = span;
    terminate(lx, t);
    switch_to(lx, next);
}

/* (dest, flag) = checked op(a, b); assert !flag. Returns dest; a new
 * temporary when `dest` is NULL. */
static nc_operand emit_checked(lowerer *lx, nc_nir_binop op, nc_operand a, nc_operand b, const nc_type *type,
                               const nc_place *dest_in, const char *message, nc_span span)
{
    nc_place dest = dest_in ? *dest_in : place_local(lx, new_local(lx, type, 0, span, false));
    nc_local_id flag = new_local(lx, nc_ty_prim(NC_PRIM_BOOL), 0, span, false);
    nc_nir_stmt st = {0};
    st.kind = NC_ST_CHECKED;
    st.dest = dest;
    st.flag = flag;
    st.op = op;
    st.rv.a = a;
    st.rv.b = b;
    st.span = span;
    push_stmt(lx, st);
    emit_assert(lx, op_local(lx, flag, span), false, message, span);
    return op_place(dest, span);
}

static const char *arena_message(lowerer *lx, const char *fmt, const char *arg)
{
    char buf[128];
    snprintf(buf, sizeof buf, fmt, arg);
    return nc_arena_strndup(&lx->s->arena, buf, strlen(buf));
}

static nc_local_id local_of(lowerer *lx, const nc_var *v)
{
    for (size_t i = lx->vars.len; i-- > 0;)
        if (lx->vars.data[i].var == v) return lx->vars.data[i].local;
    nc_ice("nir lowering", "variable without a local");
}

/* ---- expressions ------------------------------------------------------------------- */

static nc_operand lower_expr(lowerer *lx, nc_expr *e);

/* The most negative value of signed integer type t, -2^(bits-1). */
static nc_operand signed_min(const nc_type *t, nc_span span)
{
    nc_cval c = {0};
    c.kind = NC_CV_INT;
    c.neg = true;
    c.mag = (nc_u128)1 << (nc_ty_bits(t) - 1);
    return op_const(c, t, span);
}

/* Arithmetic, wrapping, bitwise, shift and comparison operators, shared by
 * binary expressions and compound assignment. `dest` receives the result
 * when not NULL (compound assignment writes the place directly). */
static nc_operand lower_binop(lowerer *lx, nc_binop op, nc_operand a, nc_operand b, const nc_type *result,
                              const nc_place *dest, nc_span span)
{
    const nc_type *t = a.type; /* operand type */
    bool is_int = nc_ty_is_integer(t);
    nc_nir_binop nb;
    if (nc_ty_is_ptr(t) && (op == NC_BIN_ADD || op == NC_BIN_SUB)) {
        nc_rvalue prv = {0};
        prv.kind = nc_ty_is_ptr(b.type) ? NC_RV_PTR_DIFF : NC_RV_PTR_OFFSET;
        prv.binop = op == NC_BIN_ADD ? NC_NB_ADD : NC_NB_SUB;
        prv.a = a;
        prv.b = b;
        if (dest) {
            assign_place(lx, *dest, prv, span);
            return op_place(*dest, span);
        }
        return emit_rv(lx, result, prv, span);
    }
    switch (op) {
    case NC_BIN_ADD: case NC_BIN_SUB: case NC_BIN_MUL:
        nb = op == NC_BIN_ADD ? NC_NB_ADD : op == NC_BIN_SUB ? NC_NB_SUB : NC_NB_MUL;
        if (is_int && !lx->wrap) {
            const char *msg = op == NC_BIN_ADD ? "integer overflow in '+'" : op == NC_BIN_SUB ? "integer overflow in '-'"
                                                                                             : "integer overflow in '*'";
            return emit_checked(lx, nb, a, b, t, dest, msg, span);
        }
        break;
    case NC_BIN_WADD: nb = NC_NB_ADD; break;
    case NC_BIN_WSUB: nb = NC_NB_SUB; break;
    case NC_BIN_WMUL: nb = NC_NB_MUL; break;
    case NC_BIN_DIV:
    case NC_BIN_MOD:
        nb = op == NC_BIN_DIV ? NC_NB_DIV : NC_NB_REM;
        if (is_int) {
            nc_operand zero = emit_binary(lx, NC_NB_NE, b, op_int(0, t, span), nc_ty_prim(NC_PRIM_BOOL), span);
            emit_assert(lx, zero, true, "division by zero", span);
            if (nc_ty_is_signed(t)) {
                nc_operand is_min = emit_binary(lx, NC_NB_EQ, a, signed_min(t, span), nc_ty_prim(NC_PRIM_BOOL), span);
                nc_operand is_m1 = emit_binary(lx, NC_NB_EQ, b, op_int(-1, t, span), nc_ty_prim(NC_PRIM_BOOL), span);
                nc_operand both = emit_binary(lx, NC_NB_AND, is_min, is_m1, nc_ty_prim(NC_PRIM_BOOL), span);
                emit_assert(lx, both, false, op == NC_BIN_DIV ? "integer overflow in '/'" : "integer overflow in '%'", span);
            }
        }
        break;
    case NC_BIN_SHL:
    case NC_BIN_SHR: {
        nb = op == NC_BIN_SHL ? NC_NB_SHL : NC_NB_SHR;
        /* The amount has its own unsigned type; check it, then give it the
         * shifted operand's type, as LLVM requires. */
        nc_operand ok = emit_binary(lx, NC_NB_LT, b, op_int((int64_t)nc_ty_bits(t), b.type, span),
                                    nc_ty_prim(NC_PRIM_BOOL), span);
        emit_assert(lx, ok, true, "shift amount too large", span);
        if (b.type != t) {
            if (b.kind == NC_OP_CONST) b.type = t;
            else b = emit_cast(lx, NC_CAST_INT_RESIZE, b, t, span);
        }
        break;
    }
    case NC_BIN_BITAND: nb = NC_NB_AND; break;
    case NC_BIN_BITOR: nb = NC_NB_OR; break;
    case NC_BIN_BITXOR: nb = NC_NB_XOR; break;
    case NC_BIN_EQ: nb = NC_NB_EQ; break;
    case NC_BIN_NE: nb = NC_NB_NE; break;
    case NC_BIN_LT: nb = NC_NB_LT; break;
    case NC_BIN_LE: nb = NC_NB_LE; break;
    case NC_BIN_GT: nb = NC_NB_GT; break;
    case NC_BIN_GE: nb = NC_NB_GE; break;
    default: nc_ice("nir lowering", "unexpected binary operator");
    }
    nc_rvalue rv = {0};
    rv.kind = NC_RV_BINARY;
    rv.binop = nb;
    rv.a = a;
    rv.b = b;
    if (dest) {
        assign_place(lx, *dest, rv, span);
        return op_place(*dest, span);
    }
    return emit_rv(lx, result, rv, span);
}

/* `&&` and `||` evaluate the right operand only when needed. */
static nc_operand lower_logical(lowerer *lx, nc_expr *e)
{
    bool is_and = e->u.binary.op == NC_BIN_AND;
    nc_local_id res = new_local(lx, nc_ty_prim(NC_PRIM_BOOL), 0, e->span, false);
    nc_operand l = lower_expr(lx, e->u.binary.lhs);
    nc_block_id rhs_b = new_block(lx), short_b = new_block(lx), join = new_block(lx);
    nc_terminator t = {0};
    t.kind = NC_TERM_BRANCH;
    t.cond = l;
    t.target = is_and ? rhs_b : short_b;
    t.other = is_and ? short_b : rhs_b;
    t.span = e->span;
    terminate(lx, t);

    switch_to(lx, rhs_b);
    nc_operand r = lower_expr(lx, e->u.binary.rhs);
    nc_rvalue use = {0};
    use.kind = NC_RV_USE;
    use.a = r;
    assign(lx, res, use, e->span);
    goto_block(lx, join, e->span);

    switch_to(lx, short_b);
    use.a = op_bool(!is_and, e->span);
    assign(lx, res, use, e->span);
    goto_block(lx, join, e->span);

    switch_to(lx, join);
    return op_local(lx, res, e->span);
}

static int cmp_cval(const void *a, const void *b)
{
    return nc_cv_cmp(*(const nc_cval *)a, *(const nc_cval *)b);
}

/* Assert that the integer `u` (of the enum's underlying type) is one of
 * the enumerators of `et`. */
static void check_enum_value(lowerer *lx, nc_operand u, const nc_type *et, nc_span span)
{
    const nc_type *b = nc_ty_prim(NC_PRIM_BOOL);
    const nc_type *ut = et->en->underlying;
    uint32_t n = et->en->nitems;
    nc_cval *vals = nc_xcalloc(n ? n : 1, sizeof *vals);
    for (uint32_t i = 0; i < n; i++) vals[i] = et->en->items[i].value;
    qsort(vals, n, sizeof *vals, cmp_cval);
    uint32_t k = 0; /* deduplicate */
    for (uint32_t i = 0; i < n; i++)
        if (k == 0 || nc_cv_cmp(vals[k - 1], vals[i]) != 0) vals[k++] = vals[i];
    n = k;
    const char *msg = arena_message(lx, "value is not an enumerator of '%s'", nc_type_name(et));
    nc_cval last = vals[n - 1], span_len;
    bool contiguous = nc_cv_sub(last, vals[0], &span_len) && !span_len.neg && span_len.mag == n - 1;
    nc_operand ok;
    if (contiguous) {
        nc_operand lo = emit_binary(lx, NC_NB_GE, u, op_const(vals[0], ut, span), b, span);
        nc_operand hi = emit_binary(lx, NC_NB_LE, u, op_const(last, ut, span), b, span);
        ok = emit_binary(lx, NC_NB_AND, lo, hi, b, span);
    } else {
        ok = emit_binary(lx, NC_NB_EQ, u, op_const(vals[0], ut, span), b, span);
        for (uint32_t i = 1; i < n; i++)
            ok = emit_binary(lx, NC_NB_OR, ok, emit_binary(lx, NC_NB_EQ, u, op_const(vals[i], ut, span), b, span), b, span);
    }
    free(vals);
    emit_assert(lx, ok, true, msg, span);
}

/* T(x) for numeric or enum T (NOVAC_TYPE_SYSTEM.md §5.2): checks, then
 * converts. */
static nc_operand lower_convert(lowerer *lx, nc_operand x, const nc_type *to, nc_span span)
{
    const nc_type *from = x.type;
    const nc_type *b = nc_ty_prim(NC_PRIM_BOOL);
    if (from == to) return x;
    if (nc_ty_is_enum(from)) /* an enum converts as its underlying integer */
        return lower_convert(lx, emit_cast(lx, NC_CAST_NOP, x, from->en->underlying, span), to, span);
    if (nc_ty_is_enum(to)) {
        nc_operand u = lower_convert(lx, x, to->en->underlying, span);
        check_enum_value(lx, u, to, span);
        return emit_cast(lx, NC_CAST_NOP, u, to, span);
    }
    const char *msg = arena_message(lx, "value out of range in conversion to '%s'", nc_type_name(to));

    if (nc_ty_is_bool(from)) return emit_cast(lx, NC_CAST_BOOL_TO_INT, x, to, span);

    if (nc_ty_is_integer(from) && nc_ty_is_integer(to)) {
        unsigned fb = nc_ty_bits(from), tb = nc_ty_bits(to);
        bool fs = nc_ty_is_signed(from), ts = nc_ty_is_signed(to);
        if (fs && !ts) { /* negative values never fit an unsigned type */
            nc_operand nonneg = emit_binary(lx, NC_NB_GE, x, op_int(0, from, span), b, span);
            emit_assert(lx, nonneg, true, msg, span);
        }
        nc_operand r = emit_cast(lx, NC_CAST_INT_RESIZE, x, to, span);
        if (tb < fb || (tb == fb && fs != ts)) {
            if (tb < fb) {
                /* Narrowing: the value survives iff converting back gives it. */
                nc_operand back = emit_cast(lx, NC_CAST_INT_RESIZE, r, from, span);
                nc_operand same = emit_binary(lx, NC_NB_EQ, back, x, b, span);
                emit_assert(lx, same, true, msg, span);
            }
            if (!fs && ts) { /* unsigned -> signed: the result must not look negative */
                nc_operand nonneg = emit_binary(lx, NC_NB_GE, r, op_int(0, to, span), b, span);
                emit_assert(lx, nonneg, true, msg, span);
            }
        }
        return r;
    }
    if (nc_ty_is_integer(from) && nc_ty_is_float(to)) return emit_cast(lx, NC_CAST_INT_TO_FLOAT, x, to, span);
    if (nc_ty_is_float(from) && nc_ty_is_float(to)) return emit_cast(lx, NC_CAST_FLOAT_RESIZE, x, to, span);

    /* float -> integer: in range (truncated toward zero) and not NaN. Compare
     * in f64; ordered comparisons are false for NaN. */
    const nc_type *f64 = nc_ty_prim(NC_PRIM_F64);
    nc_operand xd = from == f64 ? x : emit_cast(lx, NC_CAST_FLOAT_RESIZE, x, f64, span);
    unsigned tb = nc_ty_bits(to);
    double lo, hi; /* valid iff lo < x < hi (strict), with lo/hi exact in f64 */
    nc_nir_binop lo_op = NC_NB_GT;
    if (nc_ty_is_signed(to)) {
        hi = ldexp(1.0, (int)tb - 1);
        if (tb >= 64) {
            lo = -ldexp(1.0, (int)tb - 1); /* -2^(N-1) - 1 is not exact in f64; x >= -2^(N-1) is equivalent */
            lo_op = NC_NB_GE;
        } else {
            lo = -ldexp(1.0, (int)tb - 1) - 1.0;
        }
    } else {
        hi = ldexp(1.0, (int)tb);
        lo = -1.0;
    }
    nc_cval lo_v = {0}, hi_v = {0};
    lo_v.kind = hi_v.kind = NC_CV_FLOAT;
    lo_v.f = lo;
    hi_v.f = hi;
    nc_operand above = emit_binary(lx, lo_op, xd, op_const(lo_v, f64, span), b, span);
    nc_operand below = emit_binary(lx, NC_NB_LT, xd, op_const(hi_v, f64, span), b, span);
    nc_operand ok = emit_binary(lx, NC_NB_AND, above, below, b, span);
    emit_assert(lx, ok, true, msg, span);
    return emit_cast(lx, NC_CAST_FLOAT_TO_INT, x, to, span);
}

/* ---- places ------------------------------------------------------------------------ */

static uint32_t static_index(lowerer *lx, const nc_static_info *st)
{
    return nc_nir_static_for(lx->m, (nc_static_info *)st);
}

static nc_place project(lowerer *lx, nc_place base, nc_proj pr)
{
    nc_proj *projs = nc_arena_alloc(&lx->s->arena, (base.nprojs + 1) * sizeof *projs);
    if (base.nprojs) memcpy(projs, base.projs, base.nprojs * sizeof *projs);
    projs[base.nprojs] = pr;
    base.projs = projs;
    base.nprojs++;
    base.type = pr.type;
    return base;
}

static nc_place lower_place(lowerer *lx, nc_expr *e);

static nc_place deref_place(lowerer *lx, nc_place ptr, const nc_type *pointee)
{
    nc_proj pr = {0};
    pr.kind = NC_PROJ_DEREF;
    pr.type = pointee;
    return project(lx, ptr, pr);
}

/* A place for `e`: `e` itself if it denotes one, else a temporary holding
 * its value (`f().x`). */
static nc_place place_of(lowerer *lx, nc_expr *e)
{
    bool is_place = (e->kind == NC_E_NAME && (e->binding_kind == NC_BIND_VAR || e->binding_kind == NC_BIND_STATIC)) ||
                    ((e->kind == NC_E_MEMBER || e->kind == NC_E_ARROW) && e->binding_kind == NC_BIND_FIELD) ||
                    e->kind == NC_E_INDEX || (e->kind == NC_E_UNARY && e->u.unary.op == NC_UN_DEREF);
    if (is_place && e->cval.kind == NC_CV_NONE) return lower_place(lx, e);
    nc_operand v = lower_expr(lx, e);
    if (v.kind == NC_OP_COPY && v.place.base == NC_PLACE_LOCAL && !lx->fn->locals[v.place.id].is_user) return v.place;
    nc_local_id t = new_local(lx, e->type, 0, e->span, false);
    copy_to(lx, place_local(lx, t), v, e->span);
    return place_local(lx, t);
}

/* Field i of a slice, optional or result place (nc_ty_builtin_field). */
static nc_place slice_field(lowerer *lx, nc_place sp, uint32_t i)
{
    nc_proj pr = {0};
    pr.kind = NC_PROJ_FIELD;
    pr.field = i;
    pr.type = nc_ty_builtin_field(sp.type, i);
    return project(lx, sp, pr);
}

/* ---- optional and result (D-058) ---- */

/* some(v) / ok(v) (which 0) or err(v) (which 1); v NULL for `ok()`. */
static nc_operand make_variant(lowerer *lx, const nc_type *t, int which, const nc_operand *v, nc_span span)
{
    nc_rvalue rv = {0};
    rv.kind = NC_RV_AGGREGATE;
    rv.nelems = nc_ty_builtin_nfields(t);
    rv.elems = nc_arena_alloc(&lx->s->arena, rv.nelems * sizeof *rv.elems);
    if (nc_ty_is_optional(t)) {
        rv.elems[0] = *v;
        if (rv.nelems == 2) rv.elems[1] = op_bool(true, span);
    } else {
        rv.elems[0] = which == 0 && v ? *v : op_zero(t->elem, span);
        rv.elems[1] = which == 1 ? *v : op_zero(t->err, span);
        rv.elems[2] = op_bool(which == 1, span);
    }
    return emit_rv(lx, t, rv, span);
}

/* The place of an optional or result operand: moved into a temporary
 * when its type moves, so that taking the value out moves it whole. */
static nc_place variant_place(lowerer *lx, nc_expr *e)
{
    nc_place p = place_of(lx, e);
    if (!nc_ty_moves(p.type) || (p.base == NC_PLACE_LOCAL && !p.nprojs && !lx->fn->locals[p.id].is_user)) return p;
    nc_local_id t = new_local(lx, p.type, 0, e->span, false);
    copy_to(lx, place_local(lx, t), op_place(p, e->span), e->span);
    return place_local(lx, t);
}

/* Whether an optional is some, or a result is ok. */
static nc_operand variant_test(lowerer *lx, nc_place p, nc_span span)
{
    const nc_type *b = nc_ty_prim(NC_PRIM_BOOL);
    if (nc_ty_is_result(p.type)) return emit_unary(lx, NC_NU_NOT, op_place(slice_field(lx, p, 2), span), b, span);
    if (!nc_ty_opt_niche(p.type)) return op_place(slice_field(lx, p, 1), span);
    nc_place v = slice_field(lx, p, 0);
    if (nc_ty_is_slice(v.type)) v = slice_field(lx, v, 0);
    const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
    nc_operand a = emit_cast(lx, NC_CAST_PTR_TO_INT, op_place(v, span), usize, span);
    return emit_binary(lx, NC_NB_NE, a, op_int(0, usize, span), b, span);
}

/* The value of some / ok (which 0) or the error (which 1); void: nothing. */
static nc_operand variant_payload(lowerer *lx, nc_place p, int which, nc_span span)
{
    const nc_type *t = which ? p.type->err : p.type->elem;
    if (nc_ty_is_void(t)) return op_bool(false, span); /* never used as a value */
    if (nc_ty_needs_drop(t)) {
        /* Taking it out moves the whole optional or result, which is then
         * not dropped again (D-086); variant_place made p a whole local. */
        if (p.base != NC_PLACE_LOCAL || p.nprojs) nc_ice("nir lowering", "payload of a projected optional or result");
        nc_rvalue rv = {0};
        rv.kind = NC_RV_PAYLOAD;
        rv.a = op_place(p, span);
        rv.union_field = (uint32_t)which;
        return emit_rv(lx, t, rv, span);
    }
    return op_place(slice_field(lx, p, (uint32_t)which), span);
}

static nc_operand lower_variant_builtin(lowerer *lx, nc_expr *e)
{
    nc_builtin k = e->u.builtin.kind;
    if (k == NC_BUILTIN_OK || k == NC_BUILTIN_ERR) {
        nc_operand v;
        if (e->u.builtin.operand) v = lower_expr(lx, e->u.builtin.operand);
        return make_variant(lx, e->type, k == NC_BUILTIN_ERR, e->u.builtin.operand ? &v : NULL, e->span);
    }
    /* is_some() and the like only read the tag: they do not consume x. */
    bool test_only = k == NC_BUILTIN_IS_SOME || k == NC_BUILTIN_IS_NONE || k == NC_BUILTIN_IS_OK || k == NC_BUILTIN_IS_ERR ||
                     k == NC_BUILTIN_AS_REF;
    nc_place p = test_only ? place_of(lx, e->u.builtin.operand) : variant_place(lx, e->u.builtin.operand);
    nc_operand ok = variant_test(lx, p, e->span);
    const nc_type *b = nc_ty_prim(NC_PRIM_BOOL);
    bool opt = nc_ty_is_optional(p.type);
    switch (k) {
    case NC_BUILTIN_IS_SOME:
    case NC_BUILTIN_IS_OK: return ok;
    case NC_BUILTIN_IS_NONE:
    case NC_BUILTIN_IS_ERR: return emit_unary(lx, NC_NU_NOT, ok, b, e->span);
    case NC_BUILTIN_UNWRAP:
        emit_assert(lx, ok, true, opt ? "unwrapped `none`" : "unwrapped an `err`", e->span);
        return variant_payload(lx, p, 0, e->span);
    case NC_BUILTIN_UNWRAP_ERR:
        emit_assert(lx, ok, false, "unwrap_err() on an `ok`", e->span);
        return variant_payload(lx, p, 1, e->span);
    case NC_BUILTIN_AS_REF: { /* borrows x's payload: x is neither moved nor copied */
        nc_local_id res = new_local(lx, e->type, 0, e->span, false);
        nc_block_id yes = new_block(lx), no = new_block(lx), join = new_block(lx);
        nc_terminator t = {0};
        t.kind = NC_TERM_BRANCH;
        t.cond = ok;
        t.target = yes;
        t.other = no;
        t.span = e->span;
        terminate(lx, t);
        for (int which = 0; which < 2; which++) {
            switch_to(lx, which ? no : yes);
            const nc_type *pt = which ? (opt ? NULL : p.type->err) : p.type->elem;
            const nc_type *rt = which ? (opt ? NULL : e->type->err) : e->type->elem;
            nc_operand v = {0};
            if (pt && !nc_ty_is_void(pt)) {
                nc_place f = slice_field(lx, p, (uint32_t)which);
                if (nc_ty_is_ref(pt)) {
                    v = op_place(f, e->span);
                } else {
                    nc_rvalue rv = {0};
                    rv.kind = NC_RV_ADDR;
                    rv.a = op_place(f, e->span);
                    if (f.base == NC_PLACE_LOCAL) {
                        bool through_deref = false;
                        for (uint32_t i = 0; i < f.nprojs; i++)
                            if (f.projs[i].kind == NC_PROJ_DEREF) through_deref = true;
                        if (!through_deref) lx->fn->locals[f.id].borrowed = true;
                    }
                    v = emit_rv(lx, rt, rv, e->span);
                }
            }
            copy_to(lx, place_local(lx, res),
                    opt && which ? op_zero(e->type, e->span)
                                 : make_variant(lx, e->type, which, pt && !nc_ty_is_void(pt) ? &v : NULL, e->span),
                    e->span);
            goto_block(lx, join, e->span);
        }
        switch_to(lx, join);
        return op_local(lx, res, e->span);
    }
    case NC_BUILTIN_OR: {
        nc_operand d = lower_expr(lx, e->u.builtin.value);
        nc_local_id res = new_local(lx, e->type, 0, e->span, false);
        nc_block_id yes = new_block(lx), no = new_block(lx), join = new_block(lx);
        nc_terminator t = {0};
        t.kind = NC_TERM_BRANCH;
        t.cond = ok;
        t.target = yes;
        t.other = no;
        t.span = e->span;
        terminate(lx, t);
        switch_to(lx, yes);
        copy_to(lx, place_local(lx, res), variant_payload(lx, p, 0, e->span), e->span);
        goto_block(lx, join, e->span);
        switch_to(lx, no);
        copy_to(lx, place_local(lx, res), d, e->span);
        goto_block(lx, join, e->span);
        switch_to(lx, join);
        return op_local(lx, res, e->span);
    }
    default: nc_ice("nir lowering", "invalid optional or result builtin");
    }
}

static void bind_var(lowerer *lx, const nc_var *v);
static nc_local_id local_of(lowerer *lx, const nc_var *v);

/* x is pattern: the test; a binding is assigned the value where the test
 * holds and left unchanged (`uninit`) where it does not, so that it counts
 * as initialised wherever the test is known to hold. That store holds no
 * value: drop elaboration must not drop the binding on a path where the
 * pattern did not match (D-095). */
static nc_operand lower_is(lowerer *lx, nc_expr *e)
{
    nc_pattern *pat = &e->u.is.pattern;
    nc_place p = variant_place(lx, e->u.is.operand);
    nc_operand ok = variant_test(lx, p, e->span);
    bool negate = pat->kind == NC_PAT_NONE ||
                  (pat->kind == NC_PAT_NAMED && strcmp(nc_sym_str(&lx->s->strtab, pat->name), "err") == 0);
    nc_operand tst = negate ? emit_unary(lx, NC_NU_NOT, ok, nc_ty_prim(NC_PRIM_BOOL), e->span) : ok;
    if (!pat->var) return tst;
    bind_var(lx, pat->var);
    nc_place v = place_local(lx, local_of(lx, pat->var));
    nc_block_id yes = new_block(lx), no = new_block(lx), join = new_block(lx);
    nc_terminator t = {0};
    t.kind = NC_TERM_BRANCH;
    t.cond = tst;
    t.target = yes;
    t.other = no;
    t.span = e->span;
    terminate(lx, t);
    switch_to(lx, yes);
    /* In a loop condition, the previous iteration's value (D-095). */
    if (nc_ty_needs_drop(v.type)) push_drop(lx, v, false, e->span);
    copy_to(lx, v, variant_payload(lx, p, negate, e->span), e->span);
    goto_block(lx, join, e->span);
    switch_to(lx, no);
    nc_operand undef = {0};
    undef.kind = NC_OP_UNDEF;
    undef.type = v.type;
    undef.span = e->span;
    nc_nir_stmt st = {0};
    st.kind = NC_ST_ASSIGN;
    st.dest = v;
    st.rv.kind = NC_RV_USE;
    st.rv.a = undef;
    st.span = e->span;
    st.no_value = true;
    push_stmt(lx, st);
    goto_block(lx, join, e->span);
    switch_to(lx, join);
    return tst;
}

/* try x: on none / err, drop what is live and return none / the error. */
static nc_operand lower_try(lowerer *lx, nc_expr *e)
{
    nc_place p = variant_place(lx, e->u.unary.operand);
    nc_operand ok = variant_test(lx, p, e->span);
    nc_block_id yes = new_block(lx), no = new_block(lx);
    nc_terminator t = {0};
    t.kind = NC_TERM_BRANCH;
    t.cond = ok;
    t.target = yes;
    t.other = no;
    t.span = e->span;
    terminate(lx, t);
    switch_to(lx, no);
    const nc_type *rt = lx->fn->info->ret;
    nc_operand rv;
    if (nc_ty_is_optional(rt)) {
        rv = op_zero(rt, e->span);
    } else {
        nc_operand err = variant_payload(lx, p, 1, e->span);
        rv = make_variant(lx, rt, 1, &err, e->span);
    }
    uint32_t end = lx->fn->nlocals;
    drop_temps_below(lx, lx->stmt_tmark, end, e->span);
    drop_vars(lx, 0, e->span);
    nc_terminator r = {0};
    r.kind = NC_TERM_RETURN;
    r.span = e->span;
    r.value = rv;
    r.has_value = true;
    terminate(lx, r);
    switch_to(lx, yes);
    return variant_payload(lx, p, 0, e->span);
}

/* A usize value in a fresh local, so later code sees the value checked. */
static nc_operand pin_usize(lowerer *lx, nc_operand v, nc_span span)
{
    if (v.kind == NC_OP_CONST) return v;
    nc_local_id t = new_local(lx, nc_ty_prim(NC_PRIM_USIZE), 0, span, false);
    copy_to(lx, place_local(lx, t), v, span);
    return op_local(lx, t, span);
}

static nc_operand ptr_add(lowerer *lx, nc_operand p, nc_operand i, nc_span span)
{
    nc_rvalue rv = {0};
    rv.kind = NC_RV_PTR_OFFSET;
    rv.binop = NC_NB_ADD;
    rv.a = p;
    rv.b = i;
    return emit_rv(lx, p.type, rv, span);
}

static nc_operand make_slice(lowerer *lx, const nc_type *st, nc_operand ptr, nc_operand len, nc_span span)
{
    nc_rvalue rv = {0};
    rv.kind = NC_RV_AGGREGATE;
    rv.nelems = 2;
    rv.elems = nc_arena_alloc(&lx->s->arena, 2 * sizeof *rv.elems);
    rv.elems[0] = ptr;
    rv.elems[1] = len;
    return emit_rv(lx, st, rv, span);
}

/* s.sub(a, b): checks a <= b and b <= s.len (D-057). */
static nc_operand lower_slice_sub(lowerer *lx, nc_expr *e)
{
    nc_place sp = place_of(lx, e->u.builtin.operand);
    const nc_type *b1 = nc_ty_prim(NC_PRIM_BOOL);
    const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
    nc_operand a = pin_usize(lx, lower_expr(lx, e->u.builtin.value), e->span);
    nc_operand b = pin_usize(lx, lower_expr(lx, e->u.builtin.value2), e->span);
    nc_operand len = op_place(slice_field(lx, sp, 1), e->span);
    emit_assert(lx, emit_binary(lx, NC_NB_LE, a, b, b1, e->span), true, "slice range start is after its end", e->span);
    emit_assert(lx, emit_binary(lx, NC_NB_LE, b, len, b1, e->span), true, "slice range end is out of bounds", e->span);
    /* A copy of the slice, then narrowed: the copy carries the slice's loans. */
    nc_local_id t = new_local(lx, e->type, 0, e->span, false);
    copy_to(lx, place_local(lx, t), op_place(sp, e->span), e->span);
    nc_place tp = place_local(lx, t);
    nc_operand p = ptr_add(lx, op_place(slice_field(lx, tp, 0), e->span), a, e->span);
    copy_to(lx, slice_field(lx, tp, 0), p, e->span);
    copy_to(lx, slice_field(lx, tp, 1), emit_binary(lx, NC_NB_SUB, b, a, usize, e->span), e->span);
    return op_local(lx, t, e->span);
}

static nc_place lower_place(lowerer *lx, nc_expr *e)
{
    switch (e->kind) {
    case NC_E_NAME:
        if (e->binding_kind == NC_BIND_VAR) return place_local(lx, local_of(lx, e->binding));
        if (e->binding_kind == NC_BIND_STATIC) {
            nc_place p = {0};
            p.base = NC_PLACE_STATIC;
            p.id = static_index(lx, e->binding);
            p.type = e->type;
            return p;
        }
        break;
    case NC_E_UNARY: /* *p */
        return deref_place(lx, place_of(lx, e->u.unary.operand), e->type);
    case NC_E_ARROW: {
        nc_place base = deref_place(lx, place_of(lx, e->u.member.base), e->u.member.base->type->elem);
        nc_proj pr = {0};
        pr.kind = NC_PROJ_FIELD;
        pr.field = (uint32_t)(uintptr_t)e->binding;
        pr.type = e->type;
        return project(lx, base, pr);
    }
    case NC_E_MEMBER: {
        nc_place base = place_of(lx, e->u.member.base);
        nc_proj pr = {0};
        pr.kind = NC_PROJ_FIELD;
        pr.field = (uint32_t)(uintptr_t)e->binding;
        pr.type = e->type;
        return project(lx, base, pr);
    }
    case NC_E_INDEX: {
        if (nc_ty_is_slice(e->u.index.base->type)) { /* s[i]: *(s.ptr + i) after checking i < s.len */
            nc_place sp = place_of(lx, e->u.index.base);
            nc_operand i = pin_usize(lx, lower_expr(lx, e->u.index.index), e->span);
            nc_operand ok = emit_binary(lx, NC_NB_LT, i, op_place(slice_field(lx, sp, 1), e->span), nc_ty_prim(NC_PRIM_BOOL),
                                        e->span);
            emit_assert(lx, ok, true, "index out of bounds", e->u.index.index->span);
            nc_operand q = ptr_add(lx, op_place(slice_field(lx, sp, 0), e->span), i, e->span);
            return deref_place(lx, q.place, e->type);
        }
        if (nc_ty_is_ptr(e->u.index.base->type)) { /* p[i] is *(p + i): unchecked */
            nc_operand p = lower_expr(lx, e->u.index.base);
            nc_operand i = lower_expr(lx, e->u.index.index);
            nc_rvalue rv = {0};
            rv.kind = NC_RV_PTR_OFFSET;
            rv.binop = NC_NB_ADD;
            rv.a = p;
            rv.b = i;
            nc_operand q = emit_rv(lx, p.type, rv, e->span);
            return deref_place(lx, q.place, e->type);
        }
        nc_place base = place_of(lx, e->u.index.base);
        nc_operand ix = lower_expr(lx, e->u.index.index);
        nc_proj pr = {0};
        pr.kind = NC_PROJ_INDEX;
        pr.type = e->type;
        if (ix.kind == NC_OP_CONST) {
            pr.index_is_const = true; /* below the length: checked by sema (E5040) */
            pr.index = ix.cval.mag;
        } else {
            /* Copy the index, so the checked value is the one used even if
             * the variable changes before the place is accessed. */
            const nc_type *usize = nc_ty_prim(NC_PRIM_USIZE);
            nc_local_id t = new_local(lx, usize, 0, e->span, false);
            copy_to(lx, place_local(lx, t), ix, e->span);
            uint64_t len = nc_ty_is_array(base.type) ? base.type->len : 0;
            /* `T[N]` (D-083) exists only in generic definitions, lowered for
             * analysis and never emitted: its length is unknown there. */
            if (!(nc_ty_is_array(base.type) && base.type->len_param)) {
                nc_operand ok = emit_binary(lx, NC_NB_LT, op_local(lx, t, e->span), op_int((int64_t)len, usize, e->span),
                                            nc_ty_prim(NC_PRIM_BOOL), e->span);
                emit_assert(lx, ok, true, "index out of bounds", e->u.index.index->span);
            }
            pr.index_local = t;
        }
        return project(lx, base, pr);
    }
    default: break;
    }
    nc_ice("nir lowering", "expression is not a place");
}

static nc_operand lower_aggregate(lowerer *lx, nc_expr *e)
{
    if (e->u.agg.nelems == 0) return op_zero(e->type, e->span); /* `{}` */
    nc_rvalue rv = {0};
    rv.kind = NC_RV_AGGREGATE;
    rv.nelems = e->u.agg.nelems;
    rv.union_field = e->u.agg.union_field;
    rv.elems = nc_arena_alloc(&lx->s->arena, rv.nelems * sizeof *rv.elems);
    for (uint32_t i = 0; i < rv.nelems; i++) {
        nc_expr *x = e->u.agg.elems[i];
        if (x) {
            rv.elems[i] = lower_expr(lx, x);
            continue;
        }
        const nc_type *mt = nc_ty_is_array(e->type) ? e->type->elem : e->type->agg->fields[i].type;
        rv.elems[i] = op_zero(mt, e->span);
    }
    return emit_rv(lx, e->type, rv, e->span);
}

static nc_operand lower_unary(lowerer *lx, nc_expr *e)
{
    nc_unop op = e->u.unary.op;
    const nc_type *t = e->type;
    switch (op) {
    case NC_UN_PLUS: return lower_expr(lx, e->u.unary.operand);
    case NC_UN_NEG: {
        nc_operand x = lower_expr(lx, e->u.unary.operand);
        if (nc_ty_is_float(t)) return emit_unary(lx, NC_NU_NEG_FLOAT, x, t, e->span);
        if (lx->wrap) return emit_binary(lx, NC_NB_SUB, op_int(0, t, e->span), x, t, e->span);
        return emit_checked(lx, NC_NB_SUB, op_int(0, t, e->span), x, t, NULL, "integer overflow in negation", e->span);
    }
    case NC_UN_NOT: return emit_unary(lx, NC_NU_NOT, lower_expr(lx, e->u.unary.operand), t, e->span);
    case NC_UN_BITNOT: return emit_unary(lx, NC_NU_BITNOT, lower_expr(lx, e->u.unary.operand), t, e->span);
    case NC_UN_PREINC: case NC_UN_PREDEC: case NC_UN_POSTINC: case NC_UN_POSTDEC: {
        nc_place v = lower_place(lx, e->u.unary.operand);
        bool inc = op == NC_UN_PREINC || op == NC_UN_POSTINC;
        bool post = op == NC_UN_POSTINC || op == NC_UN_POSTDEC;
        nc_operand cur = op_place(v, e->span);
        nc_operand old = cur;
        if (post) {
            nc_rvalue use = {0};
            use.kind = NC_RV_USE;
            use.a = cur;
            old = emit_rv(lx, t, use, e->span);
        }
        if (nc_ty_is_ptr(t)) {
            nc_rvalue rv = {0};
            rv.kind = NC_RV_PTR_OFFSET;
            rv.binop = inc ? NC_NB_ADD : NC_NB_SUB;
            rv.a = cur;
            rv.b = op_int(1, nc_ty_prim(NC_PRIM_ISIZE), e->span);
            assign_place(lx, v, rv, e->span);
        } else if (nc_ty_is_integer(t) && lx->wrap) {
            nc_rvalue rv = {0};
            rv.kind = NC_RV_BINARY;
            rv.binop = inc ? NC_NB_ADD : NC_NB_SUB;
            rv.a = cur;
            rv.b = op_int(1, t, e->span);
            assign_place(lx, v, rv, e->span);
        } else if (nc_ty_is_integer(t)) {
            emit_checked(lx, inc ? NC_NB_ADD : NC_NB_SUB, cur, op_int(1, t, e->span), t, &v,
                         inc ? "integer overflow in '++'" : "integer overflow in '--'", e->span);
        } else {
            nc_cval one = {0};
            one.kind = NC_CV_FLOAT;
            one.f = 1.0;
            nc_rvalue rv = {0};
            rv.kind = NC_RV_BINARY;
            rv.binop = inc ? NC_NB_ADD : NC_NB_SUB;
            rv.a = cur;
            rv.b = op_const(one, t, e->span);
            assign_place(lx, v, rv, e->span);
        }
        return post ? old : op_place(v, e->span);
    }
    default: nc_ice("nir lowering", "unary operator not supported in this phase");
    }
}

/* The name of an enum value as a str (D-089): a chain of comparisons, the
 * first matching enumerator winning; "?" for a value that is none (only
 * unsafe code can make one). */
static nc_operand lower_enum_name(lowerer *lx, nc_expr *e)
{
    const nc_type *et = e->u.builtin.operand->type, *b = nc_ty_prim(NC_PRIM_BOOL);
    nc_operand u = emit_cast(lx, NC_CAST_NOP, lower_expr(lx, e->u.builtin.operand), et->en->underlying, e->span);
    nc_local_id res = new_local(lx, e->type, 0, e->span, false);
    nc_block_id join = new_block(lx);
    for (uint32_t i = 0; i <= et->en->nitems; i++) {
        nc_sym name = i < et->en->nitems ? et->en->items[i].name : nc_intern_cstr(&lx->s->strtab, "?");
        nc_block_id then_b = 0, else_b = 0;
        if (i < et->en->nitems) {
            then_b = new_block(lx);
            else_b = new_block(lx);
            nc_terminator t = {0};
            t.kind = NC_TERM_BRANCH;
            t.cond = emit_binary(lx, NC_NB_EQ, u, op_const(et->en->items[i].value, et->en->underlying, e->span), b, e->span);
            t.target = then_b;
            t.other = else_b;
            t.span = e->span;
            terminate(lx, t);
            switch_to(lx, then_b);
        }
        nc_operand o = {0};
        o.kind = NC_OP_CSTRING;
        o.str = name;
        o.type = e->type->slice_ptr;
        o.span = e->span;
        nc_rvalue use = {0};
        use.kind = NC_RV_USE;
        use.a = make_slice(lx, e->type, o, op_int((int64_t)nc_sym_len(&lx->s->strtab, name), nc_ty_prim(NC_PRIM_USIZE), e->span),
                           e->span);
        assign(lx, res, use, e->span);
        goto_block(lx, join, e->span);
        if (i < et->en->nitems) switch_to(lx, else_b);
    }
    switch_to(lx, join);
    return op_local(lx, res, e->span);
}

static nc_operand lower_cond_expr(lowerer *lx, nc_expr *e)
{
    nc_local_id res = new_local(lx, e->type, 0, e->span, false);
    nc_operand c = lower_expr(lx, e->u.cond.cond);
    nc_block_id then_b = new_block(lx), else_b = new_block(lx), join = new_block(lx);
    nc_terminator t = {0};
    t.kind = NC_TERM_BRANCH;
    t.cond = c;
    t.target = then_b;
    t.other = else_b;
    t.span = e->span;
    terminate(lx, t);
    nc_rvalue use = {0};
    use.kind = NC_RV_USE;
    switch_to(lx, then_b);
    use.a = lower_expr(lx, e->u.cond.then_e);
    assign(lx, res, use, e->span);
    goto_block(lx, join, e->span);
    switch_to(lx, else_b);
    use.a = lower_expr(lx, e->u.cond.else_e);
    assign(lx, res, use, e->span);
    goto_block(lx, join, e->span);
    switch_to(lx, join);
    return op_local(lx, res, e->span);
}

static nc_nir_fn *nir_fn_of(lowerer *lx, const nc_fn_info *info)
{
    return nc_nir_fn_for(lx->m, (nc_fn_info *)info);
}

static nc_operand lower_call(lowerer *lx, nc_expr *e)
{
    nc_expr *ce = e->u.call.callee;
    bool direct = ce->kind == NC_E_NAME && ce->binding_kind == NC_BIND_FN;
    nc_nir_fn *callee = direct ? nir_fn_of(lx, ce->binding) : NULL;
    nc_operand fnptr = {0};
    if (!direct) fnptr = lower_expr(lx, ce); /* the pointer first, then the arguments */
    nc_operand *args = e->u.call.nargs ? nc_xcalloc(e->u.call.nargs, sizeof *args) : NULL;
    for (uint32_t i = 0; i < e->u.call.nargs; i++) {
        args[i] = lower_expr(lx, e->u.call.args[i]); /* left to right */
        nc_expr *a = e->u.call.args[i];
        if (i == 0 && a->kind == NC_E_UNARY && a->u.unary.op == NC_UN_ADDR_MUT && nc_ty_is_ref(a->type)) {
            /* `v.push(v.len())`: the receiver's borrow is two-phase. */
            nc_nir_block *blk = &lx->fn->blocks[lx->cur];
            if (blk->nstmts && blk->stmts[blk->nstmts - 1].rv.kind == NC_RV_ADDR) blk->stmts[blk->nstmts - 1].two_phase = true;
        }
    }
    nc_terminator t = {0};
    t.kind = NC_TERM_CALL;
    t.callee = callee;
    t.fnptr = fnptr;
    t.args = args;
    t.nargs = e->u.call.nargs;
    t.span = e->span;
    t.dest = nc_ty_is_void(e->type) ? UINT32_MAX : new_local(lx, e->type, 0, e->span, false);
    nc_block_id next = new_block(lx);
    t.target = next;
    terminate(lx, t);
    switch_to(lx, next);
    if (t.dest == UINT32_MAX) return op_bool(false, e->span); /* void: never used as a value */
    return op_local(lx, t.dest, e->span);
}

/* The right operand is evaluated first, then the place (as in Rust); a
 * compound assignment evaluates the place once. */
static nc_operand lower_assign(lowerer *lx, nc_expr *e)
{
    nc_operand r = lower_expr(lx, e->u.binary.rhs);
    nc_place v = lower_place(lx, e->u.binary.lhs);
    if (e->u.binary.op == NC_BIN_NONE && nc_ty_needs_drop(v.type)) push_drop(lx, v, false, e->span); /* the old value */
    if (e->u.binary.op == NC_BIN_NONE) copy_to(lx, v, r, e->span);
    else lower_binop(lx, e->u.binary.op, op_place(v, e->span), r, v.type, &v, e->span);
    return op_bool(false, e->span); /* assignments have type void */
}

/* volatile_load / volatile_store (D-027): one ASSIGN marked volatile
 * between a local and the place *p. */
static nc_operand lower_volatile(lowerer *lx, nc_expr *e)
{
    nc_operand p = lower_expr(lx, e->u.builtin.operand);
    nc_place pp;
    if (p.kind == NC_OP_COPY) {
        pp = p.place;
    } else {
        nc_local_id t = new_local(lx, p.type, 0, e->span, false);
        copy_to(lx, place_local(lx, t), p, e->span);
        pp = place_local(lx, t);
    }
    nc_place target = deref_place(lx, pp, p.type->elem);
    nc_nir_stmt st = {0};
    st.kind = NC_ST_ASSIGN;
    st.rv.kind = NC_RV_USE;
    st.is_volatile = e->u.builtin.kind == NC_BUILTIN_VOLATILE_LOAD || e->u.builtin.kind == NC_BUILTIN_VOLATILE_STORE;
    st.span = e->span;
    if (e->u.builtin.kind == NC_BUILTIN_VOLATILE_STORE || e->u.builtin.kind == NC_BUILTIN_PTR_WRITE) {
        nc_operand v = lower_expr(lx, e->u.builtin.value);
        if (v.kind == NC_OP_COPY) { /* the stored value must be a local or a constant */
            nc_local_id t = new_local(lx, v.type, 0, e->span, false);
            copy_to(lx, place_local(lx, t), v, e->span);
            v = op_local(lx, t, e->span);
        }
        st.dest = target;
        st.rv.a = v;
        push_stmt(lx, st);
        return op_bool(false, e->span); /* the call has type void */
    }
    nc_local_id t = new_local(lx, e->type, 0, e->span, false);
    st.dest = place_local(lx, t);
    st.rv.a = op_place(target, e->span);
    st.raw_copy = e->u.builtin.kind == NC_BUILTIN_PTR_READ;
    push_stmt(lx, st);
    return op_local(lx, t, e->span);
}

/* A value operand that is a local or a constant. */
static nc_operand as_local(lowerer *lx, nc_operand v, nc_span span)
{
    if (v.kind == NC_OP_COPY && v.place.nprojs) {
        nc_local_id t = new_local(lx, v.type, 0, span, false);
        copy_to(lx, place_local(lx, t), v, span);
        v = op_local(lx, t, span);
    }
    return v;
}

/* The atomic builtins (D-070): one ASSIGN marked with the operation. */
static nc_operand lower_atomic(lowerer *lx, nc_expr *e)
{
    nc_builtin k = e->u.builtin.kind;
    nc_nir_stmt st = {0};
    st.kind = NC_ST_ASSIGN;
    st.span = e->span;
    st.order = e->u.builtin.order;
    st.order2 = e->u.builtin.order2;
    st.rmw = e->u.builtin.rmw;
    if (k == NC_BUILTIN_FENCE || k == NC_BUILTIN_COMPILER_FENCE) {
        st.atomic = k == NC_BUILTIN_FENCE ? NC_AT_FENCE : NC_AT_COMPILER_FENCE;
        const nc_type *u8 = nc_ty_prim(NC_PRIM_U8);
        st.dest = place_local(lx, new_local(lx, u8, 0, e->span, false));
        st.rv.kind = NC_RV_USE;
        st.rv.a.kind = NC_OP_UNDEF;
        st.rv.a.type = u8;
        st.rv.a.span = e->span;
        push_stmt(lx, st);
        return op_bool(false, e->span);
    }
    nc_operand p = lower_expr(lx, e->u.builtin.operand);
    nc_place pp;
    if (p.kind == NC_OP_COPY) {
        pp = p.place;
    } else {
        nc_local_id t = new_local(lx, p.type, 0, e->span, false);
        copy_to(lx, place_local(lx, t), p, e->span);
        pp = place_local(lx, t);
    }
    /* Values are evaluated after the pointer, left to right. */
    nc_operand v = e->u.builtin.value ? as_local(lx, lower_expr(lx, e->u.builtin.value), e->span) : (nc_operand){0};
    nc_operand v2 = e->u.builtin.value2 ? as_local(lx, lower_expr(lx, e->u.builtin.value2), e->span) : (nc_operand){0};
    nc_place target = deref_place(lx, pp, p.type->elem);
    if (k == NC_BUILTIN_ATOMIC_STORE) {
        st.atomic = NC_AT_STORE;
        st.rv.kind = NC_RV_USE;
        st.dest = target;
        st.rv.a = v;
        push_stmt(lx, st);
        return op_bool(false, e->span); /* the call has type void */
    }
    nc_local_id t = new_local(lx, e->type, 0, e->span, false);
    st.dest = place_local(lx, t);
    if (k == NC_BUILTIN_ATOMIC_LOAD) {
        st.atomic = NC_AT_LOAD;
        st.rv.kind = NC_RV_USE;
        st.rv.a = op_place(target, e->span);
    } else {
        st.atomic = k == NC_BUILTIN_ATOMIC_CAS ? NC_AT_CAS : NC_AT_RMW;
        st.rv.kind = NC_RV_BINARY;
        st.rv.binop = NC_NB_ADD; /* unused */
        st.rv.a = op_place(target, e->span);
        st.rv.b = v;
        if (k == NC_BUILTIN_ATOMIC_CAS) {
            nc_operand *d = nc_arena_alloc(&lx->s->arena, sizeof *d);
            *d = v2;
            st.rv.elems = d;
            st.rv.nelems = 1;
        }
    }
    push_stmt(lx, st);
    return op_local(lx, t, e->span);
}

static nc_operand lower_expr(lowerer *lx, nc_expr *e)
{
    if (e->cval.kind != NC_CV_NONE) {
        if (nc_ty_is_untyped(e->type)) nc_ice("nir lowering", "untyped constant reached lowering");
        return op_const(e->cval, e->type, e->span);
    }
    switch (e->kind) {
    case NC_E_MEMBER:
    case NC_E_ARROW:
    case NC_E_INDEX: return op_place(lower_place(lx, e), e->span);
    case NC_E_NULL:
    case NC_E_NONE: return op_zero(e->type, e->span); /* none is all-zero in both layouts */
    case NC_E_SOME: {
        nc_operand v = lower_expr(lx, e->u.some);
        return make_variant(lx, e->type, 0, &v, e->span);
    }
    case NC_E_IS: return lower_is(lx, e);
    case NC_E_NAME:
        /* A constant parameter in a generic definition, lowered for analysis
         * only: its value is unknown and irrelevant there (D-083). */
        if (e->binding_kind == NC_BIND_CPARAM) return op_zero(e->type, e->span);
        if (e->binding_kind == NC_BIND_FN) { /* a function as a value */
            nc_operand o = {0};
            o.kind = NC_OP_FNADDR;
            o.fn = nir_fn_of(lx, e->binding);
            o.type = e->type;
            o.span = e->span;
            return o;
        }
        return op_place(lower_place(lx, e), e->span);
    case NC_E_STRING: { /* { the bytes' address, their count }; the bytes are NUL-terminated as for c"" */
        nc_operand o = {0};
        o.kind = NC_OP_CSTRING;
        o.str = e->u.str;
        o.type = e->type->slice_ptr;
        o.span = e->span;
        size_t n = nc_sym_len(&lx->s->strtab, e->u.str); /* a str may hold NUL bytes */
        return make_slice(lx, e->type, o, op_int((int64_t)n, nc_ty_prim(NC_PRIM_USIZE), e->span), e->span);
    }
    case NC_E_CSTRING: {
        nc_operand o = {0};
        o.kind = NC_OP_CSTRING;
        o.str = e->u.str;
        o.type = e->type;
        o.span = e->span;
        return o;
    }
    case NC_E_BUILTIN: {
        if (e->u.builtin.kind == NC_BUILTIN_VOLATILE_LOAD || e->u.builtin.kind == NC_BUILTIN_VOLATILE_STORE ||
            e->u.builtin.kind == NC_BUILTIN_PTR_READ || e->u.builtin.kind == NC_BUILTIN_PTR_WRITE)
            return lower_volatile(lx, e);
        if (e->u.builtin.kind >= NC_BUILTIN_ATOMIC_LOAD && e->u.builtin.kind <= NC_BUILTIN_COMPILER_FENCE)
            return lower_atomic(lx, e);
        if (e->u.builtin.kind == NC_BUILTIN_PANIC) {
            const nc_expr *m = e->u.builtin.operand;
            emit_assert(lx, op_bool(false, e->span), true, nc_sym_str(&lx->s->strtab, m->u.str), e->span);
            return op_bool(false, e->span);
        }
        if (e->u.builtin.kind == NC_BUILTIN_SLICE_SUB) return lower_slice_sub(lx, e);
        if (e->u.builtin.kind == NC_BUILTIN_ENUM_NAME) return lower_enum_name(lx, e);
        if (e->u.builtin.kind == NC_BUILTIN_SLICE_FROM_RAW) {
            nc_operand p = lower_expr(lx, e->u.builtin.operand);
            nc_operand n = lower_expr(lx, e->u.builtin.value);
            return make_slice(lx, e->type, p, n, e->span);
        }
        if (e->u.builtin.kind >= NC_BUILTIN_OK && e->u.builtin.kind <= NC_BUILTIN_AS_REF) return lower_variant_builtin(lx, e);
        if (e->u.builtin.kind == NC_BUILTIN_SLICE_PTR)
            return op_place(slice_field(lx, place_of(lx, e->u.builtin.operand), 0), e->span);
        nc_operand x = lower_expr(lx, e->u.builtin.operand);
        nc_builtin bk = e->u.builtin.kind;
        nc_cast_kind k = bk == NC_BUILTIN_ADDR            ? NC_CAST_PTR_TO_INT
                         : bk == NC_BUILTIN_PTR_FROM_ADDR ? NC_CAST_INT_TO_PTR
                         : bk == NC_BUILTIN_TRUNCATE      ? NC_CAST_INT_RESIZE
                         : bk == NC_BUILTIN_BITCAST       ? (nc_ty_is_integer(x.type) && nc_ty_is_integer(e->type) ? NC_CAST_INT_RESIZE
                                                                                                            : NC_CAST_BITCAST)
                                                          : NC_CAST_NOP;
        return emit_cast(lx, k, x, e->type, e->span);
    }
    case NC_E_AGGREGATE: return lower_aggregate(lx, e);
    case NC_E_UNARY:
        if (e->u.unary.op == NC_UN_DEREF) return op_place(lower_place(lx, e), e->span);
        if (e->u.unary.op == NC_UN_TRY) return lower_try(lx, e);
        if (e->u.unary.op == NC_UN_ADDR || e->u.unary.op == NC_UN_ADDR_MUT) {
            nc_rvalue rv = {0};
            rv.kind = NC_RV_ADDR;
            rv.a = op_place(place_of(lx, e->u.unary.operand), e->span); /* `make().m()`: a temporary */
            if (nc_ty_is_ref(e->type) && rv.a.place.base == NC_PLACE_LOCAL) {
                bool through_deref = false;
                for (uint32_t i = 0; i < rv.a.place.nprojs; i++)
                    if (rv.a.place.projs[i].kind == NC_PROJ_DEREF) through_deref = true;
                if (!through_deref) lx->fn->locals[rv.a.place.id].borrowed = true;
            }
            return emit_rv(lx, e->type, rv, e->span);
        }
        return lower_unary(lx, e);
    case NC_E_BINARY:
        if (e->u.binary.op == NC_BIN_AND || e->u.binary.op == NC_BIN_OR) return lower_logical(lx, e);
        {
            nc_operand a = lower_expr(lx, e->u.binary.lhs);
            nc_operand b = lower_expr(lx, e->u.binary.rhs);
            return lower_binop(lx, e->u.binary.op, a, b, e->type, NULL, e->span);
        }
    case NC_E_ASSIGN: return lower_assign(lx, e);
    case NC_E_COND: return lower_cond_expr(lx, e);
    case NC_E_CALL: return lower_call(lx, e);
    case NC_E_CONVERT: return lower_convert(lx, lower_expr(lx, e->u.convert.operand), e->type, e->span);
    case NC_E_IMPLICIT: {
        nc_operand x = lower_expr(lx, e->u.convert.operand);
        if (nc_ty_is_optional(e->type) && !nc_ty_is_optional(x.type)) return make_variant(lx, e->type, 0, &x, e->span);
        if (nc_ty_is_slice(e->type) && nc_ty_is_ref(x.type)) /* T[N]& -> slice<T>: the reference itself, carrying its loan */
            return make_slice(lx, e->type, x, op_int((int64_t)x.type->elem->len, nc_ty_prim(NC_PRIM_USIZE), e->span), e->span);
        nc_cast_kind k = nc_ty_is_float(e->type) ? NC_CAST_FLOAT_RESIZE
                         : nc_ty_is_addr(e->type) || nc_ty_is_slice(e->type) || nc_ty_is_fn(e->type) ? NC_CAST_NOP /* T* -> const T*, T& -> const T& or T*,
                                                                                         * slice<T> -> slice<const T> */
                                                 : NC_CAST_INT_RESIZE;
        return emit_cast(lx, k, x, e->type, e->span); /* lossless by construction */
    }
    default: nc_ice("nir lowering", "expression kind not supported in this phase");
    }
}

/* ---- statements -------------------------------------------------------------------- */

static void lower_stmt(lowerer *lx, nc_stmt *s);

static void bind_var(lowerer *lx, const nc_var *v)
{
    var_map vm = {v, new_local(lx, v->type, v->name, v->span, true), NULL};
    nc_vec_push(&lx->vars, vm);
}

static void lower_decl(lowerer *lx, nc_var_decl *d)
{
    for (uint32_t i = 0; i < d->ndecls; i++) {
        nc_declarator *dc = &d->decls[i];
        uint32_t tmark = lx->fn->nlocals;
        nc_operand v = {0};
        bool has_init = dc->init && dc->init->kind != NC_INIT_LIST;
        if (dc->init && dc->init->kind == NC_INIT_EXPR) {
            v = lower_expr(lx, dc->init->expr); /* before the variable exists (D-038) */
        } else if (has_init) { /* uninit: counts as initialised (NOVAC_MEMORY_MODEL.md §5) */
            v.kind = NC_OP_UNDEF;
            v.type = dc->var->type;
            v.span = dc->init->span;
        }
        bind_var(lx, dc->var);
        if (has_init) {
            nc_rvalue use = {0};
            use.kind = NC_RV_USE;
            use.a = v;
            assign(lx, local_of(lx, dc->var), use, dc->span);
        }
        drop_temps(lx, tmark, dc->span);
    }
}

static void branch_on(lowerer *lx, nc_expr *cond, nc_block_id yes, nc_block_id no, nc_span span)
{
    nc_terminator t = {0};
    t.kind = NC_TERM_BRANCH;
    uint32_t tmark = lx->fn->nlocals;
    t.cond = lower_expr(lx, cond);
    if (has_drop_temps(lx, tmark)) {
        uint32_t end = lx->fn->nlocals;
        t.cond = materialize(lx, t.cond, span);
        drop_temps_below(lx, tmark, end, span);
    }
    t.target = yes;
    t.other = no;
    t.span = span;
    terminate(lx, t);
}

static void lower_loop_body(lowerer *lx, nc_stmt *body, nc_block_id brk, nc_block_id cont)
{
    size_t mark = lx->vars.len;
    loop_targets lt = {brk, cont, mark, mark};
    nc_vec_push(&lx->loops, lt);
    lower_stmt(lx, body);
    drop_vars(lx, mark, body->span);
    lx->vars.len = mark;
    lx->loops.len--;
}

static void lower_asm(lowerer *lx, nc_stmt *s)
{
    const nc_asm *a = s->u.asm_;
    nc_arena *ar = &lx->s->arena;
    nc_nir_asm *na = nc_arena_alloc(ar, sizeof *na);
    na->tmpl = nc_sym_str(&lx->s->strtab, a->tmpl);
    na->is_volatile = a->is_volatile;
    na->nins = a->ninputs;
    na->ins = nc_arena_alloc(ar, (a->ninputs + 1) * sizeof *na->ins);
    na->in_cons = nc_arena_alloc(ar, (a->ninputs + 1) * sizeof *na->in_cons);
    na->in_names = nc_arena_alloc(ar, (a->ninputs + 1) * sizeof *na->in_names);
    for (uint32_t i = 0; i < a->ninputs; i++) {
        const char *c = nc_sym_str(&lx->s->strtab, a->inputs[i].constraint);
        na->in_cons[i] = c;
        na->in_names[i] = a->inputs[i].name;
        na->ins[i] = strchr(c, 'm') ? op_place(place_of(lx, a->inputs[i].expr), a->inputs[i].span)
                                    : lower_expr(lx, a->inputs[i].expr);
    }
    na->nouts = a->noutputs;
    na->outs = nc_arena_alloc(ar, (a->noutputs + 1) * sizeof *na->outs);
    na->out_cons = nc_arena_alloc(ar, (a->noutputs + 1) * sizeof *na->out_cons);
    na->out_names = nc_arena_alloc(ar, (a->noutputs + 1) * sizeof *na->out_names);
    for (uint32_t i = 0; i < a->noutputs; i++) {
        na->out_cons[i] = nc_sym_str(&lx->s->strtab, a->outputs[i].constraint);
        na->out_names[i] = a->outputs[i].name;
        na->outs[i] = lower_place(lx, a->outputs[i].expr);
    }
    na->nclobbers = a->nclobbers;
    na->clobbers = nc_arena_alloc(ar, (a->nclobbers + 1) * sizeof *na->clobbers);
    for (uint32_t i = 0; i < a->nclobbers; i++) na->clobbers[i] = nc_sym_str(&lx->s->strtab, a->clobbers[i]);
    nc_nir_stmt st = {0};
    st.kind = NC_ST_ASM;
    st.asm_ = na;
    st.span = s->span;
    push_stmt(lx, st);
}

/* switch (D-025): one block per case; an empty case and `fallthrough`
 * continue into the next case's block. */
static void lower_switch(lowerer *lx, nc_stmt *s)
{
    uint32_t tmark = lx->fn->nlocals;
    nc_operand v = lower_expr(lx, s->u.switch_.expr);
    if (has_drop_temps(lx, tmark)) {
        uint32_t end = lx->fn->nlocals;
        v = materialize(lx, v, s->span);
        drop_temps_below(lx, tmark, end, s->span);
    }
    uint32_t ncases = s->u.switch_.ncases;
    nc_case *cs = s->u.switch_.cases;
    nc_block_id exit = new_block(lx);
    nc_block_id *bodies = nc_xcalloc(ncases ? ncases : 1, sizeof *bodies);
    uint32_t nvalues = 0;
    nc_block_id otherwise = exit;
    for (uint32_t i = 0; i < ncases; i++) {
        bodies[i] = new_block(lx);
        nvalues += cs[i].nvalues;
        if (cs[i].is_default) otherwise = bodies[i];
    }
    nc_terminator t = {0};
    t.kind = NC_TERM_SWITCH;
    t.span = s->span;
    t.cond = v;
    t.ncases = nvalues;
    t.case_values = nc_arena_alloc(&lx->s->arena, (nvalues ? nvalues : 1) * sizeof *t.case_values);
    t.case_targets = nc_arena_alloc(&lx->s->arena, (nvalues ? nvalues : 1) * sizeof *t.case_targets);
    uint32_t k = 0;
    for (uint32_t i = 0; i < ncases; i++)
        for (uint32_t j = 0; j < cs[i].nvalues; j++) {
            t.case_values[k] = cs[i].values[j]->cval;
            t.case_targets[k++] = bodies[i];
        }
    const nc_type *vt = s->u.switch_.expr->type;
    bool has_default = otherwise != exit;
    if (!has_default && (nc_ty_is_enum(vt) || nc_ty_is_bool(vt)) && nvalues) {
        /* Exhaustive (checked by sema, E4071). A bool cannot hold another
         * value; an enum can only through unsafe code, which panics here. */
        bool all_bool = nc_ty_is_bool(vt);
        bool covered = true;
        if (all_bool) {
            bool seen[2] = {false, false};
            for (uint32_t q = 0; q < nvalues; q++) seen[t.case_values[q].b] = true;
            covered = seen[0] && seen[1];
        }
        if (covered) {
            otherwise = new_block(lx);
            nc_block_id save = lx->cur;
            switch_to(lx, otherwise);
            if (!all_bool) emit_assert(lx, op_bool(false, s->span), true, "invalid enum value in switch", s->span);
            nc_terminator u = {0};
            u.kind = NC_TERM_UNREACHABLE;
            u.span = s->span;
            terminate(lx, u);
            switch_to(lx, save);
        }
    }
    t.other = otherwise;
    terminate(lx, t);

    loop_targets lt = {exit, lx->loops.len ? lx->loops.data[lx->loops.len - 1].cont : NC_NO_BLOCK, lx->vars.len,
                       lx->loops.len ? lx->loops.data[lx->loops.len - 1].cont_mark : 0};
    nc_vec_push(&lx->loops, lt);
    nc_block_id saved_ft = lx->fallthrough;
    for (uint32_t i = 0; i < ncases; i++) {
        nc_block_id next = i + 1 < ncases ? bodies[i + 1] : exit;
        lx->fallthrough = next;
        switch_to(lx, bodies[i]);
        size_t mark = lx->vars.len;
        for (uint32_t j = 0; j < cs[i].nstmts; j++) lower_stmt(lx, cs[i].stmts[j]);
        drop_vars(lx, mark, cs[i].span);
        lx->vars.len = mark;
        goto_block(lx, next, cs[i].span); /* an empty case, or the end of the last one */
    }
    lx->fallthrough = saved_ft;
    lx->loops.len--;
    free(bodies);
    switch_to(lx, exit);
}

static void lower_stmt_inner(lowerer *lx, nc_stmt *s);

static void lower_stmt(lowerer *lx, nc_stmt *s)
{
    uint32_t saved = lx->stmt_tmark;
    lx->stmt_tmark = lx->fn->nlocals;
    lower_stmt_inner(lx, s);
    lx->stmt_tmark = saved;
}

static void lower_stmt_inner(lowerer *lx, nc_stmt *s)
{
    switch (s->kind) {
    case NC_S_BLOCK: {
        size_t mark = lx->vars.len;
        for (uint32_t i = 0; i < s->u.block.count; i++) lower_stmt(lx, s->u.block.stmts[i]);
        drop_vars(lx, mark, s->span);
        lx->vars.len = mark;
        break;
    }
    case NC_S_DECL: lower_decl(lx, &s->u.decl); break;
    case NC_S_EXPR: {
        uint32_t tmark = lx->fn->nlocals;
        lower_expr(lx, s->u.expr);
        drop_temps(lx, tmark, s->span);
        break;
    }
    case NC_S_EMPTY: break;
    case NC_S_IF: {
        nc_block_id then_b = new_block(lx), join = new_block(lx);
        nc_block_id else_b = s->u.if_.else_s ? new_block(lx) : join;
        branch_on(lx, s->u.if_.cond, then_b, else_b, s->span);
        size_t mark = lx->vars.len;
        switch_to(lx, then_b);
        lower_stmt(lx, s->u.if_.then_s);
        drop_vars(lx, mark, s->span);
        lx->vars.len = mark;
        goto_block(lx, join, s->span);
        if (s->u.if_.else_s) {
            switch_to(lx, else_b);
            lower_stmt(lx, s->u.if_.else_s);
            drop_vars(lx, mark, s->span);
            lx->vars.len = mark;
            goto_block(lx, join, s->span);
        }
        switch_to(lx, join);
        break;
    }
    case NC_S_WHILE: {
        nc_block_id head = new_block(lx), body = new_block(lx), exit = new_block(lx);
        goto_block(lx, head, s->span);
        switch_to(lx, head);
        branch_on(lx, s->u.while_.cond, body, exit, s->span);
        switch_to(lx, body);
        lower_loop_body(lx, s->u.while_.body, exit, head);
        goto_block(lx, head, s->span);
        switch_to(lx, exit);
        break;
    }
    case NC_S_DO: {
        nc_block_id body = new_block(lx), cond = new_block(lx), exit = new_block(lx);
        goto_block(lx, body, s->span);
        switch_to(lx, body);
        lower_loop_body(lx, s->u.while_.body, exit, cond);
        goto_block(lx, cond, s->span);
        switch_to(lx, cond);
        branch_on(lx, s->u.while_.cond, body, exit, s->span);
        switch_to(lx, exit);
        break;
    }
    case NC_S_FOR: {
        size_t mark = lx->vars.len;
        if (s->u.for_.init_decl) lower_decl(lx, &s->u.for_.init_decl->u.decl);
        for (uint32_t i = 0; i < s->u.for_.ninit; i++) {
            uint32_t tmark = lx->fn->nlocals;
            lower_expr(lx, s->u.for_.init_exprs[i]);
            drop_temps(lx, tmark, s->span);
        }
        nc_block_id head = new_block(lx), body = new_block(lx), step = new_block(lx), exit = new_block(lx);
        goto_block(lx, head, s->span);
        switch_to(lx, head);
        if (s->u.for_.cond) branch_on(lx, s->u.for_.cond, body, exit, s->span);
        else goto_block(lx, body, s->span);
        switch_to(lx, body);
        lower_loop_body(lx, s->u.for_.body, exit, step);
        goto_block(lx, step, s->span);
        switch_to(lx, step);
        for (uint32_t i = 0; i < s->u.for_.nstep; i++) {
            uint32_t tmark = lx->fn->nlocals;
            lower_expr(lx, s->u.for_.step[i]);
            drop_temps(lx, tmark, s->span);
        }
        goto_block(lx, head, s->span);
        switch_to(lx, exit);
        drop_vars(lx, mark, s->span);
        lx->vars.len = mark;
        break;
    }
    case NC_S_BREAK:
    case NC_S_CONTINUE: {
        loop_targets lt = lx->loops.data[lx->loops.len - 1];
        drop_vars(lx, s->kind == NC_S_BREAK ? lt.brk_mark : lt.cont_mark, s->span);
        goto_block(lx, s->kind == NC_S_BREAK ? lt.brk : lt.cont, s->span);
        break;
    }
    case NC_S_RETURN: {
        nc_terminator t = {0};
        t.kind = NC_TERM_RETURN;
        t.span = s->span;
        if (s->u.ret) {
            uint32_t tmark = lx->fn->nlocals;
            t.value = lower_expr(lx, s->u.ret);
            t.has_value = true;
            if (has_drop_temps(lx, tmark) || any_drop_vars(lx) || reads_after_markers(lx, t.value)) {
                /* Into a temporary of its own, so that what it was read or
                 * moved from can be dropped before returning. */
                uint32_t end = lx->fn->nlocals;
                t.value = materialize(lx, t.value, s->span);
                drop_temps_below(lx, tmark, end, s->span);
            }
        }
        drop_vars(lx, 0, s->span);
        terminate(lx, t);
        break;
    }
    case NC_S_SWITCH: lower_switch(lx, s); break;
    case NC_S_UNSAFE: lower_stmt(lx, s->u.unsafe_body); break;
    case NC_S_DEFER: {
        var_map vm = {NULL, 0, s->u.defer_body};
        nc_vec_push(&lx->vars, vm);
        break;
    }
    case NC_S_ASM: lower_asm(lx, s); break;
    case NC_S_FALLTHROUGH:
        drop_vars(lx, lx->loops.data[lx->loops.len - 1].brk_mark, s->span);
        goto_block(lx, lx->fallthrough, s->span);
        break;
    case NC_S_UNSUPPORTED: nc_ice("nir lowering", "unsupported statement reached lowering");
    }
}

/* ---- functions and modules ---------------------------------------------------------- */

static void lower_function(lowerer *lx, nc_nir_fn *f)
{
    nc_decl *d = f->info->decl;
    lx->fn = f;
    lx->wrap = f->info->overflow_wrap;
    lx->vars.len = 0;
    for (uint32_t i = 0; i < d->u.fn.nparams; i++) {
        bind_var(lx, d->u.fn.params[i].var);
        f->locals[i].is_param = true;
    }
    f->nparams = d->u.fn.nparams;
    lx->cur = new_block(lx);
    lower_stmt(lx, d->u.fn.body);
    nc_nir_block *last = &f->blocks[lx->cur];
    if (last->term.kind == NC_TERM_NONE) {
        if (nc_ty_is_void(f->ret)) {
            drop_vars(lx, 0, d->span); /* the parameters */
            nc_terminator t = {0};
            t.kind = NC_TERM_RETURN;
            t.span = d->span;
            terminate(lx, t);
        } else {
            /* Semantic analysis proved this point unreachable (E4060). Should
             * that ever be wrong, panic rather than invoke undefined behaviour. */
            emit_assert(lx, op_bool(false, d->span), true, "control reached the end of a function without returning a value",
                        d->span);
            nc_terminator t = {0};
            t.kind = NC_TERM_UNREACHABLE;
            t.span = d->span;
            terminate(lx, t);
        }
    }
    /* Blocks opened after a terminator and never used still need one. */
    for (uint32_t b = 0; b < f->nblocks; b++)
        if (f->blocks[b].term.kind == NC_TERM_NONE) f->blocks[b].term.kind = NC_TERM_UNREACHABLE;
}

static void module_name(nc_session *s, nc_module_ast *m, nc_path *out)
{
    if (m->has_module_decl) {
        *out = m->name;
        return;
    }
    /* The file stem; semantic analysis checked it is an identifier. */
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

nc_nir_module *nc_nir_lower(nc_session *s, nc_module_ast *m)
{
    nc_nir_module *nm = nc_xcalloc(1, sizeof *nm);
    nm->file = m->file;
    module_name(s, m, &nm->name);

    /* Free functions, then methods in impl blocks. */
    NC_VEC(nc_decl *) fdecls = {0};
    for (uint32_t i = 0; i < m->ndecls; i++) {
        nc_decl *d = m->decls[i];
        if (d->kind == NC_D_FUNCTION && d->u.fn.info) nc_vec_push(&fdecls, d);
        if (d->kind == NC_D_IMPL)
            for (uint32_t k = 0; k < d->u.impl.nitems; k++)
                if (d->u.impl.items[k]->u.fn.info) nc_vec_push(&fdecls, d->u.impl.items[k]);
    }
    uint32_t nfn = (uint32_t)fdecls.len;
    nm->fns = nc_xcalloc(nfn ? nfn : 1, sizeof *nm->fns);
    bool exports_bodies = false;
    for (size_t i = 0; i < fdecls.len; i++) {
        nc_decl *d = fdecls.data[i];
        if (d->is_public && d->u.fn.info->is_generic) exports_bodies = true;
    }
    uint32_t nst = 0, nasm = 0;
    for (uint32_t i = 0; i < m->ndecls; i++) {
        if (m->decls[i]->kind == NC_D_STATIC && m->decls[i]->sema) nst++;
        if (m->decls[i]->kind == NC_D_ASM) nasm++;
    }
    if (nasm) {
        nm->asm_text = nc_arena_alloc(&s->arena, nasm * sizeof *nm->asm_text);
        for (uint32_t i = 0; i < m->ndecls; i++)
            if (m->decls[i]->kind == NC_D_ASM) nm->asm_text[nm->nasm++] = m->decls[i]->u.asm_text;
    }
    nm->statics = nc_xcalloc(nst ? nst : 1, sizeof *nm->statics);
    for (uint32_t i = 0; i < m->ndecls; i++) {
        nc_decl *d = m->decls[i];
        if (d->kind != NC_D_STATIC || !d->sema) continue;
        nc_static_info *st = d->sema;
        nc_nir_static *ns = &nm->statics[nm->nstatics++];
        ns->info = st;
        ns->name = st->name;
        ns->span = st->span;
        ns->type = st->type;
        ns->is_const = st->is_const;
        ns->is_public = st->is_public;
        ns->init = st->init;
        ns->export_symbol = st->export_symbol;
        ns->align = st->align;
        ns->section = st->section;
        ns->used = st->used;
        ns->thread_local = st->thread_local;
        if (st->export_symbol) ns->is_public = true;
        ns->is_import = st->is_import;
        ns->symbol = st->symbol;
        ns->module = st->module;
        ns->hidden = !ns->is_public && exports_bodies;
    }
    for (size_t i = 0; i < fdecls.len; i++) {
        nc_decl *d = fdecls.data[i];
        nc_nir_fn *f = nc_xcalloc(1, sizeof *f);
        f->info = d->u.fn.info;
        f->name = d->u.fn.name;
        f->span = d->u.fn.name_span;
        f->is_public = d->is_public;
        f->ret = f->info->ret;
        f->nparams = d->u.fn.nparams;
        f->is_c = f->info->is_c;
        f->is_import = f->info->is_import || !d->u.fn.body; /* a bound's method has no body (D-061) */
        if (f->is_c) f->is_public = true; /* C symbols are external */
        /* An instance (D-061): linkonce_odr, so that objects compiled in one
         * run may share one, e.g. a generic type's destructor (D-065). */
        if (f->info->generic) {
            f->is_public = false;
            f->odr = true;
            /* A generic type's destructor instance is made in one module,
             * the first to need it, and called from every module dropping
             * the type: that object must keep it (D-090). */
            const nc_type *own = f->info->owner;
            f->odr_keep = own && (nc_ty_is_struct(own) || nc_ty_is_union(own)) && own->agg->destructor == f->info;
        }
        if (f->info->owner) { /* mangled as Type.method (NOVAC_ABI.md §7) */
            f->owner = f->info->owner->name;
            f->owner_code = f->info->owner_code;
        }
        f->module = f->info->module;
        /* A module with public generic functions lets other objects compile
         * their bodies, which may call its private functions (D-063). */
        f->hidden = !f->is_public && !f->info->generic && exports_bodies;
        /* An interface's method may be called by another module's generic
         * instance, e.g. core.fmt.show::<T> calling T.fmt (D-085). */
        const nc_decl *impl = d->u.fn.impl;
        if (!f->is_public && !f->info->generic && impl && impl->kind == NC_D_IMPL && impl->u.impl.iface) f->hidden = true;
        /* A destructor runs wherever a value of its type is dropped, in
         * any module (D-090). */
        const nc_type *own = f->info->owner;
        if (!f->is_public && !f->info->generic && own && (nc_ty_is_struct(own) || nc_ty_is_union(own)) &&
            own->agg->destructor == f->info)
            f->hidden = true;
        nm->fns[nm->nfns++] = f;
    }
    nc_vec_free(&fdecls);

    lowerer lx;
    memset(&lx, 0, sizeof lx);
    lx.s = s;
    lx.m = nm;
    for (uint32_t i = 0; i < nm->nfns; i++)
        if (!nm->fns[i]->is_import) lower_function(&lx, nm->fns[i]);
    nc_vec_free(&lx.vars);
    nc_vec_free(&lx.loops);
    return nm;
}
