/*
 * System-header style alignment and offset assertions for an ABI record.
 */
#include <stddef.h>
#include <stdint.h>
struct record {
  uint32_t kind;
  uint64_t value __attribute__((aligned(16)));
};
#ifdef NEGATIVE
_Static_assert(offsetof(struct record, value) == 8, "record ABI offset mismatch");
#else
_Static_assert(offsetof(struct record, value) == 16, "record ABI offset mismatch");
#endif
_Static_assert(sizeof(struct record) == 32, "record ABI size mismatch");
struct wide_record {
  uint32_t kind;
  uint64_t value __attribute__((aligned(32)));
};
_Static_assert(offsetof(struct wide_record, value) == 32, "wide offset");
_Static_assert(sizeof(struct wide_record) == 64, "wide size");
int main(void) {
  struct wide_record w = { .kind = 9, .value = 123 };
  if (((uintptr_t)&w.value & 31) != 0 || w.kind != 9 || w.value != 123)
    return 2;
  struct record r = { .kind = 3, .value = UINT64_C(0x123456789abcdef0) };
  return ((uintptr_t)&r.value & 15) != 0 || r.kind != 3 ||
         r.value != UINT64_C(0x123456789abcdef0);
}
