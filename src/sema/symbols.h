/* Symbols produced by semantic analysis and consumed by later stages
 * (NIR lowering). NAME expressions point at these through
 * nc_expr.binding; declarators and parameters through their `var` field;
 * function declarations through `u.fn.info`. */
#ifndef NC_SEMA_SYMBOLS_H
#define NC_SEMA_SYMBOLS_H

#include "sema/types.h"
#include "support/vec.h"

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
    /* Generics (D-061). A generic function is checked once with its type
     * parameters as NC_TY_PARAM types and never lowered; each instance is a
     * copy of its declaration checked and lowered with the type arguments. */
    bool is_generic;
    const char *owner_code;       /* a method: its owner's code for the symbol ("4PairI3i32E") */
    bool in_generic_impl;
    bool self_elided;   /* of a generic impl's method: its target elides lifetimes */
    uint64_t self_lts;  /* of a generic impl's method: the lifetimes its target names */
    nc_sym section;               /* @section("name"), or 0 */
    bool used;                    /* @used: kept though unreferenced */
    bool naked;                   /* @naked: no prologue or epilogue; the body is assembly (F-606) */
    /* @interrupt (F-603, NOVAC_ABI.md §6.1): x86_intrcc, or RISC-V's
     * "interrupt" attribute at supervisor or machine level. */
    enum { NC_INTR_NONE, NC_INTR_X86, NC_INTR_RISCV_S, NC_INTR_RISCV_M } interrupt;
    bool format;                  /* @format: its last parameter is built from a format string (D-066) */         /* a method of `impl<T> Name<T>` (D-065), or its instance */
    bool body_failed;             /* generic: its body had errors, so its instances are not checked */
    bool analysis_only;           /* a generic function or a bound's method: lowered for the checks, never emitted */
    uint32_t ntparams;
    uint32_t nown;                /* a method's own type parameters, after its impl's (D-080) */
    nc_sym *tnames;               /* the type parameters' names */
    const nc_type **targs;        /* generic: the NC_TY_PARAM types; instance: the type arguments */
    nc_decl *pristine;            /* generic: its declaration as parsed, to copy */
    NC_VEC(struct nc_fn_info *) instances; /* generic: its instances */
    struct nc_fn_info *generic;   /* instance: the generic function */
    const char *inst_name;        /* instance: "max<i32>", for messages */
    const char *inst_code;        /* instance: its mangled type arguments, "I3i32E" (NOVAC_ABI.md §7) */
    nc_span inst_site;            /* instance: where it was first requested */
    uint32_t inst_depth;          /* instance: nesting of instantiations that requested it */
    /* Modules (D-063). */
    void *home;                   /* the module that declares it (struct nc_sema *) */
    const nc_path *module;        /* its module path, for the mangled symbol */
    void *inst_unit;              /* instance: the module whose object holds it */
} nc_fn_info;

/* An interface (D-033, D-061): methods a bound promises. `Copy` is built
 * in: it has no methods and every Copy type implements it. */
/* core.ops' operator interfaces (D-084). */
typedef enum nc_op_iface { NC_OP_NONE, NC_OP_EQ, NC_OP_ORD, NC_OP_ADD, NC_OP_SUB, NC_OP_MUL, NC_OP_DIV, NC_OP_REM, NC_OP_NEG } nc_op_iface;

typedef struct nc_iface {
    nc_sym name;
    nc_span span;
    nc_decl *decl;    /* NULL for Copy */
    bool is_copy;
    bool is_integer; /* the built-in `Integer` bound (D-069) */
    bool is_send, is_sync; /* the built-in `Send` and `Sync` bounds (D-071) */
    bool is_owned;         /* the built-in `Owned` bound: holds no references (D-082) */
    bool is_format;        /* the built-in `Format` bound: `{}` can format it (D-089) */
    uint8_t op;            /* one of core.ops' operator interfaces (nc_op_iface, D-084), else 0 */
    NC_VEC(const nc_type *) impls; /* the types with an `impl I for T` */
    const char *display;
    void *home; /* the module that declares it (struct nc_sema *); NULL for built-in bounds */
} nc_iface;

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
    nc_sym section;       /* @section("name"), or 0 */
    bool used;            /* @used: kept though unreferenced */
    bool thread_local;    /* @thread_local: one instance per thread (D-092) */
    nc_layout_state state;
    const nc_path *module;   /* its module path, for the mangled symbol (D-063) */
    void *home;              /* the module that declares it (struct nc_sema *) */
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
    NC_MSYM_IFACE,     /* info is nc_iface* */
} nc_module_sym_kind;

typedef struct nc_module_sym {
    nc_sym name;
    nc_module_sym_kind kind;
    nc_decl *decl;
    void *info;
} nc_module_sym;

#endif
