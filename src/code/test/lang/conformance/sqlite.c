/*
 * SQLite-style VFS method table, designated initialization and callbacks.
 */
struct file { int value; };
struct methods {
  int version;
  int (*read)(struct file *, int);
  int (*write)(struct file *, int);
};
static int read_value(struct file *f, int delta) { return f->value + delta; }
static int write_value(struct file *f, int value) { f->value = value; return 0; }
static const struct methods io = {
  .version = 1, .read = read_value, .write = write_value
};
int main(void) {
  struct file f = { 3 };
#ifdef NEGATIVE
  return io.truncate(&f, 1);
#else
  if (io.write(&f, 19)) return 1;
  return io.version != 1 || io.read(&f, 4) != 23 || f.value != 19;
#endif
}
