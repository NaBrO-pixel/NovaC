/* ncc: the NovaC compiler driver (NOVAC_COMPILER_ARCHITECTURE.md §11).
 *
 * Exit status: 0 success; 1 compilation errors; 2 command-line errors;
 * 3 internal compiler error. */
#define _POSIX_C_SOURCE 200809L /* mkstemp, close, unlink */
#include "codegen/codegen.h"
#include "driver/frontend.h"
#include "driver/link.h"
#include "driver/options.h"
#include "driver/version.h"

#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* "dir/name.nc" -> "name.<ext>" in the current directory. */
static char *derived_name(const char *input, const char *ext)
{
    const char *base = strrchr(input, '/');
    base = base ? base + 1 : input;
    const char *dot = strrchr(base, '.');
    size_t len = dot ? (size_t)(dot - base) : strlen(base);
    char *out = nc_xmalloc(len + strlen(ext) + 2);
    memcpy(out, base, len);
    out[len] = '.';
    strcpy(out + len + 1, ext);
    return out;
}

static bool has_main(nc_session *s, const nc_nir_module *m)
{
    for (uint32_t i = 0; i < m->nfns; i++)
        if (strcmp(nc_sym_str(&s->strtab, m->fns[i]->name), "main") == 0) return true;
    return false;
}

/* Compile every input; link when the action is NC_ACT_EXE. */
static bool compile(nc_session *s, const nc_options *o)
{
    nc_codegen_options cgo = {o->target,       o->cpu,          o->features,   o->opt,      o->fast_math, o->debug,
                              o->panic_minimal, o->stack_probes, o->stack_sizes, o->max_stack, o->lto,
                              o->profile_gen,   o->profile_use,  o->unwind_tables};
    if (o->action == NC_ACT_EXE && o->target->kernel) {
        nc_diag_error(&s->diag, NC_NO_SPAN, "E8007", "the target %s produces objects for the kernel's own link", o->target->name);
        nc_diag_help(&s->diag, "compile with -c and add the object to the kernel's build (NOVAC_ABI.md §10.2)");
        return false;
    }
    char **temps = NULL;
    int ntemps = 0;
    bool ok = true;
    bool any_main = false;
    nc_frontend_init_modules(s, o->import_dirs, o->nimport_dirs);

    /* The inputs; then, for an executable, every module they import whose
     * source was found (D-063). */
    for (int i = 0;; i++) {
        uint32_t file;
        const char *input;
        if (i >= o->ninputs) {
            if (o->action != NC_ACT_EXE || !ok || !nc_frontend_next_pending(s, &file)) break;
            input = nc_source_get(&s->sources, file)->name;
            goto loaded;
        }
        input = o->inputs[i];
        nc_load_result r = nc_source_load(&s->sources, o->inputs[i], &file);
        if (r != NC_LOAD_OK) {
            if (r == NC_LOAD_TOO_LARGE)
                nc_diag_error(&s->diag, NC_NO_SPAN, "E0005", "input file '%s' is too large (4 GiB or more)", o->inputs[i]);
            else
                nc_diag_error(&s->diag, NC_NO_SPAN, "E0001", "cannot read input file '%s'", o->inputs[i]);
            ok = false;
            continue;
        }
    loaded:;
        bool codegen = o->action == NC_ACT_EXE || o->action == NC_ACT_OBJ || o->action == NC_ACT_ASM ||
                       o->action == NC_ACT_LLVM_IR || o->action == NC_ACT_LLVM_BC;
        nc_nir_module *nm = NULL;
        if ((o->action == NC_ACT_C_HEADER || o->action == NC_ACT_NCI) && o->output) {
            /* The file is written only when the module checks cleanly. */
            char *buf = NULL;
            size_t len = 0;
            FILE *mem = open_memstream(&buf, &len);
            bool fe_ok = mem && nc_frontend_run(s, file, o->action, mem, NULL);
            if (mem) fclose(mem);
            if (fe_ok) {
                FILE *f = fopen(o->output, "w");
                bool wrote = f && fwrite(buf, 1, len, f) == len;
                if (f && fclose(f) != 0) wrote = false;
                if (!wrote) {
                    nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot write '%s'", o->output);
                    fe_ok = false;
                }
            }
            free(buf);
            ok &= fe_ok;
            if (s->diag.limit_reached) break;
            continue;
        }
        bool fe_ok = nc_frontend_run(s, file, o->action, stdout, codegen ? &nm : NULL);
        if (!fe_ok || !codegen) {
            ok &= fe_ok;
            nc_nir_free(nm);
            if (s->diag.limit_reached) break;
            continue;
        }
        any_main |= has_main(s, nm);

        char *path = NULL;
        nc_output_kind kind = NC_OUT_OBJ;
        switch (o->action) {
        case NC_ACT_LLVM_IR:
            kind = NC_OUT_LLVM_IR;
            path = o->output ? strdup(o->output) : NULL; /* default: stdout */
            break;
        case NC_ACT_LLVM_BC:
            kind = NC_OUT_LLVM_BC;
            path = o->output ? strdup(o->output) : derived_name(input, "bc");
            break;
        case NC_ACT_ASM:
            kind = NC_OUT_ASM;
            path = o->output ? strdup(o->output) : derived_name(input, "s");
            break;
        case NC_ACT_OBJ:
            path = o->output ? strdup(o->output) : derived_name(input, "o");
            break;
        default: { /* NC_ACT_EXE: a temporary object */
            const char *dir = getenv("TMPDIR");
            if (!dir || !*dir) dir = "/tmp";
            path = nc_xmalloc(strlen(dir) + 32);
            sprintf(path, "%s/ncc-XXXXXX", dir);
            int fd = mkstemp(path);
            if (fd < 0) {
                nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot create a temporary file in '%s'", dir);
                free(path);
                path = NULL;
                ok = false;
            } else {
                close(fd);
                temps = nc_xrealloc(temps, (size_t)(ntemps + 1) * sizeof *temps);
                temps[ntemps++] = path;
            }
            break;
        }
        }
        if (o->action != NC_ACT_EXE || path) ok &= nc_codegen(s, nm, &cgo, kind, path);
        if (o->action != NC_ACT_EXE) free(path);
        nc_nir_free(nm);
    }

    /* -fprofile-generate: compiler-rt's profile runtime writes the counters
     * at exit (D-073); NOVAC_PROFILE_RT names another archive. */
    const char **link_args = o->link_args;
    int nlink_args = o->nlink_args;
    char rt[512];
    if (ok && o->action == NC_ACT_EXE && o->profile_gen) {
        const char *env = getenv("NOVAC_PROFILE_RT");
        char arch[32];
        snprintf(arch, sizeof arch, "%s", o->target->triple);
        char *dash = strchr(arch, '-');
        if (dash) *dash = 0;
        if (env && *env) snprintf(rt, sizeof rt, "%s", env);
        else snprintf(rt, sizeof rt, "%s/libclang_rt.profile-%s.a", NC_CLANG_RT_DIR, arch);
        if (access(rt, R_OK) != 0) {
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8006", "-fprofile-generate needs the profile runtime '%s', which is missing", rt);
            nc_diag_help(&s->diag, "install compiler-rt for this target (e.g. libclang-rt-18-dev), or set NOVAC_PROFILE_RT");
            ok = false;
        } else {
            /* As clang does on Linux: the runtime's registration object is
             * reached only through this symbol. */
            link_args = nc_xcalloc((size_t)nlink_args + 3, sizeof *link_args);
            for (int i = 0; i < nlink_args; i++) link_args[i] = o->link_args[i];
            link_args[nlink_args++] = "-u"; /* understood by cc, ld and ld.lld alike */
            link_args[nlink_args++] = "__llvm_profile_runtime";
            link_args[nlink_args++] = rt;
        }
    }
    if (ok && o->action == NC_ACT_EXE) {
        /* main may come from a linked object; a freestanding program has its own entry (NOVAC_ABI.md §9.2) */
        if (!any_main && o->nlink_args == 0 && !nc_target_freestanding(o->target)) {
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8004", "no `main` function: an executable needs `i32 main()`");
            nc_diag_help(&s->diag, "to compile a module without `main`, use -c");
            ok = false;
        } else {
            if (o->lto && ntemps > 0) {
                /* The temporaries hold bitcode: one object replaces them (D-073). */
                const char *dir = getenv("TMPDIR");
                if (!dir || !*dir) dir = "/tmp";
                char *obj = nc_xmalloc(strlen(dir) + 32);
                sprintf(obj, "%s/ncc-lto-XXXXXX", dir);
                int fd = mkstemp(obj);
                if (fd < 0) {
                    nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot create a temporary file in '%s'", dir);
                    free(obj);
                    ok = false;
                } else {
                    close(fd);
                    ok = nc_codegen_lto(s, (const char *const *)temps, ntemps, &cgo, obj);
                    if (ok) ok = nc_link(s, o->target, o->linker, o->libnovac, (const char *const *)&obj, 1, link_args,
                                         nlink_args, o->output ? o->output : "a.out");
                    remove(obj);
                    free(obj);
                }
            } else {
                ok = nc_link(s, o->target, o->linker, o->libnovac, (const char *const *)temps, ntemps, link_args,
                             nlink_args, o->output ? o->output : "a.out");
            }
        }
    }
    if (link_args != o->link_args) free(link_args);
    for (int i = 0; i < ntemps; i++) {
        unlink(temps[i]);
        free(temps[i]);
    }
    free(temps);
    nc_frontend_free_modules(s);
    return ok;
}

int main(int argc, char **argv)
{
    nc_session s;
    nc_session_init(&s, stderr);

    nc_options opts;
    bool ok = nc_parse_options(argc, argv, &opts, &s.diag);
    int status = 0;
    if (!ok) {
        status = 2;
    } else if (opts.help) {
        nc_print_help(stdout);
    } else if (opts.version) {
        char llvm[32];
        nc_codegen_llvm_version(llvm, sizeof llvm);
        printf("ncc %s (NovaC compiler; LLVM %s)\n", NC_VERSION, llvm);
    } else {
        s.diag.werror = opts.werror;
        s.diag.error_limit = opts.error_limit;
        s.max_mode = opts.max_mode;
        s.defines = opts.defines;
        s.ndefines = (unsigned)opts.ndefines;
        s.features = opts.cfg_features;
        s.nfeatures = (unsigned)opts.ncfg_features;
        s.cfg_debug = opts.opt == '0';
        s.target = opts.target;
        ok = compile(&s, &opts);
        status = ok && !s.diag.errors ? 0 : 1;
    }
    free(opts.inputs);
    free(opts.link_args);
    free(opts.defines);
    free(opts.cfg_features);
    free(opts.import_dirs);
    nc_session_free(&s);
    return status;
}
