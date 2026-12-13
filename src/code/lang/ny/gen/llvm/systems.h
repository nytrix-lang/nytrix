/*
 * Nytrix Systems Mode - Performance
 *
 * Usage: @sys fn my_func() { ... }
 *
 * Features:
 * - Raw i64 values (no tagging)
 * - Stack allocation by default
 * - Aggressive LLVM optimizations
 * - No runtime type checks
 * - Direct LLVM IR generation
 * - SIMD auto-vectorization
 * - Loop unrolling
 * - Function inlining
 */

#ifndef NY_LANG_LLVM_SYSTEMS_H
#define NY_LANG_LLVM_SYSTEMS_H

#include "code/lang/ny/gen/context.h"
#include <llvm-c/Core.h>
#include <stdbool.h>

/* Systems mode context */
typedef struct {
  bool enabled;           /* @sys mode active */
  bool nogc;              /* @nogc - no GC tracking */
  bool raw_values;        /* Raw values, no tags */
  bool stack_alloc;       /* Stack allocate by default */
  bool simd_hints;        /* Enable SIMD hints */
  bool unroll_loops;      /* Auto-unroll loops */
  bool aggressive_inline; /* Aggressive inlining */
} systems_mode_t;

/* Generate raw binary operation (no tag checks) */
LLVMValueRef gen_raw_binary(codegen_t *cg, const char *op, LLVMValueRef l,
                            LLVMValueRef r);

#endif /* NY_LANG_LLVM_SYSTEMS_H */
