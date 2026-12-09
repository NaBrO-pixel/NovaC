#include "session/session.h"

void nc_session_init(nc_session *s, FILE *diag_out)
{
    nc_source_init(&s->sources);
    nc_strtab_init(&s->strtab);
    nc_arena_init(&s->arena);
    nc_diag_init(&s->diag, &s->sources, diag_out);
    s->types = NULL;
    s->max_mode = 2; /* no limit */
    s->defines = NULL;   /* no -D */
    s->ndefines = 0;
    s->features = NULL;
    s->nfeatures = 0;
    s->cfg_debug = false;
    s->target = NULL;
    s->c_void = NULL;
    s->c_header_out = NULL; /* only --emit=c-header sets it */
}

void nc_session_free(nc_session *s)
{
    nc_arena_free(&s->arena);
    nc_strtab_free(&s->strtab);
    nc_source_free(&s->sources);
}
