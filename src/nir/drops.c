/* Drop elaboration (D-053, NOVAC_MEMORY_MODEL.md §3.3).
 *
 * Lowering leaves an NC_ST_DROP wherever a value may stop being owned.
 * This pass decides each one from two forward dataflow facts about every
 * local whose type needs dropping: whether it *may* hold a value (union at
 * joins) and whether it *must* (intersection). A move out of a local and a
 * drop of it end its value; an assignment gives it one.
 *
 *   - may not hold one: the drop is removed;
 *   - must hold one:    the drop runs unconditionally;
 *   - otherwise:        the local gets a drop flag, a bool that is true
 *                       exactly while it holds a value, and the drop is
 *                       guarded by it.
 *
 * A drop of a field, element or pointer target (before an assignment
 * replaces it) always runs: the place is part of a value that is wholly
 * initialised, and nothing can be moved out of it (E5002).
 *
 * Dropping a value of struct type calls its destructor, if it has one,
 * then drops its fields in declaration order; an array drops its elements
 * in index order. Destructor calls are CALL terminators, so the block
 * holding a drop is split around it. */
#include "nir/nir.h"

#include <stdlib.h>
#include <string.h>

typedef uint64_t word;
#define WBITS 64u

static bool get(const word *s, uint32_t i) { return (s[i / WBITS] >> (i % WBITS)) & 1; }
static void set(word *s, uint32_t i) { s[i / WBITS] |= (word)1 << (i % WBITS); }
static void clr(word *s, uint32_t i) { s[i / WBITS] &= ~((word)1 << (i % WBITS)); }

typedef struct elab {
    nc_session *s;
    nc_nir_module *m;
    nc_nir_fn *f;
    uint32_t nw;
    nc_local_id *flag; /* per local: its drop flag, or UINT32_MAX */
} elab;

/* ---- the dataflow ----------------------------------------------------------------- */

static bool whole_local(const nc_place *p)
{
    return p->base == NC_PLACE_LOCAL && p->nprojs == 0;
}

static bool is_move(const nc_operand *o)
{
    return o->kind == NC_OP_COPY && nc_ty_moves(o->type) && whole_local(&o->place);
}

typedef struct state {
    word *may, *must;
} state;

static void gone(state *st, uint32_t l)
{
    clr(st->may, l);
    clr(st->must, l);
}

static void given(state *st, uint32_t l)
{
    set(st->may, l);
    set(st->must, l);
}

static void stmt_moves(const nc_nir_stmt *st, void (*fn)(void *, nc_local_id), void *ctx)
{
    if (st->kind != NC_ST_ASSIGN) return;
    if ((st->rv.kind == NC_RV_USE || st->rv.kind == NC_RV_PAYLOAD) && is_move(&st->rv.a)) fn(ctx, st->rv.a.place.id);
    if (st->rv.kind == NC_RV_AGGREGATE)
        for (uint32_t i = 0; i < st->rv.nelems; i++)
            if (is_move(&st->rv.elems[i])) fn(ctx, st->rv.elems[i].place.id);
}

static void term_moves(const nc_terminator *t, void (*fn)(void *, nc_local_id), void *ctx)
{
    if (t->kind == NC_TERM_CALL)
        for (uint32_t a = 0; a < t->nargs; a++)
            if (is_move(&t->args[a])) fn(ctx, t->args[a].place.id);
    if (t->kind == NC_TERM_RETURN && t->has_value && is_move(&t->value)) fn(ctx, t->value.place.id);
}

static void gone_cb(void *ctx, nc_local_id l) { gone(ctx, l); }

static void transfer(state *st, const nc_nir_stmt *s)
{
    if (s->kind == NC_ST_DROP) {
        if (whole_local(&s->dest)) gone(st, s->dest.id);
        return;
    }
    stmt_moves(s, gone_cb, st);
    if (s->kind == NC_ST_ASM) {
        for (uint32_t k = 0; k < s->asm_->nouts; k++)
            if (whole_local(&s->asm_->outs[k])) given(st, s->asm_->outs[k].id);
        return;
    }
    if (s->no_value) return; /* an unmatched `is` binding (D-095) */
    if (whole_local(&s->dest)) given(st, s->dest.id); /* `uninit` too: it counts as a value (§5) */
}

static uint32_t nsucc(const nc_terminator *t)
{
    switch (t->kind) {
    case NC_TERM_GOTO:
    case NC_TERM_CALL:
    case NC_TERM_ASSERT: return 1;
    case NC_TERM_BRANCH: return 2;
    case NC_TERM_SWITCH: return t->ncases + 1;
    default: return 0;
    }
}

static nc_block_id succ(const nc_terminator *t, uint32_t i)
{
    switch (t->kind) {
    case NC_TERM_BRANCH: return i == 0 ? t->target : t->other;
    case NC_TERM_SWITCH: return i < t->ncases ? t->case_targets[i] : t->other;
    default: return t->target;
    }
}

/* The state at the start of every block. Entry: parameters hold values. */
static void solve(elab *e, word *may_in, word *must_in)
{
    nc_nir_fn *f = e->f;
    uint32_t nw = e->nw;
    bool *seen = nc_xcalloc(f->nblocks, sizeof *seen);
    for (uint32_t b = 0; b < f->nblocks; b++) memset(&must_in[(size_t)b * nw], 0xFF, nw * sizeof(word));
    memset(must_in, 0, nw * sizeof(word));
    for (uint32_t p = 0; p < f->nparams; p++) {
        set(may_in, p);
        set(must_in, p);
    }
    seen[0] = true;
    word *may = nc_xcalloc(nw, sizeof *may), *must = nc_xcalloc(nw, sizeof *must);
    state st = {may, must};
    bool changed = true;
    while (changed) {
        changed = false;
        for (uint32_t b = 0; b < f->nblocks; b++) {
            if (!seen[b]) continue;
            memcpy(may, &may_in[(size_t)b * nw], nw * sizeof(word));
            memcpy(must, &must_in[(size_t)b * nw], nw * sizeof(word));
            const nc_nir_block *blk = &f->blocks[b];
            for (uint32_t k = 0; k < blk->nstmts; k++) transfer(&st, &blk->stmts[k]);
            term_moves(&blk->term, gone_cb, &st);
            if (blk->term.kind == NC_TERM_CALL && blk->term.dest != UINT32_MAX) given(&st, blk->term.dest);
            for (uint32_t k = 0; k < nsucc(&blk->term); k++) {
                nc_block_id x = succ(&blk->term, k);
                word *dm = &may_in[(size_t)x * nw], *du = &must_in[(size_t)x * nw];
                for (uint32_t i = 0; i < nw; i++) {
                    word a = dm[i] | may[i], u = du[i] & must[i];
                    if (a != dm[i] || u != du[i] || !seen[x]) {
                        dm[i] = a;
                        du[i] = u;
                        changed = true;
                    }
                }
                seen[x] = true;
            }
        }
    }
    /* Unreachable blocks: nothing is held, so their drops vanish. */
    for (uint32_t b = 0; b < f->nblocks; b++)
        if (!seen[b]) {
            memset(&may_in[(size_t)b * nw], 0, nw * sizeof(word));
            memset(&must_in[(size_t)b * nw], 0, nw * sizeof(word));
        }
    free(may);
    free(must);
    free(seen);
}

/* ---- building NIR ----------------------------------------------------------------- */

static nc_local_id new_local(nc_nir_fn *f, const nc_type *type, nc_span span)
{
    if (f->nlocals == f->cap_locals) {
        f->cap_locals = f->cap_locals ? f->cap_locals * 2 : 16;
        f->locals = nc_xrealloc(f->locals, f->cap_locals * sizeof *f->locals);
    }
    nc_nir_local *l = &f->locals[f->nlocals];
    memset(l, 0, sizeof *l);
    l->type = type;
    l->span = span;
    return f->nlocals++;
}

static nc_block_id new_block(nc_nir_fn *f)
{
    if (f->nblocks == f->cap_blocks) {
        f->cap_blocks = f->cap_blocks ? f->cap_blocks * 2 : 8;
        f->blocks = nc_xrealloc(f->blocks, f->cap_blocks * sizeof *f->blocks);
    }
    memset(&f->blocks[f->nblocks], 0, sizeof f->blocks[0]);
    return f->nblocks++;
}

static void push(nc_nir_fn *f, nc_block_id b, nc_nir_stmt st)
{
    nc_nir_block *blk = &f->blocks[b];
    if (blk->nstmts == blk->cap) {
        blk->cap = blk->cap ? blk->cap * 2 : 8;
        blk->stmts = nc_xrealloc(blk->stmts, blk->cap * sizeof *blk->stmts);
    }
    blk->stmts[blk->nstmts++] = st;
}

static nc_place local_place(nc_nir_fn *f, nc_local_id l)
{
    nc_place p = {0};
    p.base = NC_PLACE_LOCAL;
    p.id = l;
    p.type = f->locals[l].type;
    return p;
}

static nc_operand op_bool(bool b, nc_span span)
{
    nc_operand o = {0};
    o.kind = NC_OP_CONST;
    o.cval.kind = NC_CV_BOOL;
    o.cval.b = b;
    o.type = nc_ty_prim(NC_PRIM_BOOL);
    o.span = span;
    return o;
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

static nc_nir_stmt set_flag(nc_nir_fn *f, nc_local_id flag, bool v, nc_span span)
{
    nc_nir_stmt st = {0};
    st.kind = NC_ST_ASSIGN;
    st.dest = local_place(f, flag);
    st.rv.kind = NC_RV_USE;
    st.rv.a = op_bool(v, span);
    st.span = span;
    return st;
}

static nc_place project(elab *e, const nc_place *base, nc_proj pr)
{
    nc_place p = *base;
    nc_proj *projs = nc_arena_alloc(&e->s->arena, (base->nprojs + 1) * sizeof *projs);
    if (base->nprojs) memcpy(projs, base->projs, base->nprojs * sizeof *projs);
    projs[base->nprojs] = pr;
    p.projs = projs;
    p.nprojs = base->nprojs + 1;
    p.type = pr.type;
    return p;
}

static nc_nir_fn *fn_of(elab *e, const nc_fn_info *info)
{
    return nc_nir_fn_for(e->m, (nc_fn_info *)info);
}

/* Emits the destruction of the value in place p into block *cur (which is
 * left open: its terminator is NONE). */
static void glue(elab *e, nc_block_id *cur, const nc_place *p, nc_span span)
{
    nc_nir_fn *f = e->f;
    const nc_type *t = p->type;
    if (nc_ty_is_array(t)) {
        uint64_t n = t->len;
        if (n == 0) return;
        /* i = 0; head: if i < n { drop p[i]; i += 1; goto head } */
        const nc_type *usz = nc_ty_prim(NC_PRIM_USIZE);
        nc_local_id i = new_local(f, usz, span);
        nc_nir_stmt init = {0};
        init.kind = NC_ST_ASSIGN;
        init.dest = local_place(f, i);
        init.rv.kind = NC_RV_USE;
        init.rv.a.kind = NC_OP_CONST;
        init.rv.a.cval.kind = NC_CV_INT;
        init.rv.a.cval.mag = 0;
        init.rv.a.type = usz;
        init.span = span;
        push(f, *cur, init);
        nc_block_id head = new_block(f), body = new_block(f), done = new_block(f);
        f->blocks[*cur].term.kind = NC_TERM_GOTO;
        f->blocks[*cur].term.target = head;
        f->blocks[*cur].term.span = span;
        nc_local_id more = new_local(f, nc_ty_prim(NC_PRIM_BOOL), span);
        nc_nir_stmt cmp = {0};
        cmp.kind = NC_ST_ASSIGN;
        cmp.dest = local_place(f, more);
        cmp.rv.kind = NC_RV_BINARY;
        cmp.rv.binop = NC_NB_LT;
        cmp.rv.a = op_place(local_place(f, i), span);
        cmp.rv.b = init.rv.a;
        cmp.rv.b.cval.mag = n;
        cmp.span = span;
        push(f, head, cmp);
        f->blocks[head].term.kind = NC_TERM_BRANCH;
        f->blocks[head].term.cond = op_place(local_place(f, more), span);
        f->blocks[head].term.target = body;
        f->blocks[head].term.other = done;
        f->blocks[head].term.span = span;
        nc_proj pr = {0};
        pr.kind = NC_PROJ_INDEX;
        pr.index_local = i;
        pr.type = t->elem;
        nc_place elem = project(e, p, pr);
        nc_block_id at = body;
        glue(e, &at, &elem, span);
        nc_nir_stmt inc = {0};
        inc.kind = NC_ST_ASSIGN;
        inc.dest = local_place(f, i);
        inc.rv.kind = NC_RV_BINARY;
        inc.rv.binop = NC_NB_ADD; /* below n, so it cannot wrap */
        inc.rv.a = op_place(local_place(f, i), span);
        inc.rv.b = init.rv.a;
        inc.rv.b.cval.mag = 1;
        inc.span = span;
        push(f, at, inc);
        f->blocks[at].term.kind = NC_TERM_GOTO;
        f->blocks[at].term.target = head;
        f->blocks[at].term.span = span;
        *cur = done;
        return;
    }
    if (nc_ty_is_optional(t) || nc_ty_is_result(t)) { /* D-086: drop the payload the tag names */
        bool res = nc_ty_is_result(t);
        nc_proj tp = {0};
        tp.kind = NC_PROJ_FIELD;
        tp.field = res ? 2 : 1; /* optional: some; result: err */
        tp.type = nc_ty_prim(NC_PRIM_BOOL);
        nc_place tag = project(e, p, tp);
        nc_block_id yes = new_block(f), no = new_block(f), join = new_block(f);
        f->blocks[*cur].term.kind = NC_TERM_BRANCH;
        f->blocks[*cur].term.cond = op_place(tag, span);
        f->blocks[*cur].term.target = yes;
        f->blocks[*cur].term.other = no;
        f->blocks[*cur].term.span = span;
        for (int arm = 0; arm < 2; arm++) {
            nc_block_id at = arm ? no : yes;
            /* yes: optional's value or result's error (field 1); no: result's value */
            int field = arm == 0 ? (res ? 1 : 0) : res ? 0 : -1;
            if (field >= 0) {
                nc_proj pr = {0};
                pr.kind = NC_PROJ_FIELD;
                pr.field = (uint32_t)field;
                pr.type = nc_ty_builtin_field(t, (uint32_t)field);
                if (nc_ty_needs_drop(pr.type)) {
                    nc_place vp = project(e, p, pr);
                    glue(e, &at, &vp, span);
                }
            }
            f->blocks[at].term.kind = NC_TERM_GOTO;
            f->blocks[at].term.target = join;
            f->blocks[at].term.span = span;
        }
        *cur = join;
        return;
    }
    if (!nc_ty_is_struct(t)) return;
    const nc_aggregate *agg = t->agg;
    if (agg->destructor) {
        nc_nir_fn *d = fn_of(e, agg->destructor);
        /* self = &mut p; d(self) */
        nc_local_id self = new_local(f, agg->destructor->params[0], span);
        nc_nir_stmt st = {0};
        st.kind = NC_ST_ASSIGN;
        st.dest = local_place(f, self);
        st.rv.kind = NC_RV_ADDR;
        st.rv.a = op_place(*p, span);
        st.span = span;
        push(f, *cur, st);
        nc_terminator call = {0};
        call.kind = NC_TERM_CALL;
        call.span = span;
        call.callee = d;
        call.args = nc_xmalloc(sizeof *call.args);
        call.args[0] = op_place(local_place(f, self), span);
        call.nargs = 1;
        call.dest = UINT32_MAX;
        nc_block_id next = new_block(f);
        call.target = next;
        f->blocks[*cur].term = call;
        *cur = next;
    }
    for (uint32_t k = 0; k < agg->nfields; k++) {
        if (!nc_ty_needs_drop(agg->fields[k].type)) continue;
        nc_proj pr = {0};
        pr.kind = NC_PROJ_FIELD;
        pr.field = k;
        pr.type = agg->fields[k].type;
        nc_place fp = project(e, p, pr);
        glue(e, cur, &fp, span);
    }
}

/* ---- the rewrite ------------------------------------------------------------------ */

typedef enum { DROP_NONE, DROP_ALWAYS, DROP_FLAG } drop_kind;

typedef struct pending {
    drop_kind kind;
} pending;

static void need_flag(elab *e, nc_local_id l)
{
    if (e->flag[l] == UINT32_MAX) e->flag[l] = new_local(e->f, nc_ty_prim(NC_PRIM_BOOL), e->f->locals[l].span);
}

typedef struct fctx {
    elab *e;
    nc_nir_fn *f;
    nc_block_id b;
    nc_span span;
} fctx;

static void clear_flag_cb(void *ctx, nc_local_id l)
{
    fctx *c = ctx;
    if (c->e->flag[l] != UINT32_MAX) push(c->f, c->b, set_flag(c->f, c->e->flag[l], false, c->span));
}

static void elaborate_fn(elab *e)
{
    nc_nir_fn *f = e->f;
    uint32_t nlocals = f->nlocals, nblocks = f->nblocks;
    e->nw = (nlocals + WBITS - 1) / WBITS;
    if (e->nw == 0) e->nw = 1;
    uint32_t nw = e->nw;
    bool any = false;
    for (uint32_t b = 0; b < nblocks && !any; b++)
        for (uint32_t k = 0; k < f->blocks[b].nstmts; k++)
            if (f->blocks[b].stmts[k].kind == NC_ST_DROP) any = true;
    if (!any) return;

    word *may_in = nc_xcalloc((size_t)nblocks * nw, sizeof *may_in);
    word *must_in = nc_xcalloc((size_t)nblocks * nw, sizeof *must_in);
    solve(e, may_in, must_in);

    /* Decide every drop, and which locals need a flag. */
    drop_kind **kinds = nc_xcalloc(nblocks, sizeof *kinds);
    e->flag = nc_xcalloc(nlocals ? nlocals : 1, sizeof *e->flag);
    for (uint32_t l = 0; l < nlocals; l++) e->flag[l] = UINT32_MAX;
    word *may = nc_xcalloc(nw, sizeof *may), *must = nc_xcalloc(nw, sizeof *must);
    state st = {may, must};
    for (uint32_t b = 0; b < nblocks; b++) {
        nc_nir_block *blk = &f->blocks[b];
        kinds[b] = nc_xcalloc(blk->nstmts ? blk->nstmts : 1, sizeof *kinds[b]);
        memcpy(may, &may_in[(size_t)b * nw], nw * sizeof(word));
        memcpy(must, &must_in[(size_t)b * nw], nw * sizeof(word));
        for (uint32_t k = 0; k < blk->nstmts; k++) {
            const nc_nir_stmt *s = &blk->stmts[k];
            if (s->kind == NC_ST_DROP) {
                if (!whole_local(&s->dest)) kinds[b][k] = DROP_ALWAYS;
                else if (!get(may, s->dest.id)) kinds[b][k] = DROP_NONE;
                else if (get(must, s->dest.id)) kinds[b][k] = DROP_ALWAYS;
                else {
                    kinds[b][k] = DROP_FLAG;
                    need_flag(e, s->dest.id);
                }
            }
            transfer(&st, s);
        }
    }
    free(may);
    free(must);

    /* Rewrite: each original block's statements are replayed into it (and
     * the blocks its drops split off), with flag updates. */
    for (uint32_t b = 0; b < nblocks; b++) {
        nc_nir_stmt *old = f->blocks[b].stmts;
        uint32_t n = f->blocks[b].nstmts;
        nc_terminator term = f->blocks[b].term;
        f->blocks[b].stmts = NULL;
        f->blocks[b].nstmts = f->blocks[b].cap = 0;
        memset(&f->blocks[b].term, 0, sizeof f->blocks[b].term);
        nc_block_id cur = b;
        if (b == 0)
            for (uint32_t l = 0; l < nlocals; l++)
                if (e->flag[l] != UINT32_MAX) push(f, cur, set_flag(f, e->flag[l], l < f->nparams, f->locals[l].span));
        for (uint32_t k = 0; k < n; k++) {
            nc_nir_stmt *s = &old[k];
            if (s->kind != NC_ST_DROP) {
                push(f, cur, *s);
                fctx c = {e, f, cur, s->span};
                stmt_moves(s, clear_flag_cb, &c);
                if (s->kind == NC_ST_ASM) {
                    for (uint32_t q = 0; q < s->asm_->nouts; q++)
                        if (whole_local(&s->asm_->outs[q]) && e->flag[s->asm_->outs[q].id] != UINT32_MAX)
                            push(f, cur, set_flag(f, e->flag[s->asm_->outs[q].id], true, s->span));
                } else if (!s->no_value && whole_local(&s->dest) && e->flag[s->dest.id] != UINT32_MAX) {
                    push(f, cur, set_flag(f, e->flag[s->dest.id], true, s->span));
                }
                continue;
            }
            drop_kind dk = kinds[b][k];
            if (dk == DROP_NONE) continue;
            nc_local_id flag = whole_local(&s->dest) ? e->flag[s->dest.id] : UINT32_MAX;
            if (dk == DROP_FLAG) {
                /* if flag { glue } */
                nc_block_id yes = new_block(f), join = new_block(f);
                f->blocks[cur].term.kind = NC_TERM_BRANCH;
                f->blocks[cur].term.cond = op_place(local_place(f, flag), s->span);
                f->blocks[cur].term.target = yes;
                f->blocks[cur].term.other = join;
                f->blocks[cur].term.span = s->span;
                nc_block_id at = yes;
                glue(e, &at, &s->dest, s->span);
                f->blocks[at].term.kind = NC_TERM_GOTO;
                f->blocks[at].term.target = join;
                f->blocks[at].term.span = s->span;
                cur = join;
            } else {
                glue(e, &cur, &s->dest, s->span);
            }
            if (flag != UINT32_MAX) push(f, cur, set_flag(f, flag, false, s->span));
        }
        /* Moves by the terminator, then a call's result. */
        fctx c = {e, f, cur, term.span};
        term_moves(&term, clear_flag_cb, &c);
        if (term.kind == NC_TERM_CALL && term.dest != UINT32_MAX && e->flag[term.dest] != UINT32_MAX) {
            nc_block_id after = new_block(f);
            push(f, after, set_flag(f, e->flag[term.dest], true, term.span));
            f->blocks[after].term.kind = NC_TERM_GOTO;
            f->blocks[after].term.target = term.target;
            f->blocks[after].term.span = term.span;
            term.target = after;
        }
        f->blocks[cur].term = term;
        free(old);
    }
    for (uint32_t b = 0; b < nblocks; b++) free(kinds[b]);
    free(kinds);
    free(e->flag);
    e->flag = NULL;
    free(may_in);
    free(must_in);
}

/* A DROP of a value with nothing to drop only marks, for the borrow
 * checker, where a borrowed local's storage ends (D-054). */
static void strip_markers(nc_nir_fn *f)
{
    for (uint32_t b = 0; b < f->nblocks; b++) {
        nc_nir_block *blk = &f->blocks[b];
        uint32_t n = 0;
        for (uint32_t k = 0; k < blk->nstmts; k++) {
            nc_nir_stmt *st = &blk->stmts[k];
            if (st->kind == NC_ST_DROP && !nc_ty_needs_drop(st->dest.type)) continue;
            blk->stmts[n++] = *st;
        }
        blk->nstmts = n;
    }
}

/* After elaboration a payload is a plain read of its field: the moves it
 * made are already accounted for (D-086). */
static void lower_payloads(elab *e)
{
    nc_nir_fn *f = e->f;
    for (uint32_t b = 0; b < f->nblocks; b++)
        for (uint32_t k = 0; k < f->blocks[b].nstmts; k++) {
            nc_nir_stmt *st = &f->blocks[b].stmts[k];
            if (st->kind != NC_ST_ASSIGN || st->rv.kind != NC_RV_PAYLOAD) continue;
            nc_proj pr = {0};
            pr.kind = NC_PROJ_FIELD;
            pr.field = st->rv.union_field;
            pr.type = st->dest.type;
            st->rv.a.place = project(e, &st->rv.a.place, pr);
            st->rv.a.type = st->dest.type;
            st->rv.kind = NC_RV_USE;
            st->rv.union_field = 0;
        }
}

void nc_nir_elaborate_drops(nc_session *s, nc_nir_module *m)
{
    elab e;
    memset(&e, 0, sizeof e);
    e.s = s;
    e.m = m;
    for (uint32_t i = 0; i < m->nfns; i++) {
        if (m->fns[i]->is_import) continue;
        e.f = m->fns[i];
        strip_markers(e.f);
        elaborate_fn(&e);
        lower_payloads(&e);
    }
}
