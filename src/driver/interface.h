/* .nci interface files (NOVAC_COMPILER_ARCHITECTURE.md §8, D-064). */
#ifndef NC_DRIVER_INTERFACE_H
#define NC_DRIVER_INTERFACE_H

#include "ast/ast.h"

/* The first line of every .nci file; the version is the number after it. */
#define NC_INTERFACE_HEADER "// NovaC interface 1"

/* The interface of a checked module: its declarations as written (those
 * kept by @cfg), the bodies of non-generic, non-constexpr functions
 * replaced by `;`. Without the header line. Free with free(). */
char *nc_interface_text(nc_session *s, const nc_module_ast *m, size_t *len);
/* FNV-1a of an interface's text (without the header line). */
uint64_t nc_interface_hash(const char *text, size_t len);
/* The text after the header line of a .nci file, or NULL if the file
 * does not start with NC_INTERFACE_HEADER. */
const char *nc_interface_body(const char *text, size_t len, size_t *body_len);

#endif
