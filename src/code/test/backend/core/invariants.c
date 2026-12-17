/*
 * Fault-injection suite for NYIR structural validation.
 *
 * A verifier that accepts an invalid function is worse than no verifier: the
 * defect survives to machine code and becomes a miscompile. Each case builds a
 * function the verifier must accept, corrupts exactly one invariant, and
 * requires the verifier to reject it. Controls require acceptance, so a
 * verifier that simply rejects everything cannot pass this suite.
 *
 * Covered invariants: defined operands, def-before-use, single SSA definition,
 * existing branch targets, PHI predecessor edges, a terminator on every path,
 * operand type agreement, and dominance of every use.
 */
#include "opt.h"
#include "code/backend/core/internal.h"
#include "code/backend/passes/util.h"

static int failures;

static bool expect_accept(const char *what, const nyr_func_t *f, bool want) {
  char err[256] = {0};
  bool accepted = nyr_ir_verify(f, err, sizeof(err));
  if (accepted == want)
    return true;
  fprintf(stderr, "[invariants] %s: verifier %s, expected %s%s%s\n", what,
          accepted ? "accepted" : "rejected", want ? "accept" : "reject",
          err[0] ? "; said: " : "", err);
  ++failures;
  return false;
}

/*
 * x = local0; return (x + 1) * 2  -- the control for the straight-line cases.
 */
static void build_chain(nyr_func_t *f) {
  nyr_opt_begin(f);
  int x = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
  int one = nyr_opt_const(f, 1);
  int two = nyr_opt_const(f, 2);
  int sum = nyr_opt_binop(f, NYIR_ADD_I64, x, one);
  int scaled = nyr_opt_binop(f, NYIR_MUL_I64, sum, two);
  nyr_opt_ret(f, scaled);
}

/*
 * Local index of the ADD inside build_chain().
 */
enum { CHAIN_ADD = 3, CHAIN_MUL = 4, CHAIN_RET = 5 };

static void case_control(void) {
  nyr_func_t f;
  build_chain(&f);
  expect_accept("control chain", &f, true);
  /*
   * The same function must also evaluate, so the control is not vacuous.
   */
  int64_t locals[8] = {5};
  int64_t value = 0;
  if (!nyr_opt_eval_locals(&f, "control", locals, 8, &value) || value != 12) {
    fprintf(stderr, "[invariants] control evaluated to %lld, want 12\n",
            (long long)value);
    ++failures;
  }
  nyr_ir_func_free(&f);
}

static void case_undefined_operand(void) {
  nyr_func_t f;
  build_chain(&f);
  f.data[CHAIN_ADD].a = 999; /* no value 999 exists */
  expect_accept("undefined operand", &f, false);
  nyr_ir_func_free(&f);
}

static void case_use_before_def(void) {
  nyr_func_t f;
  build_chain(&f);
  f.data[CHAIN_ADD].a = f.data[CHAIN_MUL].dst; /* forward reference */
  expect_accept("use before definition", &f, false);
  nyr_ir_func_free(&f);
}

static void case_duplicate_definition(void) {
  nyr_func_t f;
  build_chain(&f);
  f.data[CHAIN_MUL].dst = f.data[CHAIN_ADD].dst;
  expect_accept("duplicate SSA definition", &f, false);
  nyr_ir_func_free(&f);
}

static void case_missing_branch_target(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_br_if(&f, x, 10);
  nyr_opt_br(&f, 7); /* label 7 is never defined */
  nyr_opt_label(&f, 10);
  nyr_opt_ret(&f, x);
  expect_accept("missing branch target", &f, false);
  nyr_ir_func_free(&f);
}

static void case_missing_terminator(void) {
  nyr_func_t f;
  build_chain(&f);
  f.data[CHAIN_RET].op = NYIR_NOP; /* fall off the end of the function */
  expect_accept("missing terminator", &f, false);
  nyr_ir_func_free(&f);
}

static void case_type_mismatch(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int i = nyr_opt_const(&f, 1);
  int sum = nyr_opt_binop(&f, NYIR_ADD_F64, i, i); /* f64 add of i64 values */
  nyr_opt_ret(&f, sum);
  expect_accept("float op on integer operands", &f, false);
  nyr_ir_func_free(&f);
}

/*
 * A value defined only on the L10 arm is used at the join: the entry -> L20 ->
 * L30 path never executes its definition, so the use is not dominated.
 */
static void case_non_dominating_use(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_br_if(&f, x, 10);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 10);
  int arm = nyr_opt_binop(&f, NYIR_ADD_I64, x, nyr_opt_const(&f, 1));
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 20);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 30);
  nyr_opt_ret(&f, arm);
  expect_accept("non-dominating use", &f, false);
  nyr_ir_func_free(&f);
}

/*
 * Valid diamond: both arms define a value, joined by a two-edge PHI.
 */
static size_t build_diamond(nyr_func_t *f) {
  nyr_opt_begin(f);
  int x = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_br_if(f, x, 10);
  nyr_opt_br(f, 20);
  nyr_opt_label(f, 10);
  int lhs = nyr_opt_binop(f, NYIR_ADD_I64, x, nyr_opt_const(f, 1));
  nyr_opt_br(f, 30);
  nyr_opt_label(f, 20);
  int rhs = nyr_opt_binop(f, NYIR_SUB_I64, x, nyr_opt_const(f, 1));
  nyr_opt_br(f, 30);
  nyr_opt_label(f, 30);
  nyr_opt_phi(f, 10, lhs, 20, rhs);
  size_t phi_index = f->len - 1;
  nyr_opt_ret(f, f->data[phi_index].dst);
  return phi_index;
}

static void case_phi_edge_mismatch(void) {
  nyr_func_t f;
  size_t phi = build_diamond(&f);
  expect_accept("control diamond", &f, true);
  f.data[phi].phi_incoming[0].predecessor_label = 99; /* not a predecessor */
  expect_accept("PHI edge to a non-predecessor", &f, false);
  nyr_ir_func_free(&f);
}

static void case_phi_duplicate_edge(void) {
  nyr_func_t f;
  size_t phi = build_diamond(&f);
  f.data[phi].phi_incoming[1].predecessor_label =
      f.data[phi].phi_incoming[0].predecessor_label;
  expect_accept("PHI with a duplicate predecessor", &f, false);
  nyr_ir_func_free(&f);
}

static void case_nested_select_condition(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int zero = nyr_opt_const(&f, 0);
  int one = nyr_opt_const(&f, 1);
  int two = nyr_opt_const(&f, 2);
  int positive = nyr_opt_cmp(&f, zero, x, NYIR_CMP_LT);
  int is_one = nyr_opt_cmp(&f, x, one, NYIR_CMP_EQ);
  size_t inner = f.len;
  int condition = nyr_opt_select(&f, positive, is_one, zero);
  nyr_opt_ret(&f, nyr_opt_select(&f, condition, x, two));
  expect_accept("select with two boolean arms as a condition", &f, true);
  f.data[inner].c = two;
  expect_accept("select condition with a non-boolean false arm", &f, false);
  f.data[inner].c = zero;
  f.data[inner].b = two;
  expect_accept("select condition with a non-boolean true arm", &f, false);
  nyr_ir_func_free(&f);
}

/*
 * Queries are made on partially constructed IR, including sparse value IDs.
 * The two incoming pairs collide under the old 32-bit PHI fingerprint.
 */
static void case_incremental_type_cache(void) {
  nyr_inst_t ins[20] = {0};
  for (size_t i = 0; i < 20; ++i) {
    ins[i].op = NYIR_NOP;
    ins[i].dst = ins[i].a = ins[i].b = ins[i].c = -1;
  }
  nyr_param_type_t param = NYIR_PARAM_F64;
  nyr_phi_incoming_t edges[2] = {{.value = 23833}, {.value = 0}};
  ins[0].op = NYIR_LOAD_LOCAL;
  ins[0].dst = 0;
  ins[1].op = NYIR_PHI;
  ins[1].dst = 40000;
  ins[1].phi_incoming = edges;
  ins[1].phi_incoming_len = 2;
  nyr_func_t f = {.data = ins, .len = 20, .next_value = 40001,
                  .param_count = 1, .param_types = &param};
  int initial = nyr_type_value_bits_incremental(&f, 40000);
  edges[0].value = 32792;
  edges[1].value = 39799;
  int changed_phi = nyr_type_value_bits_incremental(&f, 40000);
  param = NYIR_PARAM_F32;
  int changed_param = nyr_type_value_bits_incremental(&f, 0);
  /*
   * Temporary tail facts must disappear on the next query.
   */
  ins[19].op = NYIR_COPY;
  ins[19].dst = 40000;
  ins[19].a = 0;
  int tail = nyr_type_value_bits_incremental(&f, 40000);
  ins[19].op = NYIR_NOP;
  ins[19].dst = ins[19].a = -1;
  int rolled_back = nyr_type_value_bits_incremental(&f, 40000);
  if (initial != 1 || changed_phi != 0 || changed_param != 2 ||
      tail != 2 || rolled_back != 0) {
    fprintf(stderr, "[invariants] incremental type facts: %d %d %d %d %d\n",
            initial, changed_phi, changed_param, tail, rolled_back);
    ++failures;
  }
}

/*
 * Operand-only type facts must not be skipped by the integer fast path.
 * All three query implementations must agree, including on partial IR.
 */
static unsigned type_map_bits(const nyr_type_map_t *m, int v) {
  return m->value_f64[v] | (m->value_f32[v] << 1) |
         (m->value_v128_i64[v] << 2) | (m->value_v128_f64[v] << 3) |
         (m->value_v128_f32[v] << 4) | (m->value_v256_i64[v] << 5) |
         (m->value_v256_f64[v] << 6);
}

static void case_type_query_parity(void) {
  nyr_inst_t ins[24];
  for (int op = 0; op < NYIR_OP_COUNT; ++op) {
    for (size_t i = 0; i < 24; ++i)
      ins[i] = (nyr_inst_t){.op = NYIR_NOP, .dst = -1, .a = -1,
                           .b = -1, .c = -1, .d = -1, .e = -1, .f = -1};
    for (int i = 0; i < 3; ++i)
      ins[i] = (nyr_inst_t){.op = NYIR_LOAD_LOCAL, .dst = i,
                           .a = -1, .b = -1, .c = -1, .imm = i};
    ins[3] = (nyr_inst_t){.op = (nyr_op_t)op, .dst = 3,
                         .a = 0, .b = 1, .c = 2, .imm = 11};
    nyr_func_t f = {.data = ins, .len = 24, .next_value = 4};
    nyr_type_map_t map = {0};
    nyr_type_roots_t roots = {0};
    if (!nyr_type_map_init(&map, &f, 12) ||
        !nyr_type_roots_init(&roots, &f, 12)) {
      ++failures;
      nyr_type_map_free(&map);
      continue;
    }
    for (int v = 0; v < 4; ++v) {
      unsigned full = type_map_bits(&map, v);
      unsigned root = nyr_type_roots_value_bits(&roots, v);
      int inc = nyr_type_value_bits_incremental(&f, v);
      if (full != root || inc != (int)full) {
        fprintf(stderr, "[invariants] type query mismatch op=%d v=%d\n", op, v);
        ++failures;
      }
    }
    if (op == NYIR_CMP_F64 && type_map_bits(&map, 0) != 1)
      ++failures;
    if (op == NYIR_CMP_F32 && type_map_bits(&map, 0) != 2)
      ++failures;
    nyr_type_map_free(&map);
  }
  nyr_func_t malformed = {.len = 1, .next_value = 1};
  nyr_type_roots_t roots = {.incremental = &malformed};
  if (nyr_type_roots_value_bits(&roots, 0) != 0 ||
      nyr_type_roots_init(&roots, &malformed, SIZE_MAX))
    ++failures;
}

static void case_call_count_width(void) {
  nyr_inst_t in = {.op = NYIR_CALL, .a = 0};
  int args[1], argc = -1;
  const int64_t invalid[] = {INT64_C(4294967296), INT64_C(4294967297),
                             -INT64_C(4294967296), INT64_MAX, INT64_MIN};
  for (size_t i = 0; i < sizeof invalid / sizeof invalid[0]; ++i) {
    in.imm = invalid[i];
    if (nyr_call_args(&in, 1, args, 1, &argc, NULL, 0))
      ++failures;
  }
  in.imm = 1;
  if (!nyr_call_args(&in, 1, args, 1, &argc, NULL, 0) || argc != 1 || args[0] != 0)
    ++failures;
}

static void case_signed_div_magic_domain(void) {
  int64_t magic = 123;
  unsigned shift = 99;
  nyr_sdiv_magic_i64(0, &magic, &shift);
  if (magic != 0 || shift != 0)
    ++failures;
  magic = 123;
  shift = 99;
  nyr_sdiv_magic_i64(1, &magic, &shift);
  if (magic != 0 || shift != 0)
    ++failures;
  nyr_sdiv_magic_i64(3, &magic, &shift);
  if (magic == 0 || shift > 63)
    ++failures;
}

static void case_clone_ownership_and_invalid_payload(void) {
  /*
   * Different source identities, guaranteed not to collide in the small
   * identity cache, and a nonconsecutive repetition of the first one.
   */
  char names[64] = "first";
  memcpy(names + 16, "second", sizeof("second"));
  nyr_func_t f, clone = {0};
  nyr_opt_begin(&f);
  nyr_opt_const(&f, 1);
  nyr_opt_const(&f, 2);
  nyr_opt_const(&f, 3);
  f.data[0].debug.file = names;
  f.data[1].debug.file = names + 16;
  f.data[2].debug.file = names;
  bool ok = nyr_ir_func_clone(&f, &clone) && clone.len == f.len &&
            clone.data[0].debug.file != names &&
            clone.data[0].debug.file == clone.data[2].debug.file &&
            strcmp(clone.data[1].debug.file, "second") == 0;
  nyr_ir_func_free(&clone);
  /*
   * A malformed late payload must leave no partially initialized clone.
   */
  f.data[2].extra_args_len = 1;
  ok = ok && !nyr_ir_func_clone(&f, &clone) && !clone.data && !clone.len &&
       !clone.owned_symbols;
  f.data[2].extra_args_len = 0;
  nyr_ir_func_free(&clone);
  nyr_ir_func_free(&f);
  if (!ok) {
    fprintf(stderr, "[invariants] clone ownership or failure cleanup failed\n");
    ++failures;
  }
}

static void case_local_equivalence_clobbers(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int a = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int b = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  bool ok = nir_operands_same_value(&f, a, b, f.len);
  int addr = nyr_opt_emit_imm(&f, NYIR_ADDR_LOCAL, 0);
  int v = nyr_opt_const(&f, 7);
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, addr, v, -1);
  int c = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  ok = ok && !nir_operands_same_value(&f, b, c, f.len);
  int d = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  ok = ok && nir_operands_same_value(&f, c, d, f.len);
  nyr_ir_func_free(&f);
  if (!ok) {
    fprintf(stderr, "[invariants] escaped-local equivalence failed\n");
    ++failures;
  }
}

int main(void) {
  case_clone_ownership_and_invalid_payload();
  case_local_equivalence_clobbers();
  case_call_count_width();
  case_signed_div_magic_domain();
  case_incremental_type_cache();
  case_type_query_parity();
  case_control();
  case_undefined_operand();
  case_use_before_def();
  case_duplicate_definition();
  case_missing_branch_target();
  case_missing_terminator();
  case_type_mismatch();
  case_non_dominating_use();
  case_phi_edge_mismatch();
  case_phi_duplicate_edge();
  case_nested_select_condition();
  if (failures) {
    fprintf(stderr, "[invariants] %d injected defect(s) escaped validation\n",
            failures);
    return 1;
  }
  printf("[invariants] controls accepted, every injected "
         "defect rejected\n");
  return 0;
}
