/*
 * Callback-table style calls through prototyped function pointers: locals,
 * parameters, typedefs, struct fields, file-scope pointers, `(void)` and
 * variadic prototypes. An empty `()` list is unprototyped and accepts any
 * argument count. Each NEGATIVE_* macro adds one call whose argument count
 * does not match its prototype; both the reference compiler and NYC must
 * reject it.
 */
#include <stdarg.h>

typedef int (*binary_fn)(int, int);
typedef void void_alias;

struct callback_ops {
  int (*combine)(int, int);
  int (*value)(void);
  int (*sum)(int count, ...);
  binary_fn alias;
  void (*apply)(int (*)(int), int);
};

static int add(int a, int b) { return a + b; }
static int seven(void) { return 7; }
static int twice(int x) { return 2 * x; }
static int sum(int count, ...) {
  va_list ap;
  va_start(ap, count);
  int total = 0;
  for (int i = 0; i < count; ++i)
    total += va_arg(ap, int);
  va_end(ap);
  return total;
}

static int applied;
static void apply(int (*fn)(int), int x) { applied = fn(x); }

static int (*file_combine)(int, int) = add;
static int (*file_unprototyped)();
static int (*file_array[])(int, int) = {add};
static binary_fn alias_array[] = {add};
static int (*get_binary(void))(int, int) { return add; }
static binary_fn get_typedef(void) { return add; }

static int through_parameter(binary_fn fn) { return fn(3, 4); }
static int through_void_alias(int (*fn)(void_alias)) { return fn(); }
static int through_unprototyped(int (*fn)()) { return fn(1, 2); }

int main(void) {
  struct callback_ops ops = {add, seven, sum, add, apply};
  int (*local)(int, int) = add;
  int (*variadic)(int, ...) = sum;
  file_unprototyped = (int (*)())add;
  int (*local_array[1])(int, int) = {add};
  binary_fn local_alias_array[1] = {add};
  int total = local(1, 2) + ops.combine(1, 2) + ops.value() +
              ops.sum(3, 1, 2, 3) + ops.sum(0) + ops.alias(5, 5) +
              variadic(2, 10, 20) + file_combine(2, 2) +
              file_unprototyped(1, 1) + through_parameter(add) +
              through_void_alias(seven) +
              through_unprototyped((int (*)())add);
  if (file_array[0](1, 2) != 3 || alias_array[0](2, 3) != 5 ||
      local_array[0](3, 4) != 7 || local_alias_array[0](4, 5) != 9 ||
      get_binary()(5, 6) != 11 || get_typedef()(6, 7) != 13)
    return 2;
#ifdef NEGATIVE_LOCAL_ARRAY
  total += local_array[0](1);
#endif
#ifdef NEGATIVE_LOCAL_ALIAS_ARRAY
  total += local_alias_array[0](1);
#endif
#ifdef NEGATIVE_FILE_ARRAY
  total += file_array[0](1);
#endif
#ifdef NEGATIVE_ALIAS_ARRAY
  total += alias_array[0](1);
#endif
#ifdef NEGATIVE_RETURN
  total += get_binary()(1);
#endif
#ifdef NEGATIVE_TYPEDEF_RETURN
  total += get_typedef()(1);
#endif
  ops.apply(twice, 21);
#ifdef NEGATIVE_LOCAL
  total += local(1);
#endif
#ifdef NEGATIVE_FIELD
  total += ops.combine(1, 2, 3);
#endif
#ifdef NEGATIVE_TYPEDEF
  total += ops.alias(1);
#endif
#ifdef NEGATIVE_VOID
  total += ops.value(1);
#endif
#ifdef NEGATIVE_VARIADIC
  total += variadic();
#endif
#ifdef NEGATIVE_FILE_SCOPE
  total += file_combine(1, 2, 3);
#endif
  return total == 3 + 3 + 7 + 6 + 0 + 10 + 30 + 4 + 2 + 7 + 7 + 3 &&
                 applied == 42
             ? 0
             : 1;
}
