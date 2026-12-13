/* Semantic types (NOVAC_TYPE_SYSTEM.md).
 *
 *   - primitives (static, shared);
 *   - pointers `T*` / `const T*` and arrays `T[N]`: structural, interned per
 *     session, so pointer equality is type equality;
 *   - structs, unions and enums: nominal, one type object per declaration,
 *     carrying their layout (NOVAC_ABI.md §4);
 *   - untyped integer / untyped float: literal constants until context fixes
 *     their type (NOVAC_TYPE_SYSTEM.md §5.1, §8);
 *   - error: assigned to erroneous expressions; compatible with everything,
 *     so one mistake produces one diagnostic. */
#ifndef NC_SEMA_TYPES_H
#define NC_SEMA_TYPES_H

#include "ast/ast.h"

typedef enum nc_type_kind {
    NC_TY_PRIM,
    NC_TY_PTR,
    NC_TY_REF,           /* `T&`, `const T&` (elem, pointee_const), interned like pointers */
    NC_TY_SLICE,         /* `slice<T>`, `slice<const T>` (elem, pointee_const): a pointer and a usize length */
    NC_TY_OPTIONAL,      /* `optional<T>` (elem): `none` or `some(v)` (D-058) */
    NC_TY_RESULT,        /* `result<T, E>` (elem = T, err = E): `ok(v)` or `err(e)` (D-058) */
    NC_TY_FN,            /* `R fn(P...)`: elem = R, params, c_conv; a non-null code address (D-049) */
    NC_TY_ARRAY,
    NC_TY_STRUCT,
    NC_TY_UNION,
    NC_TY_ENUM,
    NC_TY_UNTYPED_INT,
    NC_TY_UNTYPED_FLOAT,
    NC_TY_NULL,          /* `null` until context gives it a pointer type */
    NC_TY_PARAM,         /* a type parameter while its generic definition is checked (D-061); with elem, a constant one (D-083) */
    NC_TY_VALUE,         /* a constant generic argument (D-083): elem = its type, cv = its value; interned */
    NC_TY_ERROR,
} nc_type_kind;

typedef struct nc_aggregate nc_aggregate;
struct nc_iface;
typedef struct nc_enum_type nc_enum_type;

enum { NC_PB_COPY = 1, NC_PB_INTEGER = 2, NC_PB_SEND = 4, NC_PB_SYNC = 8, NC_PB_OWNED = 16, NC_PB_FORMAT = 32 }; /* nc_type.param_bounds */

struct nc_type {
    nc_type_kind kind;
    nc_prim prim;            /* PRIM */
    const nc_type *elem;     /* PTR: pointee; ARRAY: element */
    bool pointee_const;      /* PTR: `const T*` */
    uint64_t len;            /* ARRAY */
    nc_aggregate *agg;       /* STRUCT, UNION */
    nc_enum_type *en;        /* ENUM */
    const char *name;        /* display name ("const u8*", "i32[4]", "Point") */
    const nc_type *next;     /* interning list */
    const nc_type *const *params; /* FN */
    uint32_t nparams;             /* FN */
    bool c_conv;                  /* FN: `@callconv(c)` */
    bool fn_unsafe;               /* FN: `R unsafe fn(P...)`, calls need `unsafe` (D-088); never with c_conv */
    bool fn_variadic;             /* FN: `@callconv(c) R fn(P, ...)` (D-088) */
    const nc_type *slice_ptr;     /* SLICE: the type of field 0, `T*` or `const T*` */
    const nc_type *err;           /* RESULT: E */
    struct nc_iface *const *bounds; /* PARAM: its interface bounds */
    uint32_t nbounds;               /* PARAM */
    uint8_t param_bounds;           /* PARAM: NC_PB_COPY (Copy or Integer), NC_PB_INTEGER (D-069) */
    nc_cval cv;                     /* VALUE */
    const nc_type *len_param;       /* ARRAY: `T[N]` with N a constant parameter (len 0), D-083 */
};

typedef struct nc_field {
    nc_sym name;
    const nc_type *type;
    uint64_t offset;
    bool is_public;
    nc_span span;
} nc_field;

/* Layout state: an aggregate's fields are resolved on first use; reaching
 * an aggregate that is still being resolved means it contains itself by
 * value (E4080). */
typedef enum nc_layout_state { NC_LAYOUT_NONE, NC_LAYOUT_BUSY, NC_LAYOUT_DONE, NC_LAYOUT_FAILED } nc_layout_state;

struct nc_aggregate {
    nc_sym name;
    nc_span span;
    nc_decl *decl;
    bool is_union;
    bool opaque;     /* `struct Name;`: no fields, no size */
    bool packed;     /* @packed */
    bool nocopy;     /* @nocopy: moves even if every field is Copy (D-014) */
    bool drop_done;  /* instance: its generic impl's destructor instantiated (D-065) */
    uint32_t nlifetimes; /* lifetime parameters (D-055) */
    bool has_refs;   /* a field holds a reference (D-055) */
    bool interior;   /* interior-mutable: core.sync's atomic types, or holds one by value (D-070) */
    bool lock_wrapper; /* std.sync.mutex<T> or core.sync.spin_mutex<T>: `{}` with the caller's view of T (D-078) */
    bool sync_prim;  /* one of core.sync's atomic types or spin_lock itself (D-070) */
    bool unsafe_send, unsafe_sync; /* @unsafe_impl(Send) / (Sync): asserted, not inferred (D-071) */
    uint8_t thread_state;          /* nc_ty_is_send/sync memo: 1 computing, 2 known, 8 Send, 16 Sync */
    struct nc_fn_info *destructor; /* `void drop(Self& self)` in an impl block, or NULL */
    nc_field *fields;
    uint32_t nfields;
    uint64_t size, align;
    nc_layout_state state;
    nc_type *type;
    /* Generic structs and unions (D-062). The generic one is not a type by
     * itself: `Pair<A, B>` names an instance, a copy of its declaration
     * completed with the type arguments. */
    bool is_generic;
    uint32_t ntparams;
    nc_sym *tnames;
    const nc_type **targs;        /* generic: NC_TY_PARAM types (with bounds); instance: the arguments */
    nc_decl *pristine;            /* generic: the declaration as parsed */
    struct { nc_aggregate **data; size_t len, cap; } instances; /* generic */
    nc_aggregate *generic;        /* instance: the generic one */
    nc_span inst_site;            /* instance: where it was first named, for notes */
    void *home;                   /* the module that declares it (struct nc_sema *, D-063) */
};

typedef struct nc_enumerator {
    nc_sym name;
    nc_cval value;   /* INT */
    nc_span span;
} nc_enumerator;

struct nc_enum_type {
    nc_sym name;
    nc_span span;
    nc_decl *decl;
    const nc_type *underlying;
    nc_enumerator *items;
    uint32_t nitems;
    nc_layout_state state;
    nc_type *type;
    void *home;      /* the module that declares it (struct nc_sema *), for type codes */
};

const nc_type *nc_ty_prim(nc_prim p);
/* `R fn(P...)`, with `@callconv(c)` when c_conv (interned; params copied). */
const nc_type *nc_ty_fn(nc_session *s, const nc_type *ret, const nc_type *const *params, uint32_t nparams, bool c_conv);
/* With the unsafe and variadic flags (D-088); a C function type is never
 * marked unsafe: calls through it need `unsafe` anyway. */
const nc_type *nc_ty_fn_ex(nc_session *s, const nc_type *ret, const nc_type *const *params, uint32_t nparams, bool c_conv,
                           bool is_unsafe, bool variadic);
const nc_type *nc_ty_untyped_int(void);
const nc_type *nc_ty_untyped_float(void);
const nc_type *nc_ty_error(void);
const nc_type *nc_ty_null(void);

/* Interned compound types (allocated in the session arena). */
const nc_type *nc_ty_ptr(nc_session *s, const nc_type *pointee, bool pointee_const);
const nc_type *nc_ty_ref(nc_session *s, const nc_type *referent, bool shared);
const nc_type *nc_ty_array(nc_session *s, const nc_type *elem, uint64_t len);
/* `T[N]` in a generic definition, N a constant parameter (D-083). */
const nc_type *nc_ty_array_param(nc_session *s, const nc_type *elem, const nc_type *len_param);
/* A constant generic argument of type ty (D-083). */
const nc_type *nc_ty_value(nc_session *s, const nc_type *ty, nc_cval v);
/* A constant generic parameter (PARAM with elem) or argument (VALUE). */
bool nc_ty_is_const_param(const nc_type *t);
/* `slice<T>` / `slice<const T>`; `str` is slice<const u8>. */
const nc_type *nc_ty_slice(nc_session *s, const nc_type *elem, bool shared);
bool nc_ty_is_slice(const nc_type *t);
/* A slice's fields in NIR places: 0 the pointer (`slice_ptr`), 1 the length (usize). */
const nc_type *nc_ty_slice_field(const nc_type *t, uint32_t i);

/* optional<T> and result<T, E> (D-058). In NIR places an optional has
 * field 0, the value, and unless it uses the niche, field 1, `present`; a
 * result has field 0 the ok value, 1 the error (both at offset 0) and 2
 * `is_err`. The niche: an optional reference, slice or function pointer
 * is the value alone, and `none` is null. */
const nc_type *nc_ty_optional(nc_session *s, const nc_type *elem);
const nc_type *nc_ty_result(nc_session *s, const nc_type *ok, const nc_type *err);
bool nc_ty_is_optional(const nc_type *t);
bool nc_ty_is_result(const nc_type *t);
bool nc_ty_opt_niche(const nc_type *t);
uint32_t nc_ty_builtin_nfields(const nc_type *t);
/* Field i of a slice, optional or result in NIR places, or NULL. */
const nc_type *nc_ty_builtin_field(const nc_type *t, uint32_t i);
/* Byte offset of a result's `is_err`, or an optional's `present`. */
uint64_t nc_ty_tag_offset(const nc_type *t);
/* A new nominal type for a struct, union or enum declaration. */
nc_type *nc_ty_new_aggregate(nc_session *s, nc_aggregate *agg);
nc_type *nc_ty_new_enum(nc_session *s, nc_enum_type *en);
/* A new type parameter named `name` (D-061); bounds are set by the caller. */
nc_type *nc_ty_new_param(nc_session *s, const char *name);
/* Whether t is or contains a type parameter. */
bool nc_ty_has_param(const nc_type *t);

bool nc_ty_is_error(const nc_type *t);
bool nc_ty_is_untyped(const nc_type *t);
bool nc_ty_is_integer(const nc_type *t); /* typed integer */
bool nc_ty_is_signed(const nc_type *t);  /* typed signed integer */
bool nc_ty_is_float(const nc_type *t);   /* typed float */
bool nc_ty_is_numeric(const nc_type *t); /* typed integer or float */
bool nc_ty_is_bool(const nc_type *t);
bool nc_ty_is_void(const nc_type *t);
bool nc_ty_is_ptr(const nc_type *t);
/* A reference, or an aggregate or array that holds one (D-055). */
bool nc_ty_has_ref(const nc_type *t);
/* Whether a `const` object of type t may still be modified (D-070). */
bool nc_ty_is_interior(const nc_type *t);
/* Send: a value of type t may move to another thread. Sync: a `const T&`
 * may be shared between threads. Inferred structurally (D-071). */
bool nc_ty_is_send(const nc_type *t);
bool nc_ty_is_sync(const nc_type *t);
bool nc_ty_is_null(const nc_type *t);
bool nc_ty_is_ref(const nc_type *t);
/* A raw pointer or a reference: an address with a pointee (`elem`). */
bool nc_ty_is_addr(const nc_type *t);
bool nc_ty_is_array(const nc_type *t);
bool nc_ty_is_struct(const nc_type *t);
bool nc_ty_is_union(const nc_type *t);
bool nc_ty_is_enum(const nc_type *t);
bool nc_ty_is_fn(const nc_type *t);
bool nc_ty_is_aggregate(const nc_type *t); /* struct, union or array */
/* Values that occupy storage (not void, error or untyped). */
bool nc_ty_is_sized(const nc_type *t);
unsigned nc_ty_bits(const nc_type *t);   /* integer width; isize/usize are 64 */
/* The integer type behind an enum, or the type itself. */
const nc_type *nc_ty_repr(const nc_type *t);

/* Ownership (D-014, NOVAC_MEMORY_MODEL.md §3). A Copy type is copied by
 * a use of its value; any other type is moved. References are neither:
 * passing one on reborrows it. A type needs dropping if it has a
 * destructor or contains a value that does. */
bool nc_ty_is_copy(const nc_type *t);
bool nc_ty_moves(const nc_type *t);       /* not Copy, and not a reference */
bool nc_ty_needs_drop(const nc_type *t);

/* Size and alignment (NOVAC_ABI.md §3, §4). Aggregates must have a
 * completed layout. */
uint64_t nc_ty_size(const nc_type *t);
uint64_t nc_ty_align(const nc_type *t);

/* Lossless implicit conversion between typed types (NOVAC_TYPE_SYSTEM.md
 * §5.1), excluding identity. */
bool nc_ty_widens(const nc_type *from, const nc_type *to);

const char *nc_type_name(const nc_type *t);
void nc_type_print(FILE *out, const nc_type *t);

#endif
