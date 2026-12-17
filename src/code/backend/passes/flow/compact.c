/*
 * IR compaction: renumbers SSA values and basic blocks into a dense
 * contiguous range after optimization removes dead entries.
 */
#include "base/common.h"
#include "base/compat.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

bool nyr_compact_with_changes(nyr_func_t *f, bool *changed) {
  *changed = false;
  if (!f || f->len == 0)
    return true;

  size_t out = 0;
  int next = 0;
  bool identity = true;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_NOP)
      continue;
    int dst = f->data[i].dst;
    if (dst >= 0) {
      if (next == INT_MAX)
        return false;
      identity &= dst == next && dst < f->next_value;
      ++next;
    }
    if (out != i)
      f->data[out] = f->data[i];
    out++;
  }
  *changed = out != f->len;
  f->len = out;

  if (f->next_value <= 0)
    return true;

  /*
   * Dense ordered definitions need neither a map allocation nor a rewrite.
   * Still validate all operands below, including PHI and call payloads.
   */
  int *map = NULL;
  if (!identity) {
    map = ny_malloc_array((size_t)f->next_value, sizeof(*map));
    if (!map)
      return false;
    for (int i = 0; i < f->next_value; ++i)
      map[i] = -1;
    next = 0;
    for (size_t i = 0; i < f->len; ++i) {
      int dst = f->data[i].dst;
      if (dst >= 0) {
        if (dst >= f->next_value) {
          free(map);
          return false;
        }
        map[dst] = next++;
      }
    }
  }
  const int bound = identity ? next : f->next_value;

  /*
   * Validate every value reference BEFORE renumbering anything. A use
   * whose definition was already erased has map[v] == -1; failing that
   * halfway through the mutation left instructions [0,k) renumbered to
   * dense ids while the rest kept old ids (two colliding id spaces, and
   * f->next_value still at the old bound). With validation up front the
   * mutation below cannot fail midway.
   */
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int refs[] = {
        in->dst,
        in->a,
        in->b,
        in->op == NYIR_INLINE_ASM &&
                (in->imm == -14 || in->imm == -82 || in->imm == -83)
            ? -1
            : in->c,
        in->d,
        in->e,
        in->f};
    for (size_t k = 0; k < sizeof(refs) / sizeof(refs[0]); ++k) {
      int v = refs[k];
      if (v >= 0 && (v >= bound || (map && map[v] < 0))) {
        free(map);
        return false;
      }
    }
    for (size_t k = 0; k < in->extra_args_len; ++k) {
      int v = in->extra_args[k];
      if (v >= 0 && (v >= bound || (map && map[v] < 0))) {
        free(map);
        return false;
      }
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && (v >= bound || (map && map[v] < 0))) {
        free(map);
        return false;
      }
    }
  }

  if (identity) {
    *changed |= f->next_value != next;
    f->next_value = next;
    return true;
  }
  *changed = true;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (!nir_remap_value(map, f->next_value, in->dst, &in->dst) ||
        !nir_remap_value(map, f->next_value, in->a, &in->a) ||
        !nir_remap_value(map, f->next_value, in->b, &in->b) ||
        (!(in->op == NYIR_INLINE_ASM &&
           (in->imm == -14 || in->imm == -82 || in->imm == -83)) &&
         !nir_remap_value(map, f->next_value, in->c, &in->c)) ||
        !nir_remap_value(map, f->next_value, in->d, &in->d) ||
        !nir_remap_value(map, f->next_value, in->e, &in->e) ||
        !nir_remap_value(map, f->next_value, in->f, &in->f)) {
      free(map);
      return false;
    }
    for (size_t k = 0; k < in->extra_args_len; ++k) {
      if (!nir_remap_value(map, f->next_value, in->extra_args[k],
                           &in->extra_args[k])) {
        free(map);
        return false;
      }
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      if (!nir_remap_value(map, f->next_value, in->phi_incoming[k].value,
                           &in->phi_incoming[k].value)) {
        free(map);
        return false;
      }
    }
  }
  f->next_value = next;
  free(map);
  return true;
}

bool nyr_compact(nyr_func_t *f) {
  bool changed;
  return nyr_compact_with_changes(f, &changed);
}
