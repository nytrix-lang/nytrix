/*
 * Structural and semantic checks for the linear tbuf inline builder.
 */
#include "opt.h"
#include "code/backend/passes/mem/tbuf_inline.h"

#include <limits.h>

static int64_t cells[16];

static int call_tbuf(nyr_func_t *f, const char *name, int base, int index,
                     int value, bool store) {
  nyr_inst_t call = nyr_opt_inst(NYIR_CALL);
  call.symbol = name;
  call.a = base;
  call.b = index;
  call.c = store ? value : -1;
  call.imm = store ? 3 : 2;
  call.scalar_class = store ? NYIR_SCALAR_POINTER : NYIR_SCALAR_I64_RAW;
  return nyr_ir_emit(f, call);
}

static size_t op_count(const nyr_func_t *f, nyr_op_t op) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == op;
  return count;
}

static bool expect(bool yes, nyr_func_t *f, const char *what) {
  if (!yes) {
    fprintf(stderr, "[tbuf-inline] %s\n", what);
    nyr_dump(stderr, f, what);
  }
  return yes;
}

static bool check_dynamic_reuse(bool disabled) {
  if (disabled)
    nyr_opt_setenv("NYTRIX_NO_TBUF_INLINE_CSE", "1");
  else
    nyr_opt_unsetenv("NYTRIX_NO_TBUF_INLINE_CSE");
  nyr_func_t f;
  nyr_opt_begin(&f);
  cells[0] = 0;
  int base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int value = nyr_opt_const(&f, 47);
  int stored = call_tbuf(&f, "core.tbuf.i64buf_store", base, index, value, true);
  int first = call_tbuf(&f, "core.tbuf.i64buf_load", stored, index, -1, false);
  int second = call_tbuf(&f, "core.tbuf.i64buf_load", stored, index, -1, false);
  int sum = nyr_opt_binop(&f, NYIR_ADD_I64, first, second);
  nyr_opt_ret(&f, sum);
  bool ok = nyr_opt_verify(&f, "tbuf-inline/dynamic-before") &&
            nyr_tbuf_inline(&f) &&
            nyr_opt_verify(&f, "tbuf-inline/dynamic-after");
  if (ok) {
    /*
     * The store returns a COPY of base, which has its own value ID. Reuse
     * the two loads' complete address and share the store's scaled offset.
     */
    ok = expect(op_count(&f, NYIR_SHL_I64) == (disabled ? 3 : 1) &&
                    op_count(&f, NYIR_ADD_I64) == (disabled ? 4 : 3) &&
                    op_count(&f, NYIR_CALL) == 0 &&
                    op_count(&f, NYIR_STORE_I64) == 1 &&
                    op_count(&f, NYIR_LOAD_I64) == 2,
                &f, "dynamic address reuse/opt-out");
  }
  if (ok)
    ok = expect(nyr_opt_eval(&f, "tbuf-inline/dynamic") == 94 && cells[0] == 47,
                &f, "store return and repeated load semantics");
  nyr_ir_func_free(&f);
  nyr_opt_unsetenv("NYTRIX_NO_TBUF_INLINE_CSE");
  return ok;
}

static bool check_blocks(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  int a = call_tbuf(&f, "core.tbuf.i64buf_load", base, index, -1, false);
  int b = call_tbuf(&f, "core.tbuf.i64buf_load", base, index, -1, false);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 20);
  int c = call_tbuf(&f, "core.tbuf.i64buf_load", base, index, -1, false);
  int d = call_tbuf(&f, "core.tbuf.i64buf_load", base, index, -1, false);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, a, c));
  bool ok = nyr_opt_verify(&f, "tbuf-inline/blocks-before") &&
            nyr_tbuf_inline(&f) &&
            nyr_opt_verify(&f, "tbuf-inline/blocks-after") &&
            op_count(&f, NYIR_SHL_I64) == 2 &&
            op_count(&f, NYIR_ADD_I64) == 3;
  /*
   * The first two calls share an address, as do the second two. A later
   * block must compute a new address even though operand IDs are identical.
   */
  if (ok) {
    int addresses[4] = {-1, -1, -1, -1};
    size_t n = 0;
    for (size_t i = 0; i < f.len; ++i)
      if (f.data[i].op == NYIR_LOAD_I64 && n < 4)
        addresses[n++] = f.data[i].a;
    ok = n == 4 && addresses[0] == addresses[1] &&
         addresses[2] == addresses[3] && addresses[0] != addresses[2];
  }
  (void)b;
  (void)d;
  ok = expect(ok, &f, "CSE must be block-local") && ok;
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_constants(bool disabled) {
  if (disabled)
    nyr_opt_setenv("NYTRIX_NO_TBUF_INLINE_CSE", "1");
  else
    nyr_opt_unsetenv("NYTRIX_NO_TBUF_INLINE_CSE");
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int idx = nyr_opt_const(&f, -2);
  int alias = nyr_opt_emit_abc(&f, NYIR_COPY, idx, -1, -1);
  int zero = nyr_opt_const(&f, 0);
  int first = call_tbuf(&f, "core.tbuf.i64buf_load", base, alias, -1, false);
  int second = call_tbuf(&f, "core.tbuf.i64buf_load", base, zero, -1, false);
  int byte_zero = call_tbuf(&f, "core.tbuf.u8buf_load", base, zero, -1, false);
  int byte_nonzero = call_tbuf(&f, "core.tbuf.u8buf_load", base, alias,
                               -1, false);
  nyr_opt_ret(&f, second);
  bool ok = nyr_opt_verify(&f, "tbuf-inline/constants-before") &&
            nyr_tbuf_inline(&f) &&
            nyr_opt_verify(&f, "tbuf-inline/constants-after") &&
            op_count(&f, NYIR_SHL_I64) == (disabled ? 2 : 0) &&
            op_count(&f, NYIR_ADD_I64) == (disabled ? 4 : 2);
  if (ok && !disabled) {
    bool found = false;
    bool byte_identity = false;
    bool byte_added = false;
    for (size_t i = 0; i < f.len; ++i)
      if (f.data[i].op == NYIR_CONST_I64 && f.data[i].imm == -16)
        found = true;
      else if (f.data[i].op == NYIR_LOAD_I64 && f.data[i].dst == byte_zero)
        byte_identity = f.data[i].a == base;
      else if (f.data[i].op == NYIR_LOAD_I64 &&
               f.data[i].dst == byte_nonzero)
        byte_added = f.data[i].a != base;
    ok = found && byte_identity && byte_added;
  }
  (void)first;
  ok = expect(ok, &f, "constant index folding/opt-out") && ok;
  nyr_ir_func_free(&f);
  nyr_opt_unsetenv("NYTRIX_NO_TBUF_INLINE_CSE");
  return ok;
}

static bool check_overflow_and_failure(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int huge = nyr_opt_const(&f, INT64_MAX);
  int result = call_tbuf(&f, "core.tbuf.i64buf_load", base, huge, -1, false);
  nyr_opt_ret(&f, result);
  bool ok = nyr_opt_verify(&f, "tbuf-inline/overflow-before") &&
            nyr_tbuf_inline(&f) &&
            nyr_opt_verify(&f, "tbuf-inline/overflow-after") &&
            op_count(&f, NYIR_SHL_I64) == 1;
  ok = expect(ok, &f, "index overflow must use wrapping shift") && ok;
  nyr_ir_func_free(&f);

  nyr_opt_begin(&f);
  base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int index = nyr_opt_const(&f, 0);
  result = call_tbuf(&f, "core.tbuf.i64buf_load", base, index, -1, false);
  nyr_opt_ret(&f, result);
  nyr_inst_t *original = f.data;
  size_t len = f.len;
  int next = f.next_value;
  f.next_value = INT_MAX; /* preflight must fail without any mutation */
  bool failed_without_edit = !nyr_tbuf_inline(&f) && f.data == original &&
                             f.len == len && f.next_value == INT_MAX &&
                             f.data[len - 2].op == NYIR_CALL;
  f.next_value = next;
  ok = expect(failed_without_edit, &f, "value-ID overflow is atomic") && ok;
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_odd_calls_and_classes(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int index = nyr_opt_const(&f, 1);
  int value = nyr_opt_const(&f, 42);
  int odd = call_tbuf(&f, "core.tbuf.i32buf_store", base, index, value, true);
  /*
   * This call carries aggregate metadata; it is not the simple tbuf ABI.
   */
  nyr_inst_t *odd_inst = &f.data[f.len - 1];
  odd_inst->arg_sizes = calloc(3, sizeof(*odd_inst->arg_sizes));
  if (!odd_inst->arg_sizes) {
    nyr_ir_func_free(&f);
    return false;
  }
  uint32_t *owned = odd_inst->arg_sizes;
  (void)odd;
  int good = call_tbuf(&f, "core.tbuf.f32buf_load", base, index, -1, false);
  int good64 = call_tbuf(&f, "core.tbuf.f64buf_load", base, index, -1, false);
  int good32 = call_tbuf(&f, "core.tbuf.i32buf_load", base, index, -1, false);
  int good8 = call_tbuf(&f, "core.tbuf.u8buf_load", base, index, -1, false);
  nyr_opt_ret(&f, good8);
  bool ok = nyr_tbuf_inline(&f);
  bool preserved = false;
  bool f32 = false, f64 = false, i32 = false, u8 = false;
  for (size_t i = 0; i < f.len; ++i) {
    const nyr_inst_t *in = &f.data[i];
    preserved |= in->op == NYIR_CALL && in->arg_sizes == owned;
    if (in->op != NYIR_LOAD_I64)
      continue;
    f32 |= in->dst == good && in->scalar_class == NYIR_SCALAR_F32;
    f64 |= in->dst == good64 && in->scalar_class == NYIR_SCALAR_F64;
    i32 |= in->dst == good32 && (in->flags & NYIR_INST_F_MEM_I32);
    u8 |= in->dst == good8 && (in->flags & NYIR_INST_F_MEM_BYTE);
  }
  ok = expect(ok && preserved && f32 && f64 && i32 && u8,
              &f, "odd ABI payload and typed memory classes") && ok;
  nyr_ir_func_free(&f); /* frees preserved aggregate array exactly once */
  return ok;
}

static bool check_many_calls(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_const(&f, (int64_t)(intptr_t)cells);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  const size_t count = 4096;
  for (size_t i = 0; i < count; ++i)
    call_tbuf(&f, "core.tbuf.i64buf_load", base, index, -1, false);
  size_t original = f.len;
  nyr_opt_ret(&f, base);
  bool ok = nyr_tbuf_inline(&f) && f.len == original + 1 + 3 &&
            op_count(&f, NYIR_SHL_I64) == 1 &&
            op_count(&f, NYIR_ADD_I64) == 1 &&
            op_count(&f, NYIR_LOAD_I64) == count;
  ok = expect(ok, &f, "large linear rewrite with shared address") && ok;
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  if (!check_dynamic_reuse(false) || !check_dynamic_reuse(true) ||
      !check_blocks() || !check_constants(false) || !check_constants(true) ||
      !check_overflow_and_failure() || !check_odd_calls_and_classes() ||
      !check_many_calls())
    return 1;
  puts("[tbuf-inline] linear builder, index folding, dominance and opt-out passed");
  return 0;
}
