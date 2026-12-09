/* Symbols produced by semantic analysis and consumed by later stages
 * (NIR lowering). NAME expressions point at these through
 * nc_expr.binding; declarators and parameters through their `var` field;
 * function declarations through `u.fn.info`. */
#ifndef NC_SEMA_SYMBOLS_H
#define NC_SEMA_SYMBOLS_H

#include "sema/types.h"

/* A local variable or parameter. */
typedef struct nc_var {
    nc_sym name;
    const nc_type *type;
    bool is_const;
    bool initializing; /* inside its own initialiser: any use is E3003 */
    nc_span span;
} nc_var;

/* How a method receives `self` (NOVAC_TYPE_SYSTEM.md §6). */
typedef enum nc_self_kind {
    NC_SELF_NONE,      /* an associated function: called as `T.f(...)` */
    NC_SELF_VALUE,     /* `Self self`: a copy */
    NC_SELF_SHARED,    /* `const Self& self`: `p.m()` borrows `&p` */
    NC_SELF_EXCLUSIVE, /* `Self& self`: `p.m()` borrows `&mut p` */
} nc_self_kind;

/* A function's resolved signature. NAME expressions bound to a function
 * point at one of these (binding_kind NC_BIND_FN). */
typedef struct nc_fn_info {
    nc_decl *decl;
    const nc_type *ret;
    const nc_type **params;
    bool *param_const;
    uint32_t nparams;
    bool is_c;        /* extern "C": the C calling convention and an unmangled symbol */
    bool is_import;   /* extern "C" without a body: defined in C, unsafe to call */
    bool variadic;    /* `...` (imports only) */
    nc_sym symbol;    /* is_c: the linker symbol (@link_name, @export, or the name) */
    const nc_type *owner;  /* a method's or associated function's impl type, or NULL */
    nc_self_kind self_kind;
    bool panic_handler; /* @panic_handler: __nova_panic calls it (NOVAC_ABI.md §9.1) */
    bool noreturn;      /* @noreturn: never returns to its caller (checked, E4061, unless imported) */
    bool overflow_wrap; /* @overflow(wrap), its own or the module's: `+ - *`, `++ --` and `-x` wrap (D-016) */
    /* D-055: ret_borrows[i] when the result may borrow from parameter i
     * (they share a lifetime, or elision picked it); NULL when the result
     * holds no reference. */
    bool *ret_borrows;
    const nc_generics *lifetimes; /* the lifetimes in scope in its signature and body */
    uint8_t check_state;          /* body: 0 unchecked, 1 being checked, 2 checked */
    bool const_ok;                /* constexpr, and its body passed nc_constfn_validate (D-059) */
} nc_fn_info;

/* A module-level `static`. Its initialiser is a checked constant
 * expression (literals, constants and aggregates of them). */
typedef struct nc_static_info {
    nc_decl *decl;
    nc_sym name;
    nc_span span;
    const nc_type *type;
    bool is_const;   /* `static const T x`: immutable, readable from safe code */
    bool is_public;
    nc_expr *init;   /* NULL until resolved */
    nc_sym export_symbol; /* @export("sym"): an unmangled external symbol, or 0 */
    bool is_import;       /* declared in `extern "C" { }`: defined in C (D-051) */
    nc_sym symbol;        /* is_import: the C symbol (its name, or @link_name) */
    uint64_t align;       /* @align(N), or 0: at least this alignment */
    nc_layout_state state;
} nc_static_info;

/* A `constexpr`: a compile-time constant without storage. */
typedef struct nc_const_info {
    nc_decl *decl;
    const nc_type *type;
    nc_cval value;
    bool is_cstr; /* `constexpr const c_char* N = c"...";` (D-052): value is `str` */
    nc_sym str;
    nc_layout_state state;
} nc_const_info;

/* A `typedef`. */
typedef struct nc_typedef_info {
    nc_decl *decl;
    const nc_type *type;
    nc_layout_state state;
} nc_typedef_info;

typedef enum nc_module_sym_kind {
    NC_MSYM_FN,
    NC_MSYM_AGGREGATE, /* struct or union: info is nc_aggregate* */
    NC_MSYM_ENUM,      /* info is nc_enum_type* */
    NC_MSYM_TYPEDEF,
    NC_MSYM_STATIC,
    NC_MSYM_CONST,
} nc_module_sym_kind;

typedef struct nc_module_sym {
    nc_sym name;
    nc_module_sym_kind kind;
    nc_decl *decl;
    void *info;
} nc_module_sym;

#endif
