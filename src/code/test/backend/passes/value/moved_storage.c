/*
 * Rewrites that insert instructions can move the instruction array, and an
 * inlined callee can be freed before its caller. Neither may leave a pointer
 * into the old storage behind.
 *
 * On glibc every allocation gets its own mapping here, so a read through a
 * stale pointer faults instead of returning plausible old bytes.
 */
#include "code/backend/core/api.h"
#include "opt.h"
#ifdef __GLIBC__
#include <malloc.h>
#endif

static nyr_scalar_class_t raw = NYIR_SCALAR_I64_RAW;

/*
 * Trim the capacity to the length, so that the next insertion must grow. The
 * old buffer stays mapped right above the new one and keeps it from growing in
 * place; the caller frees it.
 */
static bool fill_storage(nyr_func_t *f, nyr_inst_t **above) {
  size_t bytes = f->len * sizeof(*f->data);
  nyr_inst_t *tight = malloc(bytes);
  if (!tight)
    return false;
  memcpy(tight, f->data, bytes);
  *above = f->data;
  f->data = tight;
  f->cap = f->len;
  return true;
}

static int count_op(const nyr_func_t *f, nyr_op_t op) {
  int n = 0;
  for (size_t i = 0; i < f->len; ++i)
    n += f->data[i].op == op;
  return n;
}

static bool check_peephole(const char *name, bool parity) {
  static const int64_t inputs[][2] = {{0, 0}, {7, 3}, {-7, 5}, {INT64_MAX, -2}};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int y = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 1);
  int result;
  if (parity) {
    /*
     * x % 2 != 0 becomes (x & 1) != 0, with the mask inserted.
     */
    int two = nyr_opt_const(&f, 2), zero = nyr_opt_const(&f, 0);
    int mod = nyr_opt_binop(&f, NYIR_MOD_I64, x, two);
    result = nyr_opt_cmp(&f, mod, zero, NYIR_CMP_NE);
  } else {
    /*
     * (x - y) + (y << 3) becomes x + y * 7, two instructions longer.
     */
    int three = nyr_opt_const(&f, 3);
    int sub = nyr_opt_binop(&f, NYIR_SUB_I64, x, y);
    int shl = nyr_opt_binop(&f, NYIR_SHL_I64, y, three);
    result = nyr_opt_binop(&f, NYIR_ADD_I64, sub, shl);
  }
  /*
   * Several pages, so that growing cannot stay inside the last one.
   */
  for (int i = 0; i < 64; ++i)
    (void)nyr_opt_const(&f, 1000 + i);
  nyr_opt_ret(&f, result);
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].dst >= 0)
      f.data[i].scalar_class = raw;

  nyr_inst_t *above = NULL;
  size_t before = f.len;
  bool ok = fill_storage(&f, &above) && nyr_opt_verify(&f, name);
  uintptr_t old = (uintptr_t)f.data;
  ok = ok && nyr_peephole(&f) && nyr_opt_verify(&f, name);
  ok = ok && f.len > before && (uintptr_t)f.data != old;
  ok = ok && (parity ? count_op(&f, NYIR_MOD_I64) == 0
                     : count_op(&f, NYIR_MUL_I64) == 1);
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i) {
    int64_t locals[8] = {inputs[i][0], inputs[i][1]}, got = 0;
    int64_t want = parity ? inputs[i][0] % 2 != 0
                          : (int64_t)((uint64_t)inputs[i][0] +
                                      (uint64_t)inputs[i][1] * 7);
    ok = nyr_opt_eval_locals(&f, name, locals, 8, &got) && got == want;
  }
  if (!ok) {
    fprintf(stderr, "[moved-storage] %s: wrong rewrite\n", name);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  free(above);
  return ok;
}

/*
 * The small inliner splices a body into its caller. The callee owns the source
 * path of those instructions and is freed first.
 */
static bool check_inlined_path(void) {
  static const char path[] = "generated/callee.ny";
  nyr_func_t caller, callee;
  nyr_opt_begin(&callee);
  callee.param_types = malloc(sizeof(*callee.param_types));
  if (!callee.param_types)
    return false;
  callee.param_types[0] = NYIR_PARAM_I64;
  callee.param_count = 1;
  int x = nyr_opt_emit_imm(&callee, NYIR_LOAD_LOCAL, 0);
  int five = nyr_opt_const(&callee, 5);
  int sum = nyr_opt_binop(&callee, NYIR_ADD_I64, x, five);
  int product = nyr_opt_binop(&callee, NYIR_MUL_I64, sum, x);
  nyr_opt_ret(&callee, nyr_opt_binop(&callee, NYIR_XOR_I64, product, five));
  const char *owned = nyr_func_own_symbol_copy(&callee, path);
  for (size_t i = 0; i < callee.len; ++i)
    callee.data[i].debug = (nyr_debug_loc_t){.file = owned, .line = 9};

  nyr_opt_begin(&caller);
  int arg = nyr_opt_const(&caller, 11);
  nyr_inst_t call = nyr_opt_inst(NYIR_CALL);
  call.a = arg;
  call.imm = 1;
  call.symbol = "moved_storage_callee";
  nyr_opt_ret(&caller, nyr_ir_emit(&caller, call));

  nyr_inline_callee_t entry = {.name = "moved_storage_callee", .func = &callee};
  nyr_set_inline_callees(&entry, 1);
  bool ok = nyr_inline_small(&caller);
  nyr_set_inline_callees(NULL, 0);
  nyr_ir_func_free(&callee);

  int located = 0;
  for (size_t i = 0; ok && i < caller.len; ++i)
    if (caller.data[i].debug.line == 9) {
      ++located;
      ok = caller.data[i].debug.file && !strcmp(caller.data[i].debug.file, path);
    }
  int64_t locals[8] = {0}, got = 0;
  ok = ok && located >= 3 && count_op(&caller, NYIR_CALL) == 0 &&
       nyr_opt_verify(&caller, "inlined-path") &&
       nyr_opt_eval_locals(&caller, "inlined-path", locals, 8, &got) &&
       got == ((11 + 5) * 11 ^ 5);
  if (!ok)
    fprintf(stderr, "[moved-storage] inlined body lost its source path\n");
  nyr_ir_func_free(&caller);
  return ok;
}

int main(void) {
#ifdef __GLIBC__
  mallopt(M_MMAP_MAX, 1 << 16);
  mallopt(M_MMAP_THRESHOLD, 1);
#endif
  bool ok = check_peephole("add-sub-shift", false) &&
            check_peephole("odd-test", true) && check_inlined_path();
#ifdef __GLIBC__
  mallopt(M_MMAP_THRESHOLD, 128 * 1024);
#endif
  if (ok)
    puts("[moved-storage] rewrites and inlined bodies keep no stale pointers");
  return ok ? 0 : 1;
}
