/* Private interface between the semantic analysis translation units. */
#ifndef NC_SEMA_SEMA_INTERNAL_H
#define NC_SEMA_SEMA_INTERNAL_H

#include "sema/consteval.h"
#include "sema/sema.h"
#include "sema/symbols.h"
#include "support/vec.h"

typedef struct nc_scope_entry {
    nc_sym name;
    nc_var *var;
} nc_scope_entry;

/* A loop or a switch: `break` leaves the innermost of either; `continue`
 * goes to the innermost loop. */
typedef struct nc_loop_ctx {
    bool is_switch;
    bool has_break;
    bool has_continue;
} nc_loop_ctx;

/* Largest object size (2^47 bytes: beyond any version-1 address space),
 * so that sizes and offsets never overflow. */
#define NC_MAX_OBJECT_SIZE ((uint64_t)1 << 47)
/* Implementation limit on the elements initialiser lists expand to, per
 * module (E9005): each array list element costs a slot during checking. */
#define NC_MAX_LIST_ELEMS ((uint64_t)1 << 22)

typedef enum nc_mode { NC_MODE_SAFE, NC_MODE_CONTROLLED, NC_MODE_KERNEL } nc_mode;

/* A name an `import` binds (D-063): a module (`import a.b;` binds `b`), or
 * one item of it (`import a.b.{f};` binds `f`). */
typedef struct nc_import_binding {
    nc_sym name;
    struct nc_sema *module;
    struct nc_module_sym *item; /* NULL for a module */
    nc_span span;
    bool is_public;             /* `public import`: re-exported to importers (D-079) */
} nc_import_binding;

typedef struct nc_sema {
    nc_session *s;
    nc_module_ast *m;
    NC_VEC(nc_fn_info *) fns;
    NC_VEC(nc_module_sym) msyms;   /* every module-level name */
    NC_VEC(nc_scope_entry) scope;  /* innermost last */
    NC_VEC(size_t) marks;          /* scope.len at each scope entry */
    NC_VEC(nc_loop_ctx) loops;
    nc_fn_info *cur_fn;
    bool fallthrough_ok;           /* checking the last statement of a non-final case */
    uint64_t list_elems;           /* array elements expanded by initialiser lists so far */
    nc_mode mode;                  /* the module's @mode (NOVAC_MEMORY_MODEL.md §2) */
    int attr_overflow;             /* the last @overflow read by nc_sema_attrs: 0 none, 1 wrap, 2 trap */
    bool module_wrap;              /* the module declaration's @overflow(wrap) (D-016) */
    const nc_type *self_type;      /* inside an impl block: `Self` */
    bool allow_ref;                /* resolving a parameter type: a top-level reference is allowed */
    /* Lifetimes (D-055): the generic parameters whose lifetimes are in scope
     * (a function's or a struct's), and what the types resolved since the
     * last reset named: bit i for the scope's parameter i, or an elided one. */
    const nc_generics *lt_scope;
    uint64_t lt_used;
    bool lt_elided;
    bool lt_in_field;              /* resolving a field type: no elision */
    const nc_generics *impl_gen;   /* the enclosing `impl<'a> T<'a>`'s parameters */
    /* `impl<T, U> Pair<T, U>` (D-065): its type parameters, which every
     * method declared in it takes first; pending_targs binds them. */
    const nc_sym *impl_tnames;
    const nc_type *const *impl_tps;
    uint32_t impl_ntp;
    uint64_t self_lts;             /* the lifetimes `Self` names (bits of impl_gen) */
    bool self_elided;              /* `impl T` for a T with lifetimes: Self's are elided */
    NC_VEC(nc_fn_info *) methods;  /* every method and associated function */
    unsigned unsafe_depth;         /* nesting of `unsafe { }` blocks */
    bool in_defer;                 /* checking a deferred statement (D-034) */
    size_t defer_loop_base;        /* loops.len where it began: it cannot leave them */
    nc_fn_info *panic_handler;     /* the module's @panic_handler function, or NULL */
    /* Generics (D-061): the type parameters in scope and what they stand
     * for (NC_TY_PARAM types in a generic body, type arguments in an
     * instance); declaring an interface's methods for a bound or a check. */
    const nc_sym *tp_names;
    const nc_type *const *tp_types;
    uint32_t ntp;
    bool declaring_sig;            /* a method signature without a body (an interface's) */
    bool no_register;              /* declare_function: do not add it to fns / methods */
    const nc_type *const *pending_targs; /* declare_function: instantiate with these */
    NC_VEC(nc_fn_info *) instances; /* every instance, in creation order, for checking */
    NC_VEC(nc_decl *) inst_decls;  /* their declarations, appended to the module at the end */
    /* Modules (D-063). */
    nc_path path;                  /* the module path (from the file stem when undeclared) */
    NC_VEC(nc_import_binding) imports;
    bool checked;                  /* nc_sema_check has finished with it */
} nc_sema;

/* ---- constexpr functions (D-059, constfn.c) ---- */
/* Checks fn's body now if it has not been (saving the caller's state);
 * false while it is being checked, or if it cannot be evaluated. */
bool nc_sema_ready_constfn(nc_sema *sm, nc_fn_info *fn);
bool nc_constfn_validate(nc_sema *sm, nc_fn_info *fn);
bool nc_constfn_call(nc_sema *sm, const nc_fn_info *fn, const nc_cval *args, nc_span call_span, nc_cval *out);

/* ---- generics (D-061, generics.c) ---- */
/* The interface named by a bound, or NULL after a diagnostic. */
/* A type's code in mangled names (NOVAC_ABI.md §7): "5Point", "4PairI3i32E". */
const char *nc_sema_type_code(nc_sema *sm, const nc_type *t);
bool nc_sema_is_fmt_args(nc_sema *sm, const nc_type *t);
nc_fn_info *nc_sema_impl_method(nc_sema *sm, nc_fn_info *g, const nc_type *owner, nc_span site);
bool nc_sema_match_target(nc_sema *sm, const nc_type *p, const nc_type *t, const nc_type *const *params, uint32_t n,
                          const nc_type **out);
const nc_type *nc_sema_new_param(nc_sema *sm, const nc_generic_param *gp);
nc_iface *nc_sema_bound(nc_sema *sm, const nc_path *p);
bool nc_sema_implements(nc_sema *sm, const nc_type *t, const nc_iface *ifc);
/* Checks `impl I for T` against I (E4102) and records it. */
void nc_sema_check_iface_impl(nc_sema *sm, nc_iface *ifc, const nc_type *t, const nc_decl *impl);
/* The type of a call of generic fn `g` (callee `callee`, a NAME or GENERIC
 * expression): infers or resolves the type arguments, checks the
 * arguments, and returns the function to call (an instance, or `g` itself
 * inside a generic body) with the parameter and result types substituted
 * (out: params, ret); NULL on error. */
nc_fn_info *nc_sema_generic_call(nc_sema *sm, nc_fn_info *g, nc_expr *e, const nc_type ***params, const nc_type **ret);
nc_fn_info *nc_sema_generic_method_call(nc_sema *sm, nc_fn_info *g, nc_expr *e, const nc_type *owner,
                                        const nc_generic_arg *gargs, uint32_t ngargs, bool explicit_args, nc_span site,
                                        uint32_t nchecked, const nc_type ***params, const nc_type **ret);
/* `f::<T...>` used as a value (D-072): the instance (or, inside a generic
 * body, f itself) and its function pointer type in *type; NULL after
 * reporting. */
nc_fn_info *nc_sema_generic_value(nc_sema *sm, nc_fn_info *g, const nc_expr *callee, const nc_type **type);
/* t with the type parameters `from` replaced by `to`. */
const nc_type *nc_sema_subst(nc_sema *sm, const nc_type *t, const nc_type *const *from, const nc_type *const *to, uint32_t n);
/* Declares a function; used for instances and interface methods. */
nc_fn_info *nc_sema_declare_fn(nc_sema *sm, nc_decl *d);
/* Checks the bodies of instances created since the last call. */
void nc_sema_check_instances(nc_sema *sm);
void nc_sema_declare_bound_methods(nc_sema *sm, const nc_type *param, const nc_iface *ifc);
void nc_sema_check_ifaces(nc_sema *sm);
/* `Pair<A, B>`: the instance of a generic struct or union named by te (D-062). */
const nc_type *nc_sema_generic_type(nc_sema *sm, nc_aggregate *g, const nc_type_expr *te);
void nc_sema_check_generic_agg(nc_sema *sm, nc_aggregate *g);

/* ---- modules (D-063, imports.c) ---- */
/* Loads every imported module and binds the names; false if one failed. */
bool nc_sema_imports(nc_sema *sm);
/* The module `name` stands for (`import a.b;` or `import a.b as name;`), or NULL. */
nc_sema *nc_sema_module_alias(nc_sema *sm, nc_sym name);
nc_sema *nc_sema_reexported_module(nc_sema *mod, nc_sym name);
/* An item bound by `import a.b.{name};`, or NULL. */
nc_module_sym *nc_sema_imported_item(nc_sema *sm, nc_sym name);
/* `name` in module `mod`: NULL after E3001 (none) or E3032 (not public) at
 * span when `report`, silently otherwise. */
nc_module_sym *nc_sema_lookup_in(nc_sema *sm, nc_sema *mod, nc_sym name, nc_span span, bool report);
/* The module item a NAME expression denotes: qualified (e->module) or not. */
nc_module_sym *nc_sema_expr_msym(nc_sema *sm, const nc_expr *e, bool report);
/* The module item a type path names (`T` or `m.T`), or NULL after E3001. */
nc_module_sym *nc_sema_path_msym(nc_sema *sm, const nc_path *p, bool report);
/* "a.b" for messages. */
const char *nc_sema_module_name(nc_sema *sm);
/* Records sm in the session; freed with it. */
void nc_sema_register(nc_sema *sm);

/* ---- diagnostics helpers ---- */
#define NC_DIAG(sm) (&(sm)->s->diag)
const char *nc_sema_sym(nc_sema *sm, nc_sym s);

/* ---- scopes ---- */
void nc_scope_push(nc_sema *sm);
void nc_scope_pop(nc_sema *sm);
nc_var *nc_scope_lookup(nc_sema *sm, nc_sym name);
/* Lookup for a use of `name` at `span`: reports E3003 for a variable used
 * in its own initialiser and then returns NULL-equivalent via *poisoned. */
nc_var *nc_scope_use(nc_sema *sm, nc_sym name, nc_span span, bool *poisoned);
/* Declares in the innermost scope; reports E3002 on redeclaration. */
nc_var *nc_scope_declare(nc_sema *sm, nc_sym name, const nc_type *type, bool is_const, nc_span span);
nc_fn_info *nc_sema_find_fn(nc_sema *sm, nc_sym name);
/* A method or associated function of `owner`, or NULL. */
nc_fn_info *nc_sema_find_method(nc_sema *sm, const nc_type *owner, nc_sym name);
/* The same, reporting at `site` a generic impl's bounds that `owner`'s type
 * arguments do not meet (D-065). */
nc_fn_info *nc_sema_find_method_at(nc_sema *sm, const nc_type *owner, nc_sym name, nc_span site);
nc_module_sym *nc_sema_find_module_sym(nc_sema *sm, nc_sym name);
/* The value of a constexpr, evaluating it on first use (E3005 on cycles). */
nc_const_info *nc_sema_const(nc_sema *sm, nc_module_sym *ms);
/* The type of a static, resolving it on first use. */
nc_static_info *nc_sema_static(nc_sema *sm, nc_module_sym *ms);
/* --emit=c-header: write the C declarations of the module's exported API
 * (cheader.c, D-060). Called after every body has been checked. */
void nc_sema_emit_c_header(nc_sema *sm, FILE *out);

/* ---- module declarations (decls.c) ---- */
/* Enter every module-level name (E3002 on duplicates). */
void nc_sema_collect(nc_sema *sm);
/* Resolve every non-function declaration (layouts, values), reporting errors
 * even in unused ones. */
void nc_sema_resolve_decls(nc_sema *sm);
enum {
    NC_ATTR_PACKED = 1u << 0,
    NC_ATTR_REPR = 1u << 1,
    NC_ATTR_MODE = 1u << 2,
    NC_ATTR_EXPORT = 1u << 3,
    NC_ATTR_LINK_NAME = 1u << 4,
    NC_ATTR_PANIC_HANDLER = 1u << 5,
    NC_ATTR_ALIGN = 1u << 6,
    NC_ATTR_NORETURN = 1u << 7,
    NC_ATTR_CONFIG = 1u << 8,
    NC_ATTR_NOCOPY = 1u << 9,
    NC_ATTR_OVERFLOW = 1u << 10,
    NC_ATTR_FORMAT = 1u << 11,
    NC_ATTR_SECTION = 1u << 12,
    NC_ATTR_USED = 1u << 13,
    NC_ATTR_NAKED = 1u << 14,
    NC_ATTR_INTERRUPT = 1u << 15,
    NC_ATTR_UNSAFE_IMPL = 1u << 16,
    NC_ATTR_THREAD_LOCAL = 1u << 17,
};
/* The string argument of an accepted `@name("...")` attribute, or 0. */
nc_sym nc_sema_attr_string(nc_sema *sm, const nc_attr *a, uint32_t n, const char *name);
/* The core.ffi type `name` (c_int, c_char, c_void, ...), or NULL. Until
 * modules exist these names are predeclared in every module (D-045). */
const nc_type *nc_sema_ffi_type(nc_sema *sm, const char *name);
/* Reports E7030 (and E7032) unless t may appear in an extern "C"
 * signature; `what` names the position ("parameter 'x' of 'f'"). */
bool nc_sema_check_ffi(nc_sema *sm, const nc_type *t, nc_span span, const char *what);
/* The function pointer type of `fn` used as a value, or the error type (D-049). */
const nc_type *nc_sema_fn_value_type(nc_sema *sm, const struct nc_fn_info *fn, nc_span span);
/* Is the current code in an unsafe context? If not, reports E6003 for
 * `what` ("dereferencing a raw pointer") and returns false. */
bool nc_sema_require_unsafe(nc_sema *sm, nc_span span, const char *what);
/* Checks attributes: unknown names are E3040, known but unimplemented ones
 * E9001, implemented ones outside `allowed` E3041. Returns the flags of the
 * accepted ones. */
unsigned nc_sema_attrs(nc_sema *sm, const nc_attr *a, uint32_t n, unsigned allowed);

/* False, after E7010, on a target without floating point (the kernel). */
bool nc_sema_fp_allowed(nc_sema *sm, nc_span span);
/* The type a typedef names, resolving it on first use (E3005 on cycles). */
const nc_type *nc_sema_typedef(nc_sema *sm, nc_module_sym *ms);
/* The type named by a module symbol (struct, union, enum or typedef), or
 * NULL if it does not name a type. */
const nc_type *nc_sema_msym_type(nc_sema *sm, nc_module_sym *ms);

/* ---- types ---- */
/* D-055: a lifetime use; 'static, or one of sm->lt_scope's (recorded in
 * sm->lt_used). E3044 otherwise. */
bool nc_sema_lifetime(nc_sema *sm, nc_sym name, nc_span span);
/* The number of lifetime parameters of a struct or union. */
uint32_t nc_sema_agg_lifetimes(const nc_aggregate *agg);
/* Generic parameters: lifetimes are accepted (unique names, E3002); other
 * kinds are E9001 "<what> are not implemented". */
bool nc_sema_check_generics(nc_sema *sm, const nc_generics *g, const char *what, bool types_ok);
/* Resolves a written type; reports unsupported kinds (E9001) and unknown
 * names (E3001). Sets *is_const for a top-level `const`. */
const nc_type *nc_sema_resolve_type(nc_sema *sm, const nc_type_expr *te, bool *is_const);
/* Completes the layout of a struct, union or enum (and of an array's
 * element type). Returns false, reporting at `span`, if the type cannot be
 * used by value (opaque, recursive or erroneous). */
bool nc_sema_complete(nc_sema *sm, const nc_type *t, nc_span span);
/* Resolves a type that a value will have (variable, field, parameter,
 * return, element): complete and not void unless `allow_void`. */
const nc_type *nc_sema_value_type(nc_sema *sm, const nc_type_expr *te, bool *is_const, bool allow_void, const char *what);

/* ---- expressions ---- */
/* Type-check `*slot` in a value context. `expected` (may be NULL) guides
 * untyped constants. Assignments in value position are E4030. */
const nc_type *nc_check_value(nc_sema *sm, nc_expr **slot, const nc_type *expected);
/* Type-check an expression statement's expression (assignments allowed). */
void nc_check_expr_stmt(nc_sema *sm, nc_expr **slot);
/* Implicitly convert `*slot` to `to`, inserting an NC_E_IMPLICIT node or
 * fixing an untyped constant's type. Reports E4001 / E4041. `what`
 * describes the context ("initialiser of 'x'"). */
bool nc_coerce(nc_sema *sm, nc_expr **slot, const nc_type *to, const char *what);
/* Give an untyped constant its default type (i32 / f64). */
void nc_default_untyped(nc_sema *sm, nc_expr **slot);
bool nc_const_has_fn_addr(const nc_expr *e);
bool nc_sema_mentions_cparam(const nc_expr *e);
bool nc_sema_native_op(const nc_type *t, uint8_t op);
bool nc_sema_formattable(nc_sema *sm, const nc_type *t);
nc_fn_info *nc_sema_fn_instance_value(nc_sema *sm, nc_fn_info *g, const nc_type **targs, nc_span site, const nc_type **type);
/* Check a `bool` condition (E4020). */
void nc_check_condition(nc_sema *sm, nc_expr **slot);
/* Check an initialiser for a value of type `t`: an expression, or a list
 * for an aggregate. Lists become NC_E_AGGREGATE expressions; afterwards
 * in->kind is NC_INIT_EXPR. Returns false on error. */
bool nc_sema_check_init(nc_sema *sm, nc_init *in, const nc_type *t, const char *what);
/* Is the checked expression a constant (static initialisers, case values)? */
bool nc_is_constant_expr(const nc_expr *e);

/* ---- statements ---- */
/* Returns true if the statement cannot complete normally (always returns
 * or loops forever). */
bool nc_check_stmt(nc_sema *sm, nc_stmt *s);
/* asm statements (D-028): kernel mode, unsafe, operands and template. */
void nc_check_asm(nc_sema *sm, nc_stmt *s);

#endif
