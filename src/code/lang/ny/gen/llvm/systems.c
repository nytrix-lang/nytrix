/*
 * Systems layer: platform-specific codegen helpers for OS-dependent
 * features (signals, stack limits, watchdog, sanitizer integration).
 */
#include "code/lang/ny/gen/llvm/systems.h"
#include "code/lang/ny/gen/internal.h"
#include <string.h>

LLVMValueRef gen_raw_binary(codegen_t *cg, const char *op, LLVMValueRef l,
                            LLVMValueRef r) {
  LLVMValueRef result = NULL;

  switch (op[0]) {
  case '+':
    result = ny_add(cg, l, r, "raw_add");
    break;
  case '-':
    result = ny_sub(cg, l, r, "raw_sub");
    break;
  case '*':
    if (op[1] != '*')
      result = ny_mul(cg, l, r, "raw_mul");
    break;
  case '/':
    result = LLVMBuildSDiv(cg->builder, l, r, "raw_div");
    break;
  case '%':
    result = LLVMBuildSRem(cg->builder, l, r, "raw_mod");
    break;
  case '&':
    result = ny_and(cg, l, r, "raw_and");
    break;
  case '|':
    result = ny_or(cg, l, r, "raw_or");
    break;
  case '^':
    result = ny_xor(cg, l, r, "raw_xor");
    break;
  case '<':
    if (op[1] == '<') {
      result = ny_shl(cg, l, r, "raw_shl");
    } else if (op[1] == '=') {
      result = ny_sle(cg, l, r, "raw_sle");
    } else {
      result = ny_slt(cg, l, r, "raw_slt");
    }
    break;
  case '>':
    if (op[1] == '>') {
      result = ny_ashr(cg, l, r, "raw_ashr");
    } else if (op[1] == '=') {
      result = ny_sge(cg, l, r, "raw_sge");
    } else {
      result = ny_sgt(cg, l, r, "raw_sgt");
    }
    break;
  case '=':
    if (op[1] == '=') {
      result = ny_eq(cg, l, r, "raw_eq");
    }
    break;
  case '!':
    if (op[1] == '=') {
      result = ny_ne(cg, l, r, "raw_ne");
    }
    break;
  }

  return result;
}
