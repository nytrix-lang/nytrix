/*
 * Fixture for NYTRIX_PACKETIZE (masked search-loop packetization).
 *
 * The loop below is the shape the pass accepts, built by hand so the test does
 * not depend on frontend lowering:
 *
 *   10: px, py, step, hit = phi(...)
 *       if (step < bound) -> 20 else -> 30
 *   20: px' = px + 7; py' = py + 3
 *       c = (px'*px' + py'*py') < r2
 *       if c -> 50 else -> 40
 *   40: -> 60
 *   50: -> 60
 *   60: step' = phi(40:64, 50:step) + 1
 *       hit'  = phi(40:1, 50:hit)
 *       -> 10
 *   30: return hit
 *
 * `hitsIn(bound, r2)` is the closed form the scalar loop computes: whether any
 * step in [0, bound) has 10*k >= r2, where k = step + 1.  The driver checks
 * the scalar IR, runs the pass, verifies, and checks the same golden value —
 * including bounds that are not a multiple of four, which is the case the
 * lane-validity mask exists for.
 */
#include "code/backend/passes/util.h"
#include "code/backend/passes/value/loop_packetize.h"
#include "code/backend/passes/value/packetize.h"
#include "opt.h"
#include <stdio.h>
#if defined(__linux__) && defined(__x86_64__)
#include "code/backend/core/internal.h"
#include "code/backend/mach/object.h"
#endif

static void build_custom(nyr_func_t *f, int64_t bound, int64_t r2,
                         int64_t stop_val, bool swap_add) {
  nyr_opt_begin(f);
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int lim = nyr_opt_const(f, bound);
  int r2c = nyr_opt_const(f, r2);
  int dx = nyr_opt_const(f, 7);
  int dy = nyr_opt_const(f, 3);
  int jump = nyr_opt_const(f, stop_val);
  nyr_opt_br(f, 10);

  nyr_opt_label(f, 10);
  int px_at = (int)f->len;
  int px = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int py_at = (int)f->len;
  int py = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int st_at = (int)f->len;
  int st = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int hit_at = (int)f->len;
  int hit = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int cc = nyr_opt_cmp(f, st, lim, NYIR_CMP_LT);
  nyr_opt_br_if(f, cc, 20);

  /*
   * The exit is the header branch's fallthrough block.
   */
  nyr_opt_label(f, 30);
  int after = nyr_opt_binop(f, NYIR_ADD_I64, hit, one);
  nyr_opt_ret(f, after);

  nyr_opt_label(f, 20);
  int pxp = nyr_opt_binop(f, NYIR_ADD_I64, px, dx);
  int pyp = nyr_opt_binop(f, NYIR_ADD_I64, py, dy);
  int t = nyr_opt_binop(f, NYIR_ADD_I64, pxp, pyp);
  int c = nyr_opt_cmp(f, t, r2c, NYIR_CMP_LT);
  nyr_opt_br_if(f, c, 50);
  nyr_opt_label(f, 40);
  nyr_opt_br(f, 60);
  nyr_opt_label(f, 50);
  nyr_opt_br(f, 60);
  nyr_opt_label(f, 60);
  int step_merge = f->next_value;
  nyr_opt_phi(f, 40, jump, 50, st);
  int hit_merge = f->next_value;
  nyr_opt_phi(f, 40, one, 50, hit);
  int stn = swap_add ? nyr_opt_binop(f, NYIR_ADD_I64, one, step_merge)
                     : nyr_opt_binop(f, NYIR_ADD_I64, step_merge, one);
  nyr_opt_br(f, 10);

  f->data[px_at].phi_incoming[1].value = pxp;
  f->data[py_at].phi_incoming[1].value = pyp;
  f->data[st_at].phi_incoming[1].value = stn;
  f->data[hit_at].phi_incoming[1].value = hit_merge;
}

static void build(nyr_func_t *f, int64_t bound, int64_t r2) {
  build_custom(f, bound, r2, 64, false);
}

/*
 * Scalar reference: hit iff some step k in [1, bound] has 10*k >= r2.
 */
static int64_t hits_in(int64_t bound, int64_t r2) {
  for (int64_t step = 0; step < bound; ++step) {
    int64_t k = step + 1;
    if (10 * k >= r2)
      return 1;
  }
  return 0;
}

static int check(int64_t bound, int64_t r2) {
  nyr_func_t f;
  build(&f, bound, r2);
  char err[256] = {0};
  if (!nyr_ir_verify(&f, err, sizeof(err))) {
    fprintf(stderr, "[packetize] initial verify failed: %s\n", err);
    nyr_ir_func_free(&f);
    return 1;
  }
  int rc = 1;
  int64_t locals[8] = {0};
  nyr_eval_result_t before = {0}, after = {0};
  if (!nyr_ir_eval(&f, locals, 8, 10000, &before, err, sizeof(err))) {
    fprintf(stderr, "[packetize] eval before failed: %s\n", err);
    goto done;
  }
  if (!nyr_packetize(&f) || !nyr_ir_verify(&f, err, sizeof(err))) {
    fprintf(stderr, "[packetize] transform/verify failed: %s\n", err);
    goto done;
  }
  if (!nyr_ir_eval(&f, locals, 8, 10000, &after, err, sizeof(err))) {
    fprintf(stderr, "[packetize] eval after failed: %s\n", err);
    goto done;
  }
  size_t vec8 = 0;
  bool early_exit = false;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_VEC8_MUL_I64 ||
        f.data[i].op == NYIR_VEC8_LOAD_I64 ||
        f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      vec8++;
    else if (f.data[i].op == NYIR_SELECT_I64)
      early_exit = true;
  if (vec8 == 0) {
    fprintf(stderr,
            "[packetize] bound=%lld: the pass did not packetize the loop\n",
            (long long)bound);
    goto done;
  }
  if (!early_exit) {
    fprintf(stderr,
            "[packetize] bound=%lld: the packet loop has no early-stop state\n",
            (long long)bound);
    goto done;
  }
  int64_t golden = hits_in(bound, r2) + 1;
  if (before.result != golden || after.result != golden) {
    fprintf(stderr,
            "[packetize] bound=%lld r2=%lld: before=%lld after=%lld "
            "golden=%lld (post-loop continuation)\n",
            (long long)bound, (long long)r2, (long long)before.result,
            (long long)after.result, (long long)golden);
    nyr_dump(stderr, &f, "packetize-mismatch");
    goto done;
  }
  printf("[packetize] bound=%lld r2=%lld -> %lld (continuation preserved)\n",
         (long long)bound, (long long)r2, (long long)golden);
  rc = 0;
done:
  nyr_eval_result_free(&before);
  nyr_eval_result_free(&after);
  nyr_ir_func_free(&f);
  return rc;
}

/*
 * A recurrence whose increment is another value from the loop is not affine
 * with an invariant stride. It must remain scalar, even if its CFG matches.
 */
static int check_varying_stride_rejected(void) {
  nyr_func_t f;
  build(&f, 8, 50);
  int px = -1, update = -1;
  for (size_t i = 0; i < f.len; ++i) {
    nyr_inst_t *in = &f.data[i];
    if (in->op == NYIR_PHI && in->phi_incoming_len == 2 && px < 0) {
      px = in->dst;
      update = in->phi_incoming[1].value;
    }
  }
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].dst == update && f.data[i].op == NYIR_ADD_I64)
      f.data[i].b = px;
  bool ok = px >= 0 && update >= 0 && nyr_opt_verify(&f, "packet-varying") &&
            nyr_packetize(&f) && nyr_opt_verify(&f, "packet-varying-after");
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_VEC8_LOAD_I64 ||
        f.data[i].op == NYIR_VEC8_MUL_I64 ||
        f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      ok = false;
  nyr_ir_func_free(&f);
  if (!ok)
    fputs("[packetize] varying stride was not rejected\n", stderr);
  return ok ? 0 : 1;
}

/*
 * A stop on the opposite edge may exit before any hit; replacing the loop
 * with an existential search would otherwise invent a hit.
 */
static int check_mismatched_stop_rejected(void) {
  nyr_func_t f;
  build(&f, 8, 50);
  for (size_t i = 0; i < f.len; ++i) {
    nyr_inst_t *in = &f.data[i];
    if (in->op != NYIR_PHI || in->phi_incoming_len != 2 ||
        in->phi_incoming[0].predecessor_label != 40 ||
        in->phi_incoming[1].predecessor_label != 50)
      continue;
    int a = in->phi_incoming[0].value;
    in->phi_incoming[0].value = in->phi_incoming[1].value;
    in->phi_incoming[1].value = a;
    break;
  }
  bool ok = nyr_opt_verify(&f, "packet-stop-edge") &&
            nyr_opt_eval(&f, "packet-stop-edge-before") == 1 &&
            nyr_packetize(&f) && nyr_opt_verify(&f, "packet-stop-edge-after") &&
            nyr_opt_eval(&f, "packet-stop-edge-after") == 1;
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_VEC8_LOAD_I64 ||
        f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      ok = false;
  nyr_ir_func_free(&f);
  if (!ok)
    fputs("[packetize] mismatched stop edge was not rejected\n", stderr);
  return ok ? 0 : 1;
}

#if defined(__linux__) && defined(__x86_64__)
static bool check_shift_native(nyr_func_t *f, int64_t expected) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request) ||
      !(target.caps & NY_NATIVE_CAP_MACH_AVX2))
    return true;
  char err[256] = {0};
  nyr_mach_func_t mach = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  bool ok = nyr_mach_lower_nir(f, &mach, target.caps, err, sizeof(err)) &&
            nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                                         &reloc_count, &mach, &target,
                                         "shift_test", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "shift_test") : -1;
  ok = ok && symbol >= 0 && reloc_count == 0;
  void *mapping = MAP_FAILED;
  if (ok) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  int64_t got = 0;
  if (ok) {
    typedef int64_t (*fn_t)(void);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    got = fn();
    ok = got == expected;
  }
  if (!ok)
    fprintf(stderr, "[packetize-shift-native] got=%lld expected=%lld %s\n",
            (long long)got, (long long)expected, err);
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  return ok;
}
#endif

/*
 * Exercise packet mismatch at every lane, short tails, and the offset guard.
 * The result includes every array element as well as the final induction
 * value so an incorrect speculative store cannot hide behind the index.
 */
static int check_shift(int initial, int lower, int mismatch, int destination_step,
                       bool equal_continues, bool volatile_load,
                       bool unsigned_values, bool swap_compare,
                       bool strict_bound, bool extra_assume, bool pointer_iv,
                       bool extended_index) {
  enum { count = 32 };
  int64_t reference[count];
  nyr_func_t f;
  nyr_opt_begin(&f);
  nyr_opt_label(&f, 1);
  int array = nyr_opt_emit_imm(&f, NYIR_ALLOCA, count * 8);
  int one = nyr_opt_const(&f, 1);
  int three = nyr_opt_const(&f, 3);
  int64_t key_bits = unsigned_values ? INT64_MAX - 8 : 0;
  int key = nyr_opt_const(&f, key_bits);
  int sign = nyr_opt_const(&f, INT64_MIN);
  int lower_value = nyr_opt_const(&f, lower * (pointer_iv ? 8 : 1));
  int init = nyr_opt_const(&f, initial * (pointer_iv ? 8 : 1));
  int step = nyr_opt_const(&f, pointer_iv ? 8 : 1);
  int shift32 = nyr_opt_const(&f, 32);
  if (pointer_iv) {
    lower_value = nyr_opt_binop(&f, NYIR_ADD_I64, array, lower_value);
    init = nyr_opt_binop(&f, NYIR_ADD_I64, array, init);
  }
  int offset = nyr_opt_const(&f, destination_step * 8);
  int dest_base = nyr_opt_binop(&f, NYIR_ADD_I64, array, offset);
  for (int i = 0; i < count; ++i) {
    reference[i] = i == mismatch
                       ? key_bits - (equal_continues ? 1 : 0)
                   : equal_continues && i % 4 == 2 ? key_bits
                   : unsigned_values
                       ? (int64_t)((uint64_t)key_bits + (uint64_t)i + 1)
                   : i % 5 == 0 ? INT64_MAX : i + 1;
    int byte_offset = nyr_opt_const(&f, i * 8);
    int address = nyr_opt_binop(&f, NYIR_ADD_I64, array, byte_offset);
    int value = nyr_opt_const(&f, reference[i]);
    nyr_opt_emit_abc(&f, NYIR_STORE_I64, address, -1, value);
  }
  nyr_opt_label(&f, 2);
  size_t phi_at = f.len;
  int iv = f.next_value;
  nyr_opt_phi(&f, 1, init, 4, -1);
  int bound = nyr_opt_cmp(&f, iv, lower_value,
                          strict_bound ? NYIR_CMP_GT : NYIR_CMP_GE);
  nyr_opt_br_if(&f, bound, 3);
  nyr_opt_br(&f, 5);
  nyr_opt_label(&f, 3);
  int load_addr = iv;
  if (!pointer_iv) {
    int index = iv;
    if (extended_index) {
      index = nyr_opt_binop(&f, NYIR_SHL_I64, index, shift32);
      index = nyr_opt_binop(&f, NYIR_SAR_I64, index, shift32);
    }
    int load_offset = nyr_opt_binop(&f, NYIR_SHL_I64, index, three);
    load_addr = nyr_opt_binop(&f, NYIR_ADD_I64, array, load_offset);
  }
  int value = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, load_addr, -1, -1);
  if (volatile_load) {
    f.data[f.len - 1].flags |= NYIR_INST_F_MEM_VOLATILE;
    f.data[f.len - 1].effects |= NYIR_EFFECT_VOLATILE;
  }
  if (extra_assume) {
    nyr_opt_cmp(&f, value, value, NYIR_CMP_EQ);
    f.data[f.len - 1].flags |= NYIR_INST_F_ASSUME;
  }
  int test_value = value, test_key = key;
  if (unsigned_values) {
    test_value = nyr_opt_binop(&f, NYIR_XOR_I64, value, sign);
    test_key = nyr_opt_binop(&f, NYIR_XOR_I64, key, sign);
  }
  nyr_cmp_t stop_cmp = equal_continues ? NYIR_CMP_LT : NYIR_CMP_LE;
  if (swap_compare)
    stop_cmp = equal_continues ? NYIR_CMP_GT : NYIR_CMP_GE;
  int stop = nyr_opt_cmp(&f, swap_compare ? test_key : test_value,
                         swap_compare ? test_value : test_key, stop_cmp);
  nyr_opt_br_if(&f, stop, 5);
  nyr_opt_label(&f, 4);
  int store_addr;
  if (pointer_iv) {
    store_addr = nyr_opt_binop(&f, NYIR_ADD_I64, iv, offset);
  } else {
    int index = iv, base = dest_base;
    if (extended_index) {
      index = nyr_opt_binop(&f, NYIR_ADD_I64, index, one);
      index = nyr_opt_binop(&f, NYIR_SHL_I64, index, shift32);
      index = nyr_opt_binop(&f, NYIR_SAR_I64, index, shift32);
      base = array;
    }
    int store_offset = nyr_opt_binop(&f, NYIR_SHL_I64, index, three);
    store_addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, store_offset);
  }
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, store_addr, -1, value);
  int next = nyr_opt_binop(&f, NYIR_SUB_I64, iv, step);
  nyr_opt_br(&f, 2);
  f.data[phi_at].phi_incoming[1].value = next;
  nyr_opt_label(&f, 5);
  int hash = iv;
  if (pointer_iv) {
    int delta = nyr_opt_binop(&f, NYIR_SUB_I64, iv, array);
    hash = nyr_opt_binop(&f, NYIR_SAR_I64, delta, three);
  }
  for (int i = 0; i < count; ++i) {
    int byte_offset = nyr_opt_const(&f, i * 8);
    int address = nyr_opt_binop(&f, NYIR_ADD_I64, array, byte_offset);
    int read = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, address, -1, -1);
    int weight = nyr_opt_const(&f, i + 1);
    int weighted = nyr_opt_binop(&f, NYIR_MUL_I64, read, weight);
    hash = nyr_opt_binop(&f, NYIR_ADD_I64, hash, weighted);
  }
  nyr_opt_ret(&f, hash);
  int j = initial;
  while ((strict_bound ? j > lower : j >= lower) &&
         (unsigned_values
              ? (equal_continues ? (uint64_t)reference[j] >= (uint64_t)key_bits
                                 : (uint64_t)reference[j] > (uint64_t)key_bits)
              : (equal_continues ? reference[j] >= key_bits
                                 : reference[j] > key_bits))) {
    reference[j + destination_step] = reference[j];
    --j;
  }
  uint64_t expected_bits = (uint64_t)(int64_t)j;
  for (int i = 0; i < count; ++i)
    expected_bits += (uint64_t)reference[i] * (uint64_t)(i + 1);
  int64_t expected = (int64_t)expected_bits;
  char err[256] = {0};
  nyr_eval_result_t before = {0}, after = {0};
  bool ok = nyr_ir_verify(&f, err, sizeof(err)) &&
            nyr_ir_eval(&f, NULL, 0, 100000, &before, err, sizeof(err)) &&
            nyr_packetize(&f) && nyr_ir_verify(&f, err, sizeof(err)) &&
            nyr_ir_eval(&f, NULL, 0, 100000, &after, err, sizeof(err));
  int loads = 0, stores = 0, compares = 0;
  for (size_t i = 0; i < f.len; ++i) {
    loads += f.data[i].op == NYIR_VEC8_LOAD_I64;
    stores += f.data[i].op == NYIR_VEC8_STORE_I64;
    compares += f.data[i].op == NYIR_VEC8_CMP_I64;
  }
  bool rejected = volatile_load || extra_assume;
  ok = ok && loads == (rejected ? 0 : 2) &&
       stores == (rejected ? 0 : 2) && compares == (rejected ? 0 : 2) &&
       before.result == expected && after.result == expected;
#if defined(__linux__) && defined(__x86_64__)
  if (ok && (initial == 31 || destination_step != 1 || volatile_load ||
             (initial == 23 && (mismatch == -1 || mismatch == 3 ||
                                mismatch == 7 || mismatch == 15 ||
                                mismatch == 23))))
    ok = check_shift_native(&f, expected);
#endif
  if (!ok)
    fprintf(stderr, "[packetize-shift] j=%d mismatch=%d dest=%d before=%lld "
                    "after=%lld expected=%lld vec=%d/%d/%d error=%s\n",
            initial, mismatch, destination_step, (long long)before.result,
            (long long)after.result, (long long)expected, loads, stores,
            compares, err);
  nyr_eval_result_free(&before);
  nyr_eval_result_free(&after);
  nyr_ir_func_free(&f);
  return ok ? 0 : 1;
}

static bool eval_10k(nyr_func_t *f, const char *stage, int64_t *out) {
  int64_t locals[8] = {0};
  nyr_eval_result_t r = {0};
  char err[256] = {0};
  if (!nyr_ir_eval(f, locals, 8, 10000, &r, err, sizeof(err))) {
    fprintf(stderr, "[%s] eval failed: %s\n", stage, err);
    return false;
  }
  *out = r.result;
  nyr_eval_result_free(&r);
  return true;
}

static bool has_vec8_ops(const nyr_func_t *f) {
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_VEC8_LOAD_I64 ||
        f->data[i].op == NYIR_VEC8_MUL_I64 ||
        f->data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      return true;
  return false;
}

static bool counter_probe(int64_t bound, int64_t stop_val, bool swap_add,
                          nyr_cmp_t cmp_op, int64_t step_val,
                          lv_packet_counter_t *out) {
  nyr_func_t f;
  build_custom(&f, bound, 50, stop_val, swap_add);
  int *defs = nyr_build_defs(&f);
  const nyr_inst_t *guard = NULL;
  const nyr_inst_t *phi = NULL;
  for (size_t i = 0; i < f.len; ++i) {
    if (f.data[i].op == NYIR_CMP_I64 && f.data[i].cmp == NYIR_CMP_LT && !guard)
      guard = &f.data[i];
  }
  if (guard && guard->a >= 0 && defs && defs[guard->a] >= 0)
    phi = &f.data[(size_t)defs[guard->a]];
  if (guard && cmp_op != NYIR_CMP_LT)
    ((nyr_inst_t *)guard)->cmp = cmp_op;
  if (phi && step_val != 1) {
    int adv = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k)
      if (phi->phi_incoming[k].predecessor_label == 60)
        adv = phi->phi_incoming[k].value;
    if (adv >= 0 && defs[adv] >= 0) {
      int two = nyr_opt_const(&f, step_val);
      f.data[(size_t)defs[adv]].b = two;
    }
  }
  bool ok = defs && guard && phi &&
            nyr_lv_packet_counter(&f, defs, guard, phi, 60, out);
  free(defs);
  nyr_ir_func_free(&f);
  return ok;
}

static int check_packet_counter_unit(void) {
  lv_packet_counter_t out = {0};
  if (nyr_lv_packet_counter(NULL, NULL, NULL, NULL, 60, &out))
    return 1;
  if (!counter_probe(63, 64, false, NYIR_CMP_LT, 1, &out) ||
      out.bound != 63 || out.stop != 64 || out.hit_predecessor != 40 ||
      out.induction < 0 || out.advance < 0 || out.merge < 0) {
    fputs("[packetize] counter unit: standard stop=64 failed\n", stderr);
    return 1;
  }
  if (!counter_probe(63, 64, true, NYIR_CMP_LT, 1, &out) ||
      out.bound != 63 || out.stop != 64 || out.hit_predecessor != 40) {
    fputs("[packetize] counter unit: commutative 1+merge failed\n", stderr);
    return 1;
  }
  if (!counter_probe(63, 62, true, NYIR_CMP_LT, 1, &out) ||
      out.bound != 63 || out.stop != 62 || out.hit_predecessor != 40) {
    fputs("[packetize] counter unit: boundary stop=62 failed\n", stderr);
    return 1;
  }
  if (counter_probe(63, 61, false, NYIR_CMP_LT, 1, &out) ||
      counter_probe(63, INT64_MAX, false, NYIR_CMP_LT, 1, &out) ||
      counter_probe(63, 64, false, NYIR_CMP_LE, 1, &out) ||
      counter_probe(63, 64, false, NYIR_CMP_LT, 2, &out)) {
    fputs("[packetize] counter unit: invalid shape was not rejected\n", stderr);
    return 1;
  }
  return 0;
}

static int check_boundary_stop_packetized(void) {
  const int64_t r2s[2] = {50, 631};
  for (int i = 0; i < 2; ++i) {
    nyr_func_t f;
    build_custom(&f, 63, r2s[i], 62, true);
    int64_t golden = hits_in(63, r2s[i]) + 1;
    int64_t before = 0, after = 0;
    bool ok = nyr_opt_verify(&f, "packet-stop-62-before") &&
              eval_10k(&f, "packet-stop-62-before", &before) &&
              before == golden &&
              nyr_packetize(&f) && nyr_opt_verify(&f, "packet-stop-62-after") &&
              eval_10k(&f, "packet-stop-62-after", &after) &&
              after == golden &&
              has_vec8_ops(&f);
    nyr_ir_func_free(&f);
    if (!ok) {
      fputs("[packetize] boundary stop=bound-1 packetization failed\n", stderr);
      return 1;
    }
  }
  const char *saved_env = getenv("NYTRIX_NO_LOOP_PACKET_COUNTER");
  char saved_buf[64] = {0};
  bool had_saved = saved_env != NULL;
  if (had_saved)
    snprintf(saved_buf, sizeof(saved_buf), "%s", saved_env);
  nyr_opt_setenv("NYTRIX_NO_LOOP_PACKET_COUNTER", "1");
  nyr_func_t f;
  build_custom(&f, 63, 50, 62, false);
  int64_t golden = hits_in(63, 50) + 1;
  int64_t after = 0;
  bool ok = nyr_opt_verify(&f, "packet-stop-strict-before") &&
            nyr_packetize(&f) &&
            nyr_opt_verify(&f, "packet-stop-strict-after") &&
            eval_10k(&f, "packet-stop-strict-after", &after) &&
            after == golden &&
            !has_vec8_ops(&f);
  nyr_ir_func_free(&f);
  if (had_saved)
    nyr_opt_setenv("NYTRIX_NO_LOOP_PACKET_COUNTER", saved_buf);
  else
    nyr_opt_unsetenv("NYTRIX_NO_LOOP_PACKET_COUNTER");
  if (!ok) {
    fputs("[packetize] NYTRIX_NO_LOOP_PACKET_COUNTER=1 gate failed\n", stderr);
    return 1;
  }
  return 0;
}

static int check_disable_switch(void) {
  const char *saved_env = getenv("NYTRIX_NO_PACKETIZE");
  char saved_buf[64] = {0};
  bool had_saved = saved_env != NULL;
  if (had_saved)
    snprintf(saved_buf, sizeof(saved_buf), "%s", saved_env);
  nyr_opt_setenv("NYTRIX_NO_PACKETIZE", "1");
  nyr_func_t f;
  build(&f, 63, 50);
  int64_t golden = hits_in(63, 50) + 1;
  int64_t after = 0;
  bool ok = nyr_opt_verify(&f, "packet-disabled-before") &&
            nyr_packetize(&f) &&
            nyr_opt_verify(&f, "packet-disabled-after") &&
            eval_10k(&f, "packet-disabled-after", &after) &&
            after == golden &&
            !has_vec8_ops(&f);
  nyr_ir_func_free(&f);
  if (had_saved)
    nyr_opt_setenv("NYTRIX_NO_PACKETIZE", saved_buf);
  else
    nyr_opt_unsetenv("NYTRIX_NO_PACKETIZE");
  if (!ok) {
    fputs("[packetize] NYTRIX_NO_PACKETIZE=1 disable check failed\n", stderr);
    return 1;
  }
  return 0;
}

int main(void) {
  nyr_opt_setenv("NYTRIX_PACKETIZE", "1");
  int fail = 0;
  /*
   * 10*k crosses 50 at k=5, so a long bound hits and a short one does
   * not; 63 is not a multiple of four and exercises the lane mask.
   */
  fail |= check_packet_counter_unit();
  fail |= check_boundary_stop_packetized();
  fail |= check_disable_switch();
  fail |= check(63, 50);
  fail |= check(63, 620);
  fail |= check(63, 631);
  fail |= check(64, 50);
  fail |= check(4, 50);
  fail |= check(8, 0);
  fail |= check(1, 50);
  fail |= check(0, 50);
  fail |= check_varying_stride_rejected();
  fail |= check_mismatched_stop_rejected();
  for (int initial = 0; initial <= 24; ++initial)
    for (int mismatch = -1; mismatch <= initial; ++mismatch)
      fail |= check_shift(initial, 0, mismatch, 1, false, false, false, false,
                          false, false, false, false);
  for (int mismatch = -1; mismatch <= 23; ++mismatch)
    fail |= check_shift(23, 5, mismatch, 1, true, false, false, false, false,
                        false, false, false);
  for (int mismatch = -1; mismatch <= 23; ++mismatch) {
    fail |= check_shift(23, 0, mismatch, 1, false, false, true, false, false,
                        false, false, false);
    fail |= check_shift(23, 0, mismatch, 1, true, false, true, true, true,
                        false, false, false);
  }
  fail |= check_shift(23, 0, 3, 2, false, false, false, false, false, false, false, false);
  fail |= check_shift(23, -1, 0, 1, false, false, false, false, false, false, false, false);
  fail |= check_shift(31, 0, 31, 1, false, false, false, false, false, false, false, false);
  fail |= check_shift(23, 0, 3, 1, false, true, false, false, false, false, false, false);
  fail |= check_shift(23, 0, 3, 1, false, false, false, false, false, true, false, false);
  for (int mismatch = -1; mismatch <= 23; ++mismatch) {
    fail |= check_shift(23, 0, mismatch, 1, false, false, false, false, false,
                        false, true, false);
    fail |= check_shift(23, 0, mismatch, 1, false, false, false, false, false,
                        false, false, true);
  }
  if (fail) {
    fputs("[packetize] FAIL\n", stderr);
    return 1;
  }
  puts("[packetize] masked packetization preserves the reference");
  return 0;
}
