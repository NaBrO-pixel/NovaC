/* Module structure and top-level declarations (NOVAC_GRAMMAR.md §3). */
#include "parse/parser_internal.h"

#include <string.h>

typedef NC_VEC(nc_attr) attr_vec;

static void parse_attrs(nc_parser *p, attr_vec *out)
{
    while (nc_p_at(p, NC_T_AT) && !nc_p_at_callconv(p, p->pos)) {
        const nc_token *at = nc_p_advance(p);
        nc_attr a = {0};
        a.span = at->span;
        if (!nc_p_at(p, NC_T_IDENT)) {
            /* Drop the stray '@' and parse what follows normally. */
            char found[160];
            nc_p_describe(p, nc_p_cur(p), found, sizeof found);
            nc_p_recoverable(p, at->span, "E2001", "expected an attribute name after '@', found %s", found);
            continue;
        }
        a.name = nc_p_advance(p)->v.sym;
        if (nc_p_accept(p, NC_T_LPAREN)) {
            a.has_parens = true;
            NC_VEC(nc_attr_arg) args = {0};
            if (!nc_p_at(p, NC_T_RPAREN)) {
                do {
                    nc_attr_arg arg = {0};
                    if (nc_p_at(p, NC_T_IDENT) && nc_p_peek(p, 1)->kind == NC_T_ASSIGN) {
                        arg.name = nc_p_advance(p)->v.sym;
                        nc_p_advance(p);
                    }
                    arg.value = nc_parse_expr(p);
                    nc_vec_push(&args, arg);
                } while (nc_p_accept(p, NC_T_COMMA) && !p->panic);
            }
            nc_p_expect(p, NC_T_RPAREN, "')' to close the attribute arguments");
            a.nargs = (uint32_t)args.len;
            a.args = args.len ? nc_arena_memdup(&p->s->arena, args.data, args.len * sizeof *args.data) : NULL;
            nc_vec_free(&args);
        }
        a.span = nc_span_join(a.span, nc_p_prev(p)->span);
        nc_vec_push(out, a);
        if (p->panic) return;
    }
}

static void store_attrs(nc_parser *p, attr_vec *v, nc_attr **out, uint32_t *n)
{
    *n = (uint32_t)v->len;
    *out = v->len ? nc_arena_memdup(&p->s->arena, v->data, v->len * sizeof *v->data) : NULL;
    nc_vec_free(v);
}

void nc_p_parse_attrs(nc_parser *p, nc_attr **out, uint32_t *n)
{
    attr_vec v = {0};
    parse_attrs(p, &v);
    store_attrs(p, &v, out, n);
}

static bool parse_path(nc_parser *p, nc_path *path);

/* `import a.b;` | `import a.b as x;` | `import a.b.{f, g as h};` (D-063) */
static void parse_import(nc_parser *p, nc_decl *d)
{
    nc_p_advance(p);
    d->kind = NC_D_IMPORT;
    NC_VEC(nc_sym) parts = {0};
    nc_path *path = &d->u.import.path;
    path->span = nc_p_cur_span(p);
    for (;;) {
        if (!nc_p_at(p, NC_T_IDENT)) {
            nc_p_expected(p, "a module name");
            break;
        }
        nc_vec_push(&parts, nc_p_advance(p)->v.sym);
        if (!nc_p_at(p, NC_T_DOT) || nc_p_peek(p, 1)->kind == NC_T_LBRACE) break;
        nc_p_advance(p);
    }
    path->count = (uint32_t)parts.len;
    path->parts = parts.len ? nc_arena_memdup(&p->s->arena, parts.data, parts.len * sizeof *parts.data) : NULL;
    path->span = nc_span_join(path->span, nc_p_prev(p)->span);
    nc_vec_free(&parts);
    if (p->panic) return;
    if (nc_p_at(p, NC_T_DOT)) {
        nc_p_advance(p);
        nc_p_advance(p); /* '{' */
        d->u.import.has_items = true;
        NC_VEC(nc_import_item) items = {0};
        while (!nc_p_at(p, NC_T_RBRACE) && !nc_p_at(p, NC_T_EOF)) {
            if (!nc_p_at(p, NC_T_IDENT)) {
                nc_p_expected(p, "a name to import");
                break;
            }
            const nc_token *id = nc_p_advance(p);
            nc_import_item it = {id->v.sym, 0, id->span};
            if (nc_p_accept(p, NC_T_KW_AS)) {
                if (nc_p_at(p, NC_T_IDENT)) {
                    it.alias = nc_p_advance(p)->v.sym;
                    it.span = nc_span_join(it.span, nc_p_prev(p)->span);
                } else {
                    nc_p_expected(p, "a name after `as`");
                    break;
                }
            }
            nc_vec_push(&items, it);
            if (!nc_p_accept(p, NC_T_COMMA)) break;
        }
        d->u.import.nitems = (uint32_t)items.len;
        d->u.import.items = items.len ? nc_arena_memdup(&p->s->arena, items.data, items.len * sizeof *items.data) : NULL;
        nc_vec_free(&items);
        if (!p->panic) nc_p_expect(p, NC_T_RBRACE, "'}' after the imported names");
        if (p->panic) { /* leave the `;` to the declaration-level recovery */
            while (!nc_p_at(p, NC_T_RBRACE) && !nc_p_at(p, NC_T_SEMI) && !nc_p_at(p, NC_T_EOF)) nc_p_advance(p);
            nc_p_accept(p, NC_T_RBRACE);
            return;
        }
        if (!d->u.import.nitems) nc_p_recoverable(p, nc_p_prev(p)->span, "E2001", "an import list names at least one item");
    } else if (nc_p_accept(p, NC_T_KW_AS)) {
        if (nc_p_at(p, NC_T_IDENT)) {
            const nc_token *id = nc_p_advance(p);
            d->u.import.alias = id->v.sym;
            d->u.import.alias_span = id->span;
        } else {
            nc_p_expected(p, "a name after `as`");
            return;
        }
    }
    nc_p_expect(p, NC_T_SEMI, "';' after the import");
}

static bool parse_path(nc_parser *p, nc_path *path)
{
    NC_VEC(nc_sym) parts = {0};
    path->span = nc_p_cur_span(p);
    bool ok = true;
    do {
        if (!nc_p_at(p, NC_T_IDENT)) {
            nc_p_expected(p, "a module name");
            ok = false;
            break;
        }
        nc_vec_push(&parts, nc_p_advance(p)->v.sym);
    } while (nc_p_accept(p, NC_T_DOT));
    path->count = (uint32_t)parts.len;
    path->parts = parts.len ? nc_arena_memdup(&p->s->arena, parts.data, parts.len * sizeof *parts.data) : NULL;
    path->span = nc_span_join(path->span, nc_p_prev(p)->span);
    nc_vec_free(&parts);
    return ok;
}

/* at '<': `<'a, T: Bound + Other, constexpr usize N>`. */
static void parse_generic_params(nc_parser *p, nc_generics *g)
{
    const nc_token *open = nc_p_advance(p);
    NC_VEC(nc_generic_param) ps = {0};
    if (!nc_p_at(p, NC_T_GT)) {
        do {
            nc_generic_param gp = {0};
            gp.span = nc_p_cur(p)->span;
            if (nc_p_accept(p, NC_T_KW_CONSTEXPR)) {
                gp.kind = NC_GP_CONST;
                gp.type = nc_parse_type(p);
                if (nc_p_at(p, NC_T_IDENT)) gp.name = nc_p_advance(p)->v.sym;
                else nc_p_expected(p, "a constant parameter name");
            } else if (nc_p_at(p, NC_T_LIFETIME)) {
                gp.kind = NC_GP_LIFETIME;
                gp.name = nc_p_advance(p)->v.sym;
            } else if (nc_p_at(p, NC_T_IDENT)) {
                gp.kind = NC_GP_TYPE;
                gp.name = nc_p_advance(p)->v.sym;
                if (nc_p_accept(p, NC_T_COLON)) {
                    NC_VEC(nc_path) bs = {0};
                    do {
                        nc_path bound = {0};
                        parse_path(p, &bound);
                        nc_vec_push(&bs, bound);
                    } while (nc_p_accept(p, NC_T_PLUS) && !p->panic);
                    gp.nbounds = (uint32_t)bs.len;
                    gp.bounds = nc_arena_memdup(&p->s->arena, bs.data, bs.len * sizeof *bs.data);
                    nc_vec_free(&bs);
                }
            } else {
                nc_p_expected(p, "a generic parameter");
                break;
            }
            gp.span = nc_span_join(gp.span, nc_p_prev(p)->span);
            nc_vec_push(&ps, gp);
        } while (nc_p_accept(p, NC_T_COMMA) && !p->panic);
    }
    nc_p_expect(p, NC_T_GT, "'>' to close the generic parameter list");
    g->n = (uint32_t)ps.len;
    g->params = ps.len ? nc_arena_memdup(&p->s->arena, ps.data, ps.len * sizeof *ps.data) : NULL;
    g->span = nc_span_join(open->span, nc_p_prev(p)->span);
    if (!g->n) {
        /* `<>`: keep the span so that sema can reject it */
        g->params = nc_arena_alloc(&p->s->arena, sizeof *g->params);
        memset(g->params, 0, sizeof *g->params);
        g->params[0].kind = NC_GP_TYPE;
        g->params[0].span = g->span;
        g->n = 1;
    }
    nc_vec_free(&ps);
}

static void parse_params(nc_parser *p, nc_decl *d)
{
    NC_VEC(nc_param) params = {0};
    if (nc_p_at(p, NC_T_KW_VOID) && nc_p_peek(p, 1)->kind == NC_T_RPAREN) {
        nc_p_advance(p); /* `(void)` is an empty list, as in C */
    } else if (!nc_p_at(p, NC_T_RPAREN)) {
        do {
            if (nc_p_accept(p, NC_T_ELLIPSIS)) {
                d->u.fn.variadic = true;
                break;
            }
            nc_param prm = {0};
            prm.span = nc_p_cur_span(p);
            prm.type = nc_parse_type(p);
            if (nc_p_at(p, NC_T_KW_SELF)) {
                nc_p_advance(p);
                prm.is_self = true;
            } else if (nc_p_at(p, NC_T_IDENT)) {
                prm.name = nc_p_advance(p)->v.sym;
            } else {
                nc_p_expected(p, "a parameter name");
                break;
            }
            prm.span = nc_span_join(prm.span, nc_p_prev(p)->span);
            nc_vec_push(&params, prm);
        } while (nc_p_accept(p, NC_T_COMMA) && !p->panic);
    }
    nc_p_expect(p, NC_T_RPAREN, "')' to close the parameter list");
    d->u.fn.nparams = (uint32_t)params.len;
    d->u.fn.params = params.len ? nc_arena_memdup(&p->s->arena, params.data, params.len * sizeof *params.data) : NULL;
    nc_vec_free(&params);
}

static nc_decl *parse_function(nc_parser *p, nc_decl *d)
{
    d->kind = NC_D_FUNCTION;
    if (nc_p_accept(p, NC_T_KW_EXTERN)) {
        d->u.fn.has_extern = true;
        if (nc_p_at(p, NC_T_STRING_LIT)) d->u.fn.extern_abi = nc_p_advance(p)->v.sym;
        else nc_p_expected(p, "an ABI string such as \"C\" after 'extern'");
    }
    d->u.fn.is_unsafe = nc_p_accept(p, NC_T_KW_UNSAFE);
    d->u.fn.ret = nc_parse_type(p);
    if (!nc_p_at(p, NC_T_IDENT)) {
        nc_p_expected(p, "a function name");
        return d;
    }
    const nc_token *name = nc_p_advance(p);
    d->u.fn.name = name->v.sym;
    d->u.fn.name_span = name->span;
    if (nc_p_at(p, NC_T_ASSIGN) || nc_p_at(p, NC_T_SEMI) || nc_p_at(p, NC_T_COMMA)) {
        if (nc_p_error(p, name->span, "E2001", "expected '(' after the function name '%s'",
                       nc_sym_str(&p->s->strtab, d->u.fn.name)))
            nc_diag_help(&p->s->diag, "module-level variables are declared with `static` (Phase 4)");
        return d;
    }
    if (nc_p_at(p, NC_T_LT)) parse_generic_params(p, &d->u.fn.gen);
    if (!nc_p_expect(p, NC_T_LPAREN, "'(' after the function name")) return d;
    parse_params(p, d);
    if (p->panic) return d;
    if (nc_p_at(p, NC_T_LBRACE)) {
        d->u.fn.body = nc_parse_block(p);
    } else if (!nc_p_accept(p, NC_T_SEMI)) {
        nc_p_expected(p, "'{' to begin the function body");
    }
    return d;
}

/* struct / union Name [<generics>] { fields } | struct Name; */
static void parse_aggregate(nc_parser *p, nc_decl *d, bool is_union)
{
    d->kind = is_union ? NC_D_UNION : NC_D_STRUCT;
    nc_p_advance(p); /* struct / union */
    if (!nc_p_at(p, NC_T_IDENT)) {
        nc_p_expected(p, is_union ? "a union name" : "a struct name");
        return;
    }
    const nc_token *name = nc_p_advance(p);
    d->u.agg.name = name->v.sym;
    d->u.agg.name_span = name->span;
    if (nc_p_at(p, NC_T_LT)) {
        parse_generic_params(p, &d->u.agg.gen);
    }
    if (!is_union && nc_p_accept(p, NC_T_SEMI)) {
        d->u.agg.opaque = true;
        return;
    }
    if (!nc_p_expect(p, NC_T_LBRACE, "'{' to begin the fields")) return;
    NC_VEC(nc_field_decl) fields = {0};
    while (!nc_p_at(p, NC_T_RBRACE) && !nc_p_at(p, NC_T_EOF)) {
        nc_field_decl f = {0};
        attr_vec attrs = {0};
        parse_attrs(p, &attrs);
        store_attrs(p, &attrs, &f.attrs, &f.nattrs);
        f.span = nc_p_cur_span(p);
        f.is_public = nc_p_accept(p, NC_T_KW_PUBLIC);
        f.type = nc_parse_type(p);
        if (!nc_p_at(p, NC_T_IDENT)) {
            nc_p_expected(p, "a field name");
            break;
        }
        const nc_token *fn = nc_p_advance(p);
        f.name = fn->v.sym;
        f.span = fn->span;
        if (nc_p_at(p, NC_T_LBRACKET)) {
            uint32_t lo = nc_p_cur(p)->span.lo;
            while (nc_p_at(p, NC_T_LBRACKET)) nc_p_skip_balanced(p);
            uint32_t hi = nc_p_prev(p)->span.hi;
            const char *src = nc_source_get(&p->s->sources, p->file)->data;
            if (nc_p_recoverable(p, (nc_span){p->file, lo, hi}, "E2020",
                                 "array dimensions are written on the type, not after the name"))
                nc_diag_help(&p->s->diag, "write `T%.*s %s` (D-005)", (int)(hi - lo), src + lo,
                             nc_sym_str(&p->s->strtab, f.name));
        }
        nc_vec_push(&fields, f);
        if (!nc_p_expect(p, NC_T_SEMI, "';' after the field")) break;
    }
    nc_p_expect(p, NC_T_RBRACE, "'}' to close the fields");
    nc_p_accept(p, NC_T_SEMI); /* C habit `struct S { ... };` */
    d->u.agg.nfields = (uint32_t)fields.len;
    d->u.agg.fields = fields.len ? nc_arena_memdup(&p->s->arena, fields.data, fields.len * sizeof *fields.data) : NULL;
    nc_vec_free(&fields);
}

/* enum Name [: type] { A, B = expr, ... } */
static void parse_enum(nc_parser *p, nc_decl *d)
{
    d->kind = NC_D_ENUM;
    nc_p_advance(p);
    if (!nc_p_at(p, NC_T_IDENT)) {
        nc_p_expected(p, "an enum name");
        return;
    }
    const nc_token *name = nc_p_advance(p);
    d->u.en.name = name->v.sym;
    d->u.en.name_span = name->span;
    if (nc_p_accept(p, NC_T_COLON)) d->u.en.underlying = nc_parse_type(p);
    if (!nc_p_expect(p, NC_T_LBRACE, "'{' to begin the enumerators")) return;
    NC_VEC(nc_enumerator_decl) items = {0};
    while (!nc_p_at(p, NC_T_RBRACE) && !nc_p_at(p, NC_T_EOF)) {
        nc_enumerator_decl it = {0};
        if (!nc_p_at(p, NC_T_IDENT)) {
            nc_p_expected(p, "an enumerator name");
            break;
        }
        const nc_token *t = nc_p_advance(p);
        it.name = t->v.sym;
        it.span = t->span;
        if (nc_p_accept(p, NC_T_ASSIGN)) it.value = nc_parse_expr(p);
        nc_vec_push(&items, it);
        if (!nc_p_accept(p, NC_T_COMMA)) break;
    }
    nc_p_expect(p, NC_T_RBRACE, "'}' to close the enumerators");
    nc_p_accept(p, NC_T_SEMI);
    d->u.en.nitems = (uint32_t)items.len;
    d->u.en.items = items.len ? nc_arena_memdup(&p->s->arena, items.data, items.len * sizeof *items.data) : NULL;
    nc_vec_free(&items);
}

/* typedef T Name;   static T name [= init];   constexpr T NAME = expr; */
static void parse_var_like(nc_parser *p, nc_decl *d, nc_decl_kind kind)
{
    d->kind = kind;
    nc_p_advance(p);
    d->u.var.type = nc_parse_type(p);
    if (!nc_p_at(p, NC_T_IDENT)) {
        nc_p_expected(p, kind == NC_D_TYPEDEF ? "the name of the type alias" : "a name");
        return;
    }
    const nc_token *name = nc_p_advance(p);
    d->u.var.name = name->v.sym;
    d->u.var.name_span = name->span;
    if (kind != NC_D_TYPEDEF && nc_p_accept(p, NC_T_ASSIGN)) {
        if (kind == NC_D_CONSTEXPR) {
            nc_init *in = nc_p_alloc(p, sizeof *in);
            in->kind = NC_INIT_EXPR;
            in->expr = nc_parse_expr(p);
            in->span = in->expr->span;
            d->u.var.init = in;
        } else {
            d->u.var.init = nc_parse_initializer(p);
        }
    } else if (kind == NC_D_CONSTEXPR) {
        nc_p_expected(p, "'=' and a value: a constexpr needs one");
        return;
    }
    nc_p_expect(p, NC_T_SEMI, "';'");
}

/* impl [<generics>] Type [for Type] { [attrs] [public] function... } */
/* The `{ functions }` of an impl block or an interface. */
static void parse_items(nc_parser *p, nc_decl *d, nc_decl ***out, uint32_t *n, const char *what);

static void parse_impl(nc_parser *p, nc_decl *d)
{
    d->kind = NC_D_IMPL;
    nc_p_advance(p); /* impl */
    if (nc_p_at(p, NC_T_LT)) {
        parse_generic_params(p, &d->u.impl.gen);
    }
    nc_type_expr *first = nc_parse_type(p);
    if (nc_p_accept(p, NC_T_KW_FOR)) {
        d->u.impl.iface = first;
        d->u.impl.target = nc_parse_type(p);
    } else {
        d->u.impl.target = first;
    }
    if (!nc_p_expect(p, NC_T_LBRACE, "'{' to begin the impl block")) return;
    parse_items(p, d, &d->u.impl.items, &d->u.impl.nitems, "'}' to close the impl block");
}

/* interface Name [<generics>] { R m(params); ... } (D-061) */
static void parse_interface(nc_parser *p, nc_decl *d)
{
    d->kind = NC_D_INTERFACE;
    nc_p_advance(p); /* interface */
    if (!nc_p_at(p, NC_T_IDENT)) {
        nc_p_expected(p, "an interface name");
        return;
    }
    const nc_token *name = nc_p_advance(p);
    d->u.iface.name = name->v.sym;
    d->u.iface.name_span = name->span;
    if (nc_p_at(p, NC_T_LT)) parse_generic_params(p, &d->u.iface.gen);
    if (!nc_p_expect(p, NC_T_LBRACE, "'{' to begin the interface")) return;
    parse_items(p, d, &d->u.iface.items, &d->u.iface.nitems, "'}' to close the interface");
}

static void parse_items(nc_parser *p, nc_decl *d, nc_decl ***out, uint32_t *n, const char *what)
{
    NC_VEC(nc_decl *) items = {0};
    attr_vec attrs = {0};
    while (!nc_p_at(p, NC_T_RBRACE) && !nc_p_at(p, NC_T_EOF)) {
        uint32_t before = p->pos;
        parse_attrs(p, &attrs);
        nc_decl *m = nc_p_alloc(p, sizeof *m);
        m->span = attrs.len ? attrs.data[0].span : nc_p_cur_span(p);
        store_attrs(p, &attrs, &m->attrs, &m->nattrs);
        attrs.len = 0;
        m->is_public = nc_p_accept(p, NC_T_KW_PUBLIC);
        parse_function(p, m);
        if (m->kind == NC_D_FUNCTION) m->u.fn.impl = d;
        nc_vec_push(&items, m);
        if (p->panic) {
            nc_p_skip_decl(p);
            p->panic = false;
        }
        if (p->pos == before) nc_p_advance(p);
    }
    nc_vec_free(&attrs);
    nc_p_expect(p, NC_T_RBRACE, what);
    *n = (uint32_t)items.len;
    *out = items.len ? nc_arena_memdup(&p->s->arena, items.data, items.len * sizeof *items.data) : NULL;
    nc_vec_free(&items);
}

static nc_decl *parse_top_decl(nc_parser *p, attr_vec *attrs)
{
    nc_decl *d = nc_p_alloc(p, sizeof *d);
    d->span = attrs->len ? attrs->data[0].span : nc_p_cur_span(p);
    store_attrs(p, attrs, &d->attrs, &d->nattrs);
    d->is_public = nc_p_accept(p, NC_T_KW_PUBLIC);
    const nc_token *t = nc_p_cur(p);
    switch (t->kind) {
    case NC_T_KW_STRUCT: parse_aggregate(p, d, false); break;
    case NC_T_KW_UNION: parse_aggregate(p, d, true); break;
    case NC_T_KW_ENUM: parse_enum(p, d); break;
    case NC_T_KW_TYPEDEF: parse_var_like(p, d, NC_D_TYPEDEF); break;
    case NC_T_KW_STATIC: parse_var_like(p, d, NC_D_STATIC); break;
    case NC_T_KW_CONSTEXPR: {
        /* `constexpr R f(` or `constexpr R f<`: a function (D-059). */
        uint32_t after = nc_skip_type(p, p->pos + 1);
        if (after != UINT32_MAX && after + 1 < p->count && p->toks[after].kind == NC_T_IDENT &&
            (p->toks[after + 1].kind == NC_T_LPAREN || p->toks[after + 1].kind == NC_T_LT)) {
            nc_p_advance(p);
            parse_function(p, d);
            if (d->kind == NC_D_FUNCTION) d->u.fn.is_constexpr = true;
        } else {
            parse_var_like(p, d, NC_D_CONSTEXPR);
        }
        break;
    }
    case NC_T_KW_IMPL: parse_impl(p, d); break;
    case NC_T_KW_INTERFACE: parse_interface(p, d); break;
    case NC_T_KW_IMPORT: parse_import(p, d); break;
    case NC_T_KW_EXTERN: parse_function(p, d); break;
    case NC_T_KW_ASM:
        /* asm ( STRING ) ; at module level: no operands (F-606) */
        nc_p_advance(p);
        d->kind = NC_D_ASM;
        if (nc_p_at(p, NC_T_KW_VOLATILE)) {
            nc_p_recoverable(p, nc_p_cur_span(p), "E2001", "module-level `asm` cannot be `volatile`");
            nc_p_advance(p);
        }
        if (!nc_p_expect(p, NC_T_LPAREN, "'(' after 'asm'")) break;
        if (!nc_p_at(p, NC_T_STRING_LIT)) {
            nc_p_expected(p, "the assembly string");
            break;
        }
        d->u.asm_text = nc_p_advance(p)->v.sym;
        if (nc_p_at(p, NC_T_COLON)) {
            nc_p_error(p, nc_p_cur_span(p), "E2001", "module-level `asm` takes no operands or clobbers");
            break;
        }
        nc_p_expect(p, NC_T_RPAREN, "')' to close the asm declaration");
        nc_p_expect(p, NC_T_SEMI, "';'");
        break;
    case NC_T_KW_MODULE:
        nc_p_error(p, t->span, "E2001", "the module declaration must be the first declaration in the file");
        d->kind = NC_D_UNSUPPORTED;
        d->u.unsupported = "module";
        nc_p_skip_decl(p);
        break;
    default:
        if (t->kind == NC_T_KW_UNSAFE || nc_skip_type(p, p->pos) != UINT32_MAX) {
            parse_function(p, d);
        } else {
            nc_p_expected(p, "a declaration");
            d->kind = NC_D_UNSUPPORTED;
            d->u.unsupported = "error";
            nc_p_skip_decl(p);
        }
    }
    d->span = nc_span_join(d->span, nc_p_prev(p)->span);
    return d;
}

typedef NC_VEC(nc_decl *) decl_vec;

/* extern "C" { prototypes and statics } (NOVAC_ABI.md §11.1): each becomes
 * a declaration of its own. A static there is imported (D-051). */
static void parse_extern_block(nc_parser *p, attr_vec *outer, decl_vec *decls)
{
    if (outer->len) nc_p_error(p, outer->data[0].span, "E2001", "attributes cannot apply to an `extern` block");
    outer->len = 0;
    nc_p_advance(p); /* extern */
    nc_sym abi = nc_p_advance(p)->v.sym;
    nc_p_advance(p); /* { */
    attr_vec attrs = {0};
    while (!nc_p_at(p, NC_T_RBRACE) && !nc_p_at(p, NC_T_EOF)) {
        uint32_t before = p->pos;
        parse_attrs(p, &attrs);
        nc_decl *d = nc_p_alloc(p, sizeof *d);
        d->span = attrs.len ? attrs.data[0].span : nc_p_cur_span(p);
        store_attrs(p, &attrs, &d->attrs, &d->nattrs);
        attrs.len = 0;
        d->is_public = nc_p_accept(p, NC_T_KW_PUBLIC);
        if (nc_p_at(p, NC_T_KW_EXTERN)) nc_p_error(p, nc_p_cur_span(p), "E2001", "`extern` is already given by the block");
        if (nc_p_at(p, NC_T_KW_STATIC)) {
            parse_var_like(p, d, NC_D_STATIC);
            d->u.var.in_extern_block = true;
            d->u.var.extern_abi = abi;
            if (d->u.var.init)
                nc_p_error(p, d->u.var.init->span, "E2001",
                           "a static in an `extern` block is defined in C: it cannot have an initialiser");
            nc_vec_push(decls, d);
            if (p->panic) {
                nc_p_skip_decl(p);
                p->panic = false;
            }
            if (p->pos == before) nc_p_advance(p);
            continue;
        }
        parse_function(p, d);
        d->u.fn.has_extern = true;
        d->u.fn.in_extern_block = true;
        d->u.fn.extern_abi = abi;
        if (d->u.fn.body)
            nc_p_error(p, d->u.fn.name_span, "E2001", "a function in an `extern` block is a declaration: end it with ';'");
        nc_vec_push(decls, d);
        if (p->panic) {
            nc_p_skip_decl(p);
            p->panic = false;
        }
        if (p->pos == before) nc_p_advance(p);
    }
    nc_vec_free(&attrs);
    nc_p_expect(p, NC_T_RBRACE, "'}' to close the `extern` block");
}

nc_module_ast *nc_parse(nc_session *s, uint32_t file, nc_token_list toks)
{
    nc_parser p;
    memset(&p, 0, sizeof p);
    p.s = s;
    p.file = file;
    p.toks = toks.tokens;
    p.count = toks.count;
    p.sym_underscore = nc_intern_cstr(&s->strtab, "_");

    nc_module_ast *m = nc_arena_alloc(&s->arena, sizeof *m);
    m->file = file;

    attr_vec attrs = {0};
    parse_attrs(&p, &attrs);
    if (nc_p_at(&p, NC_T_KW_MODULE)) {
        nc_p_advance(&p);
        m->has_module_decl = true;
        store_attrs(&p, &attrs, &m->attrs, &m->nattrs);
        parse_path(&p, &m->name);
        nc_p_expect(&p, NC_T_SEMI, "';' after the module declaration");
        if (p.panic) {
            nc_p_skip_decl(&p);
            p.panic = false;
        }
    }

    decl_vec decls = {0};
    bool other_decls = false;
    while (!nc_p_at(&p, NC_T_EOF)) {
        uint32_t before = p.pos;
        if (!attrs.len) parse_attrs(&p, &attrs);
        if (nc_p_at(&p, NC_T_EOF)) {
            if (attrs.len)
                nc_p_error(&p, attrs.data[attrs.len - 1].span, "E2001", "attribute is not followed by a declaration");
            break;
        }
        if (nc_p_at(&p, NC_T_KW_EXTERN) && nc_p_peek(&p, 1)->kind == NC_T_STRING_LIT &&
            nc_p_peek(&p, 2)->kind == NC_T_LBRACE) {
            parse_extern_block(&p, &attrs, &decls);
            continue;
        }
        bool is_import = nc_p_at(&p, NC_T_KW_IMPORT) || (nc_p_at(&p, NC_T_KW_PUBLIC) && nc_p_peek(&p, 1)->kind == NC_T_KW_IMPORT);
        if (is_import && other_decls)
            nc_p_recoverable(&p, nc_p_cur_span(&p), "E2001", "imports come before the module's other declarations");
        other_decls |= !is_import;
        nc_decl *d = parse_top_decl(&p, &attrs);
        nc_vec_push(&decls, d);
        if (p.panic) {
            if (d->kind != NC_D_UNSUPPORTED) nc_p_skip_decl(&p);
            p.panic = false;
        }
        if (p.pos == before) nc_p_advance(&p);
    }
    nc_vec_free(&attrs);
    m->ndecls = (uint32_t)decls.len;
    m->decls = decls.len ? nc_arena_memdup(&s->arena, decls.data, decls.len * sizeof *decls.data) : NULL;
    nc_vec_free(&decls);
    return m;
}
