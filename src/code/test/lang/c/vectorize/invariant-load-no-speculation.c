/*
 * An invariant load may be read before a loop only when its address is proven
 * in bounds independently of the loop running. Each function below has an
 * invariant address that is out of bounds exactly when the loop does not run,
 * or only when a guard inside the loop fails. The buffer is followed and
 * preceded by inaccessible pages, so a speculated read faults.
 */
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

/*
 * Declared here: the freestanding header set does not provide them.
 */
extern void *mmap(void *, unsigned long, int, int, int, long);
extern int mprotect(void *, unsigned long, int);
enum { PROT_NONE_ = 0, PROT_RW_ = 3 };

enum { ELEMS = 512 }; /* one 4096-byte page of int64_t */

static __attribute__((noinline)) int64_t zero_trip(const int64_t *p, int64_t n,
                                                   int64_t k) {
  int64_t s = 0;
  for (int64_t j = 0; j < n; j++)
    s += p[k] + p[j];
  return s;
}

static __attribute__((noinline)) int64_t guarded(const int64_t *p, int64_t n,
                                                 int64_t k) {
  int64_t s = 0;
  for (int64_t j = 0; j < n; j++) {
    if (k < ELEMS)
      s += p[k];
    s += p[j];
  }
  return s;
}

static __attribute__((noinline)) int64_t limit_only(const int64_t *p,
                                                    int64_t n) {
  if (n > ELEMS)
    n = ELEMS;
  int64_t s = 0;
  for (int64_t j = 0; j < n; j++)
    s += p[n - 1] + p[j];
  return s;
}

int main(void) {
  long page = sysconf(_SC_PAGESIZE);
  if (page != 4096)
    return 0; /* layout below assumes 4 KiB pages */
  /*
   * 0x22 is MAP_PRIVATE | MAP_ANONYMOUS on Linux; the test is x86-64 only.
   */
  char *base = mmap(0, (size_t)page * 3, PROT_RW_, 0x22, -1, 0);
  if (base == (char *)-1)
    return 90;
  if (mprotect(base, (size_t)page, PROT_NONE_) ||
      mprotect(base + 2 * page, (size_t)page, PROT_NONE_))
    return 91;
  int64_t *p = (int64_t *)(base + page);
  for (int i = 0; i < ELEMS; i++)
    p[i] = i + 1;

  /*
   * zero trips with addresses just outside the buffer on both sides
   */
  if (zero_trip(p, 0, ELEMS) != 0 || zero_trip(p, 0, -1) != 0 ||
      zero_trip(p, 0, (int64_t)1 << 40) != 0)
    return 1;
  if (zero_trip(p, 4, 3) != 4 * 4 + (1 + 2 + 3 + 4))
    return 2;
  /*
   * the in-bounds guard is evaluated inside the loop
   */
  if (guarded(p, 0, ELEMS) != 0 || guarded(p, 3, ELEMS + 100) != 1 + 2 + 3 ||
      guarded(p, 3, 1) != 3 * 2 + (1 + 2 + 3))
    return 3;
  /*
   * the lower bound of n holds only when the loop body runs
   */
  if (limit_only(p, 0) != 0 || limit_only(p, -5) != 0 ||
      limit_only(p, -((int64_t)1 << 40)) != 0)
    return 4;
  if (limit_only(p, 5) != 5 * 5 + (1 + 2 + 3 + 4 + 5))
    return 5;
  return 0;
}
