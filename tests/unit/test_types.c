#include "unit.h"

#include "sema/types.h"

/* A struct with the given field types, laid out (its offsets do not matter). */
static const nc_type *mk_struct(nc_session *s, const nc_type *const *ft, uint32_t n, bool usend, bool usync)
{
    nc_aggregate *a = nc_arena_alloc(&s->arena, sizeof *a);
    memset(a, 0, sizeof *a);
    a->fields = nc_arena_alloc(&s->arena, (n ? n : 1) * sizeof *a->fields);
    memset(a->fields, 0, (n ? n : 1) * sizeof *a->fields);
    for (uint32_t i = 0; i < n; i++) a->fields[i].type = ft[i];
    a->nfields = n;
    a->state = NC_LAYOUT_DONE;
    a->unsafe_send = usend;
    a->unsafe_sync = usync;
    return nc_ty_new_aggregate(s, a);
}

/* Send and Sync (NOVAC_MEMORY_MODEL.md §8.2, D-071). */
static void test_send_sync(void)
{
    nc_session s;
    nc_session_init(&s, NULL);
    const nc_type *i32 = nc_ty_prim(NC_PRIM_I32);
    const nc_type *p = nc_ty_ptr(&s, i32, false);
    CHECK(nc_ty_is_send(i32) && nc_ty_is_sync(i32));
    CHECK(!nc_ty_is_send(p) && !nc_ty_is_sync(p));
    CHECK(!nc_ty_is_send(nc_ty_ptr(&s, i32, true)));

    const nc_type *f1[] = {p};
    const nc_type *raw = mk_struct(&s, f1, 1, false, false);      /* neither */
    const nc_type *send_only = mk_struct(&s, f1, 1, true, false); /* @unsafe_impl(Send) */
    const nc_type *sync_only = mk_struct(&s, f1, 1, false, true); /* @unsafe_impl(Sync) */
    CHECK(!nc_ty_is_send(raw) && !nc_ty_is_sync(raw));
    CHECK(nc_ty_is_send(send_only) && !nc_ty_is_sync(send_only));
    CHECK(!nc_ty_is_send(sync_only) && nc_ty_is_sync(sync_only));

    /* A shared reference or slice: Send and Sync iff the target is Sync. */
    CHECK(nc_ty_is_send(nc_ty_ref(&s, i32, true)) && nc_ty_is_sync(nc_ty_ref(&s, i32, true)));
    CHECK(!nc_ty_is_send(nc_ty_ref(&s, send_only, true)));
    CHECK(nc_ty_is_send(nc_ty_ref(&s, sync_only, true)) && nc_ty_is_sync(nc_ty_ref(&s, sync_only, true)));
    CHECK(!nc_ty_is_send(nc_ty_slice(&s, send_only, true)));
    CHECK(nc_ty_is_send(nc_ty_slice(&s, sync_only, true)));
    /* An exclusive one: Send iff the target is Send, Sync iff it is Sync. */
    CHECK(nc_ty_is_send(nc_ty_ref(&s, send_only, false)) && !nc_ty_is_sync(nc_ty_ref(&s, send_only, false)));
    CHECK(!nc_ty_is_send(nc_ty_ref(&s, sync_only, false)) && nc_ty_is_sync(nc_ty_ref(&s, sync_only, false)));
    CHECK(nc_ty_is_send(nc_ty_slice(&s, send_only, false)) && !nc_ty_is_send(nc_ty_slice(&s, sync_only, false)));

    /* Containers follow their elements; structs their fields. */
    CHECK(!nc_ty_is_send(nc_ty_array(&s, raw, 2)) && nc_ty_is_send(nc_ty_array(&s, i32, 2)));
    CHECK(!nc_ty_is_sync(nc_ty_optional(&s, raw)) && nc_ty_is_sync(nc_ty_optional(&s, i32)));
    CHECK(!nc_ty_is_send(nc_ty_result(&s, i32, raw)) && nc_ty_is_send(nc_ty_result(&s, i32, i32)));
    const nc_type *f2[] = {i32, nc_ty_ref(&s, sync_only, true)};
    const nc_type *holder = mk_struct(&s, f2, 2, false, false);
    CHECK(nc_ty_is_send(holder) && nc_ty_is_sync(holder));
    const nc_type *f3[] = {i32, send_only};
    const nc_type *mixed = mk_struct(&s, f3, 2, false, false);
    CHECK(nc_ty_is_send(mixed) && !nc_ty_is_sync(mixed));
    CHECK(nc_ty_is_send(nc_ty_fn(&s, i32, NULL, 0, false)));

    /* A parameter has what its bounds say. */
    nc_type *t = nc_ty_new_param(&s, "T");
    CHECK(!nc_ty_is_send(t) && !nc_ty_is_sync(t));
    t->param_bounds = NC_PB_SEND;
    CHECK(nc_ty_is_send(t) && !nc_ty_is_sync(t));
    nc_session_free(&s);
}

/* Function types with the unsafe and variadic flags are distinct and
 * interned; a C function type is never marked unsafe (D-088). */
static void test_fn_flags(void)
{
    nc_session s;
    nc_session_init(&s, NULL);
    const nc_type *i32 = nc_ty_prim(NC_PRIM_I32);
    const nc_type *ps[] = {i32};
    const nc_type *safe = nc_ty_fn(&s, i32, ps, 1, false);
    const nc_type *uns = nc_ty_fn_ex(&s, i32, ps, 1, false, true, false);
    CHECK(safe != uns && uns->fn_unsafe && !safe->fn_unsafe);
    CHECK(uns == nc_ty_fn_ex(&s, i32, ps, 1, false, true, false));
    CHECK(strcmp(nc_type_name(uns), "i32 unsafe fn(i32)") == 0);
    const nc_type *var = nc_ty_fn_ex(&s, i32, ps, 1, true, false, true);
    CHECK(var->fn_variadic && var != nc_ty_fn(&s, i32, ps, 1, true));
    CHECK(strcmp(nc_type_name(var), "@callconv(c) i32 fn(i32, ...)") == 0);
    CHECK(nc_ty_fn_ex(&s, i32, ps, 1, true, true, false) == nc_ty_fn(&s, i32, ps, 1, true));
    nc_session_free(&s);
}

void test_types(void)
{
    test_send_sync();
    test_fn_flags();
}
