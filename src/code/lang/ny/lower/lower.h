/* Interfaces for lowering parsed Ny syntax into backend representations. */
#ifndef NY_CODE_LANG_LOWER_H
#define NY_CODE_LANG_LOWER_H

#include "base/options.h"
#include "code/lang/ny/parser/ast.h"
#include <nyr/ir.h>
#include <stddef.h>

/* Language-owned source adapter that lowers a program into an owned NYIR
 * module. Callers release the entry and each populated function with
 * nyr_ir_func_free. */
bool nyr_build_ir(const program_t *program, const ny_options *options,
                  nyr_func_t *entry_out, nyr_func_t *functions_out,
                  size_t *function_count, const char **function_names_out,
                  size_t function_capacity, char *err, size_t err_len);

/* Live-reload builds (lower/parts/hotdeps.h). After nyr_build_ir:
 * nyr_hot_build_abandoned tells a partial (NYTRIX_HOT_ONLY) build gave up and
 * the whole program must be built instead; nyr_hot_build_commit saves the
 * build's dependency record (next to `cache_path`, the program's native
 * cache, and into the live program's record for a rebuild child). */
bool nyr_hot_build_abandoned(char *reason, size_t reason_len);
void nyr_hot_build_commit(const char *cache_path);
/* Whether the last nyr_build_ir emitted part of the program. */
bool nyr_hot_build_partial(void);
bool nyr_hot_build_retry(void);
void nyr_hot_build_retry_reset(void);

/* Resolve source-runtime aliases before the backend sees runtime symbols. */
const char *nyr_runtime_symbol(const char *name);

#endif
