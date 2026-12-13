/* Hashing declarations for byte strings and compiler-side lookup tables. */
#ifndef NY_HASH_H
#define NY_HASH_H

#include <stddef.h>
#include <stdint.h>

uint64_t ny_hash_u32v(uint64_t h, const unsigned *vals, size_t len);
uint64_t ny_hash_u64v(uint64_t h, const uint64_t *vals, size_t len);
uint64_t ny_hash_cstrv(uint64_t h, const char *const *vals, size_t len);
uint64_t ny_hash_envv(uint64_t h, const char *const *env_names, size_t len);

/* Codegen/lowering switches every compile-cache key must cover. Each list
 * expands to string literals with a trailing comma, for use inside the env
 * name arrays passed to ny_hash_envv. The order is part of the cache key. */
#define NY_CACHE_ENV_CODEGEN_KNOBS      \
  "NYTRIX_OPT_PROFILE",                 \
  "NYTRIX_VEC_INDEXED_READS",           \
  "NYTRIX_NO_PRECISE_DIV_FLUSH",        \
  "NYTRIX_NO_REGALLOC_WHOLE_SEG_COST",  \
  "NYTRIX_ALLOW_LOOP_SELF_PEEL",        \
  "NYTRIX_NO_ROTATE_EXTENDED_GUARD",    \
  "NYTRIX_NO_ROTATE_CHAINED_GUARD",     \
  "NYTRIX_NO_RUNTIME_EFFECT_SUMMARIES", \
  "NYTRIX_NO_DEDUP_LOOP_DEPTH",         \
  "NYTRIX_NO_FAST_POW2_MOD",            \
  "NYTRIX_NO_X64_ALU_SHIFTS",           \
  "NYTRIX_NO_STRENGTH_DIST_SHIFT",      \
  "NYTRIX_VEC_INDEXED_PACK",            \
  "NYTRIX_MACH_DWE",                    \
  "NYTRIX_NO_MACH_DWE",                 \
  "NYTRIX_MOD_ODD_RESIDUE",             \
  "NYTRIX_NO_MOD_ODD_RESIDUE",          \
  "NYTRIX_NO_MOD_ODD_RESIDUE_IV",       \
  "NYTRIX_IFCONV_PRIVATE_MEMORY",       \
  "NYTRIX_LITERAL_CONCAT_FOLD",
#define NY_CACHE_ENV_LOWERING_KNOBS   \
  "NYTRIX_MONO_TYPES",                \
  "NYTRIX_ENABLE_MONOMORPHIZATION",   \
  "NYTRIX_DISABLE_MONO_TYPES",        \
  "NYTRIX_DISABLE_MONOMORPHIZATION",  \
  "NYTRIX_MONO_IMPERATIVE",           \
  "NYTRIX_SIMPLE_RAW_INT_CALL_FAST",  \
  "NYTRIX_FAST_ALL_PROFILES",         \
  "NYTRIX_PROVEN_RAW_INT_EXPR_FAST",  \
  "NYTRIX_RAW_INT_EXPR_FAST",         \
  "NYTRIX_RAW_INT_SLOT_EXPR_FAST",    \
  "NYTRIX_RAW_INT_EXPR_FAST_OPS",     \
  "NYTRIX_RAW_INT_EXPR_ADDSUB_FAST",  \
  "NYTRIX_RAW_INT_EXPR_MUL_FAST",     \
  "NYTRIX_RAW_INT_HELPERS",           \
  "NYTRIX_UNTAGGED_INT_LIST_STORAGE", \
  "NYTRIX_CONST_STRING_GLOBAL_INIT",  \
  "NYTRIX_PROVEN_INT_CAST_FAST",      \
  "NYTRIX_PROVEN_INT_BRANCH_EQ_FAST", \
  "NYTRIX_PROVEN_INT_BRANCH_FAST",    \
  "NYTRIX_PROVEN_INT_MOD_FAST",       \
  "NYTRIX_PRINT_PROVEN_INT_FAST",     \
  "NYTRIX_PRINT_PROVEN_STR_FAST",

#endif
