/*
 * `d.contains(k)` with a raw integer key on a receiver of unknown type.
 * Stores tag integer keys, so the bridge must tag the key for a dictionary
 * and leave it raw for every other receiver (native sets compare raw keys).
 */
#include "code/backend/runtime/shared.h"
#include <stdio.h>

int main(void) {
  const int64_t keys[] = {0, 1, 3, 5, 196612, -7, 4611686018427387903LL};
  const size_t n = sizeof(keys) / sizeof(keys[0]);
  int64_t dict = rt_dict_new_raw(8);
  if (!dict)
    return 1;
  for (size_t i = 0; i < n; ++i)
    dict = rt_native_dict_set_nir_i64_raw_int(dict, rt_tag_v(keys[i]), 1);
  for (size_t i = 0; i < n; ++i) {
    if (rt_contains_raw_int_key(dict, keys[i]) != NY_IMM_TRUE) {
      fprintf(stderr, "dict misses raw key %lld\n", (long long)keys[i]);
      return 2;
    }
  }
  if (rt_contains_raw_int_key(dict, 2) != NY_IMM_FALSE ||
      rt_contains_raw_int_key(dict, 196613) != NY_IMM_FALSE)
    return 3;
  /*
   * Non-dictionary receivers keep the raw key: a native set of raw ints.
   */
  const int64_t input[] = {-3, 0, 1, 2, 5};
  int64_t seq = rt_tbuf_new_raw(5, 8);
  for (int64_t i = 0; i < 5; ++i)
    rt_tbuf_set_i64_raw(seq, i, input[i]);
  int64_t set = rt_set_from_sequence(seq);
  for (int64_t i = 0; i < 5; ++i)
    if (rt_contains_raw_int_key(set, input[i]) != NY_IMM_TRUE)
      return 4;
  if (rt_contains_raw_int_key(set, 9) != NY_IMM_FALSE)
    return 5;
  puts("DICT_RAW_INT_KEY_OK");
  return 0;
}
