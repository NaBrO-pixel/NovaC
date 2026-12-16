/* The borrow checker (NOVAC_MEMORY_MODEL.md §4 and §5.1, D-054).
 *
 * A **loan** is created where a reference is made: `&x` / `&mut x` (an ADDR
 * whose result is a reference), the copy of an exclusive reference into
 * another (a reborrow of `*r`), and a call whose reference result borrows
 * from its one reference argument. Each loan is first held by the local it
 * is stored in.
 *
 * Two dataflows on NIR give the non-lexical rule of §4.2:
 * - forward, `holds`: for each reference local, the loans its value may
 *   come from (a copy passes them on, a call result takes its argument's);
 * - backward, liveness of reference locals (a later read).
 * A loan is active at a point when a reference that may hold it is live
 * there. Every access is checked against the active loans of overlapping
 * places: a read against exclusive loans (E5012), a write or an exclusive
 * borrow against any (E5011 for shared, E5012 for exclusive), a move against
 * any (E5010), a shared borrow against exclusive ones (E5012). The end of a
 * borrowed local's storage, which lowering marks with a DROP, ends every
 * loan of it (E5020); a returned reference must not hold a loan of a local
 * (E5021). A method receiver's exclusive borrow is two-phase: it is checked
 * when made but not held against the call's other arguments.
 *
 * Conflicts between the arguments of one call are the type checker's
 * (D-047); this pass runs only on programs it accepted. */
#include "analysis/analysis.h"

#include <stdlib.h>
#include <string.h>

typedef uint64_t word;
#define WBITS 64u
#define NONE UINT32_MAX

static bool get(const word *s, uint32_t i) { return (s[i / WBITS] >> (i % WBITS)) & 1u; }
static void set(word *s, uint32_t i) { s[i / WBITS] |= (word)1 << (i % WBITS); }

typedef struct loan {
    nc_place place;
    bool excl;
    bool two_phase;
    bool origin;      /* D-055: what parameter `place` brought in from the caller; never conflicts */
    bool reborrow;    /* D-057: a copy of the mutable slice `place` borrows what it views, not `place` itself */
    nc_local_id holder;
    nc_span span;
} loan;

typedef enum access {
    ACC_READ,
    ACC_WRITE,
    ACC_MOVE,
    ACC_SHARED, /* a new shared borrow */
    ACC_EXCL,   /* a new exclusive borrow */
} access;

typedef struct bck {
    nc_session *s;
    const nc_nir_module *m;
    const nc_nir_fn *f;
    loan *loans;
    uint32_t nloans, cap;
    uint32_t **loan_at; /* per block, per statement (index nstmts: the terminator) */
    uint32_t *ref_ix;   /* per local: its index among the reference locals, or NONE */
    nc_local_id *refs;
    uint32_t nrefs;
    uint32_t lw;          /* words in a loan set */
    uint32_t rw;          /* words in a reference set */
    word *tp_mask;        /* per reference: the two-phase loans it first holds (nrefs * lw) */
    bool ok;
    bool *reported_loan;  /* E5020 / E5021, once per loan */
    uint32_t last_loan;   /* the last conflict reported, so one expression reports it once */
    nc_span last_span;
} bck;

static bool is_ref_local(const bck *c, const nc_operand *o, nc_local_id *out)
{
    if (o->kind != NC_OP_COPY || o->place.base != NC_PLACE_LOCAL || o->place.nprojs) return false;
    if (c->ref_ix[o->place.id] == NONE || !nc_ty_is_ref(c->f->locals[o->place.id].type)) return false;
    *out = o->place.id;
    return true;
}

/* A value that may carry loans: a copy of a reference-holding local or of
 * part of one (`v.p`, `(*r).f`). */
static bool src_of(const bck *c, const nc_operand *o, nc_local_id *out)
{
    if (o->kind != NC_OP_COPY || o->place.base != NC_PLACE_LOCAL || !nc_ty_has_ref(o->type)) return false;
    if (c->ref_ix[o->place.id] == NONE) return false;
    *out = o->place.id;
    return true;
}

static bool has_deref(const nc_place *p)
{
    for (uint32_t i = 0; i < p->nprojs; i++)
        if (p->projs[i].kind == NC_PROJ_DEREF) return true;
    return false;
}

static uint32_t new_loan(bck *c, nc_place place, bool excl, bool two_phase, nc_local_id holder, nc_span span)
{
    if (c->nloans == c->cap) {
        c->cap = c->cap ? c->cap * 2 : 16;
        c->loans = nc_xrealloc(c->loans, c->cap * sizeof *c->loans);
    }
    loan *l = &c->loans[c->nloans];
    l->place = place;
    l->excl = excl;
    l->two_phase = two_phase;
    l->origin = false;
    l->reborrow = false;
    l->holder = holder;
    l->span = span;
    return c->nloans++;
}

/* `*r`, for a reborrow through the reference local r. */
static nc_place deref_of(bck *c, nc_local_id r, nc_span span)
{
    (void)span;
    nc_proj *pr = nc_arena_alloc(&c->s->arena, sizeof *pr);
    memset(pr, 0, sizeof *pr);
    pr->kind = NC_PROJ_DEREF;
    pr->type = c->f->locals[r].type->elem;
    nc_place p = {0};
    p.base = NC_PLACE_LOCAL;
    p.id = r;
    p.projs = pr;
    p.nprojs = 1;
    p.type = pr->type;
    return p;
}

/* A copy of a mutable slice in a local (D-057): the copy reborrows it, so
 * the original cannot be used while the copy is (as `T& r2 = r`). */
static bool mut_slice_src(const bck *c, const nc_operand *o)
{
    return o->kind == NC_OP_COPY && o->place.base == NC_PLACE_LOCAL && c->ref_ix[o->place.id] != NONE &&
           nc_ty_is_slice(o->type) && !o->type->pointee_const;
}

static uint32_t slice_reborrow(bck *c, const nc_operand *o, nc_local_id holder, nc_span span)
{
    uint32_t l = new_loan(c, o->place, true, false, holder, span);
    c->loans[l].reborrow = true;
    return l;
}

/* Does a call's result borrow from argument i (D-055)? Through a function
 * pointer, from every argument: its type names no lifetimes (D-088). */
static bool ret_borrows(const nc_nir_fn *callee, uint32_t i)
{
    if (!callee) return true;
    return callee->info && callee->info->ret_borrows && i < callee->info->nparams && callee->info->ret_borrows[i];
}

/* ---- finding the loans --------------------------------------------------------------- */

static void find_loans(bck *c)
{
    const nc_nir_fn *f = c->f;
    /* D-055: one origin per parameter holding references, held by it on entry. */
    for (uint32_t i = 0; i < f->nparams; i++)
        if (c->ref_ix[i] != NONE) {
            nc_place pl = {0};
            pl.base = NC_PLACE_LOCAL;
            pl.id = i;
            pl.type = f->locals[i].type;
            uint32_t l = new_loan(c, pl, false, false, i, f->locals[i].span);
            c->loans[l].origin = true;
        }
    c->loan_at = nc_xcalloc(f->nblocks, sizeof *c->loan_at);
    for (uint32_t b = 0; b < f->nblocks; b++) {
        const nc_nir_block *blk = &f->blocks[b];
        c->loan_at[b] = nc_xmalloc((blk->nstmts + 1) * sizeof **c->loan_at);
        for (uint32_t k = 0; k <= blk->nstmts; k++) c->loan_at[b][k] = NONE;
        for (uint32_t k = 0; k < blk->nstmts; k++) {
            const nc_nir_stmt *st = &blk->stmts[k];
            if (st->kind != NC_ST_ASSIGN || st->dest.base != NC_PLACE_LOCAL || st->dest.nprojs) continue;
            const nc_type *dt = f->locals[st->dest.id].type;
            if (nc_ty_is_slice(dt) && (st->rv.kind == NC_RV_USE || st->rv.kind == NC_RV_CAST) && mut_slice_src(c, &st->rv.a)) {
                c->loan_at[b][k] = slice_reborrow(c, &st->rv.a, st->dest.id, st->span);
                continue;
            }
            if (!nc_ty_is_ref(dt)) continue;
            nc_local_id src;
            if (st->rv.kind == NC_RV_ADDR)
                c->loan_at[b][k] = new_loan(c, st->rv.a.place, !dt->pointee_const, st->two_phase, st->dest.id, st->span);
            else if ((st->rv.kind == NC_RV_USE || st->rv.kind == NC_RV_CAST) && is_ref_local(c, &st->rv.a, &src) &&
                     !f->locals[src].type->pointee_const)
                c->loan_at[b][k] = new_loan(c, deref_of(c, src, st->span), !dt->pointee_const, false, st->dest.id, st->span);
        }
        const nc_terminator *t = &blk->term;
        if (t->kind == NC_TERM_CALL && t->dest != NONE && nc_ty_has_ref(f->locals[t->dest].type)) {
            /* The result reborrows `*r` for the first exclusive reference r it
             * borrows from; the others' loans pass on through holds. */
            for (uint32_t p = 0; p < t->nargs; p++) {
                nc_local_id src;
                if (ret_borrows(t->callee, p) && mut_slice_src(c, &t->args[p])) {
                    c->loan_at[b][blk->nstmts] = slice_reborrow(c, &t->args[p], t->dest, t->span);
                    break;
                }
                if (!ret_borrows(t->callee, p) || !is_ref_local(c, &t->args[p], &src) || f->locals[src].type->pointee_const)
                    continue;
                const nc_type *dt = f->locals[t->dest].type;
                bool excl = !nc_ty_is_ref(dt) || !dt->pointee_const;
                c->loan_at[b][blk->nstmts] = new_loan(c, deref_of(c, src, t->span), excl, false, t->dest, t->span);
                break;
            }
        }
    }
}

/* ---- holds: which loans each reference may carry (forward) ---------------------------- */

static word *holds_of(const bck *c, word *h, uint32_t ref) { return &h[(size_t)ref * c->lw]; }

static void add_holds(const bck *c, word *dst, const word *h, nc_local_id src)
{
    const word *sh = holds_of(c, (word *)h, c->ref_ix[src]);
    for (uint32_t i = 0; i < c->lw; i++) dst[i] |= sh[i];
}

/* The loans the value an assignment stores may carry. */
static void value_holds(const bck *c, const word *h, const nc_nir_stmt *st, uint32_t loan_id, word *tmp)
{
    nc_local_id src;
    switch (st->rv.kind) {
    case NC_RV_USE:
    case NC_RV_CAST:
    case NC_RV_PAYLOAD:
        if (src_of(c, &st->rv.a, &src)) add_holds(c, tmp, h, src);
        break;
    case NC_RV_ADDR:
        /* `&(*r).f` lives no longer than what r borrows */
        if (st->rv.a.place.base == NC_PLACE_LOCAL && has_deref(&st->rv.a.place) && c->ref_ix[st->rv.a.place.id] != NONE)
            add_holds(c, tmp, h, st->rv.a.place.id);
        break;
    case NC_RV_AGGREGATE:
        for (uint32_t i = 0; i < st->rv.nelems; i++)
            if (src_of(c, &st->rv.elems[i], &src)) add_holds(c, tmp, h, src);
        break;
    default: break;
    }
    if (loan_id != NONE) set(tmp, loan_id);
}

static void holds_stmt(const bck *c, word *h, const nc_nir_stmt *st, uint32_t loan_id)
{
    if (st->kind != NC_ST_ASSIGN || st->dest.base != NC_PLACE_LOCAL) return;
    uint32_t d = c->ref_ix[st->dest.id];
    if (d == NONE) return;
    word *dh = holds_of(c, h, d);
    word *tmp = nc_xcalloc(c->lw, sizeof *tmp);
    value_holds(c, h, st, loan_id, tmp);
    if (st->dest.nprojs) /* `v.p = ...`: v may now hold either */
        for (uint32_t i = 0; i < c->lw; i++) dh[i] |= tmp[i];
    else memcpy(dh, tmp, c->lw * sizeof(word));
    free(tmp);
}

static void holds_term(const bck *c, word *h, const nc_terminator *t, uint32_t loan_id)
{
    if (t->kind != NC_TERM_CALL || t->dest == NONE) return;
    uint32_t d = c->ref_ix[t->dest];
    if (d == NONE) return;
    word *tmp = nc_xcalloc(c->lw, sizeof *tmp);
    nc_local_id src;
    for (uint32_t p = 0; p < t->nargs; p++)
        if (ret_borrows(t->callee, p) && src_of(c, &t->args[p], &src)) add_holds(c, tmp, h, src);
    if (loan_id != NONE) set(tmp, loan_id);
    memcpy(holds_of(c, h, d), tmp, c->lw * sizeof(word));
    free(tmp);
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

/* The operands an rvalue has: `a` for all but an aggregate, `b` for two-operand forms. */
static bool has_a(const nc_nir_stmt *st) { return st->kind == NC_ST_CHECKED || st->rv.kind != NC_RV_AGGREGATE; }
static bool has_b(const nc_nir_stmt *st)
{
    return st->kind == NC_ST_CHECKED || st->rv.kind == NC_RV_BINARY || st->rv.kind == NC_RV_PTR_OFFSET ||
           st->rv.kind == NC_RV_PTR_DIFF;
}

/* ---- liveness of references (backward) ------------------------------------------------- */

static void use_place(const bck *c, word *live, const nc_place *p)
{
    if (p->base == NC_PLACE_LOCAL && c->ref_ix[p->id] != NONE) set(live, c->ref_ix[p->id]);
}

static void use_op(const bck *c, word *live, const nc_operand *o)
{
    if (o->kind == NC_OP_COPY) use_place(c, live, &o->place);
}

static void def_local(const bck *c, word *live, nc_local_id l)
{
    uint32_t r = c->ref_ix[l];
    if (r != NONE) live[r / WBITS] &= ~((word)1 << (r % WBITS));
}

/* live := live before `st`, given live after it. */
static void live_stmt(const bck *c, word *live, const nc_nir_stmt *st)
{
    if (st->kind == NC_ST_DROP) return;
    if (st->kind == NC_ST_ASM) {
        for (uint32_t k = 0; k < st->asm_->nouts; k++) {
            const nc_place *o = &st->asm_->outs[k];
            if (o->base == NC_PLACE_LOCAL && !o->nprojs) def_local(c, live, o->id);
            else use_place(c, live, o);
        }
        for (uint32_t k = 0; k < st->asm_->nins; k++) use_op(c, live, &st->asm_->ins[k]);
        return;
    }
    if (st->dest.base == NC_PLACE_LOCAL && !st->dest.nprojs) def_local(c, live, st->dest.id);
    else use_place(c, live, &st->dest); /* writing through `*r` reads r */
    if (st->kind == NC_ST_CHECKED) def_local(c, live, st->flag);
    if (has_a(st)) use_op(c, live, &st->rv.a);
    if (has_b(st)) use_op(c, live, &st->rv.b);
    if (st->kind == NC_ST_ASSIGN && st->rv.kind == NC_RV_AGGREGATE)
        for (uint32_t i = 0; i < st->rv.nelems; i++) use_op(c, live, &st->rv.elems[i]);
}

static void live_term(const bck *c, word *live, const nc_terminator *t)
{
    if (t->kind == NC_TERM_CALL && t->dest != NONE) def_local(c, live, t->dest);
    if (t->kind == NC_TERM_BRANCH || t->kind == NC_TERM_ASSERT || t->kind == NC_TERM_SWITCH) use_op(c, live, &t->cond);
    if (t->kind == NC_TERM_RETURN && t->has_value) use_op(c, live, &t->value);
    if (t->kind == NC_TERM_CALL) {
        if (!t->callee) use_op(c, live, &t->fnptr);
        for (uint32_t a = 0; a < t->nargs; a++) use_op(c, live, &t->args[a]);
    }
}

/* ---- the checks ---------------------------------------------------------------------------- */

/* The loans active where the references in `live` hold `h`. */
static void active(const bck *c, const word *h, const word *live, word *out)
{
    memset(out, 0, c->lw * sizeof(word));
    for (uint32_t r = 0; r < c->nrefs; r++) {
        if (!get(live, r)) continue;
        const word *rh = &h[(size_t)r * c->lw];
        const word *tp = &c->tp_mask[(size_t)r * c->lw];
        for (uint32_t i = 0; i < c->lw; i++) out[i] |= rh[i] & ~tp[i];
    }
}

static const nc_type *base_type(const bck *c, const nc_place *p)
{
    return nc_nir_place_base_type(c->m, c->f, p);
}

/* §4.1: `s.a` and `s.b` are disjoint (unless s is a union); elements of
 * one array always overlap. */
static bool overlaps(const bck *c, const nc_place *a, const nc_place *b)
{
    if (a->base != b->base || a->id != b->id) return false;
    uint32_t n = a->nprojs < b->nprojs ? a->nprojs : b->nprojs;
    for (uint32_t i = 0; i < n; i++) {
        const nc_proj *pa = &a->projs[i], *pb = &b->projs[i];
        if (pa->kind != pb->kind) return true;
        if (pa->kind == NC_PROJ_FIELD && pa->field != pb->field) {
            const nc_type *parent = i ? a->projs[i - 1].type : base_type(c, a);
            return parent->kind == NC_TY_UNION;
        }
    }
    return true;
}

/* A place as the user wrote it, for messages: `s.f`, `*r`, `a[..]`. */
static void place_name(const bck *c, const nc_place *p, char *buf, size_t n)
{
    char tmp[160];
    if (p->base == NC_PLACE_STATIC) snprintf(tmp, sizeof tmp, "%s", nc_sym_str(&c->s->strtab, c->m->statics[p->id].name));
    else if (c->f->locals[p->id].name) snprintf(tmp, sizeof tmp, "%s", nc_sym_str(&c->s->strtab, c->f->locals[p->id].name));
    else {
        snprintf(buf, n, "a temporary value");
        return;
    }
    for (uint32_t i = 0; i < p->nprojs; i++) {
        const nc_proj *pr = &p->projs[i];
        const nc_type *parent = i ? p->projs[i - 1].type : base_type(c, p);
        char t2[200];
        if (pr->kind == NC_PROJ_DEREF) snprintf(t2, sizeof t2, "*%s", tmp);
        else if (pr->kind == NC_PROJ_INDEX) snprintf(t2, sizeof t2, "%s[..]", tmp);
        else if (parent->kind == NC_TY_STRUCT || parent->kind == NC_TY_UNION)
            snprintf(t2, sizeof t2, "%s.%s", tmp, nc_sym_str(&c->s->strtab, parent->agg->fields[pr->field].name));
        else snprintf(t2, sizeof t2, "%s", tmp);
        memcpy(tmp, t2, sizeof tmp - 1);
        tmp[sizeof tmp - 1] = 0;
    }
    snprintf(buf, n, "'%s'", tmp);
}

static void borrowed_here(bck *c, const loan *l)
{
    char nm[200];
    place_name(c, &l->place, nm, sizeof nm);
    nc_diag_note(&c->s->diag, l->span, "%s is borrowed %s here", nm, l->excl ? "exclusively" : "as shared");
    nc_diag_help(&c->s->diag, "a borrow lasts until the last use of the reference that holds it");
}

/* Checks one access of `p` against the active loans; true if it was reported. */
static bool check_access(bck *c, const nc_place *p, access acc, const word *act, nc_span span)
{
    for (uint32_t i = 0; i < c->nloans; i++) {
        if (!get(act, i)) continue;
        const loan *l = &c->loans[i];
        if (l->origin || !overlaps(c, p, &l->place)) continue;
        const char *code = NULL;
        const char *what = NULL;
        switch (acc) {
        case ACC_READ:
            if (l->excl) code = "E5012", what = "cannot use %s";
            break;
        case ACC_SHARED:
            if (l->excl) code = "E5012", what = "cannot borrow %s";
            break;
        case ACC_WRITE:
            code = l->excl ? "E5012" : "E5011", what = "cannot assign to %s";
            break;
        case ACC_EXCL:
            code = l->excl ? "E5012" : "E5011", what = "cannot borrow %s exclusively";
            break;
        case ACC_MOVE: code = "E5010", what = "cannot move out of %s"; break;
        }
        if (!code) continue;
        if (c->last_loan == i && c->last_span.file == span.file && c->last_span.lo == span.lo) return true;
        c->last_loan = i;
        c->last_span = span;
        char nm[200];
        place_name(c, p, nm, sizeof nm);
        char msg[300];
        snprintf(msg, sizeof msg, what, nm);
        nc_diag_error(&c->s->diag, span, code, "%s while it is borrowed %s", msg, l->excl ? "exclusively" : "as shared");
        borrowed_here(c, l);
        c->ok = false;
        return true;
    }
    return false;
}

static bool check_op(bck *c, const nc_operand *o, const word *act)
{
    if (o->kind != NC_OP_COPY) return false;
    bool mv = nc_ty_moves(o->type);
    return check_access(c, &o->place, mv ? ACC_MOVE : ACC_READ, act, o->span);
}

/* E5024: a result may only borrow from the parameters its lifetimes name (D-055). */
static void wrong_origin(bck *c, const nc_terminator *t, uint32_t i)
{
    const loan *l = &c->loans[i];
    uint32_t p = l->place.id;
    const nc_fn_info *fi = c->f->info;
    if (c->reported_loan[i] || !fi || !fi->ret_borrows || p >= fi->nparams || fi->ret_borrows[p]) return;
    c->reported_loan[i] = true;
    const char *nm = c->f->locals[p].name ? nc_sym_str(&c->s->strtab, c->f->locals[p].name) : "self";
    nc_diag_error(&c->s->diag, t->span, "E5024", "the result may borrow from '%s', but its lifetime does not allow that", nm);
    nc_diag_note(&c->s->diag, l->span, "'%s' is declared here, with a lifetime the result does not name", nm);
    nc_diag_help(&c->s->diag, "give the parameter and the result the same lifetime, as in `const T&'a f<'a>(const T&'a %s)`", nm);
    c->ok = false;
}

/* E5021: the loans a returned reference holds must not be of locals. */
static bool returns_local(bck *c, const nc_terminator *t, const word *h, uint32_t only_loan)
{
    nc_local_id v;
    if (t->kind != NC_TERM_RETURN || !t->has_value || !src_of(c, &t->value, &v)) return false;
    const word *vh = &h[(size_t)c->ref_ix[v] * c->lw];
    bool any = false;
    for (uint32_t i = 0; i < c->nloans; i++) {
        if (!get(vh, i) || (only_loan != NONE && i != only_loan)) continue;
        const loan *l = &c->loans[i];
        if (l->origin) {
            if (only_loan == NONE) wrong_origin(c, t, i);
            continue;
        }
        if (l->reborrow || l->place.base != NC_PLACE_LOCAL || has_deref(&l->place)) continue;
        any = true;
        if (c->reported_loan[i]) continue;
        c->reported_loan[i] = true;
        char nm[200];
        place_name(c, &l->place, nm, sizeof nm);
        nc_diag_error(&c->s->diag, t->span, "E5021", "cannot return a reference to %s%s", nm,
                      c->f->locals[l->place.id].is_param ? ", a parameter of this function" : ", which is local to this function");
        nc_diag_note(&c->s->diag, l->span, "%s is borrowed here", nm);
        nc_diag_help(&c->s->diag, "return the value itself, or a reference to something the caller passed by reference");
        c->ok = false;
    }
    return any;
}

/* The end of a local's storage (a scope-end DROP): every loan of it must be over (E5020). */
static void check_storage_end(bck *c, const nc_nir_block *blk, const nc_nir_stmt *st, const word *h, const word *act)
{
    for (uint32_t i = 0; i < c->nloans; i++) {
        if (!get(act, i) || c->reported_loan[i]) continue;
        const loan *l = &c->loans[i];
        if (l->origin || l->reborrow || l->place.base != NC_PLACE_LOCAL || l->place.id != st->dest.id || has_deref(&l->place))
            continue;
        if (returns_local(c, &blk->term, h, i)) continue; /* reported as E5021 */
        c->reported_loan[i] = true;
        char nm[200];
        place_name(c, &l->place, nm, sizeof nm);
        nc_diag_error(&c->s->diag, l->span, "E5020", "%s does not live long enough", nm);
        nc_diag_note(&c->s->diag, st->span, "%s goes out of scope at the end of this %s, while a reference to it is used later", nm,
                     c->f->locals[st->dest.id].is_user ? "block" : "statement");
        nc_diag_help(&c->s->diag, "declare it in an enclosing scope, so that it outlives the reference");
        c->ok = false;
    }
}

/* E5025: what is stored through a reference outlives this function's
 * locals, so it must not borrow one (D-055). */
static void check_store_through(bck *c, const nc_nir_stmt *st, const word *h, uint32_t loan_id)
{
    if (st->kind != NC_ST_ASSIGN || !has_deref(&st->dest) || !nc_ty_has_ref(st->dest.type)) return;
    word *tmp = nc_xcalloc(c->lw, sizeof *tmp);
    value_holds(c, h, st, loan_id, tmp);
    for (uint32_t i = 0; i < c->nloans; i++) {
        const loan *l = &c->loans[i];
        if (!get(tmp, i) || l->origin || l->reborrow || l->place.base != NC_PLACE_LOCAL || has_deref(&l->place) ||
            c->reported_loan[i])
            continue;
        c->reported_loan[i] = true;
        char nm[200];
        place_name(c, &l->place, nm, sizeof nm);
        nc_diag_error(&c->s->diag, st->span, "E5025", "cannot store a reference to %s through a reference", nm);
        nc_diag_note(&c->s->diag, l->span, "%s is borrowed here", nm);
        nc_diag_help(&c->s->diag, "the stored reference could outlive %s; store it in a local, or borrow from a parameter", nm);
        c->ok = false;
        break;
    }
    free(tmp);
}

static void check_block(bck *c, uint32_t b, word *h, const word *live_out)
{
    const nc_nir_fn *f = c->f;
    const nc_nir_block *blk = &f->blocks[b];
    uint32_t n = blk->nstmts;
    /* live[k]: live before statement k (k == n: before the terminator; n + 1: after it). */
    word *live = nc_xcalloc((size_t)(n + 2) * c->rw, sizeof *live);
    memcpy(&live[(size_t)(n + 1) * c->rw], live_out, c->rw * sizeof(word));
    memcpy(&live[(size_t)n * c->rw], live_out, c->rw * sizeof(word));
    live_term(c, &live[(size_t)n * c->rw], &blk->term);
    for (uint32_t k = n; k-- > 0;) {
        memcpy(&live[(size_t)k * c->rw], &live[(size_t)(k + 1) * c->rw], c->rw * sizeof(word));
        live_stmt(c, &live[(size_t)k * c->rw], &blk->stmts[k]);
    }
    word *act_in = nc_xcalloc(c->lw, sizeof *act_in);
    word *act_out = nc_xcalloc(c->lw, sizeof *act_out);
    for (uint32_t k = 0; k < n; k++) {
        const nc_nir_stmt *st = &blk->stmts[k];
        active(c, h, &live[(size_t)k * c->rw], act_in);
        active(c, h, &live[(size_t)(k + 1) * c->rw], act_out);
        if (st->kind == NC_ST_DROP) {
            if (st->scope_end) check_storage_end(c, blk, st, h, act_in);
            else check_access(c, &st->dest, ACC_WRITE, act_out, st->span);
        } else if (st->kind == NC_ST_ASM) {
            bool rep = false;
            for (uint32_t q = 0; q < st->asm_->nins && !rep; q++) rep = check_op(c, &st->asm_->ins[q], act_in);
            for (uint32_t q = 0; q < st->asm_->nouts && !rep; q++)
                rep = check_access(c, &st->asm_->outs[q], ACC_WRITE, act_out, st->span);
        } else {
            bool rep = false;
            if (st->kind == NC_ST_ASSIGN && st->rv.kind == NC_RV_ADDR) {
                const nc_type *dt = st->dest.type;
                bool excl = !dt->pointee_const;
                access acc = nc_ty_is_ref(dt) ? (excl ? ACC_EXCL : ACC_SHARED) : (excl ? ACC_WRITE : ACC_READ);
                rep = check_access(c, &st->rv.a.place, acc, act_in, st->span);
            } else {
                if (has_a(st)) rep = check_op(c, &st->rv.a, act_in);
                if (!rep && has_b(st)) rep = check_op(c, &st->rv.b, act_in);
                if (st->kind == NC_ST_ASSIGN && st->rv.kind == NC_RV_AGGREGATE)
                    for (uint32_t i = 0; i < st->rv.nelems && !rep; i++) rep = check_op(c, &st->rv.elems[i], act_in);
            }
            if (!rep) check_access(c, &st->dest, ACC_WRITE, act_out, st->span);
            check_store_through(c, st, h, c->loan_at[b][k]);
        }
        holds_stmt(c, h, st, c->loan_at[b][k]);
    }
    const nc_terminator *t = &blk->term;
    active(c, h, &live[(size_t)n * c->rw], act_in);
    bool rep = false;
    if (t->kind == NC_TERM_BRANCH || t->kind == NC_TERM_ASSERT || t->kind == NC_TERM_SWITCH) rep = check_op(c, &t->cond, act_in);
    if (t->kind == NC_TERM_RETURN && t->has_value) {
        rep = check_op(c, &t->value, act_in);
        if (!rep) returns_local(c, t, h, NONE);
    }
    if (t->kind == NC_TERM_CALL) {
        if (!t->callee) rep = check_op(c, &t->fnptr, act_in);
        for (uint32_t a = 0; a < t->nargs && !rep; a++) rep = check_op(c, &t->args[a], act_in);
    }
    free(act_in);
    free(act_out);
    free(live);
}

static void check_fn(bck *c)
{
    const nc_nir_fn *f = c->f;
    c->ref_ix = nc_xmalloc((f->nlocals ? f->nlocals : 1) * sizeof *c->ref_ix);
    c->refs = nc_xmalloc((f->nlocals ? f->nlocals : 1) * sizeof *c->refs);
    c->nrefs = 0;
    for (uint32_t l = 0; l < f->nlocals; l++) {
        c->ref_ix[l] = nc_ty_has_ref(f->locals[l].type) ? c->nrefs : NONE;
        if (c->ref_ix[l] != NONE) c->refs[c->nrefs++] = l;
    }
    c->nloans = 0;
    c->last_loan = NONE;
    find_loans(c);
    if (c->nloans == 0 || c->nrefs == 0) goto done; /* nothing is borrowed beyond one call */

    c->lw = (c->nloans + WBITS - 1) / WBITS;
    c->rw = (c->nrefs + WBITS - 1) / WBITS;
    c->tp_mask = nc_xcalloc((size_t)c->nrefs * c->lw, sizeof *c->tp_mask);
    for (uint32_t i = 0; i < c->nloans; i++)
        if (c->loans[i].two_phase) set(&c->tp_mask[(size_t)c->ref_ix[c->loans[i].holder] * c->lw], i);
    c->reported_loan = nc_xcalloc(c->nloans, sizeof *c->reported_loan);

    size_t hsz = (size_t)c->nrefs * c->lw;
    word *h_in = nc_xcalloc((size_t)f->nblocks * hsz, sizeof *h_in);
    word *live_in = nc_xcalloc((size_t)f->nblocks * c->rw, sizeof *live_in);
    word *h = nc_xcalloc(hsz, sizeof *h);
    word *lv = nc_xcalloc(c->rw, sizeof *lv);
    for (uint32_t i = 0; i < c->nloans; i++) /* each parameter holds its origin on entry */
        if (c->loans[i].origin) set(&h_in[(size_t)c->ref_ix[c->loans[i].holder] * c->lw], i);

    /* Forward: holds (a may-analysis: union, from nothing at the entry). */
    for (bool changed = true; changed;) {
        changed = false;
        for (uint32_t b = 0; b < f->nblocks; b++) {
            const nc_nir_block *blk = &f->blocks[b];
            memcpy(h, &h_in[(size_t)b * hsz], hsz * sizeof(word));
            for (uint32_t k = 0; k < blk->nstmts; k++) holds_stmt(c, h, &blk->stmts[k], c->loan_at[b][k]);
            holds_term(c, h, &blk->term, c->loan_at[b][blk->nstmts]);
            for (uint32_t s = 0; s < nsucc(&blk->term); s++) {
                word *dst = &h_in[(size_t)succ(&blk->term, s) * hsz];
                for (size_t i = 0; i < hsz; i++)
                    if ((dst[i] | h[i]) != dst[i]) {
                        dst[i] |= h[i];
                        changed = true;
                    }
            }
        }
    }
    /* Backward: liveness of the references. */
    for (bool changed = true; changed;) {
        changed = false;
        for (uint32_t b = f->nblocks; b-- > 0;) {
            const nc_nir_block *blk = &f->blocks[b];
            memset(lv, 0, c->rw * sizeof(word));
            for (uint32_t s = 0; s < nsucc(&blk->term); s++) {
                const word *src = &live_in[(size_t)succ(&blk->term, s) * c->rw];
                for (uint32_t i = 0; i < c->rw; i++) lv[i] |= src[i];
            }
            live_term(c, lv, &blk->term);
            for (uint32_t k = blk->nstmts; k-- > 0;) live_stmt(c, lv, &blk->stmts[k]);
            word *dst = &live_in[(size_t)b * c->rw];
            if (memcmp(dst, lv, c->rw * sizeof(word))) {
                memcpy(dst, lv, c->rw * sizeof(word));
                changed = true;
            }
        }
    }
    /* Check each block, from its entry state. */
    for (uint32_t b = 0; b < f->nblocks; b++) {
        const nc_nir_block *blk = &f->blocks[b];
        memset(lv, 0, c->rw * sizeof(word));
        for (uint32_t s = 0; s < nsucc(&blk->term); s++) {
            const word *src = &live_in[(size_t)succ(&blk->term, s) * c->rw];
            for (uint32_t i = 0; i < c->rw; i++) lv[i] |= src[i];
        }
        memcpy(h, &h_in[(size_t)b * hsz], hsz * sizeof(word));
        check_block(c, b, h, lv);
    }
    free(lv);
    free(h);
    free(live_in);
    free(h_in);
    free(c->reported_loan);
    free(c->tp_mask);
done:
    for (uint32_t b = 0; b < f->nblocks; b++) free(c->loan_at[b]);
    free(c->loan_at);
    free(c->refs);
    free(c->ref_ix);
}

bool nc_check_borrows(nc_session *s, const nc_nir_module *m)
{
    bck c;
    memset(&c, 0, sizeof c);
    c.s = s;
    c.m = m;
    c.ok = true;
    for (uint32_t i = 0; i < m->nfns; i++) {
        if (m->fns[i]->is_import || m->fns[i]->info->generic) continue; /* instances: see init.c */
        c.f = m->fns[i];
        check_fn(&c);
    }
    free(c.loans);
    return c.ok;
}
