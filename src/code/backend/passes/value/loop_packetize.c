/*
 * A counted search may encode its early exit by replacing the induction
 * variable with a constant on the hit edge of the latch diamond.
 */
#include "code/backend/passes/value/loop_packetize.h"
#include "code/backend/passes/util.h"

bool nyr_lv_packet_counter(const nyr_func_t *f, const int *defs,
                           const nyr_inst_t *guard, const nyr_inst_t *phi,
                           int64_t latch_label, lv_packet_counter_t *out) {
  int64_t bound;
  if (guard->op != NYIR_CMP_I64 || guard->cmp != NYIR_CMP_LT ||
      guard->a != phi->dst || phi->op != NYIR_PHI ||
      phi->phi_incoming_len != 2 ||
      !nyr_const_i64(f, defs, guard->b, &bound) || bound < INT64_MIN + 4)
    return false;

  int advance = -1;
  for (size_t i = 0; i < phi->phi_incoming_len; ++i)
    if (phi->phi_incoming[i].predecessor_label == latch_label)
      advance = phi->phi_incoming[i].value;
  if (advance < 0 || advance >= f->next_value || defs[advance] < 0)
    return false;

  const nyr_inst_t *add = &f->data[defs[advance]];
  int64_t one;
  if (add->op != NYIR_ADD_I64 ||
      !nyr_const_i64(f, defs, add->b, &one) || one != 1 ||
      add->a < 0 || add->a >= f->next_value || defs[add->a] < 0)
    return false;

  const nyr_inst_t *merge = &f->data[defs[add->a]];
  if (merge->op != NYIR_PHI || merge->phi_incoming_len != 2)
    return false;
  for (size_t hit = 0; hit < 2; ++hit) {
    int64_t stop;
    if (merge->phi_incoming[1 - hit].value != phi->dst ||
        !nyr_const_i64(f, defs, merge->phi_incoming[hit].value, &stop) ||
        stop == INT64_MAX || stop + 1 < bound)
      continue;
    *out = (lv_packet_counter_t){
        .induction = phi->dst,
        .advance = advance,
        .merge = merge->dst,
        .bound = bound,
        .hit_predecessor = merge->phi_incoming[hit].predecessor_label,
    };
    return true;
  }
  return false;
}
/*
 * Counted early-exit loop recognition shared by loop packetization.
 */
#include "code/backend/passes/util.h"
