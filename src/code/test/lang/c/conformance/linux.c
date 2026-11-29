/*
 * Linux-style type-checked container_of and READ_ONCE/WRITE_ONCE.
 */
struct node { int value; };
struct owner { unsigned long cookie; struct node link; };
#define container_of(ptr, type, member) ({                                 \
  _Static_assert(__builtin_types_compatible_p(typeof(*(ptr)),              \
      typeof(((type *)0)->member)), "container_of pointer type mismatch"); \
  (type *)((char *)(ptr) - __builtin_offsetof(type, member));              \
})
#define WRITE_ONCE(x, v) (*(volatile typeof(x) *)&(x) = (v))
#define READ_ONCE(x) (*(volatile typeof(x) *)&(x))
int main(void) {
  struct owner o = { 0x1234, { 7 } };
  struct node *n = &o.link;
#ifdef NEGATIVE
  int *wrong = &o.link.value;
  struct owner *p = container_of(wrong, struct owner, link);
#else
  struct owner *p = container_of(n, struct owner, link);
#endif
  WRITE_ONCE(p->link.value, 42);
  return p != &o || READ_ONCE(o.link.value) != 42 || p->cookie != 0x1234;
}
