/* Abstract syntax tree (NOVAC_COMPILER_ARCHITECTURE.md §7.3).
 *
 * Nodes are allocated in the session arena and never freed individually.
 * The parser builds the full grammar of NOVAC_GRAMMAR.md for expressions,
 * types and the [P2] statements; constructs a later phase implements are
 * kept in the tree so semantic analysis can reject them precisely (E9001).
 *
 * Semantic analysis annotates expressions in place (`type`, `cval`,
 * `binding`). */
#ifndef NC_AST_AST_H
#define NC_AST_AST_H

#include "lex/token.h"
#include "session/session.h"

typedef struct nc_type nc_type; /* sema/types.h */
struct nc_var;                  /* sema/sema_internal.h */
typedef struct nc_expr nc_expr;
typedef struct nc_stmt nc_stmt;
typedef struct nc_attr nc_attr;
typedef struct nc_decl nc_decl;
typedef struct nc_type_expr nc_type_expr;

/* ---- primitive types ------------------------------------------------------ */

typedef enum nc_prim {
    NC_PRIM_I8, NC_PRIM_I16, NC_PRIM_I32, NC_PRIM_I64, NC_PRIM_I128, NC_PRIM_ISIZE,
    NC_PRIM_U8, NC_PRIM_U16, NC_PRIM_U32, NC_PRIM_U64, NC_PRIM_U128, NC_PRIM_USIZE,
    NC_PRIM_F32, NC_PRIM_F64, NC_PRIM_BOOL, NC_PRIM_VOID,
    NC_PRIM_COUNT
} nc_prim;

const char *nc_prim_name(nc_prim p);
/* Maps a primitive-type keyword token (including `int`) to its primitive. */
bool nc_prim_from_token(nc_tok kind, nc_prim *out);

/* ---- paths and generic arguments -------------------------------------------- */

typedef struct nc_path {
    nc_sym *parts;
    uint32_t count;
    nc_span span;
} nc_path;

typedef struct nc_generic_arg {
    nc_type_expr *type; /* exactly one of type / expr / lifetime is set */
    nc_expr *expr;
    nc_sym lifetime;    /* `'a` (without the quote) */
    nc_span span;
} nc_generic_arg;

typedef enum nc_generic_param_kind {
    NC_GP_TYPE,     /* `T: Bound + Other` */
    NC_GP_CONST,    /* `constexpr usize N` */
    NC_GP_LIFETIME, /* `'a` (Q-07, D-055) */
} nc_generic_param_kind;

typedef struct nc_generic_param {
    nc_generic_param_kind kind;
    nc_sym name;
    nc_span span;
    nc_path *bounds;      /* TYPE */
    uint32_t nbounds;
    nc_type_expr *type;   /* CONST */
} nc_generic_param;

/* `<...>` after a function, struct, union, interface or `impl`. */
typedef struct nc_generics {
    nc_generic_param *params;
    uint32_t n;
    nc_span span;
} nc_generics;

/* ---- type expressions --------------------------------------------------------- */

typedef enum nc_type_expr_kind {
    NC_TE_PRIM,
    NC_TE_PATH,
    NC_TE_SELF,
    NC_TE_PTR,   /* inner* */
    NC_TE_REF,   /* inner& */
    NC_TE_ARRAY, /* elem[len] */
    NC_TE_FN,    /* ret fn(params) */
    NC_TE_ERROR,
} nc_type_expr_kind;

struct nc_type_expr {
    nc_type_expr_kind kind;
    nc_span span;
    /* PRIM/PATH/SELF: leading `const` on the base type.
     * PTR/REF/ARRAY/FN: `const` written after this level's suffix. */
    bool is_const;
    nc_sym lifetime;   /* REF: `T&'a` (D-055), or 0 when elided */
    nc_span lt_span;
    union {
        nc_prim prim;
        struct {
            nc_path path;
            nc_generic_arg *args;
            uint32_t nargs;
        } path;
        nc_type_expr *inner; /* PTR, REF */
        struct {
            nc_type_expr *elem;
            nc_expr *len;
        } array;
        struct {
            nc_type_expr *ret;
            nc_type_expr **params;
            uint32_t nparams;
            bool variadic;
            bool c_conv;         /* `@callconv(c)` */
            bool is_unsafe;      /* `R unsafe fn(P...)` (D-088) */
        } fn;
    } u;
};

/* ---- initialisers ---------------------------------------------------------------- */

typedef struct nc_init nc_init;

typedef struct nc_init_item {
    nc_sym field;     /* `.field = ` designator, or 0 */
    nc_expr *index;   /* `[index] = ` designator, or NULL */
    nc_init *value;
    nc_span span;
} nc_init_item;

typedef enum nc_init_kind { NC_INIT_EXPR, NC_INIT_LIST, NC_INIT_UNINIT } nc_init_kind;

struct nc_init {
    nc_init_kind kind;
    nc_span span;
    nc_expr *expr;        /* EXPR */
    nc_init_item *items;  /* LIST */
    uint32_t nitems;
};

/* ---- patterns ------------------------------------------------------------------------ */

typedef enum nc_pattern_kind { NC_PAT_SOME, NC_PAT_NONE, NC_PAT_NAMED } nc_pattern_kind;

typedef struct nc_pattern {
    nc_pattern_kind kind;
    nc_sym name;     /* NAMED: the constructor name (ok, err, an enumerator) */
    nc_sym binding;  /* bound variable, 0 if none; `_` is interned as "_" */
    bool has_parens;
    nc_span span;
    struct nc_var *var; /* sema: the bound variable, if any */
} nc_pattern;

/* ---- expressions --------------------------------------------------------------------- */

typedef enum nc_expr_kind {
    NC_E_INT, NC_E_FLOAT, NC_E_BOOL, NC_E_CHAR, NC_E_STRING, NC_E_CSTRING,
    NC_E_NULL, NC_E_NONE, NC_E_SELF,
    NC_E_NAME,
    NC_E_UNARY,
    NC_E_BINARY,
    NC_E_ASSIGN,
    NC_E_COND,
    NC_E_CALL,
    NC_E_INDEX,
    NC_E_MEMBER,   /* a.b */
    NC_E_ARROW,    /* a->b */
    NC_E_CONVERT,  /* T(x), written by the programmer */
    NC_E_IMPLICIT, /* conversion inserted by semantic analysis */
    NC_E_STRUCT_LIT,
    NC_E_SOME,
    NC_E_SIZEOF,
    NC_E_ALIGNOF,
    NC_E_OFFSETOF,
    NC_E_GENERIC,  /* name::<args> */
    NC_E_IS,
    NC_E_AGGREGATE, /* produced by sema from initialiser lists and struct literals */
    NC_E_BUILTIN,   /* produced by sema from calls of addr, ptr_cast, ptr_cast_mut, ptr_from_addr */
    NC_E_ERROR,
} nc_expr_kind;

/* Built-in pointer functions (NOVAC_TYPE_SYSTEM.md §5.3). */
typedef enum nc_builtin {
    NC_BUILTIN_ADDR,          /* addr(p): usize, safe */
    NC_BUILTIN_PTR_CAST,      /* ptr_cast::<U*>(p): keeps const, safe */
    NC_BUILTIN_PTR_CAST_MUT,  /* ptr_cast_mut::<U*>(p): may remove const, unsafe */
    NC_BUILTIN_PTR_FROM_ADDR, /* ptr_from_addr::<T>(a): T*, unsafe */
    NC_BUILTIN_VOLATILE_LOAD,  /* volatile_load::<T>(p): T, unsafe (D-027) */
    NC_BUILTIN_VOLATILE_STORE, /* volatile_store::<T>(p, v): void, unsafe (D-027) */
    NC_BUILTIN_TRUNCATE,      /* truncate::<T>(x): the low bits of an integer, safe */
    NC_BUILTIN_BITCAST,       /* bitcast::<T>(x): the same bits as another scalar of the same size, safe */
    NC_BUILTIN_SLICE_SUB,     /* s.sub(a, b): operand s, value a, value2 b (D-057) */
    NC_BUILTIN_SLICE_PTR,     /* s.as_ptr(): the first element's address, const T* or T* */
    NC_BUILTIN_OK,            /* ok(v) / ok(): operand v or NULL (D-058) */
    NC_BUILTIN_ERR,           /* err(e) */
    NC_BUILTIN_UNWRAP,        /* x.unwrap(): the value of some / ok, else a panic */
    NC_BUILTIN_UNWRAP_ERR,    /* r.unwrap_err() */
    NC_BUILTIN_OR,            /* x.or(d): operand x, value d */
    NC_BUILTIN_IS_SOME,       /* x.is_some() / is_none() / is_ok() / is_err() */
    NC_BUILTIN_IS_NONE,
    NC_BUILTIN_IS_OK,
    NC_BUILTIN_IS_ERR,
    NC_BUILTIN_AS_REF,          /* x.as_ref(): optional<const T&> / result<const T&, const E&>, borrowing x (D-089) */
    /* Atomics (F-700, D-070): unsafe operations on a T* (T an integer or raw
     * pointer type) with orderings fixed at compile time; fences are safe. */
    NC_BUILTIN_ATOMIC_LOAD,     /* atomic_load::<T>(p, ord): T */
    NC_BUILTIN_ATOMIC_STORE,    /* atomic_store::<T>(p, v, ord) */
    NC_BUILTIN_ATOMIC_RMW,      /* atomic_swap / atomic_fetch_{add,sub,and,or,xor}::<T>(p, v, ord): the old T */
    NC_BUILTIN_ATOMIC_CAS,      /* atomic_cas::<T>(p, expected, desired, success, failure): the old T */
    NC_BUILTIN_FENCE,           /* fence(ord) */
    NC_BUILTIN_COMPILER_FENCE,  /* compiler_fence(ord): orders this thread only */
    NC_BUILTIN_PANIC,           /* panic("message"): operand is the string literal; never returns */
    NC_BUILTIN_PTR_READ,        /* ptr_read::<T>(p): a bitwise copy of *p, which keeps its value (D-072) */
    NC_BUILTIN_PTR_WRITE,       /* ptr_write::<T>(p, v): moves v into *p without dropping the old value */
    NC_BUILTIN_SLICE_FROM_RAW,  /* slice_from_raw(p, n): slice<T> / slice<const T> over n elements at p, unsafe (D-090) */
    NC_BUILTIN_ENUM_NAME,       /* from format arguments only (D-089): the str name of enum value operand, "?" if none */
} nc_builtin;

/* Memory orderings of the atomic builtins (NOVAC_MEMORY_MODEL.md §8.1). */
typedef enum nc_ordering { NC_ORD_RELAXED, NC_ORD_ACQUIRE, NC_ORD_RELEASE, NC_ORD_ACQ_REL, NC_ORD_SEQ_CST } nc_ordering;
/* ATOMIC_RMW operations. */
typedef enum nc_rmw_op { NC_RMW_XCHG, NC_RMW_ADD, NC_RMW_SUB, NC_RMW_AND, NC_RMW_OR, NC_RMW_XOR } nc_rmw_op;

typedef enum nc_unop {
    NC_UN_NEG, NC_UN_PLUS, NC_UN_NOT, NC_UN_BITNOT,
    NC_UN_DEREF, NC_UN_ADDR, NC_UN_ADDR_MUT, NC_UN_TRY,
    NC_UN_PREINC, NC_UN_PREDEC, NC_UN_POSTINC, NC_UN_POSTDEC,
} nc_unop;

typedef enum nc_binop {
    NC_BIN_MUL, NC_BIN_DIV, NC_BIN_MOD, NC_BIN_WMUL,
    NC_BIN_ADD, NC_BIN_SUB, NC_BIN_WADD, NC_BIN_WSUB,
    NC_BIN_SHL, NC_BIN_SHR,
    NC_BIN_LT, NC_BIN_LE, NC_BIN_GT, NC_BIN_GE,
    NC_BIN_EQ, NC_BIN_NE,
    NC_BIN_BITAND, NC_BIN_BITXOR, NC_BIN_BITOR,
    NC_BIN_AND, NC_BIN_OR,
    NC_BIN_NONE, /* plain `=` in NC_E_ASSIGN */
} nc_binop;

const char *nc_unop_spelling(nc_unop op);
const char *nc_binop_spelling(nc_binop op);
/* "=" for NC_BIN_NONE, otherwise "+=", "<<=", ... */
const char *nc_assignop_spelling(nc_binop op);

/* Compile-time constant value attached by semantic analysis. Integers are
 * sign + magnitude so the full range of i64 and u64 is representable. */
typedef enum nc_cval_kind { NC_CV_NONE, NC_CV_INT, NC_CV_FLOAT, NC_CV_BOOL } nc_cval_kind;

typedef struct nc_cval {
    nc_cval_kind kind;
    bool neg;      /* INT: value is negative (mag > 0) */
    nc_u128 mag;   /* INT: magnitude (D-076) */
    double f;      /* FLOAT */
    bool b;        /* BOOL */
} nc_cval;

typedef enum nc_binding_kind {
    NC_BIND_NONE,
    NC_BIND_VAR,    /* struct nc_var* */
    NC_BIND_FN,     /* struct nc_fn_info* */
    NC_BIND_STATIC, /* struct nc_static_info* */
    NC_BIND_FIELD,  /* MEMBER: binding holds the field index (uintptr_t) */
    NC_BIND_CPARAM, /* a constant generic parameter in its generic definition (const nc_type*, D-083) */
} nc_binding_kind;

struct nc_expr {
    nc_expr_kind kind;
    nc_span span;
    const nc_type *type;  /* set by sema */
    nc_cval cval;         /* set by sema for constant expressions */
    nc_binding_kind binding_kind;
    void *binding;        /* NAME: struct nc_var* or struct nc_fn_info* (sema/symbols.h) */
    void *module;         /* NAME: the imported module it is looked up in (`m.f`, D-063), or NULL */
    union {
        struct {
            nc_u128 value;
            nc_suffix suffix;
        } int_lit;
        struct {
            double value;
            nc_suffix suffix;
        } float_lit;
        bool bool_lit;
        uint8_t char_lit;
        nc_sym str; /* STRING, CSTRING */
        nc_sym name;
        struct {
            nc_unop op;
            nc_expr *operand;
        } unary;
        struct {
            nc_binop op;
            nc_expr *lhs, *rhs;
        } binary; /* BINARY and ASSIGN (op NC_BIN_NONE for `=`) */
        struct {
            nc_expr *cond, *then_e, *else_e;
        } cond;
        struct {
            nc_expr *callee;
            nc_expr **args;
            uint32_t nargs;
        } call;
        struct {
            nc_expr *base, *index;
        } index;
        struct {
            nc_expr *base;
            nc_sym name;
            nc_span name_span;
        } member; /* MEMBER, ARROW */
        struct {
            nc_type_expr *type; /* CONVERT: written type */
            nc_expr *operand;
        } convert; /* CONVERT, IMPLICIT (type NULL; target is expr->type) */
        struct {
            nc_type_expr *type;
            nc_init_item *items;
            uint32_t nitems;
        } struct_lit;
        nc_expr *some;
        struct {
            nc_type_expr *type; /* exactly one of type / expr */
            nc_expr *expr;
        } size; /* SIZEOF, ALIGNOF */
        struct {
            nc_type_expr *type;
            nc_sym field;
        } offsetof_;
        struct {
            nc_expr *base;
            nc_generic_arg *args;
            uint32_t nargs;
        } generic;
        struct {
            nc_expr *operand;
            nc_pattern pattern;
        } is;
        struct {
            nc_builtin kind;
            nc_expr *operand;
            nc_expr *value;      /* volatile_store: the value stored; SLICE_SUB: the start */
            nc_expr *value2;     /* SLICE_SUB: the end */
            nc_type_expr *type;  /* the explicit type argument, or NULL */
            uint8_t order, order2; /* atomics: nc_ordering (order2: a CAS's failure ordering) */
            uint8_t rmw;         /* ATOMIC_RMW: nc_rmw_op */
        } builtin;
        struct {
            nc_expr **elems;     /* struct: one per field in order; array: one per element */
            uint32_t nelems;
            uint32_t union_field; /* union: the initialised field (nelems == 1) */
        } agg;
    } u;
};

/* ---- statements -------------------------------------------------------------------- */

typedef enum nc_stmt_kind {
    NC_S_BLOCK, NC_S_DECL, NC_S_IF, NC_S_WHILE, NC_S_DO, NC_S_FOR,
    NC_S_BREAK, NC_S_CONTINUE, NC_S_RETURN, NC_S_EXPR, NC_S_EMPTY,
    NC_S_SWITCH,
    NC_S_FALLTHROUGH,
    NC_S_UNSAFE,      /* unsafe { ... }: u.unsafe_body is the block */
    NC_S_ASM,         /* asm [volatile] ("template" : outputs : inputs : clobbers); (D-028) */
    NC_S_DEFER,       /* defer stmt; (D-034): u.defer_body */
    NC_S_UNSUPPORTED, /* goto: recognised, skipped */
} nc_stmt_kind;

typedef struct nc_case {
    nc_expr **values;  /* `case a, b:`; empty for `default:` */
    uint32_t nvalues;
    bool is_default;
    nc_stmt **stmts;
    uint32_t nstmts;
    nc_span span;
} nc_case;

typedef struct nc_asm_operand {
    nc_sym name;        /* `[name]`, or 0 */
    nc_sym constraint;  /* GCC constraint string, e.g. "=a", "Nd", "+r", "m" */
    nc_expr *expr;
    nc_span span;
} nc_asm_operand;

typedef struct nc_asm {
    nc_sym tmpl;
    bool is_volatile;
    nc_asm_operand *outputs;
    uint32_t noutputs;
    nc_asm_operand *inputs;
    uint32_t ninputs;
    nc_sym *clobbers;
    uint32_t nclobbers;
} nc_asm;

typedef struct nc_declarator {
    nc_sym name;
    nc_span span;
    nc_init *init; /* may be NULL */
    struct nc_var *var; /* set by sema */
} nc_declarator;

typedef struct nc_var_decl {
    bool is_static;
    bool is_auto;        /* `auto` / `const auto` */
    bool auto_const;     /* `const auto` */
    nc_type_expr *type;  /* NULL when is_auto */
    nc_declarator *decls;
    uint32_t ndecls;
} nc_var_decl;

struct nc_stmt {
    nc_stmt_kind kind;
    nc_span span;
    nc_attr *attrs;   /* `@cfg(...)` before a statement (D-056) */
    uint32_t nattrs;
    union {
        struct {
            nc_stmt **stmts;
            uint32_t count;
        } block;
        nc_var_decl decl;
        struct {
            nc_expr *cond;
            nc_stmt *then_s, *else_s;
        } if_;
        struct {
            nc_expr *cond;
            nc_stmt *body;
        } while_; /* WHILE and DO */
        struct {
            nc_stmt *init_decl;   /* DECL statement, or NULL */
            nc_expr **init_exprs; /* expression list, when init is not a declaration */
            uint32_t ninit;
            nc_expr *cond;        /* NULL when omitted */
            nc_expr **step;
            uint32_t nstep;
            nc_stmt *body;
        } for_;
        struct {
            nc_expr *expr;
            nc_case *cases;
            uint32_t ncases;
        } switch_;
        nc_stmt *unsafe_body; /* UNSAFE: a BLOCK */
        nc_stmt *defer_body;  /* DEFER */
        nc_asm *asm_;         /* ASM */
        nc_expr *ret; /* RETURN: NULL for `return;` */
        nc_expr *expr;
        const char *unsupported; /* construct name */
    } u;
};

/* ---- attributes and declarations ---------------------------------------------------- */

typedef struct nc_attr_arg {
    nc_sym name; /* `name = value`, or 0 */
    nc_expr *value;
} nc_attr_arg;

struct nc_attr {
    nc_sym name;
    nc_span span;
    nc_attr_arg *args;
    uint32_t nargs;
    bool has_parens;
};

typedef struct nc_param {
    nc_type_expr *type;
    nc_sym name;   /* 0 for `self` */
    bool is_self;
    nc_span span;
    struct nc_var *var; /* set by sema */
} nc_param;

typedef struct nc_field_decl {
    nc_attr *attrs;
    uint32_t nattrs;
    bool is_public;
    nc_type_expr *type;
    nc_sym name;
    nc_span span;
} nc_field_decl;

typedef struct nc_enumerator_decl {
    nc_sym name;
    nc_expr *value; /* NULL: previous value + 1 */
    nc_span span;
} nc_enumerator_decl;

/* One name of `import a.b.{f, g as h};`. */
typedef struct nc_import_item {
    nc_sym name;
    nc_sym alias; /* `as h`, or 0 */
    nc_span span;
} nc_import_item;

typedef enum nc_decl_kind {
    NC_D_FUNCTION,
    NC_D_STRUCT,
    NC_D_UNION,
    NC_D_ENUM,
    NC_D_TYPEDEF,
    NC_D_STATIC,
    NC_D_CONSTEXPR,
    NC_D_IMPL,
    NC_D_INTERFACE, /* `interface Name { R m(...); ... }` (D-033, D-061) */
    NC_D_IMPORT,    /* `import a.b;`, `import a.b as x;`, `import a.b.{f, g as h};` (D-019, D-063) */
    NC_D_ASM,       /* module-level `asm("...");` (D-028, F-606) */
    NC_D_UNSUPPORTED,
} nc_decl_kind;

struct nc_decl {
    nc_decl_kind kind;
    nc_span span;
    nc_attr *attrs;
    uint32_t nattrs;
    bool is_public;
    union {
        struct {
            nc_sym name;
            nc_span name_span;
            nc_sym extern_abi;  /* "C" in `extern "C"`, or 0 */
            bool has_extern;
            bool in_extern_block; /* declared inside `extern "C" { ... }` */
            bool is_unsafe;
            bool is_constexpr;  /* `constexpr R f(...)`: callable at compile time (D-059) */
            nc_type_expr *ret;
            nc_generics gen;    /* generic parameters */
            nc_param *params;
            uint32_t nparams;
            bool variadic;
            nc_stmt *body;      /* NULL for a declaration without body */
            struct nc_fn_info *info; /* set by sema; NULL for a rejected duplicate */
            struct nc_decl *impl;    /* the enclosing impl block, for methods */
        } fn;
        struct {
            nc_sym name;
            nc_span name_span;
            nc_generics gen;
            bool opaque;           /* `struct Name;` */
            nc_field_decl *fields;
            uint32_t nfields;
        } agg; /* STRUCT, UNION */
        struct {
            nc_sym name;
            nc_span name_span;
            nc_type_expr *underlying; /* NULL: i32 */
            nc_enumerator_decl *items;
            uint32_t nitems;
        } en;
        struct {
            nc_sym name;
            nc_span name_span;
            nc_type_expr *type;
            nc_init *init;         /* STATIC: may be NULL; CONSTEXPR: an expression */
            bool in_extern_block;  /* STATIC declared in `extern "C" { ... }`: imported */
            nc_sym extern_abi;     /* its ABI string, when in_extern_block */
        } var; /* TYPEDEF, STATIC, CONSTEXPR */
        struct {
            nc_type_expr *target;  /* the type the methods belong to */
            nc_type_expr *iface;   /* `impl I for T`: the interface (Phase 6), or NULL */
            nc_generics gen;
            nc_decl **items;       /* FUNCTION declarations */
            uint32_t nitems;
        } impl;
        struct {
            nc_sym name;
            nc_span name_span;
            nc_generics gen;
            nc_decl **items;       /* FUNCTION declarations without bodies */
            uint32_t nitems;
        } iface;
        struct {
            nc_path path;            /* the module */
            nc_sym alias;            /* `as x`, or 0: the module's last component */
            nc_span alias_span;
            bool has_items;          /* `.{...}`: these names, unqualified */
            nc_import_item *items;
            uint32_t nitems;
            void *module;            /* sema: the imported module (nc_sema *) */
        } import;
        nc_sym asm_text; /* ASM: the assembly, copied to the object verbatim */
        const char *unsupported; /* "import", ... */
    } u;
    void *sema; /* the symbol semantic analysis created for this declaration */
};

/* A deep copy of a declaration with every field set by semantic analysis
 * cleared, for instantiating generics (clone.c, D-061). Attributes are
 * shared. Allocated in `arena`. */
nc_decl *nc_ast_clone_decl(struct nc_arena *arena, const nc_decl *d);

typedef struct nc_module_ast {
    uint32_t file;
    bool has_module_decl;
    nc_path name;
    nc_attr *attrs; /* on the module declaration */
    uint32_t nattrs;
    nc_decl **decls;
    uint32_t ndecls;
    uint32_t nsource_decls; /* decls from the source; sema appends instances after them */
    bool is_interface;      /* parsed from a .nci file: never compiled (D-064) */
    bool has_iface_hash;    /* the driver computed iface_hash (D-064) */
    uint64_t iface_hash;
} nc_module_ast;

/* ---- dump (NOVAC_COMPILER_ARCHITECTURE.md §7.3) ----------------------------------- */

/* When `print_type` is non-NULL every expression is annotated with its type
 * (" :i32"); semantic analysis supplies the printer, keeping this module
 * independent of sema. */
typedef void (*nc_type_printer)(FILE *out, const nc_type *t);
void nc_ast_dump(nc_session *s, const nc_module_ast *m, nc_type_printer print_type, FILE *out);

#endif
