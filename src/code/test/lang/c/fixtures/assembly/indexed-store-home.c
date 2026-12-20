/*
 * File purpose: Regression fixture for indexed store home in the assembly test group.
 */
typedef unsigned int u32;
struct rcu_head { struct rcu_head *next; void (*func)(struct rcu_head *); };
struct net_generic {
  union {
    struct { u32 len; struct rcu_head rcu; } s;
    struct { struct {} __empty; void *ptr[]; };
  };
};
struct net { char pad[64]; struct net_generic *gen; };
#define GENERIC_BYTES (24 + 16 * sizeof(void *))
static union { struct net_generic ng; unsigned char raw[GENERIC_BYTES]; }
    generic_store;
static union { struct net_generic ng; unsigned char raw[GENERIC_BYTES]; }
    old_store;
static int rcu_calls;
static struct net_generic *last_rcu;
static struct net_generic *alloc_generic(void) {
  for (unsigned i = 0; i < GENERIC_BYTES; ++i)
    generic_store.raw[i] = 0;
  generic_store.ng.s.len = 13;
  return &generic_store.ng;
}
static void kfree_rcu_stub(struct net_generic *ng, struct rcu_head *rcu) {
  (void)rcu;
  last_rcu = ng;
  rcu_calls++;
}
static __attribute__((noinline)) int
net_assign_generic(struct net *net, u32 id, void *data) {
  struct net_generic *ng, *old_ng;
  if (__builtin_expect(!!(id < 3), 0))
    do {
      __asm__ volatile("925: nop\n\t"
                       ".pushsection .discard.annotate_insn, \"M\", @progbits, "
                       "8; .long 925b - ., 3; .popsection" ::: "memory");
      __builtin_unreachable();
    } while (0);
  old_ng = net->gen;
  if (old_ng->s.len > id) {
    old_ng->ptr[id] = data;
    return 0;
  }
  ng = alloc_generic();
  if (!ng)
    return -12;
  for (unsigned i = 3; i < old_ng->s.len; ++i)
    ng->ptr[i] = old_ng->ptr[i];
  ng->ptr[id] = data;
  net->gen = ng;
  kfree_rcu_stub(old_ng, &old_ng->s.rcu);
  return 0;
}
int main(void) {
  struct net net;
  void *p = (void *)0x1234, *q = (void *)0x5678;
  for (unsigned i = 0; i < sizeof net; ++i)
    ((unsigned char *)&net)[i] = 0;
  for (unsigned i = 0; i < sizeof old_store; ++i)
    old_store.raw[i] = 0;
  old_store.ng.s.len = 13;
  net.gen = &old_store.ng;
  int fast = net_assign_generic(&net, 5, p);
  if (fast != 0 || old_store.ng.ptr[5] != p || net.gen != &old_store.ng)
    return 1;
  old_store.ng.s.len = 4;
  int slow = net_assign_generic(&net, 6, q);
  if (slow != 0 || net.gen != &generic_store.ng ||
      generic_store.ng.s.len != 13 || generic_store.ng.ptr[6] != q ||
      rcu_calls != 1 || last_rcu != &old_store.ng)
    return 2;
  return 0;
}
