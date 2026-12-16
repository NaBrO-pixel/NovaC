/* NIR utilities: release, verification and the --emit=nir dump. */
#include "nir/nir.h"

#include "lex/lexer.h"

#include <inttypes.h>
#include <string.h>
#include <stdlib.h>

nc_nir_fn *nc_nir_fn_for(nc_nir_module *m, nc_fn_info *info)
{
    for (uint32_t i = 0; i < m->nfns; i++)
        if (m->fns[i]->info == info) return m->fns[i];
    /* Defined in another module's object (D-063). */
    nc_nir_fn *f = nc_xcalloc(1, sizeof *f);
    f->info = info;
    f->name = info->decl->u.fn.name;
    f->span = info->decl->u.fn.name_span;
    f->is_public = true;
    f->ret = info->ret;
    f->nparams = info->nparams;
    f->is_c = info->is_c;
    f->is_import = true;
    f->owner = info->owner ? info->owner->name : NULL;
    f->owner_code = info->owner_code;
    f->module = info->module;
    m->fns = nc_xrealloc(m->fns, (m->nfns + 1) * sizeof *m->fns);
    m->fns[m->nfns++] = f;
    return f;
}

uint32_t nc_nir_static_for(nc_nir_module *m, nc_static_info *st)
{
    for (uint32_t i = 0; i < m->nstatics; i++)
        if (m->statics[i].info == st) return i;
    m->statics = nc_xrealloc(m->statics, (m->nstatics + 1) * sizeof *m->statics);
    nc_nir_static *ns = &m->statics[m->nstatics];
    memset(ns, 0, sizeof *ns);
    ns->info = st;
    ns->name = st->name;
    ns->span = st->span;
    ns->type = st->type;
    ns->is_const = st->is_const;
    ns->is_public = true;
    ns->is_import = true;
    ns->symbol = st->is_import ? st->symbol : st->export_symbol; /* 0: mangled in its module */
    ns->module = st->module;
    return m->nstatics++;
}

static void free_fn(nc_nir_fn *f)
{
    for (uint32_t b = 0; b < f->nblocks; b++) {
        free(f->blocks[b].stmts);
        free(f->blocks[b].term.args);
    }
    free(f->blocks);
    free(f->locals);
    free(f);
}

void nc_nir_strip_analysis_only(nc_nir_module *m)
{
    uint32_t k = 0;
    for (uint32_t i = 0; i < m->nfns; i++) {
        if (m->fns[i]->info->analysis_only) free_fn(m->fns[i]);
        else m->fns[k++] = m->fns[i];
    }
    m->nfns = k;
}

void nc_nir_free(nc_nir_module *m)
{
    if (!m) return;
    for (uint32_t i = 0; i < m->nfns; i++) {
        nc_nir_fn *f = m->fns[i];
        for (uint32_t b = 0; b < f->nblocks; b++) {
            free(f->blocks[b].stmts);
            free(f->blocks[b].term.args);
        }
        free(f->blocks);
        free(f->locals);
        free(f);
    }
    free(m->fns);
    free(m->statics);
    free(m->iface_refs);
    free(m);
}

const char *nc_nir_binop_name(nc_nir_binop op)
{
    static const char *const names[] = {
        "add", "sub", "mul", "div", "rem", "shl", "shr", "and", "or", "xor",
        "eq", "ne", "lt", "le", "gt", "ge",
    };
    return (unsigned)op < sizeof names / sizeof names[0] ? names[op] : "?";
}

const nc_type *nc_nir_place_base_type(const nc_nir_module *m, const nc_nir_fn *f, const nc_place *p)
{
    return p->base == NC_PLACE_LOCAL ? f->locals[p->id].type : m->statics[p->id].type;
}

/* ---- verification ---- */

static bool check_place(const nc_nir_module *m, const nc_nir_fn *f, const nc_place *p, char *why, size_t n)
{
    if (p->base == NC_PLACE_LOCAL ? p->id >= f->nlocals : p->id >= m->nstatics) {
        snprintf(why, n, "place refers to nonexistent %s %u", p->base == NC_PLACE_LOCAL ? "local" : "static", p->id);
        return false;
    }
    const nc_type *t = nc_nir_place_base_type(m, f, p);
    for (uint32_t i = 0; i < p->nprojs; i++) {
        const nc_proj *pr = &p->projs[i];
        const nc_type *next = NULL;
        if (pr->kind == NC_PROJ_FIELD) {
            if ((nc_ty_is_struct(t) || nc_ty_is_union(t)) && pr->field < t->agg->nfields) next = t->agg->fields[pr->field].type;
            else next = nc_ty_builtin_field(t, pr->field); /* slice, optional, result */
        } else if (pr->kind == NC_PROJ_DEREF) {
            if (nc_ty_is_addr(t) && !nc_ty_is_void(t->elem)) next = t->elem;
        } else if (nc_ty_is_array(t)) {
            bool ok_index = pr->index_is_const ? t->len_param || pr->index < t->len
                                               : pr->index_local < f->nlocals &&
                                                     f->locals[pr->index_local].type == nc_ty_prim(NC_PRIM_USIZE);
            if (ok_index) next = t->elem;
        }
        if (!next || next != pr->type) {
            snprintf(why, n, "invalid projection %u of a place of type %s", i, nc_type_name(t));
            return false;
        }
        t = next;
    }
    if (t != p->type) {
        snprintf(why, n, "place type %s differs from its projected type %s", nc_type_name(p->type), nc_type_name(t));
        return false;
    }
    return true;
}

static bool check_operand(const nc_nir_module *m, const nc_nir_fn *f, const nc_operand *o, char *why, size_t n)
{
    if (!o->type) {
        snprintf(why, n, "operand without a type");
        return false;
    }
    if (o->kind == NC_OP_COPY) {
        if (!check_place(m, f, &o->place, why, n)) return false;
        if (o->place.type != o->type) {
            snprintf(why, n, "operand type %s differs from its place's type %s", nc_type_name(o->type),
                     nc_type_name(o->place.type));
            return false;
        }
    } else if (o->kind == NC_OP_CONST && o->cval.kind == NC_CV_NONE) {
        snprintf(why, n, "constant operand without a value");
        return false;
    } else if (o->kind == NC_OP_FNADDR && (!o->fn || !nc_ty_is_fn(o->type))) {
        snprintf(why, n, "function address without a function or of non-function type");
        return false;
    }
    if (nc_ty_is_untyped(o->type) || nc_ty_is_error(o->type)) {
        snprintf(why, n, "operand of type %s reached NIR", nc_type_name(o->type));
        return false;
    }
    return true;
}

static bool check_rvalue(const nc_nir_module *m, const nc_nir_fn *f, const nc_nir_stmt *st, char *why, size_t n)
{
    const nc_rvalue *rv = &st->rv;
    const nc_type *dt = st->dest.type;
    if (st->kind == NC_ST_CHECKED)
        return check_operand(m, f, &rv->a, why, n) && check_operand(m, f, &rv->b, why, n);
    switch (rv->kind) {
    case NC_RV_USE:
        if (!check_operand(m, f, &rv->a, why, n)) return false;
        if (rv->a.type != dt) {
            snprintf(why, n, "assignment of %s to a place of type %s", nc_type_name(rv->a.type), nc_type_name(dt));
            return false;
        }
        return true;
    case NC_RV_BINARY: return check_operand(m, f, &rv->a, why, n) && check_operand(m, f, &rv->b, why, n);
    case NC_RV_ADDR:
        if (!check_operand(m, f, &rv->a, why, n)) return false;
        if (rv->a.kind != NC_OP_COPY || !nc_ty_is_addr(dt) || dt->elem != rv->a.type) {
            snprintf(why, n, "malformed address-of producing %s", nc_type_name(dt));
            return false;
        }
        return true;
    case NC_RV_PTR_OFFSET:
    case NC_RV_PTR_DIFF: {
        if (!check_operand(m, f, &rv->a, why, n) || !check_operand(m, f, &rv->b, why, n)) return false;
        bool ok = nc_ty_is_ptr(rv->a.type);
        if (rv->kind == NC_RV_PTR_OFFSET)
            ok = ok && dt == rv->a.type &&
                 (rv->b.type == nc_ty_prim(NC_PRIM_ISIZE) || rv->b.type == nc_ty_prim(NC_PRIM_USIZE));
        else
            ok = ok && rv->b.type == rv->a.type && dt == nc_ty_prim(NC_PRIM_ISIZE);
        if (!ok) {
            snprintf(why, n, "malformed pointer arithmetic producing %s", nc_type_name(dt));
            return false;
        }
        return true;
    }
    case NC_RV_UNARY:
    case NC_RV_CAST: return check_operand(m, f, &rv->a, why, n);
    case NC_RV_PAYLOAD:
        if (!check_operand(m, f, &rv->a, why, n)) return false;
        if (rv->a.kind != NC_OP_COPY || rv->a.place.base != NC_PLACE_LOCAL || rv->a.place.nprojs ||
            !(nc_ty_is_optional(rv->a.type) || nc_ty_is_result(rv->a.type)) || rv->union_field >= nc_ty_builtin_nfields(rv->a.type) ||
            nc_ty_builtin_field(rv->a.type, rv->union_field) != dt) {
            snprintf(why, n, "malformed payload of %s", nc_type_name(rv->a.type));
            return false;
        }
        return true;
    case NC_RV_AGGREGATE: {
        bool slice = nc_ty_builtin_nfields(dt) != 0; /* slice, optional, result */
        uint32_t expect = nc_ty_is_array(dt) ? (uint32_t)dt->len : nc_ty_is_struct(dt) ? dt->agg->nfields
                          : slice                                                    ? nc_ty_builtin_nfields(dt)
                                                                                     : 1;
        if ((!nc_ty_is_aggregate(dt) && !slice) || rv->nelems != expect ||
            (nc_ty_is_union(dt) && rv->union_field >= dt->agg->nfields)) {
            snprintf(why, n, "malformed aggregate of type %s", nc_type_name(dt));
            return false;
        }
        for (uint32_t i = 0; i < rv->nelems; i++) {
            if (!check_operand(m, f, &rv->elems[i], why, n)) return false;
            const nc_type *mt = nc_ty_is_array(dt)   ? dt->elem
                                : slice              ? nc_ty_builtin_field(dt, i)
                                : nc_ty_is_union(dt) ? dt->agg->fields[rv->union_field].type
                                                     : dt->agg->fields[i].type;
            /* slice<T> { T[N]& or T*, len }: the reference keeps its loan (D-057) */
            if (nc_ty_is_slice(dt) && i == 0 && nc_ty_is_ref(rv->elems[i].type) && nc_ty_is_array(rv->elems[i].type->elem) &&
                rv->elems[i].type->elem->elem == dt->elem && (dt->pointee_const || !rv->elems[i].type->pointee_const))
                continue;
            if (rv->elems[i].type != mt) {
                snprintf(why, n, "aggregate member %u of %s has type %s", i, nc_type_name(dt), nc_type_name(rv->elems[i].type));
                return false;
            }
        }
        return true;
    }
    }
    return false;
}

static bool check_block_id(const nc_nir_fn *f, nc_block_id b, char *why, size_t n)
{
    if (b < f->nblocks) return true;
    snprintf(why, n, "branch to nonexistent block bb%u", b);
    return false;
}

bool nc_nir_verify(const nc_nir_module *m, char *why, size_t n)
{
    for (uint32_t i = 0; i < m->nfns; i++) {
        const nc_nir_fn *f = m->fns[i];
        if (f->is_import) {
            if (f->nblocks) {
                snprintf(why, n, "an imported function has blocks");
                return false;
            }
            continue;
        }
        if (f->nblocks == 0) {
            snprintf(why, n, "function without blocks");
            return false;
        }
        for (uint32_t b = 0; b < f->nblocks; b++) {
            const nc_nir_block *blk = &f->blocks[b];
            for (uint32_t s = 0; s < blk->nstmts; s++) {
                const nc_nir_stmt *st = &blk->stmts[s];
                if (st->kind == NC_ST_ASM) {
                    for (uint32_t k = 0; k < st->asm_->nouts; k++)
                        if (!check_place(m, f, &st->asm_->outs[k], why, n)) return false;
                    for (uint32_t k = 0; k < st->asm_->nins; k++)
                        if (!check_operand(m, f, &st->asm_->ins[k], why, n)) return false;
                    continue;
                }
                if (!check_place(m, f, &st->dest, why, n)) return false;
                if (st->kind == NC_ST_DROP) continue;
                if (st->dest.base == NC_PLACE_STATIC && m->statics[st->dest.id].is_const) {
                    snprintf(why, n, "bb%u: assignment to an immutable static", b);
                    return false;
                }
                if (!check_rvalue(m, f, st, why, n)) return false;
                if (st->kind == NC_ST_CHECKED && (st->flag >= f->nlocals || !nc_ty_is_bool(f->locals[st->flag].type))) {
                    snprintf(why, n, "bb%u: checked operation without a bool flag", b);
                    return false;
                }
            }
            const nc_terminator *t = &blk->term;
            switch (t->kind) {
            case NC_TERM_NONE:
                snprintf(why, n, "bb%u has no terminator", b);
                return false;
            case NC_TERM_GOTO:
                if (!check_block_id(f, t->target, why, n)) return false;
                break;
            case NC_TERM_BRANCH:
            case NC_TERM_ASSERT:
                if (!check_operand(m, f, &t->cond, why, n)) return false;
                if (!nc_ty_is_bool(t->cond.type)) {
                    snprintf(why, n, "bb%u: condition is not bool", b);
                    return false;
                }
                if (!check_block_id(f, t->target, why, n)) return false;
                if (t->kind == NC_TERM_BRANCH && !check_block_id(f, t->other, why, n)) return false;
                break;
            case NC_TERM_RETURN:
                if (t->has_value != !nc_ty_is_void(f->ret)) {
                    snprintf(why, n, "bb%u: return value does not match the function type", b);
                    return false;
                }
                if (t->has_value && !check_operand(m, f, &t->value, why, n)) return false;
                break;
            case NC_TERM_CALL:
                if (!check_block_id(f, t->target, why, n)) return false;
                if (!t->callee) { /* through a function pointer */
                    if (!check_operand(m, f, &t->fnptr, why, n)) return false;
                    const nc_type *ft = t->fnptr.type;
                    if (!nc_ty_is_fn(ft) || (ft->fn_variadic ? t->nargs < ft->nparams : t->nargs != ft->nparams)) {
                        snprintf(why, n, "bb%u: indirect call with a wrong argument count", b);
                        return false;
                    }
                    for (uint32_t a = 0; a < t->nargs; a++) {
                        if (!check_operand(m, f, &t->args[a], why, n)) return false;
                        if (a < ft->nparams && t->args[a].type != ft->params[a]) {
                            snprintf(why, n, "bb%u: argument %u has the wrong type", b, a);
                            return false;
                        }
                    }
                    break;
                }
                if (t->callee->info->variadic ? t->nargs < t->callee->nparams : t->nargs != t->callee->nparams) {
                    snprintf(why, n, "bb%u: call with a wrong argument count", b);
                    return false;
                }
                for (uint32_t a = 0; a < t->nargs; a++) {
                    if (!check_operand(m, f, &t->args[a], why, n)) return false;
                    /* a call between generic bodies passes the caller's parameter types (D-061) */
                    if (a < t->callee->nparams && t->args[a].type != t->callee->info->params[a] &&
                        !t->callee->info->is_generic) {
                        snprintf(why, n, "bb%u: argument %u has the wrong type", b, a);
                        return false;
                    }
                }
                break;
            case NC_TERM_SWITCH:
                if (!check_operand(m, f, &t->cond, why, n)) return false;
                if (!check_block_id(f, t->other, why, n)) return false;
                for (uint32_t c = 0; c < t->ncases; c++)
                    if (!check_block_id(f, t->case_targets[c], why, n)) return false;
                break;
            case NC_TERM_UNREACHABLE:
                break;
            }
        }
    }
    return true;
}

/* ---- dump ---- */

/* The module and function being dumped, for the names of statics and fields. */
static const nc_nir_module *dump_module;
static const nc_nir_fn *dump_fn;

static void place(nc_session *s, FILE *out, const nc_place *p)
{
    if (p->base == NC_PLACE_LOCAL) fprintf(out, "_%u", p->id);
    else fprintf(out, "@%s", nc_sym_str(&s->strtab, dump_module->statics[p->id].name));
    for (uint32_t i = 0; i < p->nprojs; i++) {
        const nc_proj *pr = &p->projs[i];
        const nc_type *parent = i ? p->projs[i - 1].type : nc_nir_place_base_type(dump_module, dump_fn, p);
        if (pr->kind == NC_PROJ_FIELD && nc_ty_builtin_nfields(parent)) {
            static const char *const names[3][3] = {{".ptr", ".len", ""}, {".value", ".present", ""}, {".ok", ".err", ".is_err"}};
            fputs(names[nc_ty_is_slice(parent) ? 0 : nc_ty_is_optional(parent) ? 1 : 2][pr->field], out);
        } else if (pr->kind == NC_PROJ_FIELD) {
            fprintf(out, ".%s", nc_sym_str(&s->strtab, parent->agg->fields[pr->field].name));
        } else if (pr->kind == NC_PROJ_DEREF) {
            fputs(".*", out);
        } else if (pr->index_is_const) {
            fprintf(out, "[%" PRIu64 "]", pr->index);
        } else {
            fprintf(out, "[_%u]", pr->index_local);
        }
    }
}

static void cval(FILE *out, nc_cval v, const nc_type *t)
{
    switch (v.kind) {
    case NC_CV_INT: {
        char digits[40];
        fprintf(out, "const %s%s%s", v.neg ? "-" : "", nc_u128_str(v.mag, digits), nc_type_name(t));
        break;
    }
    case NC_CV_FLOAT: fprintf(out, "const %.17g%s", v.f, nc_type_name(t)); break;
    case NC_CV_BOOL: fprintf(out, "const %s", v.b ? "true" : "false"); break;
    default: fputs("const ?", out); break;
    }
}

static void operand(nc_session *s, FILE *out, const nc_operand *o)
{
    switch (o->kind) {
    case NC_OP_COPY: place(s, out, &o->place); return;
    case NC_OP_ZERO: fprintf(out, "zeroed %s", nc_type_name(o->type)); return;
    case NC_OP_UNDEF: fprintf(out, "uninit %s", nc_type_name(o->type)); return;
    case NC_OP_CSTRING: {
        fputs("c\"", out);
        const char *str = nc_sym_str(&s->strtab, o->str);
        for (uint32_t i = 0; i < nc_sym_len(&s->strtab, o->str); i++) {
            unsigned char ch = (unsigned char)str[i];
            if (ch >= 0x20 && ch < 0x7f && ch != '"' && ch != '\\') fputc(ch, out);
            else fprintf(out, "\\x%02x", ch);
        }
        fputc('"', out);
        return;
    }
    case NC_OP_CONST: cval(out, o->cval, o->type); return;
    case NC_OP_FNADDR:
        fprintf(out, "fn %s%s%s", o->fn->owner ? o->fn->owner : "", o->fn->owner ? "." : "",
                nc_sym_str(&s->strtab, o->fn->name));
        return;
    }
}

static const char *cast_name(nc_cast_kind k)
{
    switch (k) {
    case NC_CAST_INT_RESIZE: return "int_resize";
    case NC_CAST_INT_TO_FLOAT: return "int_to_float";
    case NC_CAST_FLOAT_TO_INT: return "float_to_int";
    case NC_CAST_FLOAT_RESIZE: return "float_resize";
    case NC_CAST_BOOL_TO_INT: return "bool_to_int";
    case NC_CAST_NOP: return "nop";
    case NC_CAST_PTR_TO_INT: return "ptr_to_int";
    case NC_CAST_INT_TO_PTR: return "int_to_ptr";
    case NC_CAST_BITCAST: return "bitcast";
    }
    return "?";
}

static void rvalue(nc_session *s, FILE *out, const nc_rvalue *rv, const nc_type *dest_type)
{
    switch (rv->kind) {
    case NC_RV_USE: operand(s, out, &rv->a); break;
    case NC_RV_BINARY:
        fprintf(out, "%s(", nc_nir_binop_name(rv->binop));
        operand(s, out, &rv->a);
        fputs(", ", out);
        operand(s, out, &rv->b);
        fputc(')', out);
        break;
    case NC_RV_UNARY:
        fputs(rv->unop == NC_NU_NEG_FLOAT ? "fneg(" : rv->unop == NC_NU_NOT ? "not(" : "bitnot(", out);
        operand(s, out, &rv->a);
        fputc(')', out);
        break;
    case NC_RV_CAST:
        fprintf(out, "%s(", cast_name(rv->cast));
        operand(s, out, &rv->a);
        fprintf(out, " as %s)", nc_type_name(dest_type));
        break;
    case NC_RV_PAYLOAD:
        fputs("payload(", out);
        operand(s, out, &rv->a);
        fprintf(out, ", %u)", rv->union_field);
        break;
    case NC_RV_ADDR:
        fputs("addr(", out);
        operand(s, out, &rv->a);
        fputc(')', out);
        break;
    case NC_RV_PTR_OFFSET:
    case NC_RV_PTR_DIFF:
        fputs(rv->kind == NC_RV_PTR_DIFF ? "ptr_diff(" : rv->binop == NC_NB_ADD ? "ptr_add(" : "ptr_sub(", out);
        operand(s, out, &rv->a);
        fputs(", ", out);
        operand(s, out, &rv->b);
        fputc(')', out);
        break;
    case NC_RV_AGGREGATE:
        fprintf(out, "%s {", nc_type_name(dest_type));
        if (nc_ty_is_union(dest_type))
            fprintf(out, " .%s =", nc_sym_str(&s->strtab, dest_type->agg->fields[rv->union_field].name));
        for (uint32_t i = 0; i < rv->nelems; i++) {
            fputs(i ? ", " : " ", out);
            operand(s, out, &rv->elems[i]);
        }
        fputs(" }", out);
        break;
    }
}

void nc_nir_dump(nc_session *s, const nc_nir_module *m, FILE *out)
{
    fputs("module ", out);
    for (uint32_t i = 0; i < m->name.count; i++)
        fprintf(out, "%s%s", i ? "." : "", nc_sym_str(&s->strtab, m->name.parts[i]));
    fputc('\n', out);
    dump_module = m;
    for (uint32_t i = 0; i < m->nstatics; i++) {
        const nc_nir_static *st = &m->statics[i];
        if (st->is_import) {
            fprintf(out, "\nextern \"C\" static %s%s: %s; // symbol %s\n", st->is_const ? "const " : "",
                    nc_sym_str(&s->strtab, st->name), nc_type_name(st->type), nc_sym_str(&s->strtab, st->symbol));
            continue;
        }
        fprintf(out, "\nstatic %s%s%s: %s\n", st->is_public ? "public " : "", st->is_const ? "const " : "",
                nc_sym_str(&s->strtab, st->name), nc_type_name(st->type));
    }
    for (uint32_t i = 0; i < m->nfns; i++) {
        const nc_nir_fn *f = m->fns[i];
        dump_fn = f;
        if (f->is_import) {
            fprintf(out, "\nextern \"C\" fn %s(", nc_sym_str(&s->strtab, f->name));
            for (uint32_t p = 0; p < f->nparams; p++) fprintf(out, "%s%s", p ? ", " : "", nc_type_name(f->info->params[p]));
            fprintf(out, "%s) -> %s; // symbol %s\n", f->info->variadic ? ", ..." : "", nc_type_name(f->ret),
                    nc_sym_str(&s->strtab, f->info->symbol));
            continue;
        }
        fprintf(out, "\nfn %s%s%s%s%s(", f->is_c ? "extern \"C\" " : "", f->is_public ? "public " : "",
                f->owner ? f->owner : "", f->owner ? "." : "", nc_sym_str(&s->strtab, f->name));
        for (uint32_t p = 0; p < f->nparams; p++)
            fprintf(out, "%s_%u: %s", p ? ", " : "", p, nc_type_name(f->locals[p].type));
        fprintf(out, ") -> %s {\n", nc_type_name(f->ret));
        for (uint32_t l = f->nparams; l < f->nlocals; l++) {
            fprintf(out, "    let _%u: %s;", l, nc_type_name(f->locals[l].type));
            if (f->locals[l].name) fprintf(out, " // %s", nc_sym_str(&s->strtab, f->locals[l].name));
            fputc('\n', out);
        }
        for (uint32_t b = 0; b < f->nblocks; b++) {
            const nc_nir_block *blk = &f->blocks[b];
            fprintf(out, "  bb%u:\n", b);
            for (uint32_t k = 0; k < blk->nstmts; k++) {
                const nc_nir_stmt *st = &blk->stmts[k];
                if (st->kind == NC_ST_ASM) {
                    const nc_nir_asm *a = st->asm_;
                    fputs("    asm ", out);
                    nc_print_escaped(out, a->tmpl, strlen(a->tmpl));
                    fputs(" (out", out);
                    for (uint32_t q = 0; q < a->nouts; q++) {
                        fprintf(out, " \"%s\" ", a->out_cons[q]);
                        place(s, out, &a->outs[q]);
                    }
                    fputs(") (in", out);
                    for (uint32_t q = 0; q < a->nins; q++) {
                        fprintf(out, " \"%s\" ", a->in_cons[q]);
                        operand(s, out, &a->ins[q]);
                    }
                    fputs(")\n", out);
                    continue;
                }
                if (st->kind == NC_ST_DROP) {
                    fputs("    drop ", out);
                    place(s, out, &st->dest);
                    fputc('\n', out);
                    continue;
                }
                if (st->kind == NC_ST_CHECKED) {
                    fputs("    (", out);
                    place(s, out, &st->dest);
                    fprintf(out, ", _%u) = checked_%s(", st->flag, nc_nir_binop_name(st->op));
                    operand(s, out, &st->rv.a);
                    fputs(", ", out);
                    operand(s, out, &st->rv.b);
                    fputs(")\n", out);
                } else {
                    fputs("    ", out);
                    place(s, out, &st->dest);
                    static const char *const at[] = {"", "atomic_load", "atomic_store", "atomic_rmw", "atomic_cas",
                                                     "fence", "compiler_fence"};
                    static const char *const ord[] = {"relaxed", "acquire", "release", "acq_rel", "seq_cst"};
                    static const char *const rmw[] = {"xchg", "add", "sub", "and", "or", "xor"};
                    if (st->atomic) {
                        fprintf(out, " = %s", at[st->atomic]);
                        if (st->atomic == NC_AT_RMW) fprintf(out, ".%s", rmw[st->rmw]);
                        fprintf(out, "[%s", ord[st->order]);
                        if (st->atomic == NC_AT_CAS) fprintf(out, ", %s", ord[st->order2]);
                        fputs("] ", out);
                        if (st->atomic == NC_AT_CAS) {
                            operand(s, out, &st->rv.a);
                            fputs(", ", out);
                            operand(s, out, &st->rv.b);
                            fputs(", ", out);
                            operand(s, out, &st->rv.elems[0]);
                        } else if (st->atomic < NC_AT_FENCE) {
                            rvalue(s, out, &st->rv, st->dest.type);
                        }
                        fputc('\n', out);
                        continue;
                    }
                    fputs(st->is_volatile ? " = volatile " : " = ", out);
                    rvalue(s, out, &st->rv, st->dest.type);
                    fputc('\n', out);
                }
            }
            const nc_terminator *t = &blk->term;
            fputs("    ", out);
            switch (t->kind) {
            case NC_TERM_NONE: fputs("<unterminated>", out); break;
            case NC_TERM_GOTO: fprintf(out, "goto bb%u", t->target); break;
            case NC_TERM_BRANCH:
                fputs("branch ", out);
                operand(s, out, &t->cond);
                fprintf(out, " -> bb%u, bb%u", t->target, t->other);
                break;
            case NC_TERM_RETURN:
                fputs("return", out);
                if (t->has_value) {
                    fputc(' ', out);
                    operand(s, out, &t->value);
                }
                break;
            case NC_TERM_CALL:
                if (t->dest != UINT32_MAX) fprintf(out, "_%u = ", t->dest);
                if (t->callee) {
                    fprintf(out, "call %s%s%s(", t->callee->owner ? t->callee->owner : "", t->callee->owner ? "." : "",
                            nc_sym_str(&s->strtab, t->callee->name));
                } else {
                    fputs("call (", out);
                    operand(s, out, &t->fnptr);
                    fputs(")(", out);
                }
                for (uint32_t a = 0; a < t->nargs; a++) {
                    if (a) fputs(", ", out);
                    operand(s, out, &t->args[a]);
                }
                fprintf(out, ") -> bb%u", t->target);
                break;
            case NC_TERM_ASSERT:
                fputs("assert ", out);
                if (!t->expected) fputc('!', out);
                operand(s, out, &t->cond);
                fprintf(out, ", \"%s\" -> bb%u", t->message, t->target);
                break;
            case NC_TERM_SWITCH:
                fputs("switch ", out);
                operand(s, out, &t->cond);
                fputs(" [", out);
                for (uint32_t c = 0; c < t->ncases; c++) {
                    if (c) fputs(", ", out);
                    cval(out, t->case_values[c], t->cond.type);
                    fprintf(out, " -> bb%u", t->case_targets[c]);
                }
                fprintf(out, "] otherwise bb%u", t->other);
                break;
            case NC_TERM_UNREACHABLE: fputs("unreachable", out); break;
            }
            fputc('\n', out);
        }
        fputs("}\n", out);
    }
}
