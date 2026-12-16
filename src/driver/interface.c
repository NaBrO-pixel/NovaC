/* .nci interface files (NOVAC_COMPILER_ARCHITECTURE.md §8, D-064): a
 * module's declarations as written, with the bodies of functions that
 * importers never compile replaced by `;`. Generic and constexpr
 * functions keep their bodies: importers instantiate or evaluate them. */
#include "driver/interface.h"

#include <stdlib.h>
#include <string.h>

#include "session/session.h"
#include "support/vec.h"

typedef struct sbuf {
    char *p;
    size_t len, cap;
} sbuf;

static void put(sbuf *b, const char *s, size_t n)
{
    if (b->len + n + 1 > b->cap) {
        b->cap = (b->len + n + 1) * 2;
        b->p = nc_xrealloc(b->p, b->cap);
    }
    memcpy(b->p + b->len, s, n);
    b->len += n;
    b->p[b->len] = 0;
}

static void puts_(sbuf *b, const char *s) { put(b, s, strlen(s)); }

typedef struct cut {
    uint32_t lo, hi; /* the body's bytes, replaced by ";" */
} cut;

typedef NC_VEC(cut) cut_vec;

/* Importers compile generic functions (and methods of generic impls) for
 * their own instances and evaluate constexpr functions. */
static bool keeps_body(const nc_decl *d, bool generic_impl)
{
    return generic_impl || d->u.fn.is_constexpr || d->u.fn.gen.n > 0;
}

static void fn_cut(const nc_decl *d, bool generic_impl, cut_vec *cuts)
{
    if (d->kind != NC_D_FUNCTION || !d->u.fn.body || keeps_body(d, generic_impl)) return;
    cut c = {d->u.fn.body->span.lo, d->u.fn.body->span.hi};
    nc_vec_push(cuts, c);
}

/* The text of span `sp`, less the cuts inside it (in order). */
static void put_span(sbuf *b, const char *src, nc_span sp, const cut_vec *cuts)
{
    uint32_t at = sp.lo;
    for (size_t i = 0; i < cuts->len; i++) {
        const cut *c = &cuts->data[i];
        if (c->lo < at || c->hi > sp.hi) continue;
        uint32_t end = c->lo;
        while (end > at && (src[end - 1] == ' ' || src[end - 1] == '\t' || src[end - 1] == '\n')) end--;
        put(b, src + at, end - at);
        puts_(b, ";");
        at = c->hi;
    }
    put(b, src + at, sp.hi - at);
}

char *nc_interface_text(nc_session *s, const nc_module_ast *m, size_t *len)
{
    const nc_source_file *f = nc_source_get(&s->sources, m->file);
    const char *src = f->data;
    sbuf b = {0};
    puts_(&b, "");
    /* For a .nci file, the text after its header line. */
    uint32_t start = 0;
    if (m->is_interface) {
        size_t bl;
        const char *body = nc_interface_body(src, f->len, &bl);
        if (body) start = (uint32_t)(body - src);
    }
    /* The module declaration and what precedes it (its attributes, the
     * file's leading comments). */
    if (m->has_module_decl && m->name.span.file == m->file) {
        uint32_t end = m->name.span.hi;
        while (end < f->len && src[end] != ';') end++;
        if (end < f->len) end++;
        put(&b, src + start, end - start);
        puts_(&b, "\n");
    }
    uint32_t n = m->nsource_decls ? m->nsource_decls : m->ndecls;
    for (uint32_t i = 0; i < n; i++) {
        const nc_decl *d = m->decls[i];
        if (d->kind == NC_D_UNSUPPORTED || d->kind == NC_D_ASM || d->span.file != m->file) continue;
        cut_vec cuts = {0};
        fn_cut(d, false, &cuts);
        if (d->kind == NC_D_IMPL)
            for (uint32_t k = 0; k < d->u.impl.nitems; k++) fn_cut(d->u.impl.items[k], d->u.impl.gen.n > 0, &cuts);
        bool in_block = (d->kind == NC_D_FUNCTION && d->u.fn.in_extern_block) ||
                        (d->kind == NC_D_STATIC && d->u.var.in_extern_block);
        if (in_block) puts_(&b, "extern \"C\" { ");
        put_span(&b, src, d->span, &cuts);
        if (in_block) puts_(&b, " }");
        puts_(&b, "\n");
        nc_vec_free(&cuts);
    }
    *len = b.len;
    return b.p;
}

uint64_t nc_interface_hash(const char *text, size_t len)
{
    uint64_t h = 0xcbf29ce484222325ull; /* FNV-1a */
    for (size_t i = 0; i < len; i++) {
        h ^= (unsigned char)text[i];
        h *= 0x100000001b3ull;
    }
    return h;
}

const char *nc_interface_body(const char *text, size_t len, size_t *body_len)
{
    size_t hl = strlen(NC_INTERFACE_HEADER);
    if (len <= hl || memcmp(text, NC_INTERFACE_HEADER, hl) != 0) return NULL;
    if (text[hl] != ';' && text[hl] != '\n' && text[hl] != ' ') return NULL; /* "...interface 12" */
    const char *nl = memchr(text, '\n', len);
    if (!nl) return NULL;
    *body_len = len - (size_t)(nl + 1 - text);
    return nl + 1;
}
