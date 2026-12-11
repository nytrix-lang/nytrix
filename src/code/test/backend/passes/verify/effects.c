/*
 * Exhaustive contract test for the opcode-level NYIR effect table.
 */
#include <limits.h>
#include <nyr/ir.h>
#include <stdio.h>
#include <string.h>

static unsigned expected_effects(nyr_op_t op) {
  switch (op) {
  case NYIR_NOP:
  case NYIR_CONST_I64:
  case NYIR_COPY:
  case NYIR_PHI:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_ROR_I64:
  case NYIR_CMP_I64:
  case NYIR_LABEL:
  case NYIR_CONST_F64:
  case NYIR_ADD_F64:
  case NYIR_SUB_F64:
  case NYIR_MUL_F64:
  case NYIR_DIV_F64:
  case NYIR_I64_TO_F64:
  case NYIR_F64_TO_I64:
  case NYIR_F32_TO_I64:
  case NYIR_CMP_F64:
  case NYIR_SQRT_F64:
  case NYIR_CONST_F32:
  case NYIR_ADD_F32:
  case NYIR_SUB_F32:
  case NYIR_MUL_F32:
  case NYIR_DIV_F32:
  case NYIR_I64_TO_F32:
  case NYIR_F64_TO_F32:
  case NYIR_F32_TO_F64:
  case NYIR_CMP_F32:
  case NYIR_ADDR_LOCAL:
  case NYIR_ADDR_SYMBOL:
  case NYIR_CAPTURE_RET:
  case NYIR_VEC4_ADD_F64:
  case NYIR_VEC4_SUB_F64:
  case NYIR_VEC4_MUL_F64:
  case NYIR_VEC4_DIV_F64:
  case NYIR_VEC4_FMA_F64:
  case NYIR_VEC4_SET1_F64:
  case NYIR_VEC4_I64_TO_F64:
  case NYIR_VEC4_SHUFFLE_F64:
  case NYIR_VEC8_ADD_F32:
  case NYIR_VEC8_SUB_F32:
  case NYIR_VEC8_MUL_F32:
  case NYIR_VEC8_DIV_F32:
  case NYIR_VEC8_FMA_F32:
  case NYIR_VEC8_SET1_F32:
  case NYIR_VEC8_SHUFFLE_F32:
  case NYIR_VEC4_ADD_I64:
  case NYIR_VEC4_SUB_I64:
  case NYIR_VEC4_AND_I64:
  case NYIR_VEC4_OR_I64:
  case NYIR_VEC4_XOR_I64:
  case NYIR_VEC4_SHL_I64:
  case NYIR_VEC4_SAR_I64:
  case NYIR_VEC4_REDUCE_ADD_I64:
  case NYIR_VEC8_ADD_I64:
  case NYIR_VEC8_SUB_I64:
  case NYIR_VEC8_MUL_I64:
  case NYIR_VEC8_AND_I64:
  case NYIR_VEC8_OR_I64:
  case NYIR_VEC8_XOR_I64:
  case NYIR_VEC8_SAR_I64:
  case NYIR_VEC8_SHR_I64:
  case NYIR_VEC8_SHL_I64:
  case NYIR_VEC8_DIV_CONST_I64:
  case NYIR_VEC8_CMP_I64:
  case NYIR_VEC8_SELECT_I64:
  case NYIR_VEC8_REDUCE_ADD_I64:
  case NYIR_SIN_F64:
  case NYIR_COS_F64:
  case NYIR_VEC4_REDUCE_ADD_F64:
  case NYIR_VEC4_SET1_I64:
  case NYIR_VEC8_SET1_I64:
  case NYIR_SELECT_I64:
  case NYIR_ROR32_I64:
  case NYIR_BSWAP_I64:
  case NYIR_BSWAP32_I64:
    return NYIR_EFFECT_NONE;
  case NYIR_LOAD_LOCAL:
    return NYIR_EFFECT_READ_LOCAL;
  case NYIR_STORE_LOCAL:
    return NYIR_EFFECT_WRITE_LOCAL;
  case NYIR_LOAD_I64:
  case NYIR_VEC4_LOAD_F64:
  case NYIR_VEC8_LOAD_F32:
  case NYIR_VEC4_LOAD_I64:
  case NYIR_VEC8_LOAD_I64:
  /*
   * Four independent lane loads from a scalar base plus vector byte offsets.
   * Every lane must be safe to read, so the gather reads memory and may trap;
   * it never writes, is not volatile, and has no call/allocation effect.
   */
  case NYIR_VEC8_GATHER_I64:
    return NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP;
  case NYIR_STORE_I64:
  case NYIR_VEC4_STORE_F64:
  case NYIR_VEC8_STORE_F32:
  case NYIR_VEC4_STORE_I64:
  case NYIR_VEC8_STORE_I64:
    return NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP;
  case NYIR_DIV_I64:
  case NYIR_MOD_I64:
    return NYIR_EFFECT_MAY_TRAP;
  case NYIR_SFENCE:
    return NYIR_EFFECT_CONTROL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
  case NYIR_BOUNDS_CHECK:
    return NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP;
  case NYIR_COPY_STRUCT:
  case NYIR_VA_START:
  case NYIR_VA_ARG:
    return NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
           NYIR_EFFECT_MAY_TRAP;
  case NYIR_ALLOCA:
    return NYIR_EFFECT_ALLOCATION;
  case NYIR_VA_SAVE:
    return NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_WRITE_MEMORY;
  case NYIR_CALL:
    return NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
  case NYIR_INLINE_ASM:
    return NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
           NYIR_EFFECT_VOLATILE;
  case NYIR_READ_X86_RSP:
    return NYIR_EFFECT_VOLATILE;
  case NYIR_STACK_GUARD_LOAD:
    return NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_VOLATILE;
  case NYIR_STACK_GUARD_STORE:
    return NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_VOLATILE;
  case NYIR_RET:
  case NYIR_BR:
  case NYIR_BR_IF:
  case NYIR_BR_INDIRECT:
    return NYIR_EFFECT_CONTROL;
  case NYIR_OP_COUNT:
    return NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
  }
  /*
   * A new opcode must be classified explicitly in both tables.
   */
  return UINT_MAX;
}

static bool rsp_binary_roundtrip(void) {
  nyr_func_t source = {0};
  nyr_func_t loaded = {0};
  char name[32] = {0};
  char err[256] = {0};
  FILE *artifact = tmpfile();
  int value =
      nyr_ir_emit(&source, (nyr_inst_t){.op = NYIR_READ_X86_RSP, .dst = -1});
  bool ok = artifact && value == 0 &&
            nyr_dump_binary(artifact, &source, "rsp_roundtrip") &&
            fflush(artifact) == 0 && fseek(artifact, 0, SEEK_SET) == 0 &&
            nyr_load_binary(artifact, &loaded, name, sizeof(name), err,
                            sizeof(err)) &&
            loaded.len == 1 && loaded.data[0].op == NYIR_READ_X86_RSP &&
            loaded.data[0].dst == value &&
            loaded.data[0].effects == NYIR_EFFECT_VOLATILE &&
            strcmp(name, "rsp_roundtrip") == 0;
  if (!ok)
    fprintf(stderr, "[effects] RSP-read NYIR binary round-trip failed: %s\n",
            err);
  if (artifact)
    fclose(artifact);
  nyr_ir_func_free(&loaded);
  nyr_ir_func_free(&source);
  return ok;
}

int main(void) {
  for (int raw = 0; raw < NYIR_OP_COUNT; ++raw) {
    nyr_op_t op = (nyr_op_t)raw;
    unsigned want = expected_effects(op);
    nyr_inst_t inst = {.op = op};
    unsigned got = nyr_inst_effects(&inst);
    if (want == UINT_MAX || got != want) {
      fprintf(stderr, "[effects] %s (%d): expected 0x%x, got 0x%x\n",
              nyr_op_name(op), raw, want, got);
      return 1;
    }
  }
  /*
   * State the gather mask in both directions. The exhaustive table above
   * pins equality; this makes the required bits and the forbidden bits
   * explicit so an over-broad classification cannot hide behind the table.
   */
  {
    nyr_inst_t gather = {.op = NYIR_VEC8_GATHER_I64};
    unsigned effects = nyr_inst_effects(&gather);
    const unsigned required = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP;
    const unsigned forbidden = NYIR_EFFECT_WRITE_MEMORY |
                               NYIR_EFFECT_VOLATILE | NYIR_EFFECT_CALL |
                               NYIR_EFFECT_ALLOCATION;
    if ((effects & required) != required || (effects & forbidden) != 0) {
      fprintf(stderr,
              "[effects] vec8.gather.i64 mask 0x%x must contain 0x%x and "
              "exclude 0x%x\n",
              effects, required, forbidden);
      return 1;
    }
  }
  nyr_inst_t invalid = {.op = (nyr_op_t)NYIR_OP_COUNT};
  nyr_inst_t out_of_range = {.op = (nyr_op_t)(NYIR_OP_COUNT + 7)};
  if (nyr_inst_effects(NULL) != NYIR_EFFECT_NONE ||
      nyr_inst_effects(&invalid) != NYIR_EFFECT_UNKNOWN_SIDE_EFFECT ||
      nyr_inst_effects(&out_of_range) != NYIR_EFFECT_UNKNOWN_SIDE_EFFECT) {
    fprintf(stderr,
            "[effects] null/invalid opcode handling is not conservative\n");
    return 1;
  }
  if (!rsp_binary_roundtrip())
    return 1;
  const unsigned call_effects[] = {
      NYIR_EFFECT_CALL,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_ALLOCATION |
          NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
          NYIR_EFFECT_ALLOCATION,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
          NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
          NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
          NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_ALLOCATION |
          NYIR_EFFECT_MAY_TRAP,
      NYIR_EFFECT_CALL | NYIR_EFFECT_VOLATILE | NYIR_EFFECT_IO,
      NYIR_EFFECT_CALL | NYIR_EFFECT_FFI | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT,
  };
  const char *call_names[] = {"rt_value_to_f64",
                              "rt_native_is_int",
                              "rt_cstr_to_str",
                              "rt_load8_idx",
                              "rt_store8_idx",
                              "rt_retain_owned",
                              "rt_rc_count",
                              "rt_release_owned",
                              "rt_drop_owned",
                              "rt_drop_owned_slot",
                              "rt_len_strict",
                              "rt_monotonic_ns_raw",
                              NULL};
  for (size_t i = 0; i < sizeof(call_effects) / sizeof(call_effects[0]); ++i) {
    nyr_inst_t call = {.op = NYIR_CALL, .symbol = call_names[i]};
    unsigned got = nyr_call_effect_summary(&call);
    if (got != call_effects[i]) {
      fprintf(stderr, "[effects] call %s: expected 0x%x, got 0x%x\n",
              call_names[i] ? call_names[i] : "<unknown>", call_effects[i],
              got);
      return 1;
    }
  }
  /*
   * Do not treat arbitrary i64 boxing as pure: large values allocate.
   */
  const struct {
    const char *name;
    unsigned effects;
  } additions[] = {
      {"rt_untag", NYIR_EFFECT_CALL},
      {"rt_bool_not", NYIR_EFFECT_CALL},
      {"rt_i64_max", NYIR_EFFECT_CALL},
      {"rt_box_i64", NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                          NYIR_EFFECT_ALLOCATION},
      {"rt_value_is_ptr", NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY},
      {"rt_is_bigint_raw", NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY},
      {"rt_is_str_obj", NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY},
      {"rt_dict_new_internal_raw", NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION},
      {"rt_bigint_from_int", NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION},
      {"rt_str_chr", NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION},
      {"rt_str_chr_raw", NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION},
      {"rt_str_repeat", NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                            NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_MAY_TRAP},
      {"rt_str_repeat_raw", NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                                NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_MAY_TRAP},
      {"rt_cstr_builder_repeat_known",
       NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
           NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_MAY_TRAP}};
  for (size_t i = 0; i < sizeof(additions) / sizeof(additions[0]); ++i) {
    nyr_inst_t call = {.op = NYIR_CALL, .symbol = additions[i].name};
    if (nyr_call_effect_summary(&call) != additions[i].effects) {
      fprintf(stderr, "[effects] new summary for %s is wrong\n",
              additions[i].name);
      return 1;
    }
  }
  nyr_inst_t contracts = {.op = NYIR_CALL};
  for (size_t arg = 0; arg < NYIR_CALL_MAX_ARGS; ++arg)
    nyr_call_arg_contract_set(&contracts, arg, (uint8_t)(arg % 4));
  for (size_t arg = 0; arg < NYIR_CALL_MAX_ARGS; ++arg) {
    uint8_t want = (uint8_t)(arg % 4);
    uint8_t got = nyr_call_arg_contract_get(&contracts, arg);
    if (got != want) {
      fprintf(stderr, "[effects] call contract slot %zu: expected %u, got %u\n",
              arg, (unsigned)want, (unsigned)got);
      return 1;
    }
  }
  return 0;
}
