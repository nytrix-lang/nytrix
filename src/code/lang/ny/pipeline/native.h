/* Native compilation pipeline interfaces for Ny programs. */
#ifndef NY_LANG_PIPELINE_NATIVE_H
#define NY_LANG_PIPELINE_NATIVE_H

#include "base/options.h"
#include "code/backend/core/module.h"
#include "code/lang/ny/parser/ast.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct codegen_t;
typedef struct nyr_jit_image_impl_t nyr_jit_image_t;

typedef struct {
  nyr_func_t entry;
  nyr_func_t *functions;
  const char **names;
  size_t count;
  bool valid;
} ny_pipeline_nir_program_t;

typedef void (*nyr_link_visitor_t)(const char *library, void *ctx);

const nyr_runtime_services_t *ny_pipeline_runtime_services_get(void);
char *ny_pipeline_native_cache_path(const char *source, const ny_options *opt);
uint64_t ny_pipeline_diag_meta_hash(const ny_options *opt,
                                    const char *parse_name);
void ny_pipeline_nir_program_free(ny_pipeline_nir_program_t *program);
bool ny_pipeline_dump_built_nir(const ny_options *options,
                                const ny_pipeline_nir_program_t *program,
                                char *err, size_t err_len);

/* Language-owned source adapter: lower a program to neutral NYIR, then hand
 * the module to the backend LLVM emitter. */
bool ny_pipeline_emit_llvm_program(struct codegen_t *cg,
                                   const program_t *program,
                                   const ny_options *options, char *err,
                                   size_t err_len);
bool ny_pipeline_emit_llvm_program_with_nir(
    struct codegen_t *cg, const program_t *program, const ny_options *options,
    ny_pipeline_nir_program_t *built_nir, char *err, size_t err_len);

bool ny_pipeline_emit_asm(const program_t *program, const ny_options *options,
                          const char *path, char *err, size_t err_len);
bool ny_pipeline_emit_asm_with_nir(
    const program_t *program, const ny_options *options,
    const ny_pipeline_nir_program_t *built_nir, const char *path, char *err,
    size_t err_len);
bool ny_pipeline_emit_asm_entry(const program_t *program,
                                const ny_options *options, const char *path,
                                const char *entry_name, bool tag_return,
                                char *err, size_t err_len);
bool ny_pipeline_emit_program_object(const program_t *program,
                                     const ny_options *options,
                                     const char *path, const char *entry_name,
                                     bool tag_return, char *err,
                                     size_t err_len);
bool ny_pipeline_eval_ir_for_program(const program_t *program,
                                     const ny_options *options, char *err,
                                     size_t err_len);
bool ny_pipeline_eval_ir_binary_file(const char *path,
                                     const ny_options *options, char *err,
                                     size_t err_len);
bool ny_pipeline_dump_vm_ir_for_program(const program_t *program,
                                        const ny_options *options, char *err,
                                        size_t err_len);
bool ny_pipeline_emit_ir_binary_file(const char *input_path,
                                     const char *output_path,
                                     const ny_options *options, char *err,
                                     size_t err_len);
bool ny_pipeline_dump_ir_for_program(const program_t *program,
                                     const ny_options *options, char *err,
                                     size_t err_len);
bool ny_pipeline_write_tier_report(const program_t *program,
                                   const ny_options *options, char *err,
                                   size_t err_len);
bool ny_pipeline_result_oracle(const program_t *program,
                               const ny_options *options, char *err,
                               size_t err_len);
bool ny_pipeline_load_jit_links(const program_t *program,
                                const ny_options *options);
bool ny_pipeline_jit_compile(const program_t *program,
                             const ny_options *options, nyr_jit_image_t *image,
                             char *err, size_t err_len);
void ny_pipeline_visit_program_links(const program_t *program,
                                     nyr_link_visitor_t visitor, void *ctx);
void ny_pipeline_visit_program_links_for_options(const program_t *program,
                                                 const ny_options *options,
                                                 nyr_link_visitor_t visitor,
                                                 void *ctx);

#endif
