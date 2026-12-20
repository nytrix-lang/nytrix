/*
 * File purpose: Regression fixture for inplace literal exact in the assembly test group.
 */
typedef struct { int v; } lock_t;
struct two { lock_t a; unsigned char tag[3]; };
struct holder { lock_t lk; int neighbour; };
static struct holder h;
static lock_t *where(struct holder *x) { return &x->lk; }
__attribute__((noinline)) void init(struct holder *x) { *where(x) = (lock_t){0}; }
__attribute__((noinline)) void init3(unsigned char (*t)[8]) { struct { unsigned char b[3]; } *q = (void *)t; *q = (typeof(*q)){{1,2,3}}; }
int main(void) {
  unsigned char buf[8] = {9,9,9,9,9,9,9,9};
  h.lk.v = 5; h.neighbour = 77;
  init(&h); init3(&buf);
  return h.neighbour == 77 && h.lk.v == 0 && buf[2] == 3 && buf[3] == 9 ? 0 : 1;
}
