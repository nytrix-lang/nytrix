/* Shared recognition for counted early-exit loops in packetization passes. */
#ifndef NYR_LOOP_PACKETIZE_H
#define NYR_LOOP_PACKETIZE_H

#include "code/backend/core/nyr.h"

typedef struct {
  int induction;
  int advance;
  int merge;
  int64_t bound;
  int64_t stop;
  int64_t hit_predecessor;
} lv_packet_counter_t;

bool nyr_lv_packet_counter(const nyr_func_t *f, const int *defs,
                           const nyr_inst_t *guard, const nyr_inst_t *phi,
                           int64_t latch_label, lv_packet_counter_t *out);

#endif
