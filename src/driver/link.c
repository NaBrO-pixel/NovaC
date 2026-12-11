#define _XOPEN_SOURCE 700 /* posix_spawnp, waitpid, mkstemp */
#include "driver/link.h"

#include <errno.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

/* The module path in `__nova_iface_3geo6shapes_<hash>`, dotted; false if
 * `sym` is not such a symbol. */
static bool iface_module(const char *sym, char *out, size_t n)
{
    const char *p = sym + strlen("__nova_iface_");
    size_t k = 0;
    out[0] = 0;
    while (*p >= '0' && *p <= '9') {
        char *end;
        unsigned long len = strtoul(p, &end, 10);
        if (len == 0 || strlen(end) < len) return false;
        if (k + len + 2 > n) return false;
        if (k) out[k++] = '.';
        memcpy(out + k, end, len);
        k += len;
        out[k] = 0;
        p = end + len;
    }
    return k > 0 && *p == '_';
}

/* The linker's messages (captured in `log`): passed on, unless an
 * unresolved interface symbol shows that an object was compiled against
 * another version of a module's interface (D-064): then E8010. */
static bool report_iface_mismatch(nc_session *s, const char *log)
{
    bool found = false;
    char seen[1024] = "";
    for (const char *p = strstr(log, "__nova_iface_"); p; p = strstr(p + 1, "__nova_iface_")) {
        char mod[256];
        if (!iface_module(p, mod, sizeof mod)) continue;
        char key[260];
        snprintf(key, sizeof key, "|%s|", mod);
        if (strstr(seen, key)) continue;
        if (strlen(seen) + strlen(key) < sizeof seen) strcat(seen, key);
        /* Its __nova_module_ symbol missing too: its object is not linked,
         * which the linker's own messages say. */
        char modsym[300];
        size_t plen = (size_t)(strchr(p + strlen("__nova_iface_"), '_') - (p + strlen("__nova_iface_")));
        snprintf(modsym, sizeof modsym, "__nova_module_%.*s", (int)plen, p + strlen("__nova_iface_"));
        if (strstr(log, modsym)) continue;
        nc_diag_error(&s->diag, NC_NO_SPAN, "E8010",
                      "linking failed: an object was compiled against another version of module '%s' than the one linked",
                      mod);
        nc_diag_help(&s->diag, "recompile the modules that import '%s' against its current source or interface (--emit=nci)",
                     mod);
        found = true;
    }
    return found;
}

static char *join(const char *dir, const char *file)
{
    char *p = nc_xmalloc(strlen(dir) + strlen(file) + 2);
    sprintf(p, "%s/%s", dir, file);
    return p;
}

bool nc_link(nc_session *s, const nc_target *t, const char *linker, const char *libnovac, const char *const *objects,
             int nobjects, const char *const *extra, int nextra, const char *output)
{
    char cmd[128];
    char *crt0 = NULL, *lib = NULL;
    if (t->libnovac) {
        if (!libnovac || !*libnovac) libnovac = getenv("NOVAC_LIBNOVAC");
        if (!libnovac || !*libnovac) {
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8006", "the target %s links against LibNovaC, but no LibNovaC was given",
                          t->name);
            nc_diag_help(&s->diag, "build it (`make lib` in LibNovaC) and pass --libnovac=<build>/target, or set NOVAC_LIBNOVAC");
            return false;
        }
        crt0 = join(libnovac, "crt0.o");
        lib = join(libnovac, "libNovaC.a");
        if (access(crt0, R_OK) != 0 || access(lib, R_OK) != 0) {
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8006", "'%s' does not contain crt0.o and libNovaC.a", libnovac);
            free(crt0);
            free(lib);
            return false;
        }
    }
    bool bare = nc_target_freestanding(t);
    /* `lld` names LLVM's linker, whose bare command is only a dispatcher:
     * ld.lld for a link ncc lays out itself, and through the C compiler
     * driver (which adds the C runtime's start files) for a hosted one. */
    bool use_lld = linker && strcmp(linker, "lld") == 0;
    if (use_lld && (bare || t->libnovac)) linker = "ld.lld";
    else if (use_lld) linker = NULL;
    if (linker) snprintf(cmd, sizeof cmd, "%s", linker);
    else if (bare) snprintf(cmd, sizeof cmd, "ld.lld"); /* one linker for every architecture (D-068) */
    else if (t->libnovac) snprintf(cmd, sizeof cmd, "ld");
    else if (nc_target_is_host(t)) snprintf(cmd, sizeof cmd, "cc");
    else snprintf(cmd, sizeof cmd, "%sgcc", t->cross_prefix);

    char **argv = nc_xcalloc((size_t)nobjects + (size_t)nextra + 16, sizeof *argv);
    int n = 0;
    argv[n++] = cmd;
    if (use_lld && !linker) argv[n++] = "-fuse-ld=lld";
    if (t->libnovac) {
        /* ld -m elf_x86_64 -static -nostdlib -e _start crt0.o <objects> libNovaC.a */
        static char *const head[] = {"-m", "elf_x86_64", "-static", "-nostdlib", "-e", "_start"};
        for (size_t i = 0; i < sizeof head / sizeof head[0]; i++) argv[n++] = head[i];
        argv[n++] = crt0;
    } else if (bare) {
        /* ld.lld -static -nostdlib <objects> [-T script] [-e entry]: no start
         * files, no C library; the entry defaults to _start (NOVAC_ABI.md §9.2). */
        argv[n++] = "-static";
        argv[n++] = "-nostdlib";
    }
    for (int i = 0; i < nobjects; i++) argv[n++] = (char *)objects[i];
    for (int i = 0; i < nextra; i++) argv[n++] = (char *)extra[i];
    if (lib) argv[n++] = lib;
    argv[n++] = "-o";
    argv[n++] = (char *)output;
    argv[n] = NULL;

    /* The linker's messages go to a temporary file, to be read for E8010. */
    const char *dir = getenv("TMPDIR");
    if (!dir || !*dir) dir = "/tmp";
    char *logpath = join(dir, "ncc-link-XXXXXX");
    int logfd = mkstemp(logpath);
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    if (logfd >= 0) posix_spawn_file_actions_adddup2(&fa, logfd, STDERR_FILENO);

    pid_t pid;
    int rc = posix_spawnp(&pid, cmd, &fa, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    free(argv);
    free(crt0);
    free(lib);
    if (rc != 0) {
        if (logfd >= 0) {
            close(logfd);
            unlink(logpath);
        }
        free(logpath);
        nc_diag_error(&s->diag, NC_NO_SPAN, "E8003", "cannot run the linker '%s': %s", cmd, strerror(rc));
        if (!nc_target_is_host(t) && !linker)
            nc_diag_help(&s->diag, "install a cross C toolchain for %s (e.g. the package gcc-%.*s) or use --linker=",
                         t->name, (int)(strlen(t->cross_prefix) - 1), t->cross_prefix);
        return false;
    }
    int status = 0;
    bool waited = true;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) {
            waited = false;
            break;
        }
    }
    /* Read the linker's messages back. */
    char *log = NULL;
    size_t loglen = 0;
    if (logfd >= 0) {
        FILE *f = fdopen(logfd, "r");
        if (f) {
            rewind(f);
            char chunk[4096];
            size_t got;
            while ((got = fread(chunk, 1, sizeof chunk, f)) > 0) {
                log = nc_xrealloc(log, loglen + got + 1);
                memcpy(log + loglen, chunk, got);
                loglen += got;
            }
            fclose(f);
        } else {
            close(logfd);
        }
        unlink(logpath);
    }
    free(logpath);
    if (log) log[loglen] = 0;
    if (!waited) {
        free(log);
        nc_diag_error(&s->diag, NC_NO_SPAN, "E8002", "linking failed: cannot wait for '%s'", cmd);
        return false;
    }
    bool failed = !WIFEXITED(status) || WEXITSTATUS(status) != 0;
    if (failed && log && report_iface_mismatch(s, log)) {
        free(log);
        return false;
    }
    if (log) {
        fwrite(log, 1, loglen, stderr);
        free(log);
    }
    if (failed) {
        nc_diag_error(&s->diag, NC_NO_SPAN, "E8002", "linking failed: '%s' exited with status %d", cmd,
                      WIFEXITED(status) ? WEXITSTATUS(status) : -1);
        return false;
    }
    return true;
}
