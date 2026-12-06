/*
 * ny-perf loops: disassembles an executable and reports its loops (size, memory ops, frame use).
 */
#define _POSIX_C_SOURCE 200809L
#include <ctype.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include "perf.h"

typedef struct {
  unsigned long long addr;
  char *text;
} Insn;
typedef struct {
  char *name;
  Insn *v;
  size_t n, cap;
} Func;
typedef struct {
  size_t fn, first, last, size, mem, frame, copy;
  char vec[160];
  unsigned counts[128];
  char mnemonics[128][32];
  size_t mnemonic_count;
} Loop;
static Func *funcs;
static size_t func_count, func_cap;
static Loop *loops;
static size_t loop_count, loop_cap;
static int sort_kind;
static bool show_body;

static void *grow(void *p, size_t *cap, size_t need, size_t item) {
  if (*cap >= need)
    return p;
  size_t next = *cap ? *cap * 2 : 32;
  while (next < need)
    next *= 2;
  void *q = realloc(p, next * item);
  if (!q) {
    perror("realloc");
    exit(2);
  }
  *cap = next;
  return q;
}
static char *trim(char *s) {
  while (isspace((unsigned char)*s))
    ++s;
  size_t n = strlen(s);
  while (n && isspace((unsigned char)s[n - 1]))
    s[--n] = 0;
  return s;
}
static int disassemble(const char *path) {
  int fds[2];
  if (pipe(fds)) {
    perror("pipe");
    return -1;
  }
  pid_t pid = fork();
  if (pid < 0) {
    perror("fork");
    close(fds[0]);
    close(fds[1]);
    return -1;
  }
  if (!pid) {
    close(fds[0]);
    dup2(fds[1], STDOUT_FILENO);
    close(fds[1]);
    execlp("objdump", "objdump", "-d", "-Mintel", "--no-show-raw-insn", path,
           (char *)NULL);
    perror("objdump");
    _exit(127);
  }
  close(fds[1]);
  FILE *in = fdopen(fds[0], "r");
  if (!in) {
    perror("fdopen");
    close(fds[0]);
    return -1;
  }
  char *line = NULL;
  size_t linecap = 0;
  ssize_t len;
  Func *cur = NULL;
  while ((len = getline(&line, &linecap, in)) >= 0) {
    (void)len;
    char *lt = strchr(line, '<'), *gt = lt ? strstr(lt, ">:") : NULL;
    if (lt && gt) {
      size_t n = (size_t)(gt - lt - 1);
      funcs = grow(funcs, &func_cap, func_count + 1, sizeof(*funcs));
      cur = &funcs[func_count++];
      memset(cur, 0, sizeof(*cur));
      cur->name = strndup(lt + 1, n);
      continue;
    }
    if (!cur)
      continue;
    char *p = line;
    while (isspace((unsigned char)*p))
      ++p;
    char *end = NULL;
    errno = 0;
    unsigned long long addr = strtoull(p, &end, 16);
    if (errno || end == p || *end != ':')
      continue;
    char *text = trim(end + 1);
    if (!*text)
      continue;
    cur->v = grow(cur->v, &cur->cap, cur->n + 1, sizeof(*cur->v));
    cur->v[cur->n++] = (Insn){addr, strdup(text)};
  }
  free(line);
  fclose(in);
  int status = 0;
  waitpid(pid, &status, 0);
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
static bool is_reg(const char *s) {
  if (strncmp(s, "xmm", 3) == 0 || strncmp(s, "ymm", 3) == 0 ||
      strncmp(s, "zmm", 3) == 0)
    return true;
  if (*s == 'r' && isdigit((unsigned char)s[1]))
    return true;
  static const char *r[] = {"rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rsp",
                            "rbp", "eax", "ebx", "ecx", "edx", "esi", "edi",
                            "esp", "ebp", "ax",  "bx",  "cx",  "dx",  "si",
                            "di",  "sp",  "bp",  "al",  "bl",  "cl",  "dl"};
  for (size_t i = 0; i < sizeof(r) / sizeof(*r); i++)
    if (!strcmp(s, r[i]))
      return true;
  return false;
}
static void add_mnemonic(Loop *l, const char *m, bool vector) {
  size_t i;
  for (i = 0; i < l->mnemonic_count; i++)
    if (!strcmp(l->mnemonics[i], m))
      break;
  if (i == l->mnemonic_count && i < 128) {
    snprintf(l->mnemonics[i], 32, "%s", m);
    l->counts[i] = 0;
    l->mnemonic_count++;
  }
  if (i < 128)
    l->counts[i]++;
  if (vector && !strstr(l->vec, m)) {
    size_t n = strlen(l->vec);
    if (n && n + 1 < sizeof(l->vec)) {
      l->vec[n++] = ',';
      l->vec[n] = 0;
    }
    size_t m_len = strlen(m);
    if (n < sizeof(l->vec) && m_len < sizeof(l->vec) - n)
      memcpy(l->vec + n, m, m_len + 1);
  }
}
static void analyze(void) {
  for (size_t f = 0; f < func_count; f++) {
    if (!*funcs[f].name)
      continue;
    for (size_t i = 0; i < funcs[f].n; i++) {
      char *copy = strdup(funcs[f].v[i].text), *save = NULL;
      char *mn = strtok_r(copy, " \t", &save);
      if (!mn) {
        free(copy);
        continue;
      }
      if (!(mn[0] == 'j' || !strncmp(mn, "loop", 4))) {
        free(copy);
        continue;
      }
      char *op = strtok_r(NULL, " \t", &save);
      if (!op) {
        free(copy);
        continue;
      }
      unsigned long long target = strtoull(op, NULL, 16);
      size_t first = funcs[f].n;
      for (size_t k = 0; k < i; k++)
        if (funcs[f].v[k].addr == target) {
          first = k;
          break;
        }
      if (first == funcs[f].n) {
        free(copy);
        continue;
      }
      loops = grow(loops, &loop_cap, loop_count + 1, sizeof(*loops));
      Loop *l = &loops[loop_count++];
      memset(l, 0, sizeof(*l));
      l->fn = f;
      l->first = first;
      l->last = i;
      l->size = i - first + 1;
      for (size_t k = first; k <= i; k++) {
        char *t = funcs[f].v[k].text;
        if (strstr(t, "PTR"))
          l->mem++;
        if (strstr(t, "[rbp") || strstr(t, "[rsp"))
          l->frame++;
        char *ins = strdup(t), *sv = NULL, *m = strtok_r(ins, " \t", &sv),
             *a = strtok_r(NULL, ",", &sv), *b = strtok_r(NULL, ",", &sv);
        if (m && !strcmp(m, "mov") && a && b) {
          a = trim(a);
          b = trim(b);
          if (is_reg(a) && is_reg(b))
            l->copy++;
        }
        if (m) {
          bool vector =
              strstr(t, "xmm") || strstr(t, "ymm") || strstr(t, "zmm");
          add_mnemonic(l, m, vector);
        }
        free(ins);
      }
      free(copy);
    }
  }
}
static int metric(const Loop *l) {
  return sort_kind == 1   ? (int)l->mem
         : sort_kind == 2 ? (int)l->frame
                          : (int)l->size;
}
static void print_loop(Loop *l) {
  Func *f = &funcs[l->fn];
  unsigned order[128];
  size_t n = l->mnemonic_count;
  for (size_t i = 0; i < n; i++)
    order[i] = (unsigned)i;
  for (size_t i = 0; i < n; i++)
    for (size_t j = i + 1; j < n; j++)
      if (l->counts[order[j]] > l->counts[order[i]]) {
        unsigned t = order[i];
        order[i] = order[j];
        order[j] = t;
      }
  char mix[256] = "";
  for (size_t i = 0; i < n && i < 8; i++) {
    char part[48];
    snprintf(part, sizeof(part), "%s%s:%u", i ? ", " : "",
             l->mnemonics[order[i]], l->counts[order[i]]);
    size_t mix_len = strlen(mix), part_len = strlen(part);
    if (mix_len < sizeof(mix) && part_len < sizeof(mix) - mix_len)
      memcpy(mix + mix_len, part, part_len + 1);
  }
  printf("%-40.40s %llx..%llx  insns=%-4zu mem=%-3zu frame=%-3zu copy=%-3zu "
         "vec=%s\n",
         f->name, f->v[l->first].addr, f->v[l->last].addr, l->size, l->mem,
         l->frame, l->copy, *l->vec ? l->vec : "-");
  printf("    %s\n", mix);
  if (show_body) {
    for (size_t i = l->first; i <= l->last; i++)
      printf("    %llx: %s\n", f->v[i].addr, f->v[i].text);
    puts("");
  }
}
int ny_perf_loops_main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(
        stderr,
        "usage: ny-perf loops EXE [FUNC] [-n N] [--body] [--sort size|mem|frame]\n");
    return 2;
  }
  const char *file = argv[1], *wanted = NULL;
  int limit = 10;
  for (int i = 2; i < argc; i++) {
    if (!strcmp(argv[i], "--body"))
      show_body = true;
    else if (!strcmp(argv[i], "-n") && i + 1 < argc)
      limit = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--sort") && i + 1 < argc) {
      char *v = argv[++i];
      if (!strcmp(v, "size"))
        sort_kind = 0;
      else if (!strcmp(v, "mem"))
        sort_kind = 1;
      else if (!strcmp(v, "frame"))
        sort_kind = 2;
      else {
        fprintf(stderr, "invalid sort key: %s\n", v);
        return 2;
      }
    } else if (argv[i][0] == '-') {
      fprintf(stderr, "unknown option: %s\n", argv[i]);
      return 2;
    } else
      wanted = argv[i];
  }
  if (disassemble(file)) {
    fprintf(stderr, "objdump failed for %s\n", file);
    return 1;
  }
  if (wanted) {
    for (size_t f = 0; f < func_count; f++)
      if (!strstr(funcs[f].name, wanted))
        free(funcs[f].name), funcs[f].name = strdup("");
  }
  analyze();
  for (size_t i = 0; i < loop_count; i++)
    for (size_t j = i + 1; j < loop_count; j++) {
      int a = metric(&loops[i]), b = metric(&loops[j]);
      if ((sort_kind == 0 && a > b) || (sort_kind != 0 && a < b)) {
        Loop t = loops[i];
        loops[i] = loops[j];
        loops[j] = t;
      }
    }
  if (!loop_count) {
    fprintf(stderr, "no loops found\n");
    return 1;
  }
  if (limit < 0)
    limit = 0;
  size_t count = (size_t)limit < loop_count ? (size_t)limit : loop_count;
  for (size_t i = 0; i < count; i++)
    print_loop(&loops[i]);
  return 0;
}
