/*
 * LICM may hoist a typed buffer's count (data[-24]) across in-bounds
 * payload writes, but must reject header aliases, unknown writes, and reads
 * that may be skipped. Index and direct-pointer runtime helpers are not in
 * the read-only LICM allowlist because they consult dynamic handle state.
 */
#include "opt.h"

typedef enum {
  TBUF_STORE_PAYLOAD,
  TBUF_STORE_HEADER,
  TBUF_STORE_UNKNOWN,
  TBUF_STORE_OUT_OF_BOUNDS,
  TBUF_STORE_UNKNOWN_OFFSET,
  TBUF_STORE_SEGMENT,
  TBUF_STORE_EARLY_TRAP,
  TBUF_STORE_CALL,
  TBUF_STORE_NONE,
} tbuf_store_t;

static int tbuf_call(nyr_func_t *f, const char *name, int a, int b, int argc) {
  nyr_inst_t in = nyr_opt_inst(NYIR_CALL);
  in.symbol = name;
  in.a = a;
  in.b = b;
  in.imm = argc;
  return nyr_ir_emit(f, in);
}

static size_t tbuf_label(const nyr_func_t *f, int64_t label) {
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_LABEL && f->data[i].imm == label)
      return i;
  return SIZE_MAX;
}

static size_t tbuf_read_pos(const nyr_func_t *f, int value) {
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].dst == value)
      return i;
  return SIZE_MAX;
}

static bool tbuf_header_case(const char *name, tbuf_store_t store,
                             bool raw_load, bool body_read,
                             bool opt_out, bool should_hoist) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  nyr_opt_label(&f, 1);
  int zero = nyr_opt_const(&f, 0), one = nyr_opt_const(&f, 1);
  int four = nyr_opt_const(&f, 4), eight = nyr_opt_const(&f, 8);
  int minus24 = nyr_opt_const(&f, -24);
  int count = four;
  int base = tbuf_call(&f, "rt_tbuf_new_typed_raw", count, eight, 2);
  int header_addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, minus24);
  int unknown_addr = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int unknown_offset = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 1);
  int out_offset = nyr_opt_const(&f, 64);
  nyr_opt_br(&f, 2);

  nyr_opt_label(&f, 2);
  size_t phi_at = f.len;
  int iv = f.next_value;
  nyr_opt_phi(&f, 1, zero, 3, -1);
  if (store == TBUF_STORE_EARLY_TRAP)
    (void)nyr_opt_binop(&f, NYIR_DIV_I64, one, unknown_offset);
  int read = -1;
  if (!body_read)
    read = raw_load ? nyr_opt_emit_abc(&f, NYIR_LOAD_I64, header_addr, -1, -1)
                    : tbuf_call(&f, "rt_tbuf_len_raw", base, -1, 1);
  int bound = body_read ? four : read;
  int cmp = nyr_opt_cmp(&f, iv, bound, NYIR_CMP_LT);
  nyr_opt_br_if(&f, cmp, 3);
  nyr_opt_br(&f, 4);

  nyr_opt_label(&f, 3);
  if (body_read)
    read = raw_load ? nyr_opt_emit_abc(&f, NYIR_LOAD_I64, header_addr, -1, -1)
                    : tbuf_call(&f, "rt_tbuf_len_raw", base, -1, 1);
  int store_addr = base;
  if (store == TBUF_STORE_HEADER)
    store_addr = header_addr;
  else if (store == TBUF_STORE_UNKNOWN)
    store_addr = unknown_addr;
  else if (store == TBUF_STORE_OUT_OF_BOUNDS)
    store_addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, out_offset);
  else if (store == TBUF_STORE_UNKNOWN_OFFSET)
    store_addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, unknown_offset);
  if (store == TBUF_STORE_CALL) {
    nyr_inst_t append = nyr_opt_inst(NYIR_CALL);
    append.symbol = "rt_tbuf_append_raw";
    append.a = base;
    append.b = one;
    append.c = zero;
    append.imm = 3;
    (void)nyr_ir_emit(&f, append);
  } else if (store != TBUF_STORE_NONE) {
    (void)nyr_opt_emit_abc(&f, NYIR_STORE_I64, store_addr, -1, one);
    if (store == TBUF_STORE_SEGMENT)
      f.data[f.len - 1u].flags |= NYIR_INST_F_MEM_SEG_FS;
  }
  if (body_read)
    (void)nyr_opt_binop(&f, NYIR_ADD_I64, read, one);
  int next = nyr_opt_binop(&f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(&f, 2);
  nyr_opt_label(&f, 4);
  nyr_opt_ret(&f, iv);
  f.data[phi_at].phi_incoming[1].value = next;

  bool ok = read >= 0 && nyr_alias_analysis(&f) &&
            nyr_opt_verify(&f, "licm-tbuf-before");
  size_t before = tbuf_read_pos(&f, read), header = tbuf_label(&f, 2);
  ok &= before > header && header != SIZE_MAX;
  if (opt_out)
    ok &= nyr_opt_setenv("NYTRIX_NO_LICM_READONLY_TBUF", "1") == 0;
  else
    ok &= nyr_opt_unsetenv("NYTRIX_NO_LICM_READONLY_TBUF") == 0;
  ok &= nyr_licm(&f) && nyr_opt_verify(&f, "licm-tbuf-after");
  size_t after = tbuf_read_pos(&f, read);
  header = tbuf_label(&f, 2);
  ok &= after != SIZE_MAX && header != SIZE_MAX &&
        (should_hoist ? after < header : after > header);
  if (!ok) {
    fprintf(stderr, "[licm-tbuf-readonly] %s: read=%zu header=%zu expected=%s\n",
            name, after, header, should_hoist ? "hoist" : "remain");
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool tbuf_unapproved_call(const char *name, int argc) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  nyr_opt_label(&f, 1);
  int zero = nyr_opt_const(&f, 0), one = nyr_opt_const(&f, 1);
  int four = nyr_opt_const(&f, 4), eight = nyr_opt_const(&f, 8);
  int base = tbuf_call(&f, "rt_tbuf_new_typed_raw", four, eight, 2);
  nyr_opt_br(&f, 2);
  nyr_opt_label(&f, 2);
  size_t phi_at = f.len;
  int iv = f.next_value;
  nyr_opt_phi(&f, 1, zero, 3, -1);
  int read = tbuf_call(&f, name, base, zero, argc);
  int cmp = nyr_opt_cmp(&f, iv, read, NYIR_CMP_LT);
  nyr_opt_br_if(&f, cmp, 3);
  nyr_opt_br(&f, 4);
  nyr_opt_label(&f, 3);
  int next = nyr_opt_binop(&f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(&f, 2);
  nyr_opt_label(&f, 4);
  nyr_opt_ret(&f, iv);
  f.data[phi_at].phi_incoming[1].value = next;
  bool ok = nyr_alias_analysis(&f) && nyr_opt_verify(&f, "tbuf-call-before") &&
            nyr_licm(&f) && nyr_opt_verify(&f, "tbuf-call-after");
  size_t after = tbuf_read_pos(&f, read), header = tbuf_label(&f, 2);
  ok &= after > header && header != SIZE_MAX;
  if (!ok) {
    fprintf(stderr, "[licm-tbuf-readonly] unsafe call hoist: %s\n", name);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  bool ok = true;
  ok &= tbuf_header_case("count-with-payload-store", TBUF_STORE_PAYLOAD,
                         false, false, false, true);
  ok &= tbuf_header_case("raw-header-with-payload-store", TBUF_STORE_PAYLOAD,
                         true, false, false, true);
  ok &= tbuf_header_case("raw-header-opt-out", TBUF_STORE_PAYLOAD,
                         true, false, true, false);
  ok &= tbuf_header_case("count-opt-out", TBUF_STORE_PAYLOAD,
                         false, false, true, false);
  ok &= tbuf_header_case("count-header-write", TBUF_STORE_HEADER,
                         false, false, false, false);
  ok &= tbuf_header_case("raw-header-write", TBUF_STORE_HEADER,
                         true, false, false, false);
  ok &= tbuf_header_case("unknown-alias-store", TBUF_STORE_UNKNOWN,
                         false, false, false, false);
  ok &= tbuf_header_case("out-of-bounds-positive-offset", TBUF_STORE_OUT_OF_BOUNDS,
                         true, false, false, false);
  ok &= tbuf_header_case("unbounded-offset", TBUF_STORE_UNKNOWN_OFFSET,
                         false, false, false, false);
  ok &= tbuf_header_case("segment-relative-store", TBUF_STORE_SEGMENT,
                         false, false, false, false);
  ok &= tbuf_header_case("trap-before-raw-header", TBUF_STORE_EARLY_TRAP,
                         true, false, false, false);
  ok &= tbuf_header_case("unknown-writing-call", TBUF_STORE_CALL,
                         false, false, false, false);
  ok &= tbuf_header_case("raw-header-skipped-on-zero-trip", TBUF_STORE_PAYLOAD,
                         true, true, false, false);
  ok &= tbuf_unapproved_call("rt_tbuf_index_read_raw", 2);
  ok &= tbuf_unapproved_call("rt_tbuf_direct_elem8_ptr_raw", 1);
  (void)nyr_opt_unsetenv("NYTRIX_NO_LICM_READONLY_TBUF");
  if (ok)
    puts("[licm-tbuf-readonly] ok safe header hoists and alias/trap barriers");
  return ok ? 0 : 1;
}
