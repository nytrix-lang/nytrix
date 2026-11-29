/*
 * Function-wide return ABI checks must also permit distinct integer words.
 */
#include "code/backend/passes/util.h"
#include "opt.h"

static int return_value(nyr_func_t *f, nyr_scalar_class_t cls, int value,
                        int64_t *expected) {
  nyr_inst_t in = nyr_opt_inst(NYIR_CONST_I64);
  in.imm = value;
  if (cls == NYIR_SCALAR_F64) {
    double number = value;
    in.op = NYIR_CONST_F64;
    memcpy(&in.imm, &number, sizeof(number));
  } else if (cls == NYIR_SCALAR_F32) {
    float number = value;
    uint32_t bits;
    memcpy(&bits, &number, sizeof(bits));
    in.op = NYIR_CONST_F32;
    in.imm = bits;
  }
  *expected = in.imm;
  return nyr_ir_emit(f, in);
}

static void emit_return(nyr_func_t *f, int value, nyr_scalar_class_t cls) {
  nyr_inst_t in = nyr_opt_inst(NYIR_RET);
  in.a = value;
  in.scalar_class = cls;
  nyr_ir_emit(f, in);
}

static bool check_pair(nyr_scalar_class_t left, nyr_scalar_class_t right,
                       bool accepted) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int condition = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int64_t expected[2];
  nyr_opt_br_if(&f, condition, 1);
  int value = return_value(&f, left, 42, &expected[0]);
  emit_return(&f, value, left);
  nyr_opt_label(&f, 1);
  value = return_value(&f, right, 84, &expected[1]);
  emit_return(&f, value, right);
  char err[256] = {0};
  bool verified = nyr_ir_verify(&f, err, sizeof(err));
  bool ok = verified == accepted;
  if (!accepted)
    ok = ok && strstr(err, "function return ABI differs") &&
         strstr(err, "instruction") && strstr(err, "this return uses");
  for (int path = 0; ok && accepted && path < 2; ++path) {
    int64_t locals[] = {path}, result = -1;
    ok = nyr_opt_eval_locals(&f, "return-abi", locals, 1, &result) &&
         result == expected[path];
  }
  if (!ok)
    fprintf(stderr,
            "[return-abi] left=%s right=%s accepted=%d verified=%d: %s\n",
            nyr_scalar_class_name(left), nyr_scalar_class_name(right), accepted,
            verified, err);
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_return_class_reconciliation(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int condition = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_br_if(&f, condition, 1);
  int result = nyr_opt_const_f64(&f, 1.25);
  emit_return(&f, result, NYIR_SCALAR_UNKNOWN);
  nyr_opt_label(&f, 1);
  result = nyr_opt_const_f64(&f, 2.5);
  emit_return(&f, result, NYIR_SCALAR_UNKNOWN);

  /*
   * Agreeing f64 exits are discoverable from whole-function producer facts.
   */
  nyr_reconcile_local_scalar_classes(&f);
  char err[256] = {0};
  bool saw_return = false;
  bool ok = true;
  for (size_t i = 0; i < f.len; ++i) {
    if (f.data[i].op != NYIR_RET)
      continue;
    saw_return = true;
    ok = ok && f.data[i].scalar_class == NYIR_SCALAR_F64;
  }
  ok = ok && saw_return && nyr_ir_verify(&f, err, sizeof(err));
  if (!ok)
    fprintf(stderr, "[return-abi] whole-function inference: %s\n",
            err[0] ? err : "return class was not inferred");
  nyr_ir_func_free(&f);
  return ok;
}

static void reconciliation_store(nyr_func_t *f, int slot, int value,
                                 nyr_scalar_class_t cls) {
  nyr_inst_t store = nyr_opt_inst(NYIR_STORE_LOCAL);
  store.imm = slot;
  store.a = value;
  store.scalar_class = cls;
  nyr_ir_emit(f, store);
}

static size_t reconciliation_load(nyr_func_t *f, int slot) {
  size_t index = f->len;
  nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, slot);
  f->data[index].scalar_class = NYIR_SCALAR_UNKNOWN;
  return index;
}

/*
 * Mixed-class locals cannot use a whole-function slot classification. A
 * reaching store can refine a load, but labels, calls and address-taking
 * must block that inference. An unrelated slot must not block it.
 */
static bool check_local_class_reconciliation(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int word = nyr_opt_const(&f, 42);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int real = nyr_opt_const_f64(&f, 1.25);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_F64;
  size_t loads[6];
  reconciliation_store(&f, 0, word, NYIR_SCALAR_I64_RAW);
  loads[0] = reconciliation_load(&f, 0);
  reconciliation_store(&f, 1, word, NYIR_SCALAR_I64_RAW);
  loads[1] = reconciliation_load(&f, 0);
  nyr_opt_emit_imm(&f, NYIR_ADDR_LOCAL, 0);
  loads[2] = reconciliation_load(&f, 0);
  reconciliation_store(&f, 0, real, NYIR_SCALAR_F64);
  loads[3] = reconciliation_load(&f, 0);
  nyr_opt_label(&f, 10);
  loads[4] = reconciliation_load(&f, 0);
  reconciliation_store(&f, 0, word, NYIR_SCALAR_I64_RAW);
  nyr_inst_t call = nyr_opt_inst(NYIR_CALL);
  call.symbol = "external";
  nyr_ir_emit(&f, call);
  loads[5] = reconciliation_load(&f, 0);
  nyr_opt_ret(&f, word);
  nyr_reconcile_local_scalar_classes(&f);
  const nyr_scalar_class_t expected[] = {
      NYIR_SCALAR_I64_RAW, NYIR_SCALAR_I64_RAW, NYIR_SCALAR_UNKNOWN,
      NYIR_SCALAR_F64, NYIR_SCALAR_UNKNOWN, NYIR_SCALAR_UNKNOWN};
  bool ok = true;
  for (size_t i = 0; i < sizeof(loads) / sizeof(loads[0]); ++i) {
    nyr_scalar_class_t actual = f.data[loads[i]].scalar_class;
    if (actual != expected[i]) {
      fprintf(stderr, "[return-abi] local load %zu expected %s, got %s\n",
              i, nyr_scalar_class_name(expected[i]),
              nyr_scalar_class_name(actual));
      ok = false;
    }
  }
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  const nyr_scalar_class_t words[] = {
      NYIR_SCALAR_UNKNOWN, NYIR_SCALAR_I64_RAW,      NYIR_SCALAR_I64_TAGGED,
      NYIR_SCALAR_STRING,  NYIR_SCALAR_TYPED_BUFFER, NYIR_SCALAR_OBJECT,
      NYIR_SCALAR_POINTER, NYIR_SCALAR_CLOSURE};
  for (size_t i = 0; i < sizeof(words) / sizeof(words[0]); ++i) {
    for (size_t j = 0; j < sizeof(words) / sizeof(words[0]); ++j)
      if (!check_pair(words[i], words[j], true))
        return 1;
    if (!check_pair(words[i], NYIR_SCALAR_F32, false) ||
        !check_pair(NYIR_SCALAR_F32, words[i], false) ||
        !check_pair(words[i], NYIR_SCALAR_F64, false) ||
        !check_pair(NYIR_SCALAR_F64, words[i], false))
      return 1;
  }
  if (!check_pair(NYIR_SCALAR_F32, NYIR_SCALAR_F32, true) ||
      !check_pair(NYIR_SCALAR_F64, NYIR_SCALAR_F64, true) ||
      !check_pair(NYIR_SCALAR_F32, NYIR_SCALAR_F64, false) ||
      !check_pair(NYIR_SCALAR_F64, NYIR_SCALAR_F32, false) ||
      !check_return_class_reconciliation() || !check_local_class_reconciliation())
    return 1;
  puts("[return-abi] compatible paths execute; mixed conventions are rejected; "
       "whole-function float returns are inferred");
  return 0;
}
