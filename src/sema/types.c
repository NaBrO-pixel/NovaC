#include "sema/types.h"

#include <stdio.h>
#include <string.h>

static const nc_type prims[NC_PRIM_COUNT] = {
#define P(x, n) {.kind = NC_TY_PRIM, .prim = x, .name = n}
    P(NC_PRIM_I8, "i8"), P(NC_PRIM_I16, "i16"), P(NC_PRIM_I32, "i32"), P(NC_PRIM_I64, "i64"),
    P(NC_PRIM_I128, "i128"), P(NC_PRIM_ISIZE, "isize"), P(NC_PRIM_U8, "u8"), P(NC_PRIM_U16, "u16"),
    P(NC_PRIM_U32, "u32"), P(NC_PRIM_U64, "u64"), P(NC_PRIM_U128, "u128"), P(NC_PRIM_USIZE, "usize"), P(NC_PRIM_F32, "f32"), P(NC_PRIM_F64, "f64"),
    P(NC_PRIM_BOOL, "bool"), P(NC_PRIM_VOID, "void"),
#undef P
};
static const nc_type untyped_int = {.kind = NC_TY_UNTYPED_INT, .prim = NC_PRIM_VOID, .name = "{integer}"};
static const nc_type untyped_float = {.kind = NC_TY_UNTYPED_FLOAT, .prim = NC_PRIM_VOID, .name = "{float}"};
static const nc_type null_type = {.kind = NC_TY_NULL, .prim = NC_PRIM_VOID, .name = "null"};
static const nc_type error_type = {.kind = NC_TY_ERROR, .prim = NC_PRIM_VOID, .name = "{error}"};

const nc_type *nc_ty_prim(nc_prim p) { return &prims[p]; }
const nc_type *nc_ty_untyped_int(void) { return &untyped_int; }
const nc_type *nc_ty_untyped_float(void) { return &untyped_float; }
const nc_type *nc_ty_error(void) { return &error_type; }
const nc_type *nc_ty_null(void) { return &null_type; }

/* ---- interning (the list hangs off the session; nodes live in its arena) ---- */

static nc_type *new_type(nc_session *s, nc_type_kind kind)
{
    nc_type *t = nc_arena_alloc(&s->arena, sizeof *t);
    t->kind = kind;
    return t;
}

static const char *format_name(nc_session *s, const char *fmt, const char *a, uint64_t n)
{
    char buf[512];
    snprintf(buf, sizeof buf, fmt, a, (unsigned long long)n);
    return nc_arena_strndup(&s->arena, buf, strlen(buf));
}

const nc_type *nc_ty_ptr(nc_session *s, const nc_type *pointee, bool pointee_const)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_PTR && t->elem == pointee && t->pointee_const == pointee_const) return t;
    nc_type *t = new_type(s, NC_TY_PTR);
    t->elem = pointee;
    t->pointee_const = pointee_const;
    t->name = format_name(s, pointee_const ? "const %s*" : "%s*", nc_type_name(pointee), 0);
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_fn(nc_session *s, const nc_type *ret, const nc_type *const *params, uint32_t nparams, bool c_conv)
{
    return nc_ty_fn_ex(s, ret, params, nparams, c_conv, false, false);
}

const nc_type *nc_ty_fn_ex(nc_session *s, const nc_type *ret, const nc_type *const *params, uint32_t nparams, bool c_conv,
                           bool is_unsafe, bool variadic)
{
    if (c_conv) is_unsafe = false;
    for (const nc_type *t = s->types; t; t = t->next) {
        if (t->kind != NC_TY_FN || t->elem != ret || t->nparams != nparams || t->c_conv != c_conv ||
            t->fn_unsafe != is_unsafe || t->fn_variadic != variadic)
            continue;
        bool same = true;
        for (uint32_t i = 0; i < nparams && same; i++) same = t->params[i] == params[i];
        if (same) return t;
    }
    nc_type *t = new_type(s, NC_TY_FN);
    t->elem = ret;
    t->nparams = nparams;
    t->c_conv = c_conv;
    t->fn_unsafe = is_unsafe;
    t->fn_variadic = variadic;
    t->params = nparams ? nc_arena_memdup(&s->arena, params, nparams * sizeof *params) : NULL;
    char buf[1024];
    size_t n = (size_t)snprintf(buf, sizeof buf, "%s%s %sfn(", c_conv ? "@callconv(c) " : "", nc_type_name(ret),
                                is_unsafe ? "unsafe " : "");
    for (uint32_t i = 0; i < nparams && n < sizeof buf; i++)
        n += (size_t)snprintf(buf + n, sizeof buf - n, "%s%s", i ? ", " : "", nc_type_name(params[i]));
    if (variadic && n < sizeof buf) n += (size_t)snprintf(buf + n, sizeof buf - n, "%s...", nparams ? ", " : "");
    if (n < sizeof buf) snprintf(buf + n, sizeof buf - n, ")");
    t->name = nc_arena_strndup(&s->arena, buf, strlen(buf));
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_ref(nc_session *s, const nc_type *referent, bool shared)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_REF && t->elem == referent && t->pointee_const == shared) return t;
    nc_type *t = new_type(s, NC_TY_REF);
    t->elem = referent;
    t->pointee_const = shared;
    t->name = format_name(s, shared ? "const %s&" : "%s&", nc_type_name(referent), 0);
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_slice(nc_session *s, const nc_type *elem, bool shared)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_SLICE && t->elem == elem && t->pointee_const == shared) return t;
    nc_type *t = new_type(s, NC_TY_SLICE);
    t->elem = elem;
    t->pointee_const = shared;
    t->slice_ptr = nc_ty_ptr(s, elem, shared);
    if (shared && elem->kind == NC_TY_PRIM && elem->prim == NC_PRIM_U8) t->name = "str";
    else t->name = format_name(s, shared ? "slice<const %s>" : "slice<%s>", nc_type_name(elem), 0);
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_array(nc_session *s, const nc_type *elem, uint64_t len)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_ARRAY && t->elem == elem && t->len == len && !t->len_param) return t;
    nc_type *t = new_type(s, NC_TY_ARRAY);
    t->elem = elem;
    t->len = len;
    t->name = format_name(s, "%s[%llu]", nc_type_name(elem), len);
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_array_param(nc_session *s, const nc_type *elem, const nc_type *len_param)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_ARRAY && t->elem == elem && t->len_param == len_param) return t;
    nc_type *t = new_type(s, NC_TY_ARRAY);
    t->elem = elem;
    t->len_param = len_param;
    char buf[256];
    snprintf(buf, sizeof buf, "%s[%s]", nc_type_name(elem), nc_type_name(len_param));
    t->name = nc_arena_strndup(&s->arena, buf, strlen(buf));
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_value(nc_session *s, const nc_type *ty, nc_cval v)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_VALUE && t->elem == ty && t->cv.kind == v.kind && t->cv.neg == v.neg && t->cv.mag == v.mag &&
            t->cv.b == v.b)
            return t;
    nc_type *t = new_type(s, NC_TY_VALUE);
    t->elem = ty;
    t->cv = v;
    char buf[64];
    if (v.kind == NC_CV_BOOL) {
        snprintf(buf, sizeof buf, "%s", v.b ? "true" : "false");
    } else {
        char digits[48];
        snprintf(buf, sizeof buf, "%s%s", v.neg ? "-" : "", nc_u128_str(v.mag, digits));
    }
    t->name = nc_arena_strndup(&s->arena, buf, strlen(buf));
    t->next = s->types;
    s->types = t;
    return t;
}

bool nc_ty_is_const_param(const nc_type *t)
{
    return t && ((t->kind == NC_TY_PARAM && t->elem) || t->kind == NC_TY_VALUE);
}

nc_type *nc_ty_new_aggregate(nc_session *s, nc_aggregate *agg)
{
    nc_type *t = new_type(s, agg->is_union ? NC_TY_UNION : NC_TY_STRUCT);
    t->agg = agg;
    t->name = nc_sym_str(&s->strtab, agg->name);
    agg->type = t;
    return t;
}

nc_type *nc_ty_new_enum(nc_session *s, nc_enum_type *en)
{
    nc_type *t = new_type(s, NC_TY_ENUM);
    t->en = en;
    t->name = nc_sym_str(&s->strtab, en->name);
    en->type = t;
    return t;
}

/* ---- predicates ---- */

bool nc_ty_is_error(const nc_type *t) { return !t || t->kind == NC_TY_ERROR; }
bool nc_ty_is_untyped(const nc_type *t) { return t && (t->kind == NC_TY_UNTYPED_INT || t->kind == NC_TY_UNTYPED_FLOAT); }
bool nc_ty_is_integer(const nc_type *t) { return t && t->kind == NC_TY_PRIM && t->prim <= NC_PRIM_USIZE; }
bool nc_ty_is_signed(const nc_type *t) { return t && t->kind == NC_TY_PRIM && t->prim <= NC_PRIM_ISIZE; }
bool nc_ty_is_float(const nc_type *t)
{
    return t && t->kind == NC_TY_PRIM && (t->prim == NC_PRIM_F32 || t->prim == NC_PRIM_F64);
}
bool nc_ty_is_numeric(const nc_type *t) { return nc_ty_is_integer(t) || nc_ty_is_float(t); }
bool nc_ty_is_bool(const nc_type *t) { return t && t->kind == NC_TY_PRIM && t->prim == NC_PRIM_BOOL; }
bool nc_ty_is_void(const nc_type *t) { return t && t->kind == NC_TY_PRIM && t->prim == NC_PRIM_VOID; }
bool nc_ty_is_ptr(const nc_type *t) { return t && t->kind == NC_TY_PTR; }
bool nc_ty_is_null(const nc_type *t) { return t && t->kind == NC_TY_NULL; }
bool nc_ty_is_ref(const nc_type *t) { return t && t->kind == NC_TY_REF; }
bool nc_ty_is_addr(const nc_type *t) { return t && (t->kind == NC_TY_PTR || t->kind == NC_TY_REF); }
bool nc_ty_is_array(const nc_type *t) { return t && t->kind == NC_TY_ARRAY; }
bool nc_ty_is_slice(const nc_type *t) { return t && t->kind == NC_TY_SLICE; }

const nc_type *nc_ty_slice_field(const nc_type *t, uint32_t i)
{
    return i == 0 ? t->slice_ptr : i == 1 ? nc_ty_prim(NC_PRIM_USIZE) : NULL;
}

const nc_type *nc_ty_optional(nc_session *s, const nc_type *elem)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_OPTIONAL && t->elem == elem) return t;
    nc_type *t = new_type(s, NC_TY_OPTIONAL);
    t->elem = elem;
    t->name = format_name(s, "optional<%s>", nc_type_name(elem), 0);
    t->next = s->types;
    s->types = t;
    return t;
}

const nc_type *nc_ty_result(nc_session *s, const nc_type *ok, const nc_type *err)
{
    for (const nc_type *t = s->types; t; t = t->next)
        if (t->kind == NC_TY_RESULT && t->elem == ok && t->err == err) return t;
    nc_type *t = new_type(s, NC_TY_RESULT);
    t->elem = ok;
    t->err = err;
    char buf[512];
    snprintf(buf, sizeof buf, "result<%s, %s>", nc_type_name(ok), nc_type_name(err));
    t->name = nc_arena_strndup(&s->arena, buf, strlen(buf));
    t->next = s->types;
    s->types = t;
    return t;
}

bool nc_ty_is_optional(const nc_type *t) { return t && t->kind == NC_TY_OPTIONAL; }
bool nc_ty_is_result(const nc_type *t) { return t && t->kind == NC_TY_RESULT; }

bool nc_ty_opt_niche(const nc_type *t)
{
    return nc_ty_is_optional(t) && (t->elem->kind == NC_TY_REF || t->elem->kind == NC_TY_SLICE || t->elem->kind == NC_TY_FN);
}

uint32_t nc_ty_builtin_nfields(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_SLICE: return 2;
    case NC_TY_OPTIONAL: return nc_ty_opt_niche(t) ? 1 : 2;
    case NC_TY_RESULT: return 3;
    default: return 0;
    }
}

const nc_type *nc_ty_builtin_field(const nc_type *t, uint32_t i)
{
    if (i >= nc_ty_builtin_nfields(t)) return NULL;
    switch (t->kind) {
    case NC_TY_SLICE: return nc_ty_slice_field(t, i);
    case NC_TY_OPTIONAL: return i == 0 ? t->elem : nc_ty_prim(NC_PRIM_BOOL);
    case NC_TY_RESULT: return i == 0 ? t->elem : i == 1 ? t->err : nc_ty_prim(NC_PRIM_BOOL);
    default: return NULL;
    }
}

static uint64_t round_up(uint64_t n, uint64_t a) { return a ? (n + a - 1) / a * a : n; }

/* C layout of `struct { union { T ok; E err; } u; bool is_err; }`. */
static uint64_t result_align(const nc_type *t)
{
    uint64_t a = nc_ty_align(t->elem), b = nc_ty_align(t->err);
    return a > b ? a : b;
}

uint64_t nc_ty_tag_offset(const nc_type *t)
{
    if (nc_ty_is_optional(t)) return nc_ty_size(t->elem);
    uint64_t a = nc_ty_size(t->elem), b = nc_ty_size(t->err);
    return round_up(a > b ? a : b, result_align(t));
}
bool nc_ty_is_struct(const nc_type *t) { return t && t->kind == NC_TY_STRUCT; }
bool nc_ty_is_union(const nc_type *t) { return t && t->kind == NC_TY_UNION; }
bool nc_ty_is_enum(const nc_type *t) { return t && t->kind == NC_TY_ENUM; }
bool nc_ty_is_fn(const nc_type *t) { return t && t->kind == NC_TY_FN; }
bool nc_ty_is_aggregate(const nc_type *t)
{
    return t && (t->kind == NC_TY_STRUCT || t->kind == NC_TY_UNION || t->kind == NC_TY_ARRAY);
}

bool nc_ty_is_sized(const nc_type *t)
{
    if (!t || nc_ty_is_error(t) || nc_ty_is_untyped(t) || nc_ty_is_null(t) || nc_ty_is_void(t)) return false;
    if (t->kind == NC_TY_STRUCT || t->kind == NC_TY_UNION) return !t->agg->opaque && t->agg->state == NC_LAYOUT_DONE;
    return true;
}

const nc_type *nc_ty_repr(const nc_type *t)
{
    return t && t->kind == NC_TY_ENUM && t->en->underlying ? t->en->underlying : t;
}

unsigned nc_ty_bits(const nc_type *t)
{
    if (!nc_ty_is_integer(t)) return 0;
    switch (t->prim) {
    case NC_PRIM_I8: case NC_PRIM_U8: return 8;
    case NC_PRIM_I16: case NC_PRIM_U16: return 16;
    case NC_PRIM_I32: case NC_PRIM_U32: return 32;
    case NC_PRIM_I128: case NC_PRIM_U128: return 128;
    default: return 64;
    }
}

uint64_t nc_ty_size(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_PRIM:
        switch (t->prim) {
        case NC_PRIM_I8: case NC_PRIM_U8: case NC_PRIM_BOOL: return 1;
        case NC_PRIM_I16: case NC_PRIM_U16: return 2;
        case NC_PRIM_I32: case NC_PRIM_U32: case NC_PRIM_F32: return 4;
        case NC_PRIM_VOID: return 0;
        case NC_PRIM_I128: case NC_PRIM_U128: return 16; /* aligned to 16 on every target (NOVAC_ABI.md §3) */
        default: return 8;
        }
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_FN: return 8; /* every version-1 target is 64-bit (D-023) */
    case NC_TY_SLICE: return 16;
    case NC_TY_OPTIONAL:
        if (nc_ty_opt_niche(t)) return nc_ty_size(t->elem);
        return round_up(nc_ty_tag_offset(t) + 1, nc_ty_align(t->elem));
    case NC_TY_RESULT: return round_up(nc_ty_tag_offset(t) + 1, result_align(t));
    case NC_TY_ARRAY: return t->len * nc_ty_size(t->elem);
    case NC_TY_STRUCT: case NC_TY_UNION: return t->agg->size;
    case NC_TY_ENUM: return nc_ty_size(nc_ty_repr(t));
    default: return 0;
    }
}

uint64_t nc_ty_align(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_ARRAY: return nc_ty_align(t->elem);
    case NC_TY_SLICE: return 8;
    case NC_TY_OPTIONAL: return nc_ty_align(t->elem);
    case NC_TY_RESULT: return result_align(t);
    case NC_TY_STRUCT: case NC_TY_UNION: return t->agg->align;
    case NC_TY_ENUM: return nc_ty_align(nc_ty_repr(t));
    default: {
        uint64_t s = nc_ty_size(t);
        return s ? s : 1;
    }
    }
}

static bool is_size(const nc_type *t)
{
    return t->prim == NC_PRIM_ISIZE || t->prim == NC_PRIM_USIZE;
}

bool nc_ty_widens(const nc_type *from, const nc_type *to)
{
    if (from == to || from->kind != NC_TY_PRIM || to->kind != NC_TY_PRIM) return false;
    if (from->prim == NC_PRIM_F32 && to->prim == NC_PRIM_F64) return true;
    if (!nc_ty_is_integer(from) || !nc_ty_is_integer(to)) return false;
    unsigned fb = nc_ty_bits(from), tb = nc_ty_bits(to);
    bool fs = nc_ty_is_signed(from), ts = nc_ty_is_signed(to);
    if (is_size(from)) return false; /* isize/usize never widen implicitly */
    if (is_size(to)) return fb <= 32 && fs == ts; /* only types of at most 32 bits, same signedness */
    if (fs == ts) return tb > fb;
    return !fs && ts && tb > fb; /* unsigned -> wider signed */
}

bool nc_ty_is_copy(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_REF:
    case NC_TY_SLICE: return t->pointee_const; /* a shared reference or slice is Copy */
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return nc_ty_is_copy(t->elem);
    case NC_TY_RESULT: return nc_ty_is_copy(t->elem) && nc_ty_is_copy(t->err);
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (t->agg->destructor || t->agg->nocopy) return false;
        if (t->agg->generic && t->agg->generic->destructor) return false; /* impl<T> Name<T> { drop } (D-065) */
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (!nc_ty_is_copy(t->agg->fields[i].type)) return false;
        return true;
    case NC_TY_PARAM: return t->param_bounds & NC_PB_COPY;
    default: return true;
    }
}

nc_type *nc_ty_new_param(nc_session *s, const char *name)
{
    nc_type *t = nc_arena_alloc(&s->arena, sizeof *t);
    t->kind = NC_TY_PARAM;
    t->name = nc_arena_strndup(&s->arena, name, strlen(name));
    return t;
}

bool nc_ty_has_param(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_PARAM: return true;
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        for (uint32_t i = 0; t->agg->generic && i < t->agg->ntparams; i++)
            if (nc_ty_has_param(t->agg->targs[i])) return true;
        return false;
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_SLICE:
    case NC_TY_OPTIONAL: return nc_ty_has_param(t->elem);
    case NC_TY_ARRAY: return t->len_param || nc_ty_has_param(t->elem);
    case NC_TY_RESULT: return nc_ty_has_param(t->elem) || nc_ty_has_param(t->err);
    case NC_TY_FN:
        if (nc_ty_has_param(t->elem)) return true;
        for (uint32_t i = 0; i < t->nparams; i++)
            if (nc_ty_has_param(t->params[i])) return true;
        return false;
    default: return false;
    }
}

bool nc_ty_has_ref(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_REF:
    case NC_TY_SLICE: return true;
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return nc_ty_has_ref(t->elem);
    case NC_TY_RESULT: return nc_ty_has_ref(t->elem) || nc_ty_has_ref(t->err);
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        /* A type holding references declares lifetime parameters (E5023),
         * known before its fields are: an instance used as a type argument
         * may not be complete yet (D-077). */
        if (t->agg->has_refs) return true;
        if (t->agg->decl && t->agg->decl->kind != NC_D_TYPEDEF)
            for (uint32_t i = 0; i < t->agg->decl->u.agg.gen.n; i++)
                if (t->agg->decl->u.agg.gen.params[i].kind == NC_GP_LIFETIME) return true;
        return false;
    default: return false;
    }
}

bool nc_ty_is_interior(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return nc_ty_is_interior(t->elem);
    case NC_TY_RESULT: return nc_ty_is_interior(t->elem) || nc_ty_is_interior(t->err);
    case NC_TY_STRUCT:
    case NC_TY_UNION: return t->agg->interior;
    default: return false;
    }
}

/* Send/Sync (NOVAC_MEMORY_MODEL.md §8.2, D-071). Scalars, enums and
 * function pointers are both; raw pointers neither; a shared reference or
 * slice is Send and Sync iff its target is Sync; an exclusive one is Send
 * iff its target is Send and Sync iff it is Sync; containers follow their
 * elements; a struct or union follows its fields unless @unsafe_impl
 * asserts it. A type reached again while being computed (through a
 * reference) is assumed to have the property. */
static void agg_thread(nc_aggregate *a);

static bool thread_prop(const nc_type *t, bool sync)
{
    switch (t->kind) {
    case NC_TY_PTR: return false;
    case NC_TY_REF:
    case NC_TY_SLICE: {
        const nc_type *e = t->kind == NC_TY_SLICE ? t->slice_ptr->elem : t->elem;
        return t->pointee_const || sync ? nc_ty_is_sync(e) : nc_ty_is_send(e);
    }
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return thread_prop(t->elem, sync);
    case NC_TY_RESULT: return thread_prop(t->elem, sync) && thread_prop(t->err, sync);
    case NC_TY_STRUCT:
    case NC_TY_UNION:
        if (sync ? t->agg->unsafe_sync : t->agg->unsafe_send) return true;
        if (t->agg->thread_state & 1) return true; /* being computed: assume it */
        if (!(t->agg->thread_state & 2)) agg_thread(t->agg);
        return t->agg->thread_state & (sync ? 16 : 8);
    case NC_TY_PARAM: return t->param_bounds & (sync ? NC_PB_SYNC : NC_PB_SEND);
    default: return true;
    }
}

static void agg_thread(nc_aggregate *a)
{
    if (a->state != NC_LAYOUT_DONE) return; /* unknown fields: decided when complete */
    a->thread_state = 1;
    bool send = true, sync = true;
    for (uint32_t i = 0; i < a->nfields; i++) {
        send = send && thread_prop(a->fields[i].type, false);
        sync = sync && thread_prop(a->fields[i].type, true);
    }
    a->thread_state = (uint8_t)(2 | (send ? 8 : 0) | (sync ? 16 : 0));
}

bool nc_ty_is_send(const nc_type *t) { return thread_prop(t, false); }
bool nc_ty_is_sync(const nc_type *t) { return thread_prop(t, true); }

bool nc_ty_moves(const nc_type *t)
{
    return !nc_ty_is_ref(t) && !nc_ty_is_slice(t) && !nc_ty_is_copy(t); /* exclusive borrows are reborrowed */
}

bool nc_ty_needs_drop(const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_ARRAY:
    case NC_TY_OPTIONAL: return nc_ty_needs_drop(t->elem);
    case NC_TY_RESULT: return nc_ty_needs_drop(t->elem) || nc_ty_needs_drop(t->err); /* D-086 */
    case NC_TY_STRUCT:
        if (t->agg->destructor) return true;
        if (t->agg->generic && t->agg->generic->destructor) return true;
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (nc_ty_needs_drop(t->agg->fields[i].type)) return true;
        return false;
    default: return false; /* unions have Copy fields and no destructor */
    }
}

const char *nc_type_name(const nc_type *t)
{
    return t && t->name ? t->name : "{unknown}";
}

void nc_type_print(FILE *out, const nc_type *t)
{
    fputs(nc_type_name(t), out);
}
