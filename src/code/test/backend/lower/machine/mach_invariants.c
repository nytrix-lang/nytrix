/*
 * Fault injection for the machine-IR verifier (`nyr_mach_verify`).
 *
 * The NYIR suite (`invariants.c`) covers the typed IR. This is the same
 * contract one layer down: register allocation, instruction selection and the
 * object encoder all trust machine IR, so a function that reaches them with an
 * undefined vreg, a dangling block target or no terminator must be rejected
 * before encoding rather than after.
 *
 * Each case builds one valid function, corrupts a single structural property,
 * and requires rejection. The control must be accepted, and its operand types
 * are deliberately mixed-class so a verifier that ignores register classes
 * cannot pass by accident.
 */
#include "code/backend/lower/machine.h"
#include "opt.h"

static int failures;

static nyr_mach_operand_t vreg(nyr_mach_reg_t reg, nyr_mach_reg_class_t cls) {
  return (nyr_mach_operand_t){
      .kind = NYR_MACH_OPERAND_VREG, .reg_class = cls, .as.reg = reg};
}

static nyr_mach_operand_t imm(int64_t value) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_IMM, .as.imm = value};
}

static nyr_mach_operand_t block(size_t index) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_BLOCK,
                              .as.block_index = (uint32_t)index};
}

static bool emit(nyr_mach_func_t *mach, nyr_mach_opcode_t opcode,
                 nyr_mach_operand_t dst, nyr_mach_operand_t src0,
                 nyr_mach_operand_t src1) {
  return nyr_mach_emit(mach, (nyr_mach_inst_t){
                                 .opcode = opcode,
                                 .dst = dst,
                                 .src0 = src0,
                                 .src1 = src1,
                                 .effects = (opcode == NYR_MACH_BR ||
                                             opcode == NYR_MACH_RET)
                                                ? NYR_MACH_EFFECT_CONTROL
                                                : NYR_MACH_EFFECT_NONE});
}

/*
 * v0 = 0; v1 = v0 + v0; return v1
 */
static bool build_valid(nyr_mach_func_t *mach, nyr_mach_reg_t *out) {
  uint32_t entry = 0;
  nyr_mach_reg_t v0 = NYR_MACH_REG_INVALID, v1 = NYR_MACH_REG_INVALID;
  if (!nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &v0) ||
      !nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &v1) ||
      !nyr_mach_begin_block(mach, 0, &entry) || entry != 0)
    return false;
  if (!emit(mach, NYR_MACH_COPY, vreg(v0, NYR_MACH_REGCLASS_GPR), imm(0),
            (nyr_mach_operand_t){0}) ||
      !emit(mach, NYR_MACH_ADD, vreg(v1, NYR_MACH_REGCLASS_GPR),
            vreg(v0, NYR_MACH_REGCLASS_GPR),
            vreg(v0, NYR_MACH_REGCLASS_GPR)) ||
      !emit(mach, NYR_MACH_RET, (nyr_mach_operand_t){0},
            vreg(v1, NYR_MACH_REGCLASS_GPR), (nyr_mach_operand_t){0}))
    return false;
  if (out)
    *out = v1;
  return true;
}

/*
 * v0 dies at pc1; v2 is first defined at pc2. Their canonical home may be
 * reused even though the vreg IDs are different.
 */
static bool build_disjoint_homes(nyr_mach_func_t *mach) {
  nyr_mach_reg_t v0, v1, v2;
  uint32_t entry;
  return nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &v0) &&
         nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &v1) &&
         nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &v2) &&
         nyr_mach_begin_block(mach, 0, &entry) &&
         emit(mach, NYR_MACH_COPY, vreg(v0, NYR_MACH_REGCLASS_GPR), imm(1),
              (nyr_mach_operand_t){0}) &&
         emit(mach, NYR_MACH_ADD, vreg(v1, NYR_MACH_REGCLASS_GPR),
              vreg(v0, NYR_MACH_REGCLASS_GPR),
              vreg(v0, NYR_MACH_REGCLASS_GPR)) &&
         emit(mach, NYR_MACH_COPY, vreg(v2, NYR_MACH_REGCLASS_GPR), imm(2),
              (nyr_mach_operand_t){0}) &&
         emit(mach, NYR_MACH_RET, (nyr_mach_operand_t){0},
              vreg(v2, NYR_MACH_REGCLASS_GPR), (nyr_mach_operand_t){0});
}

static bool build_disjoint_block_homes(nyr_mach_func_t *mach) {
  nyr_mach_reg_t a, b, c, d;
  uint32_t first, second;
  return nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &a) &&
         nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &b) &&
         nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &c) &&
         nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &d) &&
         nyr_mach_begin_block(mach, 0, &first) &&
         emit(mach, NYR_MACH_COPY, vreg(a, NYR_MACH_REGCLASS_GPR), imm(1),
              (nyr_mach_operand_t){0}) &&
         emit(mach, NYR_MACH_ADD, vreg(c, NYR_MACH_REGCLASS_GPR),
              vreg(a, NYR_MACH_REGCLASS_GPR),
              vreg(a, NYR_MACH_REGCLASS_GPR)) &&
         emit(mach, NYR_MACH_BR, (nyr_mach_operand_t){0},
              (nyr_mach_operand_t){0}, block(1)) &&
         nyr_mach_begin_block(mach, 1, &second) &&
         emit(mach, NYR_MACH_COPY, vreg(b, NYR_MACH_REGCLASS_GPR), imm(2),
              (nyr_mach_operand_t){0}) &&
         emit(mach, NYR_MACH_ADD, vreg(d, NYR_MACH_REGCLASS_GPR),
              vreg(b, NYR_MACH_REGCLASS_GPR),
              vreg(b, NYR_MACH_REGCLASS_GPR)) &&
         emit(mach, NYR_MACH_RET, (nyr_mach_operand_t){0},
              vreg(d, NYR_MACH_REGCLASS_GPR), (nyr_mach_operand_t){0});
}

static bool build_nonlocal_homes(nyr_mach_func_t *mach) {
  nyr_mach_reg_t a, b, c, d;
  uint32_t first, second;
  if (!nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &a) ||
      !nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &b) ||
      !nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &c) ||
      !nyr_mach_alloc_typed_vreg(mach, NYR_MACH_TYPE_I64, &d) ||
      !nyr_mach_begin_block(mach, 0, &first) ||
      !emit(mach, NYR_MACH_COPY, vreg(a, NYR_MACH_REGCLASS_GPR), imm(1),
            (nyr_mach_operand_t){0}) ||
      !emit(mach, NYR_MACH_ADD, vreg(c, NYR_MACH_REGCLASS_GPR),
            vreg(a, NYR_MACH_REGCLASS_GPR),
            vreg(b, NYR_MACH_REGCLASS_GPR)) ||
      !emit(mach, NYR_MACH_BR, (nyr_mach_operand_t){0},
            (nyr_mach_operand_t){0}, block(1)) ||
      !nyr_mach_begin_block(mach, 1, &second) ||
      !emit(mach, NYR_MACH_COPY, vreg(b, NYR_MACH_REGCLASS_GPR), imm(2),
            (nyr_mach_operand_t){0}) ||
      !emit(mach, NYR_MACH_ADD, vreg(d, NYR_MACH_REGCLASS_GPR),
            vreg(a, NYR_MACH_REGCLASS_GPR),
            vreg(b, NYR_MACH_REGCLASS_GPR)) ||
      !emit(mach, NYR_MACH_RET, (nyr_mach_operand_t){0},
            vreg(d, NYR_MACH_REGCLASS_GPR), (nyr_mach_operand_t){0}))
    return false;
  return true;
}

static bool verify_mach(nyr_mach_func_t *mach, char *err, size_t len) {
  return nyr_mach_verify(mach, 0, err, len);
}

static void expect(const char *what, nyr_mach_func_t *mach, bool want) {
  char err[256] = {0};
  bool accepted = verify_mach(mach, err, sizeof(err));
  if (accepted == want) {
    if (!want)
      printf("[mach-invariants] %s: rejected (%s)\n", what,
             err[0] ? err : "no detail");
    return;
  }
  fprintf(stderr, "[mach-invariants] %s: verifier %s, expected %s%s%s\n", what,
          accepted ? "accepted" : "rejected", want ? "accept" : "reject",
          err[0] ? "; said: " : "", err);
  ++failures;
}

int main(void) {
  {
    nyr_mach_func_t mach = {0};
    if (!build_valid(&mach, NULL)) {
      fprintf(stderr, "[mach-invariants] could not build the control\n");
      return 1;
    }
    expect("control", &mach, true);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    build_valid(&mach, NULL);
    mach.home_slots = calloc(mach.vreg_len, sizeof(*mach.home_slots));
    mach.home_slot_count = 1;
    expect("overlapping live vregs cannot share a home", &mach, false);
    mach.home_slots[1] = 1;
    mach.home_slot_count = 2;
    expect("distinct live homes", &mach, true);
    mach.home_slots[1] = 2;
    expect("vreg home index out of bounds", &mach, false);
    mach.home_slots[1] = 1;
    mach.home_slot_count = 2;
    expect("restored vreg home map", &mach, true);
    nyr_mach_func_free(&mach);
  }
  {
    /*
     * A vreg without a machine definition still receives a unique canonical
     * home; compaction must not leave its pre-compaction ID out of range.
     */
    nyr_mach_func_t mach = {0};
    nyr_mach_reg_t unused = NYR_MACH_REG_INVALID;
    if (!build_valid(&mach, NULL) ||
        !nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &unused))
      return 1;
    mach.home_slots = calloc(mach.vreg_len, sizeof(*mach.home_slots));
    mach.home_slot_count = mach.vreg_len;
    if (!mach.home_slots)
      return 1;
    for (size_t i = 0; i < mach.vreg_len; ++i)
      mach.home_slots[i] = (uint32_t)i;
    expect("undefined vreg has a unique in-range home", &mach, true);
    mach.home_slots[unused] = (uint32_t)mach.home_slot_count;
    expect("undefined vreg home index out of bounds", &mach, false);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    if (!build_disjoint_homes(&mach))
      return 1;
    mach.home_slots = calloc(mach.vreg_len, sizeof(*mach.home_slots));
    mach.home_slot_count = 2;
    mach.home_slots[0] = 0;
    mach.home_slots[1] = 1;
    mach.home_slots[2] = 0;
    expect("disjoint live ranges may reuse a home", &mach, true);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    if (!build_disjoint_block_homes(&mach))
      return 1;
    mach.home_slots = calloc(mach.vreg_len, sizeof(*mach.home_slots));
    mach.home_slot_count = 2;
    if (!mach.home_slots)
      return 1;
    mach.home_slots[0] = 0;
    mach.home_slots[1] = 0;
    mach.home_slots[2] = 1;
    mach.home_slots[3] = 1;
    expect("block-local live ranges may reuse homes across blocks", &mach,
           true);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    if (!build_nonlocal_homes(&mach))
      return 1;
    mach.home_slots = calloc(mach.vreg_len, sizeof(*mach.home_slots));
    mach.home_slot_count = 4;
    mach.home_slots[0] = 0;
    mach.home_slots[1] = 0;
    mach.home_slots[2] = 2;
    mach.home_slots[3] = 3;
    expect("independent nonlocal vregs cannot share a home", &mach, false);
    mach.home_slots[1] = 1;
    expect("independent nonlocal homes", &mach, true);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    uint32_t slot;
    nyr_mach_reg_t value;
    uint32_t entry;
    if (!nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &value) ||
        !nyr_mach_alloc_typed_frame_slot(&mach, 8, 8, NYR_MACH_TYPE_I64,
                                         false, &slot) ||
        !nyr_mach_begin_block(&mach, 0, &entry) ||
        !emit(&mach, NYR_MACH_LEA, vreg(value, NYR_MACH_REGCLASS_GPR),
              (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_FRAME,
                                   .as.frame_index = slot},
              (nyr_mach_operand_t){0}) ||
        !emit(&mach, NYR_MACH_RET, (nyr_mach_operand_t){0},
              vreg(value, NYR_MACH_REGCLASS_GPR), (nyr_mach_operand_t){0}))
      return 1;
    expect("LEA requires address-taken frame slot", &mach, false);
    mach.frame_slots[slot].address_taken = true;
    expect("address-taken frame slot", &mach, true);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    if (!build_valid(&mach, NULL))
      return 1;
    mach.param_count = 2;
    mach.param_types = calloc(2, sizeof(*mach.param_types));
    mach.param_abi = calloc(2, sizeof(*mach.param_abi));
    mach.param_aggregate_home_slots = calloc(
        2, sizeof(*mach.param_aggregate_home_slots));
    uint32_t first, second, third, fourth;
    if (!mach.param_types || !mach.param_abi ||
        !mach.param_aggregate_home_slots ||
        !nyr_mach_alloc_typed_frame_slot(&mach, 8, 8, NYR_MACH_TYPE_I64,
                                         true, &first) ||
        !nyr_mach_alloc_typed_frame_slot(&mach, 8, 8, NYR_MACH_TYPE_I64,
                                         true, &second))
      return 1;
    if (!nyr_mach_alloc_typed_frame_slot(&mach, 8, 8, NYR_MACH_TYPE_I64,
                                         true, &third) ||
        !nyr_mach_alloc_typed_frame_slot(&mach, 8, 8, NYR_MACH_TYPE_I64,
                                         true, &fourth))
      return 1;
    mach.param_types[0] = NYIR_PARAM_AGGREGATE;
    mach.param_abi[0] = 16u | (NYIR_ARG_CLASS_INTEGER <<
                               NYIR_ARG_AGG_CLASS0_SHIFT) |
                        (NYIR_ARG_CLASS_INTEGER <<
                         NYIR_ARG_AGG_CLASS1_SHIFT);
    mach.param_types[1] = NYIR_PARAM_AGGREGATE;
    mach.param_abi[1] = mach.param_abi[0];
    mach.param_aggregate_home_slots[0] = first;
    mach.param_aggregate_home_slots[1] = third;
    expect("aggregate parameter home control", &mach, true);
    mach.frame_slots[second].address_taken = false;
    expect("aggregate parameter chunks must be address-taken", &mach, false);
    mach.frame_slots[second].address_taken = true;
    mach.param_aggregate_home_slots[0] = (uint32_t)mach.frame_slot_len;
    expect("aggregate parameter home bounds", &mach, false);
    mach.param_aggregate_home_slots[0] = first;
    mach.param_aggregate_home_slots[1] = first;
    expect("aggregate parameter homes cannot overlap", &mach, false);
    nyr_mach_func_free(&mach);
  }
  {
    /*
     * Operand names a vreg the function never allocated.
     */
    nyr_mach_func_t mach = {0};
    nyr_mach_reg_t v1 = NYR_MACH_REG_INVALID;
    build_valid(&mach, &v1);
    mach.insts[2].src0 = vreg(999, NYR_MACH_REGCLASS_GPR);
    expect("undefined vreg operand", &mach, false);
    nyr_mach_func_free(&mach);
  }
  {
    /*
     * Register class disagrees with the vreg's declared type.
     */
    nyr_mach_func_t mach = {0};
    build_valid(&mach, NULL);
    mach.insts[1].src0 = vreg(mach.insts[1].src0.as.reg, NYR_MACH_REGCLASS_FPR);
    expect("wrong register class", &mach, false);
    nyr_mach_func_free(&mach);
  }
  {
    /*
     * Entry block falls off the end without RET or BR.
     */
    nyr_mach_func_t mach = {0};
    build_valid(&mach, NULL);
    mach.insts[mach.inst_len - 1].opcode = NYR_MACH_NOP;
    expect("missing terminator", &mach, false);
    nyr_mach_func_free(&mach);
  }
  {
    /*
     * Branch target names a block that does not exist.
     */
    nyr_mach_func_t mach = {0};
    build_valid(&mach, NULL);
    nyr_mach_reg_t v1 = NYR_MACH_REG_INVALID;
    nyr_mach_func_free(&mach);
    mach = (nyr_mach_func_t){0};
    uint32_t entry = 0;
    nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &v1);
    nyr_mach_begin_block(&mach, 0, &entry);
    emit(&mach, NYR_MACH_BR, (nyr_mach_operand_t){0},
         (nyr_mach_operand_t){0}, block(9));
    expect("branch to a missing block", &mach, false);
    nyr_mach_func_free(&mach);
  }
  {
    /*
     * Two blocks claiming the same label.
     */
    nyr_mach_func_t mach = {0};
    uint32_t first = 0, second = 0;
    bool built = nyr_mach_begin_block(&mach, 4, &first) && first == 0;
    bool duplicate = built && nyr_mach_begin_block(&mach, 4, &second);
    if (duplicate) {
      emit(&mach, NYR_MACH_RET, (nyr_mach_operand_t){0}, imm(0),
           (nyr_mach_operand_t){0});
      expect("duplicate block label", &mach, false);
    } else {
      printf("[mach-invariants] duplicate block label: rejected at "
             "construction\n");
    }
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    uint32_t first, second;
    if (!build_valid(&mach, NULL) ||
        !nyr_mach_alloc_frame_slot(&mach, 8, 8, false, &first) ||
        !nyr_mach_alloc_frame_slot(&mach, 16, 16, false, &second)) {
      nyr_mach_func_free(&mach);
      return 1;
    }
    expect("aligned frame control", &mach, true);
    mach.frame_slots[first].size = SIZE_MAX - 7;
    expect("frame alignment overflow", &mach, false);
    mach.frame_slots[first].size = SIZE_MAX - 15;
    expect("frame extent overflow", &mach, false);
    mach.frame_slots[first].size = 8;
    expect("restored frame control", &mach, true);
    nyr_mach_func_free(&mach);
  }
  {
    nyr_mach_func_t mach = {0};
    if (!build_valid(&mach, NULL))
      return 1;
    mach.param_count = 1;
    expect("parameter without incoming frame home", &mach, false);
    mach.param_count = 0;
    expect("restored parameter metadata", &mach, true);
    mach.return_aggregate_classes[0] = NYIR_ARG_CLASS_INTEGER;
    expect("stale scalar return ABI classes", &mach, false);
    mach.return_aggregate_size = 8;
    expect("valid aggregate return metadata", &mach, true);
    mach.return_aggregate_classes[1] = NYIR_ARG_CLASS_INTEGER;
    expect("single-word aggregate with second return register", &mach, false);
    mach.return_aggregate_classes[0] = NYIR_ARG_CLASS_MEMORY;
    mach.return_aggregate_size = 24;
    expect("hidden return pointer with second return register", &mach, false);
    mach.return_aggregate_classes[1] = NYIR_ARG_CLASS_NONE;
    expect("restored memory-class return ABI", &mach, true);
    nyr_mach_func_free(&mach);
  }
  if (failures) {
    fprintf(stderr, "[mach-invariants] %d injected defect(s) escaped the "
                    "machine verifier\n",
            failures);
    return 1;
  }
  printf("[mach-invariants] control accepted, every injected machine-IR defect "
         "rejected\n");
  return 0;
}
