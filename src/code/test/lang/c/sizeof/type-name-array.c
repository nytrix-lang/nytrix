/*
 * Regression: sizeof(type-name) must retain array extents after a pointer or
 * scalar element type. Linux uses sizeof(char *[5]) for its modprobe argv.
 */
struct sizeof_array_record {
  unsigned long long value;
  unsigned int flags;
};

int main(void) {
  if (sizeof(char *[5]) != 5 * sizeof(char *))
    return 1;
  if (sizeof(int[5]) != 5 * sizeof(int))
    return 2;
  if (sizeof(int[2][3]) != 6 * sizeof(int))
    return 3;
  if (sizeof(struct sizeof_array_record[3]) !=
      3 * sizeof(struct sizeof_array_record))
    return 4;
  if (sizeof(int[0]) != 0)
    return 5;
  if (sizeof(char[5]) != 5)
    return 6;
  return 0;
}
