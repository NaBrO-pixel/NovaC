/* Definite initialisation: a forward "must" dataflow analysis over the NIR
 * control-flow graph. The state of a block is the set of locals that are
 * initialised on *every* path reaching it (intersection at joins). Blocks
 * not reachable from the entry keep the full set, so dead code is not
 * reported. Only declared variables are checked: temporaries are assigned
 * before use by construction.
 *
 * Variables are tracked whole: reading a field or element needs the whole
 * variable initialised, and so does assigning one (NOVAC_MEMORY_MODEL.md
 * §5); initialise an aggregate with a list, where omitted members are
 * zero (D-043). */
#include "analysis/analysis.h"

#include <stdlib.h>
#include <string.h>

typedef uint64_t word;
#define WBITS 64u

typedef struct bitset {
    word *w;
    uint32_t nwords;
} bitset;

static bool get(const word *s, uint32_t i) { return (s[i / WBITS] >> (i % WBITS)) & 1; }
static void set(word *s, uint32_t i) { s[i / WBITS] |= (word)1 << (i % WBITS); }

static void clr(word *s, uint32_t i) { s[i / WBITS] &= ~((word)1 << (i % WBITS)); }

/* The operands of a statement or terminator that are moved: by-value uses
 * of a type that moves (D-014). An ADDR's operand only names its place. */
typedef void (*operand_fn)(void *ctx, const nc_operand *o);

static void moved_operands(const nc_nir_stmt *st, operand_fn fn, void *ctx)
{
    if (st->kind != NC_ST_ASSIGN || st->raw_copy) return;
    if (st->rv.kind == NC_RV_USE || st->rv.kind == NC_RV_PAYLOAD) fn(ctx, &st->rv.a);
    if (st->rv.kind == NC_RV_AGGREGATE)
        for (uint32_t i = 0; i < st->rv.nelems; i++) fn(ctx, &st->rv.elems[i]);
}

static void moved_term_operands(const nc_terminator *t, operand_fn fn, void *ctx)
{
    if (t->kind == NC_TERM_CALL)
        for (uint32_t a = 0; a < t->nargs; a++) fn(ctx, &t->args[a]);
    if (t->kind == NC_TERM_RETURN && t->has_value) fn(ctx, &t->value);
}

static bool is_move(const nc_operand *o)
{
    return o->kind == NC_OP_COPY && nc_ty_moves(o->type);
}

/* Transfer state: `init` (must, intersection) and `moved` (may, union). */
typedef struct flow {
    word *init, *moved;
} flow;

static void move_out(void *ctx, const nc_operand *o)
{
    flow *fl = ctx;
    if (!is_move(o) || o->place.base != NC_PLACE_LOCAL || o->place.nprojs) return;
    clr(fl->init, o->place.id);
    set(fl->moved, o->place.id);
}

static void mark_assigned(word *s, const nc_nir_stmt *st)
{
    if (st->kind == NC_ST_DROP) return;
    if (st->kind == NC_ST_ASM) {
        for (uint32_t k = 0; k < st->asm_->nouts; k++)
            if (st->asm_->outs[k].base == NC_PLACE_LOCAL && st->asm_->outs[k].nprojs == 0) set(s, st->asm_->outs[k].id);
        return;
    }
    if (st->dest.base == NC_PLACE_LOCAL && st->dest.nprojs == 0) set(s, st->dest.id);
    if (st->kind == NC_ST_CHECKED) set(s, st->flag);
}

/* The successors of a block: nsucc() of them, the i-th given by succ(). */
static uint32_t nsucc(const nc_terminator *t)
{
    switch (t->kind) {
    case NC_TERM_GOTO:
    case NC_TERM_CALL:
    case NC_TERM_ASSERT: return 1;
    case NC_TERM_BRANCH:
        /* A constant condition (`while (true)`) has one successor, as in the
         * type checker's return-path analysis. */
        return t->cond.kind == NC_OP_CONST && t->cond.cval.kind == NC_CV_BOOL ? 1 : 2;
    case NC_TERM_SWITCH: return t->ncases + 1;
    default: return 0;
    }
}

static nc_block_id succ(const nc_terminator *t, uint32_t i)
{
    switch (t->kind) {
    case NC_TERM_BRANCH:
        if (t->cond.kind == NC_OP_CONST && t->cond.cval.kind == NC_CV_BOOL) return t->cond.cval.b ? t->target : t->other;
        return i == 0 ? t->target : t->other;
    case NC_TERM_SWITCH: return i < t->ncases ? t->case_targets[i] : t->other;
    default: return t->target;
    }
}

static void transfer_stmt(flow *fl, const nc_nir_stmt *st, uint32_t nw)
{
    moved_operands(st, move_out, fl);
    word *before = nc_xcalloc(nw, sizeof *before);
    memcpy(before, fl->init, nw * sizeof(word));
    mark_assigned(fl->init, st);
    for (uint32_t i = 0; i < nw; i++) fl->moved[i] &= ~(fl->init[i] & ~before[i]); /* newly assigned */
    free(before);
}

typedef struct checker {
    nc_session *s;
    const nc_nir_fn *f;
    bool *reported; /* per local */
    const word *moved; /* the may-be-moved set at the current point */
    nc_span *move_span; /* per local: where it is first moved */
    bool ok;
} checker;

static void need(checker *c, const word *state, const nc_place *p, nc_span span, bool partial_write)
{
    if (p->base != NC_PLACE_LOCAL) return; /* statics are always initialised */
    uint32_t id = p->id;
    const nc_nir_local *l = &c->f->locals[id];
    if (!l->is_user || get(state, id) || c->reported[id]) return;
    c->reported[id] = true;
    c->ok = false;
    const char *name = nc_sym_str(&c->s->strtab, l->name);
    if (c->moved && get(c->moved, id)) {
        nc_diag_error(&c->s->diag, span, "E5001", "use of moved value '%s'", name);
        nc_diag_note(&c->s->diag, c->move_span[id], "'%s' was moved here, because '%s' is not Copy", name,
                     nc_type_name(l->type));
        nc_diag_help(&c->s->diag, "assign '%s' a new value before using it again", name);
        return;
    }
    if (partial_write)
        nc_diag_error(&c->s->diag, span, "E5031", "assignment to a part of possibly-uninitialised variable '%s'", name);
    else
        nc_diag_error(&c->s->diag, span, "E5031", "use of possibly-uninitialised variable '%s'", name);
    nc_diag_note(&c->s->diag, l->span, "'%s' is declared here without an initialiser", name);
    if (partial_write)
        nc_diag_help(&c->s->diag, "initialise '%s' first, e.g. with `= {}`, which sets every member to zero", name);
}

static void use(checker *c, const word *state, const nc_operand *o)
{
    if (o->kind == NC_OP_COPY) need(c, state, &o->place, o->span, false);
}

/* E5002: only a whole local can be moved out of (NOVAC_MEMORY_MODEL.md §3.2). */
static void check_move_source(void *ctx, const nc_operand *o)
{
    checker *c = ctx;
    if (!is_move(o)) return;
    if (o->place.base == NC_PLACE_LOCAL && o->place.nprojs == 0) {
        /* The earliest move in the source: a later one cannot reach an
         * earlier use outside a loop, and the use itself may be a move. */
        nc_span *ms = &c->move_span[o->place.id];
        if (!ms->hi || o->span.lo < ms->lo) *ms = o->span;
        return;
    }
    c->ok = false;
    const char *what = o->place.base == NC_PLACE_STATIC         ? "a static"
                       : o->place.projs[o->place.nprojs - 1].kind == NC_PROJ_FIELD ? "a field"
                       : o->place.projs[o->place.nprojs - 1].kind == NC_PROJ_INDEX ? "an array element"
                                                                                   : "the target of a pointer";
    nc_diag_error(&c->s->diag, o->span, "E5002", "cannot move a value of type '%s' out of %s", nc_type_name(o->type), what);
    nc_diag_help(&c->s->diag, "only a whole local variable can be moved from; '%s' is not Copy", nc_type_name(o->type));
}

static void use_stmt(checker *c, const word *state, const nc_nir_stmt *st)
{
    if (st->kind == NC_ST_DROP) return;
    if (st->kind == NC_ST_ASM) {
        const nc_nir_asm *a = st->asm_;
        for (uint32_t k = 0; k < a->nins; k++) use(c, state, &a->ins[k]);
        for (uint32_t k = 0; k < a->nouts; k++) {
            bool rw = a->out_cons[k][0] == '+';
            if (rw || a->outs[k].nprojs) need(c, state, &a->outs[k], st->span, !rw && a->outs[k].projs[0].kind != NC_PROJ_DEREF);
        }
        return;
    }
    if (st->kind == NC_ST_CHECKED || st->rv.kind != NC_RV_AGGREGATE) use(c, state, &st->rv.a); /* an aggregate has no `a` */
    if (st->kind == NC_ST_CHECKED || st->rv.kind == NC_RV_BINARY || st->rv.kind == NC_RV_PTR_OFFSET ||
        st->rv.kind == NC_RV_PTR_DIFF)
        use(c, state, &st->rv.b);
    if (st->kind == NC_ST_ASSIGN && st->rv.kind == NC_RV_AGGREGATE)
        for (uint32_t i = 0; i < st->rv.nelems; i++) use(c, state, &st->rv.elems[i]);
    /* Writing through `*p` reads p; writing a field or element needs the whole variable. */
    if (st->dest.nprojs) need(c, state, &st->dest, st->span, st->dest.projs[0].kind != NC_PROJ_DEREF);
}

static void check_fn(checker *c, const nc_nir_fn *f)
{
    uint32_t nw = (f->nlocals + WBITS - 1) / WBITS;
    if (nw == 0) nw = 1;
    word *in = nc_xcalloc((size_t)f->nblocks * nw, sizeof *in);
    word *in_mv = nc_xcalloc((size_t)f->nblocks * nw, sizeof *in_mv);
    word *tmp = nc_xcalloc(nw, sizeof *tmp);
    word *tmp_mv = nc_xcalloc(nw, sizeof *tmp_mv);
    bool *reachable = nc_xcalloc(f->nblocks, sizeof *reachable);

    /* Reachability, so that unreachable blocks do not weaken the result. */
    uint32_t *stack = nc_xcalloc(f->nblocks, sizeof *stack);
    uint32_t sp = 0;
    reachable[0] = true;
    stack[sp++] = 0;
    while (sp) {
        uint32_t b = stack[--sp];
        const nc_terminator *t = &f->blocks[b].term;
        for (uint32_t k = 0; k < nsucc(t); k++) {
            nc_block_id x = succ(t, k);
            if (!reachable[x]) {
                reachable[x] = true;
                stack[sp++] = x;
            }
        }
    }

    /* Initial states: entry = parameters only, nothing moved; others =
     * everything initialised (top), nothing moved (bottom). */
    for (uint32_t b = 0; b < f->nblocks; b++) memset(&in[(size_t)b * nw], b == 0 ? 0 : 0xFF, nw * sizeof(word));
    for (uint32_t p = 0; p < f->nparams; p++) set(&in[0], p);

    flow fl = {tmp, tmp_mv};
    bool changed = true;
    while (changed) {
        changed = false;
        for (uint32_t b = 0; b < f->nblocks; b++) {
            if (!reachable[b]) continue;
            memcpy(tmp, &in[(size_t)b * nw], nw * sizeof(word));
            memcpy(tmp_mv, &in_mv[(size_t)b * nw], nw * sizeof(word));
            const nc_nir_block *blk = &f->blocks[b];
            for (uint32_t k = 0; k < blk->nstmts; k++) transfer_stmt(&fl, &blk->stmts[k], nw);
            moved_term_operands(&blk->term, move_out, &fl);
            if (blk->term.kind == NC_TERM_CALL && blk->term.dest != UINT32_MAX) {
                set(tmp, blk->term.dest);
                clr(tmp_mv, blk->term.dest);
            }
            for (uint32_t k = 0; k < nsucc(&blk->term); k++) {
                nc_block_id x = succ(&blk->term, k);
                word *dst = &in[(size_t)x * nw];
                word *dmv = &in_mv[(size_t)x * nw];
                for (uint32_t i = 0; i < nw; i++) {
                    word w = dst[i] & tmp[i], v = dmv[i] | tmp_mv[i];
                    if (w != dst[i] || v != dmv[i]) {
                        dst[i] = w;
                        dmv[i] = v;
                        changed = true;
                    }
                }
            }
        }
    }

    /* Report reads of locals not initialised on every path, and moves out
     * of anything but a whole local. */
    c->f = f;
    c->reported = nc_xcalloc(f->nlocals ? f->nlocals : 1, sizeof *c->reported);
    c->move_span = nc_xcalloc(f->nlocals ? f->nlocals : 1, sizeof *c->move_span);
    /* Where each local is moved, for the note on E5001. */
    for (uint32_t b = 0; b < f->nblocks; b++) {
        if (!reachable[b]) continue;
        const nc_nir_block *blk = &f->blocks[b];
        for (uint32_t k = 0; k < blk->nstmts; k++) moved_operands(&blk->stmts[k], check_move_source, c);
        moved_term_operands(&blk->term, check_move_source, c);
    }
    c->moved = tmp_mv;
    for (uint32_t b = 0; b < f->nblocks; b++) {
        if (!reachable[b]) continue;
        memcpy(tmp, &in[(size_t)b * nw], nw * sizeof(word));
        memcpy(tmp_mv, &in_mv[(size_t)b * nw], nw * sizeof(word));
        const nc_nir_block *blk = &f->blocks[b];
        for (uint32_t k = 0; k < blk->nstmts; k++) {
            const nc_nir_stmt *st = &blk->stmts[k];
            use_stmt(c, tmp, st);
            transfer_stmt(&fl, st, nw);
        }
        const nc_terminator *t = &blk->term;
        if (t->kind == NC_TERM_BRANCH || t->kind == NC_TERM_ASSERT || t->kind == NC_TERM_SWITCH) use(c, tmp, &t->cond);
        if (t->kind == NC_TERM_RETURN && t->has_value) use(c, tmp, &t->value);
        if (t->kind == NC_TERM_CALL) {
            if (!t->callee) use(c, tmp, &t->fnptr); /* a call through a function pointer reads it */
            /* Each argument is read before any is moved: `f(x, x)` moves x twice. */
            for (uint32_t a = 0; a < t->nargs; a++) {
                use(c, tmp, &t->args[a]);
                move_out(&fl, &t->args[a]);
            }
        }
    }
    c->moved = NULL;
    free(c->move_span);
    free(c->reported);
    free(stack);
    free(reachable);
    free(tmp_mv);
    free(tmp);
    free(in_mv);
    free(in);
}

bool nc_check_init(nc_session *s, const nc_nir_module *m)
{
    checker c;
    memset(&c, 0, sizeof c);
    c.s = s;
    c.ok = true;
    /* An instance of a generic function was checked as the generic one,
     * where its type parameters are not Copy unless bounded so (D-061). */
    for (uint32_t i = 0; i < m->nfns; i++)
        if (!m->fns[i]->is_import && !m->fns[i]->info->generic) check_fn(&c, m->fns[i]);
    return c.ok;
}
