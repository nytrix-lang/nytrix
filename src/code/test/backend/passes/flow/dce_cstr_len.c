/*
 * Dead cstring lengths may be dropped only when their input is proven safe.
 * Producer calls and trapping/side-effecting length queries must survive.
 */
#include "opt.h"

typedef enum {
  DCE_CSTR_PRODUCER,
  DCE_CSTR_PRODUCER_COPY,
  DCE_CSTR_REACHABLE_LABEL,
  DCE_CSTR_NULL,
  DCE_CSTR_REPEAT,
  DCE_CSTR_BIGINT,
  DCE_CSTR_UNKNOWN_LOCAL,
  DCE_CSTR_UNTRUSTED_CONST,
  DCE_CSTR_TAGGED_NIL_PRODUCER,
  DCE_CSTR_MEMORY_BARRIER,
  DCE_CSTR_LABEL_BARRIER,
  DCE_CSTR_EXTRA_EFFECT,
  DCE_CSTR_UNKNOWN_EFFECT,
  DCE_CSTR_RUNTIME_EXTERN,
  DCE_CSTR_LIVE,
  DCE_CSTR_CONSTANT_TIME,
} dce_cstr_case_t;

static int call(nyr_func_t *f, const char *name, int first, int second,
                int argc, unsigned effects, unsigned flags) {
  nyr_inst_t inst = nyr_opt_inst(NYIR_CALL);
  inst.a = first;
  inst.b = second;
  inst.imm = argc;
  inst.symbol = name;
  inst.flags = flags;
  inst.effects = effects;
  inst.scalar_class = !strcmp(name, "rt_cstr_len")
                          ? NYIR_SCALAR_I64_RAW : NYIR_SCALAR_STRING;
  return nyr_ir_emit(f, inst);
}

static size_t count_calls(const nyr_func_t *f, const char *name) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == NYIR_CALL && f->data[i].symbol &&
             !strcmp(f->data[i].symbol, name);
  return count;
}

static bool check(dce_cstr_case_t which, const char *disable,
                  bool want_len, bool want_producer) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  if (disable && nyr_opt_setenv("NYTRIX_NO_DCE_CSTR_LEN", disable) != 0)
    return false;
  if (!disable && nyr_opt_unsetenv("NYTRIX_NO_DCE_CSTR_LEN") != 0)
    return false;

  int arg = nyr_opt_const(&f, 19);
  if (which == DCE_CSTR_UNKNOWN_LOCAL) {
    f.param_types = calloc(1, sizeof(*f.param_types));
    if (!f.param_types)
      return false;
    f.param_count = 1;
    f.param_types[0] = NYIR_PARAM_I64;
    arg = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  } else if (which == DCE_CSTR_NULL) {
    arg = nyr_opt_const(&f, 0);
  } else if (which == DCE_CSTR_UNTRUSTED_CONST) {
    arg = nyr_opt_const(&f, 4096);
  }
  if (which == DCE_CSTR_REACHABLE_LABEL)
    nyr_opt_label(&f, INT64_C(9876543210));

  const char *producer = "rt_i64_to_cstr_raw";
  int source = arg;
  bool has_producer = which != DCE_CSTR_NULL &&
                      which != DCE_CSTR_UNKNOWN_LOCAL &&
                      which != DCE_CSTR_UNTRUSTED_CONST;
  if (has_producer) {
    if (which == DCE_CSTR_REPEAT)
      producer = "rt_str_repeat_raw";
    else if (which == DCE_CSTR_BIGINT)
      producer = "rt_bigint_to_cstr_raw";
    else if (which == DCE_CSTR_TAGGED_NIL_PRODUCER)
      producer = "rt_cstr_to_str";
    source = call(&f, producer, arg,
                  which == DCE_CSTR_REPEAT ? nyr_opt_const(&f, 3) : -1,
                  which == DCE_CSTR_REPEAT ? 2 : 1,
                  NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION |
                      NYIR_EFFECT_MAY_TRAP,
                  NYIR_INST_F_EFFECTS_KNOWN | NYIR_INST_F_EXTERN);
  }
  if (which == DCE_CSTR_PRODUCER_COPY)
    source = nyr_opt_emit_abc(&f, NYIR_COPY, source, -1, -1);
  if (which == DCE_CSTR_MEMORY_BARRIER)
    (void)call(&f, "rt_free", source, -1, 1,
               NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY |
                   NYIR_EFFECT_MAY_TRAP,
               NYIR_INST_F_EFFECTS_KNOWN);
  if (which == DCE_CSTR_LABEL_BARRIER)
    nyr_opt_label(&f, INT64_C(9876543211));

  unsigned effects = NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                     NYIR_EFFECT_MAY_TRAP;
  if (which == DCE_CSTR_EXTRA_EFFECT)
    effects |= NYIR_EFFECT_IO;
  unsigned flags = NYIR_INST_F_EFFECTS_KNOWN;
  if (which == DCE_CSTR_UNKNOWN_EFFECT)
    effects |= NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
  if (which == DCE_CSTR_RUNTIME_EXTERN)
    flags |= NYIR_INST_F_EXTERN;
  if (which == DCE_CSTR_CONSTANT_TIME)
    flags |= NYIR_INST_F_CONSTANT_TIME;
  int len = call(&f, "rt_cstr_len", source, -1, 1, effects, flags);
  int answer = which == DCE_CSTR_LIVE ? len : nyr_opt_const(&f, 7);
  nyr_opt_ret(&f, answer);

  char err[256] = {0};
  bool ok = len >= 0 && nyr_ir_verify(&f, err, sizeof(err)) &&
            nyr_dce(&f) && nyr_ir_verify(&f, err, sizeof(err)) &&
            (count_calls(&f, "rt_cstr_len") == (size_t)want_len) &&
            (!has_producer ||
             count_calls(&f, producer) == (size_t)want_producer);
  if (!ok) {
    fprintf(stderr, "[dce-cstr-len] case=%d optout=%s: %s\n", (int)which,
            disable ? disable : "unset", err);
    nyr_dump(stderr, &f, "dce-cstr-len");
  }
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  const dce_cstr_case_t positive[] = {
      DCE_CSTR_PRODUCER, DCE_CSTR_PRODUCER_COPY,
      DCE_CSTR_REACHABLE_LABEL, DCE_CSTR_NULL,
      DCE_CSTR_REPEAT, DCE_CSTR_BIGINT, DCE_CSTR_RUNTIME_EXTERN};
  for (size_t i = 0; i < sizeof(positive) / sizeof(*positive); ++i) {
    dce_cstr_case_t which = positive[i];
    if (!check(which, NULL, false, which != DCE_CSTR_NULL) ||
        !check(which, "0", false, which != DCE_CSTR_NULL) ||
        !check(which, "1", true, which != DCE_CSTR_NULL))
      return 1;
  }
  const dce_cstr_case_t negative[] = {
      DCE_CSTR_UNKNOWN_LOCAL, DCE_CSTR_UNTRUSTED_CONST,
      DCE_CSTR_TAGGED_NIL_PRODUCER, DCE_CSTR_MEMORY_BARRIER,
      DCE_CSTR_LABEL_BARRIER, DCE_CSTR_EXTRA_EFFECT,
      DCE_CSTR_UNKNOWN_EFFECT,
      DCE_CSTR_LIVE, DCE_CSTR_CONSTANT_TIME};
  for (size_t i = 0; i < sizeof(negative) / sizeof(*negative); ++i)
    if (!check(negative[i], NULL, true,
               negative[i] != DCE_CSTR_UNKNOWN_LOCAL &&
               negative[i] != DCE_CSTR_UNTRUSTED_CONST))
      return 1;
  (void)nyr_opt_unsetenv("NYTRIX_NO_DCE_CSTR_LEN");
  puts("[dce-cstr-len] safe dead lengths removed; may-trap calls preserved");
  return 0;
}
