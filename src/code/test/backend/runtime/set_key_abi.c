/*
 * Native set constructors and erased key operands share one raw-key ABI.
 */
#include "code/backend/runtime/shared.h"
#include <stdio.h>

static int check_members(int64_t set, const int64_t *keys, size_t count) {
  if (!set || rt_set_len_raw(set) != (int64_t)count)
    return 0;
  for (size_t i = 0; i < count; ++i) {
    if (rt_contains_raw(set, keys[i]) != NY_IMM_TRUE ||
        rt_set_contains_raw(set, keys[i]) != NY_IMM_TRUE ||
        rt_contains_tagged_key(set, rt_tag_v(keys[i])) != NY_IMM_TRUE) {
      fprintf(stderr, "missing set key %lld\n", (long long)keys[i]);
      return 0;
    }
  }
  return rt_contains_raw(set, 99) == NY_IMM_FALSE &&
         rt_contains_tagged_key(set, rt_tag_v(99)) == NY_IMM_FALSE;
}

int main(void) {
  const int64_t input[] = {-3, 0, 1, 2, 3, 3, 5};
  const int64_t unique[] = {-3, 0, 1, 2, 3, 5};
  const size_t count = sizeof(input) / sizeof(input[0]);
  for (int layout = 0; layout < 2; ++layout) {
    int64_t seq = rt_tbuf_new_raw((int64_t)count, layout ? 24 : 8);
    if (!seq)
      return 1;
    for (size_t i = 0; i < count; ++i) {
      if (layout)
        rt_tbuf_set_tagged(seq, (int64_t)i, rt_tag_v(input[i]));
      else
        rt_tbuf_set_i64_raw(seq, (int64_t)i, input[i]);
    }
    int64_t set = rt_set_from_sequence(seq);
    if (!check_members(set, unique, sizeof(unique) / sizeof(unique[0])))
      return 2;
    if (rt_set_contains_raw(seq, 1) != NY_IMM_FALSE ||
        rt_set_contains_raw(rt_tag_v(1), 1) != NY_IMM_FALSE)
      return 3;
    if (rt_set_from_sequence(set) != set)
      return 3;
    set = rt_any_add(set, rt_tag_v(7));
    if (rt_contains_raw(set, 7) != NY_IMM_TRUE ||
        rt_contains_raw(set, 15) != NY_IMM_FALSE)
      return 4;
    set = rt_any_collection_remove_raw(set, rt_tag_v(1));
    if (rt_contains_raw(set, 1) != NY_IMM_FALSE ||
        rt_contains_raw(set, 3) != NY_IMM_TRUE)
      return 5;
    set = rt_clear_raw(set);
    if (rt_set_len_raw(set) != 0 ||
        rt_contains_tagged_key(set, rt_tag_v(3)) != NY_IMM_FALSE)
      return 6;
  }
  /*
   * A raw key equal to a different integer's tagged encoding is not equal.
   */
  int64_t set = rt_set_add_raw(rt_set_new(8), 3);
  if (rt_contains_raw(set, 1) != NY_IMM_FALSE ||
      rt_contains_tagged_key(set, rt_tag_v(1)) != NY_IMM_FALSE ||
      rt_contains_raw(set, 3) != NY_IMM_TRUE ||
      rt_contains_tagged_key(set, rt_tag_v(3)) != NY_IMM_TRUE)
    return 7;
  puts("[set-key-abi] compact and descriptor constructors, raw/tagged lookup, mutation and clear passed");
  return 0;
}
