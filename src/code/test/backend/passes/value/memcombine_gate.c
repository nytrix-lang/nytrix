/*
 * Focused seam test: memcombine only calls SLP when a basic block has two
 * scalar memory operations of exactly the same opcode, width, and class.
 *
 * Kept out of ny-full's backend test registry because it provides a counting
 * nyr_slp_vectorize stub. CMake registers it as nyr-memcombine-gate-test.
 */
#include "code/backend/core/nyr.h"
#include <stdio.h>
#include <stdlib.h>

bool nyr_memcombine(nyr_func_t *f);

static unsigned slp_calls;

/*
 * A stub makes the admission decision observable without vectorizer linking.
 */
bool nyr_slp_vectorize(nyr_func_t *f) {
  (void)f;
  ++slp_calls;
  return true;
}

static bool check(const char *name, nyr_inst_t *inst, size_t count,
                  bool should_call) {
  nyr_func_t f = {.data = inst, .len = count};
  unsigned before = slp_calls;
  bool ok = nyr_memcombine(&f) && (slp_calls != before) == should_call &&
            slp_calls - before <= 1;
  if (!ok)
    fprintf(stderr, "memcombine gate: %s: expected SLP call=%d, got %u\n", name,
            (int)should_call, slp_calls - before);
  return ok;
}

int main(void) {
  nyr_inst_t mixed_ops[] = {
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_I64_RAW},
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_I64_RAW}};
  nyr_inst_t mixed_width[] = {
      {.op = NYIR_STORE_I64,
       .scalar_class = NYIR_SCALAR_I64_RAW,
       .flags = NYIR_INST_F_MEM_BYTE},
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_I64_RAW}};
  nyr_inst_t mixed_class[] = {
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_F64},
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_I64_RAW}};
  nyr_inst_t separated_blocks[] = {
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_I64_RAW},
      {.op = NYIR_BR},
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_I64_RAW}};
  nyr_inst_t interleaved[] = {
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_F64},
      {.op = NYIR_ADD_I64}, /* The addresses need not be adjacent. */
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_I64_RAW},
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_F64}};
  nyr_inst_t matching_narrow[] = {
      {.op = NYIR_STORE_I64,
       .scalar_class = NYIR_SCALAR_I64_RAW,
       .flags = NYIR_INST_F_MEM_U16},
      {.op = NYIR_ADD_I64},
      {.op = NYIR_STORE_I64,
       .scalar_class = NYIR_SCALAR_I64_RAW,
       .flags = NYIR_INST_F_MEM_U16 | NYIR_INST_F_MEM_VOLATILE}};
  nyr_inst_t later_match[] = {
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_F64},
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_I64_RAW},
      {.op = NYIR_STORE_I64, .scalar_class = NYIR_SCALAR_I64_RAW},
      {.op = NYIR_LOAD_I64, .scalar_class = NYIR_SCALAR_I64_RAW}};

  bool ok = check("mixed opcode", mixed_ops, 2, false) &&
            check("mixed width", mixed_width, 2, false) &&
            check("mixed scalar class", mixed_class, 2, false) &&
            check("branch resets block", separated_blocks, 3, false) &&
            check("interleaved matching loads", interleaved, 4, true) &&
            check("matching 16-bit stores", matching_narrow, 3, true) &&
            check("match after mismatches", later_match, 4, true);

  if (setenv("NYTRIX_NO_MEMCOMBINE_EXACT_GATE", "1", 1) != 0)
    return 1;
  ok = check("opt-out restores broad candidate", mixed_ops, 2, true) && ok;
  if (setenv("NYTRIX_NO_MEMCOMBINE_EXACT_GATE", "0", 1) != 0)
    return 1;
  ok = check("zero keeps exact gate", mixed_ops, 2, false) && ok;
  if (unsetenv("NYTRIX_NO_MEMCOMBINE_EXACT_GATE") != 0)
    return 1;

  if (ok)
    puts("memcombine exact gate ok");
  return ok ? 0 : 1;
}
