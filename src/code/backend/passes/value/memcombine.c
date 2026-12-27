/*
 * Memory combination seam.
 *
 * SLP owns the legality proof and the actual widening.  This pass is only a
 * cheap gate, so do not require the scalar memory operations to be textually
 * adjacent: real address/value calculations commonly sit between them.  A
 * block with two scalar memory operations of the same opcode, access width,
 * and scalar class is enough to hand the function to SLP; SLP still proves
 * contiguity, lane ownership, trapping order, and intervening effects before
 * committing a candidate.
 */
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
bool nyr_slp_vectorize(nyr_func_t *f);
static _Thread_local bool memcombine_last_ran_slp = false;
bool nyr_memcombine_last_ran_slp(void) { return memcombine_last_ran_slp; }

static bool memcombine_scalar_mem(nyr_op_t op) {
  return op == NYIR_LOAD_I64 || op == NYIR_STORE_I64;
}

static int memcombine_width(const nyr_inst_t *in) {
  unsigned width = in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                                NYIR_INST_F_MEM_I32);
  switch (width) {
  case 0:
    return 0; /* full 64-bit access */
  case NYIR_INST_F_MEM_BYTE:
    return 1;
  case NYIR_INST_F_MEM_U16:
    return 2;
  case NYIR_INST_F_MEM_I32:
    return 3;
  default:
    return -1; /* invalid combination: defer to SLP/verification */
  }
}

static bool memcombine_candidate(const nyr_func_t *f) {
  if (!f || f->len < 2)
    return false;
  const char *opt_out = getenv("NYTRIX_NO_MEMCOMBINE_EXACT_GATE");
  bool exact = !(opt_out && *opt_out && strcmp(opt_out, "0") != 0);
  /*
   * At most four widths and two opcodes; each bit identifies a scalar class.
   */
  uint32_t seen[2][4] = {{0}};
  size_t block_mem = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    nyr_op_t op = in->op;
    if (op == NYIR_LABEL || op == NYIR_BR || op == NYIR_BR_IF ||
        op == NYIR_RET) {
      block_mem = 0;
      memset(seen, 0, sizeof(seen));
      continue;
    }
    if (!memcombine_scalar_mem(op))
      continue;
    if (!exact) {
      if (++block_mem >= 2)
        return true;
      continue;
    }
    int width = memcombine_width(in);
    unsigned scalar_class = (unsigned)in->scalar_class;
    if (width < 0 || scalar_class >= 32)
      return true; /* Let the SLP legality checks handle unexpected metadata. */
    uint32_t bit = UINT32_C(1) << scalar_class;
    uint32_t *classes = &seen[op == NYIR_LOAD_I64 ? 0 : 1][width];
    if (*classes & bit)
      return true;
    *classes |= bit;
  }
  return false;
}

bool nyr_slp_vectorize_with_changes(nyr_func_t *f, bool *any_change);

bool nyr_memcombine_with_changes(nyr_func_t *f, bool *any_change) {
  memcombine_last_ran_slp = false;
  if (any_change)
    *any_change = false;
  if (!memcombine_candidate(f))
    return true;
  memcombine_last_ran_slp = true;
  if (any_change)
    *any_change = true;
  return nyr_slp_vectorize(f);
}

bool nyr_memcombine(nyr_func_t *f) {
  bool changed = false;
  return nyr_memcombine_with_changes(f, &changed);
}
