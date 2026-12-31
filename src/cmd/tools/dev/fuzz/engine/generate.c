/*
 * Fuzz generator: synthesizes random Nytrix programs from shape
 * templates, covering parser, type checker, and codegen edge cases.
 */
#include "base/rng.h"
#include "core.h"
#include "shape.h"
#include "shared.h"
#ifdef NY_TOOL_READ_WORKER
#include "cmd/tools/read.h"
#endif

typedef struct {
  char name[96];
  char family[96];
  char generator[32];
  char features[512];
  char source[512];
  char hash[32];
  int weights[5];
  int fast_rank;
} gen_shape_t;

typedef struct {
  gen_shape_t items[256];
  int count;
} gen_shapes_t;

typedef struct {
  const gen_shape_t *shape;
  char name[160];
  char profile[32];
  char generator[32];
  char method[32];
  char source_kind[96];
  char emission_shape[96];
  int seed;
  int index;
  int n;
  int rounds;
  int values[128];
  int salt;
  int bias;
  bool insane;
} gen_case_t;

static const char *profile_names[] = {"balanced", "optimizer", "memory",
                                      "strings", "state"};

static int rng_range(uint64_t *state, int lo, int hi) {
  uint64_t span = (uint64_t)(hi - lo + 1);
  return lo + (int)(ny_xorshift64star(state) % span);
}

#ifdef NY_TOOL_READ_WORKER
static bool parse_shape_fields_checked(const char *data, const char *path,
                                       gen_shape_t *s) {
  if (!ny_use_read_worker || !data || !path)
    return false;
  FILE *batch = ny_read_begin();
  if (!batch)
    return false;
  bool ok = ny_read_field(batch, data) && ny_read_field(batch, path);
  char *raw = NULL;
  char *blocks[11] = {0};
  if (ok)
    raw = ny_read_blocks(batch, "fuzz-shape", blocks, 11, 16384);
  fclose(batch);
  if (!raw)
    return false;
  char rank_b[32], weight_b[5][32];
  snprintf(rank_b, sizeof(rank_b), "%d", s->fast_rank);
  for (int i = 0; i < 5; ++i)
    snprintf(weight_b[i], sizeof(weight_b[i]), "%d", s->weights[i]);
  const char *expected[11] = {s->name, s->family, s->generator, s->features,
                              rank_b, weight_b[0], weight_b[1], weight_b[2],
                              weight_b[3], weight_b[4], s->source};
  bool match = true;
  for (int i = 0; i < 11; ++i) {
    if (strcmp(blocks[i], expected[i]) != 0) {
      match = false;
      break;
    }
  }
  if (match) {
    snprintf(s->name, sizeof(s->name), "%s", blocks[0]);
    snprintf(s->family, sizeof(s->family), "%s", blocks[1]);
    snprintf(s->generator, sizeof(s->generator), "%s", blocks[2]);
    snprintf(s->features, sizeof(s->features), "%s", blocks[3]);
    s->fast_rank = atoi(blocks[4]);
    for (int i = 0; i < 5; ++i)
      s->weights[i] = atoi(blocks[5 + i]);
    snprintf(s->source, sizeof(s->source), "%s", blocks[10]);
  }
  free(raw);
  return match;
}
#endif

static void parse_shape_for_gen(const char *path, gen_shapes_t *shapes) {
  if (shapes->count >= (int)(sizeof(shapes->items) / sizeof(shapes->items[0])))
    return;
  file_buf_t f = {0};
  if (!read_file(path, &f))
    return;
  gen_shape_t s;
  memset(&s, 0, sizeof(s));
  if (!fuzz_extract_shape_name(f.data, s.name, sizeof(s.name))) {
    free(f.data);
    return;
  }
  (void)fuzz_extract_quoted_after(
      strstr(f.data, "family ") ? strstr(f.data, "family ") : f.data, "family ",
      s.family, sizeof(s.family));
  (void)fuzz_extract_quoted_after(
      strstr(f.data, "generator ") ? strstr(f.data, "generator ") : f.data,
      "generator ", s.generator, sizeof(s.generator));
  if (!s.family[0])
    fuzz_extract_quoted_after(f.data, "family ", s.family, sizeof(s.family));
  if (!s.generator[0])
    fuzz_extract_quoted_after(f.data, "generator ", s.generator,
                              sizeof(s.generator));
  if (!fuzz_extract_features(f.data, s.features, sizeof(s.features)))
    snprintf(s.features, sizeof(s.features), "[]");
  fuzz_source_from_path(path, s.source, sizeof(s.source));
  snprintf(s.hash, sizeof(s.hash), "%016" PRIx64, fnv1a64(f.data, f.len));
  s.fast_rank = fuzz_extract_int_after(f.data, "fast_rank", 100);
  for (int i = 0; i < 5; ++i)
    s.weights[i] = fuzz_extract_weight(f.data, profile_names[i]);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker)
    (void)parse_shape_fields_checked(f.data, path, &s);
#endif
  shapes->items[shapes->count++] = s;
  free(f.data);
}

static void visit_gen_shape(const char *path, void *context) {
  parse_shape_for_gen(path, context);
}

static int shape_cmp(const void *a, const void *b) {
  const gen_shape_t *x = (const gen_shape_t *)a;
  const gen_shape_t *y = (const gen_shape_t *)b;
  if (x->fast_rank != y->fast_rank)
    return x->fast_rank - y->fast_rank;
  return strcmp(x->name, y->name);
}

static int profile_index(const char *profile) {
  for (int i = 0; i < 5; ++i)
    if (strcmp(profile, profile_names[i]) == 0)
      return i;
  return 0;
}

static bool generator_match(const gen_shape_t *s, const char *generator) {
  if (strcmp(s->generator, "program") == 0)
    return generator && strcmp(generator, "program") == 0;
  if (!generator || !*generator || strcmp(generator, "mixed") == 0 ||
      strcmp(generator, "auto") == 0)
    return true;
  if (strcmp(generator, "generate") == 0 || strcmp(generator, "typed") == 0 ||
      strcmp(generator, "ir") == 0)
    return strcmp(s->generator, "typed") == 0;
  if (strcmp(generator, "optimizer") == 0)
    return strcmp(s->generator, "optimizer") == 0;
  if (strcmp(generator, "stress") == 0)
    return strcmp(s->generator, "stress") == 0;
  return strcmp(s->generator, generator) == 0;
}

static bool generator_is_mixed(const char *generator) {
  return !generator || !*generator || strcmp(generator, "mixed") == 0 ||
         strcmp(generator, "auto") == 0;
}

static const char *normalize_schedule(const char *schedule) {
  if (!schedule || !*schedule)
    return "smart";
  if (strcmp(schedule, "ranked") == 0 || strcmp(schedule, "coverage") == 0 ||
      strcmp(schedule, "weighted") == 0 || strcmp(schedule, "smart") == 0)
    return schedule;
  return "smart";
}

static const char *source_kind_for_method(const char *method,
                                          const gen_shape_t *shape) {
  if (method && strcmp(method, "ir") == 0)
    return "nytrix-core-ir-typed-ast";
  if (method && strcmp(method, "stress") == 0)
    return "nytrix-core-stress-optimizer";
  if (shape && strcmp(shape->generator, "optimizer") == 0)
    return "nytrix-core-optimizer-pattern";
  if (shape && strcmp(shape->generator, "torture") == 0)
    return "nytrix-core-gcc-torture-inspired";
  return "nytrix-core-typed-ast";
}

static const char *case_prefix_for_method(const char *method) {
  if (method && strcmp(method, "ir") == 0)
    return "ir";
  if (method && strcmp(method, "stress") == 0)
    return "stress";
  return "nytrix";
}

static const char *emission_shape_name(const char *shape) {
  if (!shape)
    return "";
  if (strcmp(shape, "stress-induction-affine") == 0)
    return "optimizer-induction-affine";
  if (strcmp(shape, "stress-two-level-reduction") == 0)
    return "optimizer-two-level-reduction";
  if (strcmp(shape, "stress-histogram-update") == 0)
    return "optimizer-histogram-update";
  if (strcmp(shape, "stress-byte-scan-load8") == 0)
    return "optimizer-byte-scan-load8";
  if (strcmp(shape, "stress-emi-dead-guard") == 0)
    return "optimizer-emi-dead-guard";
  return shape;
}

static int collect_shapes(const gen_shapes_t *all, gen_shape_t *out,
                          int max_out, const char *generator,
                          const char *shape_name) {
  int n = 0;
  for (int i = 0; i < all->count && n < max_out; ++i) {
    if (shape_name && *shape_name &&
        strcmp(all->items[i].name, shape_name) != 0)
      continue;
    if (generator_match(&all->items[i], generator))
      out[n++] = all->items[i];
  }
  return n;
}

static void sort_shapes(gen_shape_t *out, int n) {
  qsort(out, (size_t)n, sizeof(out[0]), shape_cmp);
}

static const gen_shape_t *choose_weighted_shape(const gen_shape_t *pool,
                                                int pool_n, int idx, int seed,
                                                const char *profile) {
  if (pool_n <= 0)
    return NULL;
  int pi = profile_index(profile);
  int total = 0;
  for (int i = 0; i < pool_n; ++i)
    total += pool[i].weights[pi] > 0 ? pool[i].weights[pi] : 0;
  if (total <= 0)
    return &pool[idx % pool_n];
  uint64_t state = ((uint64_t)seed << 32) ^ (uint64_t)(idx * 0x9e3779b1u) ^
                   (uint64_t)strlen(profile);
  int pick = (int)(ny_xorshift64star(&state) % (uint64_t)total);
  for (int i = 0; i < pool_n; ++i) {
    int w = pool[i].weights[pi] > 0 ? pool[i].weights[pi] : 0;
    if (pick < w)
      return &pool[i];
    pick -= w;
  }
  return &pool[pool_n - 1];
}

static const gen_shape_t *choose_coverage_shape(const gen_shape_t *pool,
                                                int pool_n, int idx, int seed,
                                                bool mixed) {
  if (pool_n <= 0)
    return NULL;
  if (!mixed)
    return &pool[idx % pool_n];
  const char *groups[32];
  int group_n = 0;
  for (int i = 0; i < pool_n; ++i) {
    const char *g = pool[i].generator[0] ? pool[i].generator : "typed";
    bool seen = false;
    for (int j = 0; j < group_n; ++j) {
      if (strcmp(groups[j], g) == 0) {
        seen = true;
        break;
      }
    }
    if (!seen && group_n < (int)(sizeof(groups) / sizeof(groups[0])))
      groups[group_n++] = g;
  }
  if (group_n <= 1)
    return &pool[idx % pool_n];
  int position = idx % pool_n;
  int epoch = idx / pool_n;
  int start_group =
      (int)(((uint32_t)seed + (uint32_t)epoch) % (uint32_t)group_n);
  int emitted = 0;
  for (int rank = 0; rank < pool_n; ++rank) {
    for (int slot = 0; slot < group_n; ++slot) {
      const char *group = groups[(start_group + slot) % group_n];
      int seen_in_group = 0;
      for (int i = 0; i < pool_n; ++i) {
        const char *g = pool[i].generator[0] ? pool[i].generator : "typed";
        if (strcmp(g, group) != 0)
          continue;
        if (seen_in_group++ != rank)
          continue;
        if (emitted++ == position)
          return &pool[i];
        break;
      }
    }
  }
  return &pool[idx % pool_n];
}

static const gen_shape_t *choose_shape(const gen_shape_t *pool, int pool_n,
                                       int idx, int seed, const char *profile,
                                       bool fast, const char *schedule,
                                       const char *requested_generator) {
  if (pool_n <= 0)
    return NULL;
  schedule = normalize_schedule(schedule);
  bool mixed = generator_is_mixed(requested_generator);
  if (strcmp(schedule, "weighted") == 0)
    return choose_weighted_shape(pool, pool_n, idx, seed, profile);
  if (strcmp(schedule, "coverage") == 0)
    return choose_coverage_shape(pool, pool_n, idx, seed, mixed);
  if (strcmp(schedule, "smart") == 0 && mixed)
    return choose_coverage_shape(pool, pool_n, idx, seed, true);
  if (fast || idx < pool_n)
    return &pool[idx % pool_n];
  return choose_weighted_shape(pool, pool_n, idx, seed, profile);
}

#ifdef NY_TOOL_READ_WORKER
static void rank_order_for_pool(const gen_shape_t *pool, int n, int *order) {
  for (int i = 0; i < n; ++i)
    order[i] = i;
  for (int i = 1; i < n; ++i) {
    int key = order[i];
    int j = i - 1;
    while (j >= 0 && shape_cmp(&pool[order[j]], &pool[key]) > 0) {
      order[j + 1] = order[j];
      --j;
    }
    order[j + 1] = key;
  }
}
#endif

static bool plan_shapes(gen_shape_t *pool, int pool_n, int cases, int seed,
                        const char *profile, const char *generator,
                        const char *schedule, bool fast, int *order_out,
                        int *choices_out) {
#ifdef NY_TOOL_READ_WORKER
  if (!ny_use_read_worker || pool_n <= 0 || pool_n > 128 || cases <= 0 ||
      cases > 100000)
    return false;
  int ref_order[128];
  rank_order_for_pool(pool, pool_n, ref_order);
  gen_shape_t ref_pool[128];
  for (int i = 0; i < pool_n; ++i)
    ref_pool[i] = pool[ref_order[i]];
  FILE *reference = tmpfile();
  if (!reference)
    return false;
  bool ok = true;
  for (int i = 0; i < pool_n && ok; ++i)
    ok = fprintf(reference, "%d\n", ref_order[i]) > 0;
  for (int i = 0; i < cases && ok; ++i) {
    const gen_shape_t *shape =
        choose_shape(ref_pool, pool_n, i, seed, profile, fast, schedule, generator);
    int pos = shape ? (int)(shape - ref_pool) : 0;
    ok = fprintf(reference, "%d\n", pos) > 0;
  }
  FILE *batch = ok ? ny_read_begin() : NULL;
  if (!batch) {
    fclose(reference);
    return false;
  }
  char fast_b[2], seed_b[32], cases_b[32], pool_b[32];
  snprintf(fast_b, sizeof(fast_b), "%d", fast ? 1 : 0);
  snprintf(seed_b, sizeof(seed_b), "%d", seed);
  snprintf(cases_b, sizeof(cases_b), "%d", cases);
  snprintf(pool_b, sizeof(pool_b), "%d", pool_n);
  ok = ny_read_field(batch, schedule) && ny_read_field(batch, profile) &&
       ny_read_field(batch, generator) && ny_read_field(batch, fast_b) &&
       ny_read_field(batch, seed_b) && ny_read_field(batch, cases_b) &&
       ny_read_field(batch, pool_b);
  for (int i = 0; i < pool_n && ok; ++i) {
    char rank_b[32], weight_b[5][32];
    snprintf(rank_b, sizeof(rank_b), "%d", pool[i].fast_rank);
    for (int k = 0; k < 5; ++k)
      snprintf(weight_b[k], sizeof(weight_b[k]), "%d", pool[i].weights[k]);
    ok = ny_read_field(batch, pool[i].name) &&
         ny_read_field(batch, pool[i].generator) && ny_read_field(batch, rank_b);
    for (int k = 0; k < 5 && ok; ++k)
      ok = ny_read_field(batch, weight_b[k]);
  }
  char *out = ok ? ny_read_verified(batch, "fuzz-plan", reference) : NULL;
  fclose(batch);
  fclose(reference);
  if (!out)
    return false;
  char *p = out;
  bool parsed = true;
  for (int i = 0; i < pool_n + cases; ++i) {
    char *end = NULL;
    long value = strtol(p, &end, 10);
    if (end == p || value < 0 || value >= pool_n) {
      parsed = false;
      break;
    }
    if (i < pool_n)
      order_out[i] = (int)value;
    else
      choices_out[i - pool_n] = (int)value;
    if (*end == '\n')
      p = end + 1;
    else if (*end == '\0')
      p = end;
    else {
      parsed = false;
      break;
    }
  }
  if (parsed && *p != '\0')
    parsed = false;
  free(out);
  return parsed;
#else
  (void)pool;
  (void)pool_n;
  (void)cases;
  (void)seed;
  (void)profile;
  (void)generator;
  (void)schedule;
  (void)fast;
  (void)order_out;
  (void)choices_out;
  return false;
#endif
}

static bool rank_or_sort_shapes(gen_shape_t *pool, int pool_n, int cases,
                                int seed, const char *profile,
                                const char *generator, const char *schedule,
                                bool fast, int **choices_out) {
  if (choices_out)
    *choices_out = NULL;
  if (pool_n <= 0)
    return false;
  if (cases > 0 && cases <= 100000) {
    int order[128];
    int *choices = malloc((size_t)cases * sizeof(*choices));
    if (choices && plan_shapes(pool, pool_n, cases, seed, profile, generator,
                               schedule, fast, order, choices)) {
      gen_shape_t ranked[128];
      for (int i = 0; i < pool_n; ++i)
        ranked[i] = pool[order[i]];
      memcpy(pool, ranked, (size_t)pool_n * sizeof(pool[0]));
      if (choices_out)
        *choices_out = choices;
      else
        free(choices);
      return true;
    }
    free(choices);
  }
  sort_shapes(pool, pool_n);
  return false;
}

static void print_shape_list_json(const gen_shapes_t *all,
                                  const gen_shape_t *pool, int pool_n,
                                  const char *shape_dir, const char *profile,
                                  const char *generator, const char *shape_name,
                                  const char *method, const char *schedule) {
  int pi = profile_index(profile);
  printf("{\"ok\":true,\"engine\":\"nytrix_core\",\"mode\":\"list-shapes\","
         "\"shape_dir\":");
  json_str(stdout, shape_dir ? shape_dir : "");
  printf(",\"profile\":");
  json_str(stdout, profile ? profile : "balanced");
  printf(",\"generator\":");
  json_str(stdout, generator ? generator : "mixed");
  printf(",\"generator_kind\":");
  json_str(stdout, method ? method : "mixed");
  printf(",\"method\":");
  json_str(stdout, method ? method : "mixed");
  printf(",\"shape\":");
  json_str(stdout, shape_name ? shape_name : "");
  printf(",\"schedule\":");
  json_str(stdout, normalize_schedule(schedule));
  printf(",\"count\":%d,\"selected_shape_count\":%d,\"shape_count\":%d,"
         "\"shapes\":[",
         pool_n, pool_n, all ? all->count : 0);
  for (int i = 0; i < pool_n; ++i) {
    const gen_shape_t *s = &pool[i];
    printf("%s{\"name\":", i ? "," : "");
    json_str(stdout, s->name);
    printf(",\"family\":");
    json_str(stdout, s->family);
    printf(",\"generator\":");
    json_str(stdout, s->generator);
    printf(",\"fast_rank\":%d,\"weight\":%d,\"features\":%s,\"source\":",
           s->fast_rank, s->weights[pi] > 0 ? s->weights[pi] : 0,
           s->features[0] ? s->features : "[]");
    json_str(stdout, s->source);
    printf(",\"shape_hash\":");
    json_str(stdout, s->hash);
    printf("}");
  }
  printf("]}\n");
}

static int scale_for_salt(int salt, int mod, int add) {
  return salt % mod + add;
}

static void print_int_array(FILE *f, const int *values, int n,
                            const char *sep) {
  for (int i = 0; i < n; ++i) {
    if (i)
      fputs(sep, f);
    fprintf(f, "%d", values[i]);
  }
}

static void emit_zero_values(FILE *f, int n) {
  for (int i = 0; i < n; ++i) {
    if (i)
      fputs(", ", f);
    fputc('0', f);
  }
}

static void emit_c_prelude(FILE *f, bool need_get) {
  fputs("#include <stdbool.h>\n#include <stdint.h>\n#include <stdio.h>\n\n", f);
  if (need_get) {
    fputs("static int nytrix_get(const int *data, int n, int idx, int defv) {\n"
          "    if (idx < 0 || idx >= n) return defv;\n"
          "    return data[idx];\n"
          "}\n\n",
          f);
  }
}

static bool shape_needs_get(const char *shape) {
  shape = emission_shape_name(shape);
  return strcmp(shape, "defaulted-oob-get") == 0;
}

static void emit_c_metadata(FILE *f, const gen_case_t *c) {
  fprintf(f,
          "/* nytrix: seed=%d shape=%s generator=%s profile=%s insane=%s n=%d "
          "rounds=%d */\n"
          "/* repro: ./build/nytrix synth print --lang both --shape %s "
          "--generator %s --seed %d --out build/repro */\n",
          c->seed, c->shape->name, c->generator, c->profile,
          c->insane ? "true" : "false", c->n, c->rounds, c->shape->name,
          c->generator, c->seed);
}

static void emit_c_case(FILE *f, const gen_case_t *c) {
  const char *s = c->emission_shape[0] ? c->emission_shape : emission_shape_name(c->shape->name);
  int n = c->n, rounds = c->rounds, salt = c->salt, bias = c->bias;
  emit_c_metadata(f, c);
  emit_c_prelude(f, shape_needs_get(s));
  if (strcmp(s, "branch-helper-chain") == 0) {
    fprintf(f,
            "static int fold0(int x) {\n"
            "    int y = (((x * 3) + %d) %% 97);\n"
            "    if ((y %% 2) == 0) {\n"
            "        y += (x %% 11);\n"
            "    } else {\n"
            "        y -= (x %% 7);\n"
            "    }\n"
            "    return y;\n"
            "}\n\n"
            "static int fold1(int x) {\n"
            "    int y = fold0((x + %d));\n"
            "    if (y > 40) {\n"
            "        return (y - 13);\n"
            "    } else {\n"
            "        return (y + 17);\n"
            "    }\n"
            "}\n\n"
            "int main(void) {\n"
            "    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        acc += fold1((i + (acc %% 5)));\n"
            "        if ((acc %% 4) == 1) {\n"
            "            acc += fold0(i);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            salt, bias, rounds);
  } else if (strcmp(s, "bounded-mod-reduction") == 0) {
    fprintf(f,
            "int main(void) {\n"
            "    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int v = ((((i + %d) * 7) + %d) %% 113);\n"
            "        acc += ((v %% 9) * (i %% 5));\n"
            "        if ((i %% 3) == 2) {\n"
            "            acc -= (v %% 7);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            rounds, salt, bias);
  } else if (strcmp(s, "readonly-array-scan") == 0) {
    fprintf(f, "int main(void) {\n    const int data[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f,
            "};\n    int acc = 0;\n    for (int i = 0; i < %d; i += 1) {\n"
            "        int idx = (((i * %d) + %d) %% %d);\n"
            "        acc += (data[idx] * ((i %% 4) + 1));\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            rounds, scale_for_salt(salt, 5, 1), bias, n);
  } else if (strcmp(s, "fixed-array-mutation") == 0) {
    fprintf(f, "int main(void) {\n    int work[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f,
            "};\n    int acc = 0;\n    for (int i = 0; i < %d; i += 1) {\n"
            "        int idx = (((i * %d) + %d) %% %d);\n"
            "        int next = (((work[idx] + i) + acc) %% 127);\n"
            "        work[idx] = next;\n"
            "        acc += (work[idx] - (i %% 3));\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            rounds, scale_for_salt(salt, 7, 1), bias, n);
  } else if (strcmp(s, "defaulted-oob-get") == 0) {
    fprintf(f, "int main(void) {\n    const int data[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f,
            "};\n    int acc = 0;\n    for (int i = 0; i < %d; i += 1) {\n"
            "        int idx = (i %% %d);\n"
            "        int got = nytrix_get(data, (int)(sizeof(data) / "
            "sizeof(data[0])), idx, %d);\n"
            "        if ((idx < 0) || (idx >= ((int)(sizeof(data) / "
            "sizeof(data[0]))))) {\n"
            "            acc += (got - i);\n"
            "        } else {\n"
            "            acc += (got + (i %% 5));\n"
            "        }\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            rounds, n + 3, bias);
  } else if (strcmp(s, "nested-helper-reduction") == 0) {
    int outer = rounds / 4;
    if (outer < 8)
      outer = 8;
    fprintf(f,
            "static int mix(int x, int y) {\n"
            "    int z = (((x * %d) + (y * 3)) %% 173);\n"
            "    if (z > 80) {\n"
            "        z -= (x %% 17);\n"
            "    } else {\n"
            "        z += (y %% 19);\n"
            "    }\n"
            "    return z;\n"
            "}\n\n"
            "int main(void) {\n"
            "    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        for (int j = 0; j < 4; j += 1) {\n"
            "            acc += mix((i + j), (acc + %d));\n"
            "            if (((i + j) %% 3) == 1) {\n"
            "                acc -= (mix(j, i) %% 11);\n"
            "            }\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            scale_for_salt(salt, 9, 2), outer, bias);
  } else if (strcmp(s, "branch-ladder-state") == 0) {
    fprintf(f,
            "int main(void) {\n"
            "    int state = %d;\n"
            "    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        if (((state + i) %% 5) == 0) {\n"
            "            state = ((state + %d) %% 211);\n"
            "            acc += state;\n"
            "        } else {\n"
            "            if ((i %% 2) == 0) {\n"
            "                state = (((state * 3) + i) %% 211);\n"
            "            } else {\n"
            "                state = ((state + (i * 2)) %% 211);\n"
            "            }\n"
            "            acc -= (state %% 23);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", (acc + state));\n"
            "    return 0;\n"
            "}\n",
            bias, rounds, salt);
  } else if (strcmp(s, "array-copy-update") == 0) {
    fprintf(f, "int main(void) {\n    const int src[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f, "};\n    int dst[%d] = {", n);
    emit_zero_values(f, n);
    fprintf(f,
            "};\n    int acc = 0;\n    for (int i = 0; i < %d; i += 1) {\n"
            "        int v = (src[i] + %d);\n"
            "        dst[i] = ((v + (i * %d)) %% 149);\n"
            "    }\n"
            "    for (int j = 0; j < %d; j += 1) {\n"
            "        int idx = ((j + %d) %% %d);\n"
            "        acc += dst[idx];\n"
            "        if ((j %% 4) == 3) {\n"
            "            dst[idx] = ((dst[idx] + acc) %% 149);\n"
            "        }\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            n, bias, scale_for_salt(salt, 5, 1), rounds, salt, n);
  } else if (strcmp(s, "optimizer-induction-affine") == 0) {
    fprintf(f, "int main(void) {\n    const int src[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f, "};\n    int dst[%d] = {", n);
    emit_zero_values(f, n);
    fprintf(f,
            "};\n    int acc = 0;\n    for (int i = 0; i < %d; i += 1) {\n"
            "        int v = (((src[i] * %d) + (i + %d)) %% 251);\n"
            "        dst[i] = v;\n"
            "    }\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int idx = ((i + %d) %% %d);\n"
            "        acc += (dst[idx] * ((i %% 3) + 1));\n"
            "        if ((idx %% 2) == 0) {\n"
            "            acc -= (src[idx] %% 7);\n"
            "        }\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            n, scale_for_salt(salt, 5, 2), bias, rounds, salt, n);
  } else if (strcmp(s, "optimizer-two-level-reduction") == 0) {
    int outer = rounds / 5;
    if (outer < 6)
      outer = 6;
    fprintf(f,
            "int main(void) {\n"
            "    int acc = %d;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int row = (((i * %d) + acc) %% 257);\n"
            "        for (int j = 0; j < 5; j += 1) {\n"
            "            int mix = (((row * (j + 1)) + (i * 3)) %% 263);\n"
            "            if (mix > 130) {\n"
            "                acc += (mix %% 17);\n"
            "            } else {\n"
            "                acc -= ((mix + j) %% 19);\n"
            "            }\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            bias, outer, scale_for_salt(salt, 11, 3));
  } else if (strcmp(s, "optimizer-histogram-update") == 0) {
    fprintf(f, "int main(void) {\n    const int data[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(
        f,
        "};\n    int hist[8] = {0, 0, 0, 0, 0, 0, 0, 0};\n    int acc = 0;\n"
        "    for (int i = 0; i < %d; i += 1) {\n"
        "        int idx = ((i + %d) %% %d);\n"
        "        int bucket = ((data[idx] + i) %% 8);\n"
        "        int old = hist[bucket];\n"
        "        hist[bucket] = (((old + data[idx]) + %d) %% 127);\n"
        "        acc += hist[bucket];\n"
        "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
        rounds, salt, n, bias);
  } else if (strcmp(s, "optimizer-byte-scan-load8") == 0) {
    const char *alphabet = "NytrixTypedOptimizer0123456789abcdef";
    int text_len = n + (salt % 17) + 12;
    if (text_len < 12)
      text_len = 12;
    if (text_len > 32)
      text_len = 32;
    char text[64];
    int step = salt % 7 + 1;
    int alen = (int)strlen(alphabet);
    for (int i = 0; i < text_len; ++i)
      text[i] = alphabet[(salt + bias + i * step) % alen];
    text[text_len] = '\0';
    fprintf(f,
            "int main(void) {\n"
            "    const char text[] = \"%s\";\n"
            "    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int ch = ((int)(unsigned char)text[i]);\n"
            "        if (ch > 96) {\n"
            "            acc += ((ch + i) %% 31);\n"
            "        } else {\n"
            "            acc -= ((ch + %d) %% 17);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            text, text_len, bias);
  } else if (strcmp(s, "optimizer-emi-dead-guard") == 0) {
    fprintf(f,
            "int main(void) {\n"
            "    int acc = %d;\n"
            "    int state = %d;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int v = (((i * %d) + state) %% 197);\n"
            "        if (i < 0) {\n"
            "            acc += (v * 999);\n"
            "            state = -12345;\n"
            "        } else {\n"
            "            acc += (v + (i %% 5));\n"
            "        }\n"
            "        if ((i >= 0) && (i < %d)) {\n"
            "            state = (((state * 5) + v) %% 223);\n"
            "        } else {\n"
            "            acc -= 777;\n"
            "        }\n"
            "        if (((state + i) %% 4) == 2) {\n"
            "            acc -= (state %% 11);\n"
            "        } else {\n"
            "            acc += ((state + v) %% 17);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", (acc + state));\n"
            "    return 0;\n"
            "}\n",
            bias, salt % 31 + 1, rounds, scale_for_salt(salt, 13, 3), rounds);
  } else if (strcmp(s, "optimizer-pure-call-cse") == 0) {
    fprintf(f,
            "static int pure_mix(int x, int y) {\n"
            "    int a = (((x * %d) + (y * %d) + %d) %% 257);\n"
            "    int b = (((a * a) + (x %% 17) + (y %% 19)) %% 263);\n"
            "    if ((b %% 3) == 0) {\n"
            "        return ((b + a) %% 211);\n"
            "    }\n"
            "    return ((b - (a %% 23)) %% 211);\n"
            "}\n\n"
            "static int pure_fold(int x) {\n"
            "    int left = pure_mix(x, %d);\n"
            "    int right = pure_mix(x, %d);\n"
            "    int both = (left + right);\n"
            "    if (left == right) {\n"
            "        return (both + pure_mix((x + 1), %d));\n"
            "    }\n"
            "    return (both - pure_mix((x + 2), %d));\n"
            "}\n\n"
            "int main(void) {\n"
            "    int acc = %d;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int a = pure_fold((i + (acc %% 7)));\n"
            "        int b = pure_fold((i + (acc %% 7)));\n"
            "        if (a == b) {\n"
            "            acc += ((a %% 29) + pure_mix(i, %d));\n"
            "        } else {\n"
            "            acc -= ((b %% 31) + pure_mix(%d, i));\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            scale_for_salt(salt, 7, 3), scale_for_salt(bias, 5, 2), bias, salt,
            salt, bias, bias, bias, rounds, salt, bias);
  } else if (strcmp(s, "optimizer-pure-array-read-cse") == 0) {
    fprintf(f, "static const int data[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f,
            "};\n\n"
            "static int pure_pick(int x, int saltv) {\n"
            "    int idx = (((x * %d) + saltv) %% %d);\n"
            "    int v = data[idx];\n"
            "    int mix = (((v * %d) + (idx * 7) + saltv) %% 271);\n"
            "    if ((mix %% 2) == 0) {\n"
            "        return ((mix + v + idx) %% 223);\n"
            "    }\n"
            "    return ((mix + 223 - (v %% 17)) %% 223);\n"
            "}\n\n"
            "int main(void) {\n"
            "    int acc = %d;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int key = (i + (acc %% 11) + %d);\n"
            "        int a = pure_pick(key, %d);\n"
            "        int b = pure_pick(key, %d);\n"
            "        int c = pure_pick((key + 1), %d);\n"
            "        if (a == b) {\n"
            "            acc = ((acc + a + c + (i %% 5)) %% 100000);\n"
            "        } else {\n"
            "            acc = ((acc + b + 17) %% 100000);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            scale_for_salt(salt, 5, 2), n, scale_for_salt(bias, 7, 3), bias,
            rounds, salt % 31 + 1, salt, salt, bias);
  } else if (strcmp(s, "optimizer-pure-branch-compose") == 0) {
    fprintf(f,
            "static int pure_gate(int x) {\n"
            "    int v = (((x * %d) + %d) %% 251);\n"
            "    if ((v %% 5) < 2) {\n"
            "        return (((v * 3) + %d) %% 293);\n"
            "    }\n"
            "    if ((v %% 7) == 3) {\n"
            "        return ((v + x + %d) %% 293);\n"
            "    }\n"
            "    return ((v + (x %% 29) + %d) %% 293);\n"
            "}\n\n"
            "static int pure_compose(int x, int y) {\n"
            "    int z = (x + y + %d);\n"
            "    int a = pure_gate(z);\n"
            "    int b = pure_gate(z);\n"
            "    if (a == b) {\n"
            "        int c = pure_gate((x + (a %% 5) + %d));\n"
            "        return ((a + c + y) %% 307);\n"
            "    }\n"
            "    return ((b + pure_gate((y + %d))) %% 307);\n"
            "}\n\n"
            "int main(void) {\n"
            "    int acc = %d;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int x = (i + (acc %% 13));\n"
            "        int a = pure_compose(x, %d);\n"
            "        int b = pure_compose(x, %d);\n"
            "        if (a == b) {\n"
            "            acc = ((acc + a + pure_gate((i + %d))) %% 100000);\n"
            "        } else {\n"
            "            acc = ((acc + b + 23) %% 100000);\n"
            "        }\n"
            "    }\n"
            "    printf(\"%%d\\n\", acc);\n"
            "    return 0;\n"
            "}\n",
            scale_for_salt(salt, 9, 4), bias, salt, bias, salt + bias, bias,
            salt, bias, bias, rounds, salt, salt, bias);
  } else if (strcmp(s, "torture-add-compare-grid") == 0) {
    fprintf(f,
            "int main(void) {\n"
            "    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int a = (((i * %d) + %d) %% 241);\n"
            "        int b = (((i * %d) + %d) %% 241);\n"
            "        int s = (a + b);\n"
            "        if ((s %% 7) == 0) {\n            acc += s;\n        } "
            "else {\n            acc -= (s %% 11);\n        }\n"
            "        if (((a + i) %% 5) != 3) {\n            acc += a;\n       "
            " } else {\n            acc -= b;\n        }\n"
            "        if (a < b) {\n            acc += (b - a);\n        } else "
            "{\n            acc += (a - b);\n        }\n"
            "        if ((s >= 64) && (s <= 320)) {\n            acc += (s %% "
            "13);\n        } else {\n            acc -= (s %% 17);\n        }\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            rounds, scale_for_salt(salt, 17, 3), bias,
            scale_for_salt(salt, 11, 5), bias + 7);
  } else if (strcmp(s, "torture-crc-mix-loop") == 0) {
    fprintf(f, "int main(void) {\n    const int data[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f,
            "};\n    int crc = %d;\n    for (int i = 0; i < %d; i += 1) {\n"
            "        int idx = ((i + %d) %% %d);\n"
            "        int byte = ((data[idx] + i) & 255);\n"
            "        crc = (((crc * 33) ^ byte) & 65535);\n"
            "        if ((crc & 1) == 0) {\n"
            "            crc = ((crc + 4129) & 65535);\n"
            "        } else {\n"
            "            crc = ((crc ^ 33800) & 65535);\n"
            "        }\n"
            "    }\n    printf(\"%%d\\n\", crc);\n    return 0;\n}\n",
            (salt << 3) & 255, rounds, bias, n);
  } else {
    fprintf(f, "int main(void) {\n    const int src[%d] = {", n);
    print_int_array(f, c->values, n, ", ");
    fprintf(f, "};\n    int tmp[%d] = {", n);
    emit_zero_values(f, n);
    fprintf(f, "};\n    int out[%d] = {", n);
    emit_zero_values(f, n);
    fprintf(f,
            "};\n    int acc = 0;\n"
            "    for (int i = 0; i < %d; i += 1) {\n"
            "        int v = src[i];\n"
            "        tmp[i] = 0;\n"
            "        tmp[i] = (((v * %d) + i) %% 251);\n"
            "        out[i] = tmp[i];\n"
            "    }\n"
            "    for (int j = 0; j < %d; j += 1) {\n"
            "        int idx = ((j + %d) %% %d);\n"
            "        int old = out[idx];\n"
            "        out[idx] = ((old + tmp[idx]) %% 251);\n"
            "        acc += (out[idx] + (j %% 7));\n"
            "    }\n    printf(\"%%d\\n\", acc);\n    return 0;\n}\n",
            n, scale_for_salt(salt, 5, 2), rounds, bias, n);
  }
}

static void emit_ny_array(FILE *f, const int *values, int n) {
  fputc('[', f);
  print_int_array(f, values, n, ", ");
  fputc(']', f);
}

static void emit_ny_zero_array(FILE *f, int n) {
  fputc('[', f);
  emit_zero_values(f, n);
  fputc(']', f);
}

static void emit_ny_metadata(FILE *f, const gen_case_t *c) {
  fprintf(f,
          ";; nytrix: seed=%d shape=%s generator=%s profile=%s insane=%s n=%d "
          "rounds=%d\n"
          ";; repro: ./build/nytrix synth print --lang both --shape %s "
          "--generator %s --seed %d --out build/repro\n",
          c->seed, c->shape->name, c->generator, c->profile,
          c->insane ? "true" : "false", c->n, c->rounds, c->shape->name,
          c->generator, c->seed);
}

static void emit_ny_case(FILE *f, const gen_case_t *c) {
  const char *s = c->emission_shape[0] ? c->emission_shape : emission_shape_name(c->shape->name);
  int n = c->n, rounds = c->rounds, salt = c->salt, bias = c->bias;
  emit_ny_metadata(f, c);
  fputs("use core\n\n", f);
  if (strcmp(s, "branch-helper-chain") == 0) {
    fprintf(f,
            "fn fold0(int: x) int {\n"
            "   mut int: y = (((x * 3) + %d) %% 97)\n"
            "   if((y %% 2) == 0){\n"
            "      y += (x %% 11)\n"
            "   } else {\n"
            "      y -= (x %% 7)\n"
            "   }\n"
            "   return y\n"
            "}\n\n"
            "fn fold1(int: x) int {\n"
            "   def int: y = fold0((x + %d))\n"
            "   if(y > 40){\n"
            "      return (y - 13)\n"
            "   } else {\n"
            "      return (y + 17)\n"
            "   }\n"
            "}\n\n"
            "mut int: acc = 0\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   acc += fold1((i + (acc %% 5)))\n"
            "   if((acc %% 4) == 1){\n"
            "      acc += fold0(i)\n"
            "   }\n"
            "   i += 1\n"
            "}\n"
            "print(acc)\n",
            salt, bias, rounds);
  } else if (strcmp(s, "bounded-mod-reduction") == 0) {
    fprintf(f,
            "mut int: acc = 0\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   def int: v = ((((i + %d) * 7) + %d) %% 113)\n"
            "   acc += ((v %% 9) * (i %% 5))\n"
            "   if((i %% 3) == 2){\n"
            "      acc -= (v %% 7)\n"
            "   }\n"
            "   i += 1\n"
            "}\n"
            "print(acc)\n",
            rounds, salt, bias);
  } else if (strcmp(s, "readonly-array-scan") == 0) {
    fputs("def data = ", f);
    emit_ny_array(f, c->values, n);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: idx = (((i * %d) + %d) %% %d)\n"
            "   acc += (get(data, idx, 0) * ((i %% 4) + 1))\n"
            "   i += 1\n}\nprint(acc)\n",
            rounds, scale_for_salt(salt, 5, 1), bias, n);
  } else if (strcmp(s, "fixed-array-mutation") == 0) {
    fputs("mut work = ", f);
    emit_ny_array(f, c->values, n);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: idx = (((i * %d) + %d) %% %d)\n"
            "   def int: next = (((get(work, idx, 0) + i) + acc) %% 127)\n"
            "   work = set_idx(work, idx, next)\n"
            "   acc += (get(work, idx, 0) - (i %% 3))\n"
            "   i += 1\n}\nprint(acc)\n",
            rounds, scale_for_salt(salt, 7, 1), bias, n);
  } else if (strcmp(s, "defaulted-oob-get") == 0) {
    fputs("def data = ", f);
    emit_ny_array(f, c->values, n);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: idx = (i %% %d)\n"
            "   def int: got = get(data, idx, %d)\n"
            "   if((idx < 0) || (idx >= len(data))){\n"
            "      acc += (got - i)\n"
            "   } else {\n"
            "      acc += (got + (i %% 5))\n"
            "   }\n"
            "   i += 1\n}\nprint(acc)\n",
            rounds, n + 3, bias);
  } else if (strcmp(s, "nested-helper-reduction") == 0) {
    int outer = rounds / 4;
    if (outer < 8)
      outer = 8;
    fprintf(f,
            "fn mix(int: x, int: y) int {\n"
            "   mut int: z = (((x * %d) + (y * 3)) %% 173)\n"
            "   if(z > 80){\n"
            "      z -= (x %% 17)\n"
            "   } else {\n"
            "      z += (y %% 19)\n"
            "   }\n"
            "   return z\n"
            "}\n\n"
            "mut int: acc = 0\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   mut int: j = 0\n"
            "   while(j < 4){\n"
            "      acc += mix((i + j), (acc + %d))\n"
            "      if(((i + j) %% 3) == 1){\n"
            "         acc -= (mix(j, i) %% 11)\n"
            "      }\n"
            "      j += 1\n"
            "   }\n"
            "   i += 1\n"
            "}\n"
            "print(acc)\n",
            scale_for_salt(salt, 9, 2), outer, bias);
  } else if (strcmp(s, "branch-ladder-state") == 0) {
    fprintf(f,
            "mut int: state = %d\n"
            "mut int: acc = 0\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   if(((state + i) %% 5) == 0){\n"
            "      state = ((state + %d) %% 211)\n"
            "      acc += state\n"
            "   } else {\n"
            "      if((i %% 2) == 0){\n"
            "         state = (((state * 3) + i) %% 211)\n"
            "      } else {\n"
            "         state = ((state + (i * 2)) %% 211)\n"
            "      }\n"
            "      acc -= (state %% 23)\n"
            "   }\n"
            "   i += 1\n"
            "}\n"
            "print((acc + state))\n",
            bias, rounds, salt);
  } else if (strcmp(s, "array-copy-update") == 0) {
    fputs("def src = ", f);
    emit_ny_array(f, c->values, n);
    fputs("\nmut dst = ", f);
    emit_ny_zero_array(f, n);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: v = (get(src, i, 0) + %d)\n"
            "   dst = set_idx(dst, i, ((v + (i * %d)) %% 149))\n"
            "   i += 1\n}\n"
            "mut int: j = 0\nwhile(j < %d){\n"
            "   def int: idx = ((j + %d) %% %d)\n"
            "   acc += get(dst, idx, 0)\n"
            "   if((j %% 4) == 3){\n"
            "      dst = set_idx(dst, idx, ((get(dst, idx, 0) + acc) %% 149))\n"
            "   }\n"
            "   j += 1\n}\nprint(acc)\n",
            n, bias, scale_for_salt(salt, 5, 1), rounds, salt, n);
  } else if (strcmp(s, "optimizer-induction-affine") == 0) {
    fputs("def src = ", f);
    emit_ny_array(f, c->values, n);
    fputs("\nmut dst = ", f);
    emit_ny_zero_array(f, n);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: v = (((get(src, i, 0) * %d) + (i + %d)) %% 251)\n"
            "   dst = set_idx(dst, i, v)\n"
            "   i += 1\n}\n"
            "mut int: i = 0\nwhile(i < %d){\n"
            "   def int: idx = ((i + %d) %% %d)\n"
            "   acc += (get(dst, idx, 0) * ((i %% 3) + 1))\n"
            "   if((idx %% 2) == 0){\n"
            "      acc -= (get(src, idx, 0) %% 7)\n"
            "   }\n"
            "   i += 1\n}\nprint(acc)\n",
            n, scale_for_salt(salt, 5, 2), bias, rounds, salt, n);
  } else if (strcmp(s, "optimizer-two-level-reduction") == 0) {
    int outer = rounds / 5;
    if (outer < 6)
      outer = 6;
    fprintf(f,
            "mut int: acc = %d\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: row = (((i * %d) + acc) %% 257)\n"
            "   mut int: j = 0\n"
            "   while(j < 5){\n"
            "      def int: mix = (((row * (j + 1)) + (i * 3)) %% 263)\n"
            "      if(mix > 130){\n"
            "         acc += (mix %% 17)\n"
            "      } else {\n"
            "         acc -= ((mix + j) %% 19)\n"
            "      }\n"
            "      j += 1\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint(acc)\n",
            bias, outer, scale_for_salt(salt, 11, 3));
  } else if (strcmp(s, "optimizer-histogram-update") == 0) {
    fputs("def data = ", f);
    emit_ny_array(f, c->values, n);
    fputs("\nmut hist = [0, 0, 0, 0, 0, 0, 0, 0]", f);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: idx = ((i + %d) %% %d)\n"
            "   def int: bucket = ((get(data, idx, 0) + i) %% 8)\n"
            "   def int: old = get(hist, bucket, 0)\n"
            "   hist = set_idx(hist, bucket, (((old + get(data, idx, 0)) + %d) "
            "%% 127))\n"
            "   acc += get(hist, bucket, 0)\n"
            "   i += 1\n}\nprint(acc)\n",
            rounds, salt, n, bias);
  } else if (strcmp(s, "optimizer-byte-scan-load8") == 0) {
    const char *alphabet = "NytrixTypedOptimizer0123456789abcdef";
    int text_len = n + (salt % 17) + 12;
    if (text_len < 12)
      text_len = 12;
    if (text_len > 32)
      text_len = 32;
    char text[64];
    int step = salt % 7 + 1;
    int alen = (int)strlen(alphabet);
    for (int i = 0; i < text_len; ++i)
      text[i] = alphabet[(salt + bias + i * step) % alen];
    text[text_len] = '\0';
    fprintf(f,
            "def text = \"%s\"\n"
            "mut int: acc = 0\n"
            "mut int: i = 0\n"
            "while(i < len(text)){\n"
            "   def int: ch = load8(text, i)\n"
            "   if(ch > 96){\n"
            "      acc += ((ch + i) %% 31)\n"
            "   } else {\n"
            "      acc -= ((ch + %d) %% 17)\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint(acc)\n",
            text, bias);
  } else if (strcmp(s, "optimizer-emi-dead-guard") == 0) {
    fprintf(f,
            "mut int: acc = %d\nmut int: state = %d\nmut int: i = 0\nwhile(i < "
            "%d){\n"
            "   def int: v = (((i * %d) + state) %% 197)\n"
            "   if(i < 0){\n"
            "      acc += (v * 999)\n"
            "      state = -12345\n"
            "   } else {\n"
            "      acc += (v + (i %% 5))\n"
            "   }\n"
            "   if((i >= 0) && (i < %d)){\n"
            "      state = (((state * 5) + v) %% 223)\n"
            "   } else {\n"
            "      acc -= 777\n"
            "   }\n"
            "   if(((state + i) %% 4) == 2){\n"
            "      acc -= (state %% 11)\n"
            "   } else {\n"
            "      acc += ((state + v) %% 17)\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint((acc + state))\n",
            bias, salt % 31 + 1, rounds, scale_for_salt(salt, 13, 3), rounds);
  } else if (strcmp(s, "optimizer-pure-call-cse") == 0) {
    fprintf(f,
            "fn pure_mix(int: x, int: y) int {\n"
            "   def int: a = (((x * %d) + (y * %d) + %d) %% 257)\n"
            "   def int: b = (((a * a) + (x %% 17) + (y %% 19)) %% 263)\n"
            "   if((b %% 3) == 0){\n"
            "      return ((b + a) %% 211)\n"
            "   }\n"
            "   return ((b - (a %% 23)) %% 211)\n"
            "}\n\n"
            "fn pure_fold(int: x) int {\n"
            "   def int: left = pure_mix(x, %d)\n"
            "   def int: right = pure_mix(x, %d)\n"
            "   def int: both = (left + right)\n"
            "   if(left == right){\n"
            "      return (both + pure_mix((x + 1), %d))\n"
            "   }\n"
            "   return (both - pure_mix((x + 2), %d))\n"
            "}\n\n"
            "mut int: acc = %d\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   def int: a = pure_fold((i + (acc %% 7)))\n"
            "   def int: b = pure_fold((i + (acc %% 7)))\n"
            "   if(a == b){\n"
            "      acc += ((a %% 29) + pure_mix(i, %d))\n"
            "   } else {\n"
            "      acc -= ((b %% 31) + pure_mix(%d, i))\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint(acc)\n",
            scale_for_salt(salt, 7, 3), scale_for_salt(bias, 5, 2), bias, salt,
            salt, bias, bias, bias, rounds, salt, bias);
  } else if (strcmp(s, "optimizer-pure-array-read-cse") == 0) {
    fputs("def data = ", f);
    emit_ny_array(f, c->values, n);
    fprintf(f,
            "\n"
            "fn pure_pick(int: x, int: saltv) int {\n"
            "   def int: idx = (((x * %d) + saltv) %% %d)\n"
            "   def int: v = get(data, idx, 0)\n"
            "   def int: mix = (((v * %d) + (idx * 7) + saltv) %% 271)\n"
            "   if((mix %% 2) == 0){\n"
            "      return ((mix + v + idx) %% 223)\n"
            "   }\n"
            "   return ((mix + 223 - (v %% 17)) %% 223)\n"
            "}\n\n"
            "mut int: acc = %d\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   def int: key = (i + (acc %% 11) + %d)\n"
            "   def int: a = pure_pick(key, %d)\n"
            "   def int: b = pure_pick(key, %d)\n"
            "   def int: c = pure_pick((key + 1), %d)\n"
            "   if(a == b){\n"
            "      acc = ((acc + a + c + (i %% 5)) %% 100000)\n"
            "   } else {\n"
            "      acc = ((acc + b + 17) %% 100000)\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint(acc)\n",
            scale_for_salt(salt, 5, 2), n, scale_for_salt(bias, 7, 3), bias,
            rounds, salt % 31 + 1, salt, salt, bias);
  } else if (strcmp(s, "optimizer-pure-branch-compose") == 0) {
    fprintf(f,
            "fn pure_gate(int: x) int {\n"
            "   def int: v = (((x * %d) + %d) %% 251)\n"
            "   if((v %% 5) < 2){\n"
            "      return (((v * 3) + %d) %% 293)\n"
            "   }\n"
            "   if((v %% 7) == 3){\n"
            "      return ((v + x + %d) %% 293)\n"
            "   }\n"
            "   return ((v + (x %% 29) + %d) %% 293)\n"
            "}\n\n"
            "fn pure_compose(int: x, int: y) int {\n"
            "   def int: z = (x + y + %d)\n"
            "   def int: a = pure_gate(z)\n"
            "   def int: b = pure_gate(z)\n"
            "   if(a == b){\n"
            "      def int: c = pure_gate((x + (a %% 5) + %d))\n"
            "      return ((a + c + y) %% 307)\n"
            "   }\n"
            "   return ((b + pure_gate((y + %d))) %% 307)\n"
            "}\n\n"
            "mut int: acc = %d\n"
            "mut int: i = 0\n"
            "while(i < %d){\n"
            "   def int: x = (i + (acc %% 13))\n"
            "   def int: a = pure_compose(x, %d)\n"
            "   def int: b = pure_compose(x, %d)\n"
            "   if(a == b){\n"
            "      acc = ((acc + a + pure_gate((i + %d))) %% 100000)\n"
            "   } else {\n"
            "      acc = ((acc + b + 23) %% 100000)\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint(acc)\n",
            scale_for_salt(salt, 9, 4), bias, salt, bias, salt + bias, bias,
            salt, bias, bias, rounds, salt, salt, bias);
  } else if (strcmp(s, "torture-add-compare-grid") == 0) {
    fprintf(f,
            "mut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: a = (((i * %d) + %d) %% 241)\n"
            "   def int: b = (((i * %d) + %d) %% 241)\n"
            "   def int: s = (a + b)\n"
            "   if((s %% 7) == 0){\n"
            "      acc += s\n"
            "   } else {\n"
            "      acc -= (s %% 11)\n"
            "   }\n"
            "   if(((a + i) %% 5) != 3){\n"
            "      acc += a\n"
            "   } else {\n"
            "      acc -= b\n"
            "   }\n"
            "   if(a < b){\n"
            "      acc += (b - a)\n"
            "   } else {\n"
            "      acc += (a - b)\n"
            "   }\n"
            "   if((s >= 64) && (s <= 320)){\n"
            "      acc += (s %% 13)\n"
            "   } else {\n"
            "      acc -= (s %% 17)\n"
            "   }\n"
            "   i += 1\n"
            "}\nprint(acc)\n",
            rounds, scale_for_salt(salt, 17, 3), bias,
            scale_for_salt(salt, 11, 5), bias + 7);
  } else if (strcmp(s, "torture-crc-mix-loop") == 0) {
    fputs("def data = ", f);
    emit_ny_array(f, c->values, n);
    fprintf(f,
            "\nmut int: crc = %d\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: idx = ((i + %d) %% %d)\n"
            "   def int: byte = ((get(data, idx, 0) + i) & 255)\n"
            "   crc = (((crc * 33) ^ byte) & 65535)\n"
            "   if((crc & 1) == 0){\n"
            "      crc = ((crc + 4129) & 65535)\n"
            "   } else {\n"
            "      crc = ((crc ^ 33800) & 65535)\n"
            "   }\n"
            "   i += 1\n}\nprint(crc)\n",
            (salt << 3) & 255, rounds, bias, n);
  } else {
    fputs("def src = ", f);
    emit_ny_array(f, c->values, n);
    fputs("\nmut tmp = ", f);
    emit_ny_zero_array(f, n);
    fputs("\nmut out = ", f);
    emit_ny_zero_array(f, n);
    fprintf(f,
            "\nmut int: acc = 0\nmut int: i = 0\nwhile(i < %d){\n"
            "   def int: v = get(src, i, 0)\n"
            "   tmp = set_idx(tmp, i, 0)\n"
            "   tmp = set_idx(tmp, i, (((v * %d) + i) %% 251))\n"
            "   out = set_idx(out, i, get(tmp, i, 0))\n"
            "   i += 1\n}\n"
            "mut int: j = 0\nwhile(j < %d){\n"
            "   def int: idx = ((j + %d) %% %d)\n"
            "   def int: old = get(out, idx, 0)\n"
            "   out = set_idx(out, idx, ((old + get(tmp, idx, 0)) %% 251))\n"
            "   acc += (get(out, idx, 0) + (j %% 7))\n"
            "   j += 1\n}\nprint(acc)\n",
            n, scale_for_salt(salt, 5, 2), rounds, bias, n);
  }
}

static void safe_case_name(const char *prefix, const char *shape, int idx,
                           char *out, size_t out_sz) {
  const char *raw = shape ? shape : "";
  if (prefix && strcmp(prefix, "stress") == 0 &&
      strncmp(raw, "stress-", 7) == 0)
    raw += 7;
  char safe[128];
  size_t j = 0;
  for (const unsigned char *p = (const unsigned char *)raw;
       *p && j + 1 < sizeof(safe); ++p) {
    if ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') ||
        (*p >= '0' && *p <= '9'))
      safe[j++] = (char)*p;
    else if (*p == '-' || *p == '_' || *p == '.')
      safe[j++] = '_';
  }
  safe[j] = '\0';
  snprintf(out, out_sz, "%s_%03d_%s", prefix && *prefix ? prefix : "nytrix",
           idx, safe[0] ? safe : "case");
}

static void fuzz_worker_corpus_meta(const char *generator,
                                    const gen_shape_t *shape, int idx,
                                    const char *schedule, char *method_out,
                                    size_t method_sz, char *source_out,
                                    size_t source_sz, char *prefix_out,
                                    size_t prefix_sz, char *name_out,
                                    size_t name_sz, char *emission_out,
                                    size_t emission_sz, char *schedule_out,
                                    size_t schedule_sz) {
  const char *method = fuzz_canonical_generator_method(generator);
  if (strcmp(method, "mixed") == 0)
    method = shape->generator;
  const char *source = source_kind_for_method(method, shape);
  const char *prefix = case_prefix_for_method(method);
  char name[160] = {0};
  safe_case_name(prefix, shape->name, idx, name, sizeof(name));
  const char *emission = emission_shape_name(shape->name);
  const char *sched = normalize_schedule(schedule);
  snprintf(method_out, method_sz, "%s", method);
  snprintf(source_out, source_sz, "%s", source);
  snprintf(prefix_out, prefix_sz, "%s", prefix);
  snprintf(name_out, name_sz, "%s", name);
  snprintf(emission_out, emission_sz, "%s", emission);
  snprintf(schedule_out, schedule_sz, "%s", sched);
#ifdef NY_TOOL_READ_WORKER
  if (!ny_use_read_worker)
    return;
  FILE *batch = ny_read_begin();
  FILE *reference = batch ? tmpfile() : NULL;
  char idx_b[32];
  snprintf(idx_b, sizeof(idx_b), "%d", idx);
  bool ok = reference && ny_read_field(batch, generator) &&
            ny_read_field(batch, shape->generator) &&
            ny_read_field(batch, shape->name) && ny_read_field(batch, idx_b) &&
            ny_read_field(batch, schedule) &&
            fprintf(reference, "%s\n%s\n%s\n%s\n%s\n%s\n", method, source,
                    prefix, name, emission, sched) > 0;
  char *validated =
      ok ? ny_read_verified(batch, "fuzz-corpus-meta", reference) : NULL;
  if (reference)
    fclose(reference);
  fclose(batch);
  if (!validated)
    return;
  char *lines[6] = {0};
  char *p = validated;
  int count = 0;
  while (count < 6) {
    lines[count++] = p;
    char *nl = strchr(p, '\n');
    if (!nl)
      break;
    *nl = '\0';
    p = nl + 1;
  }
  if (count == 6) {
    snprintf(method_out, method_sz, "%s", lines[0]);
    snprintf(source_out, source_sz, "%s", lines[1]);
    snprintf(prefix_out, prefix_sz, "%s", lines[2]);
    snprintf(name_out, name_sz, "%s", lines[3]);
    snprintf(emission_out, emission_sz, "%s", lines[4]);
    snprintf(schedule_out, schedule_sz, "%s", lines[5]);
  }
  free(validated);
#else
  (void)generator;
  (void)idx;
#endif
}

static const char *fuzz_worker_schedule(const char *schedule) {
  static _Thread_local char buf[32];
  gen_shape_t dummy;
  memset(&dummy, 0, sizeof(dummy));
  char method_b[32], source_b[96], prefix_b[32], name_b[160], emission_b[96],
      schedule_b[32];
  fuzz_worker_corpus_meta("", &dummy, 0, schedule, method_b,
                          sizeof(method_b), source_b, sizeof(source_b), prefix_b,
                          sizeof(prefix_b), name_b, sizeof(name_b), emission_b,
                          sizeof(emission_b), schedule_b, sizeof(schedule_b));
  snprintf(buf, sizeof(buf), "%s", schedule_b);
  return buf;
}

static void derive_case_params_fallback(const char *name, int seed, int idx,
                                        bool fast, bool insane, int *n_out,
                                        int *rounds_out, int *values_out,
                                        int *salt_out, int *bias_out) {
  uint64_t state = fnv1a64(name, strlen(name));
  state ^= (uint64_t)(seed + idx * 0x45D9F3B);
  state ^= (uint64_t)idx << 33;
  int n = insane ? rng_range(&state, 32, 96) : rng_range(&state, 5, 11);
  int rounds = insane ? rng_range(&state, 512, 4096) : rng_range(&state, 24, 72);
  if (fast && !insane && rounds > 32)
    rounds = 32;
  if (fast && insane && rounds > 1024)
    rounds = 1024;
  for (int i = 0; i < n; ++i)
    values_out[i] = rng_range(&state, 1, 31);
  *n_out = n;
  *rounds_out = rounds;
  *salt_out = rng_range(&state, 3, 47);
  *bias_out = rng_range(&state, 2, 19);
}

static bool parse_case_params(const char *text, int *n_out, int *rounds_out,
                              int *values_out, int *salt_out, int *bias_out) {
  if (!text || !*text)
    return false;
  long parsed[100];
  int count = 0;
  const char *p = text;
  while (*p) {
    char *end = NULL;
    long value = strtol(p, &end, 10);
    if (end == p || value < -2147483647L || value > 2147483647L ||
        count >= (int)(sizeof(parsed) / sizeof(parsed[0])))
      return false;
    parsed[count++] = value;
    if (*end == '\n')
      p = end + 1;
    else if (*end == '\0')
      p = end;
    else
      return false;
  }
  if (count < 4 || parsed[0] < 0 || parsed[0] > 96 ||
      count != (int)parsed[0] + 4)
    return false;
  int n = (int)parsed[0];
  if (parsed[1] < 0 || parsed[n + 2] < 0 || parsed[n + 3] < 0)
    return false;
  for (int i = 0; i < n; ++i)
    values_out[i] = (int)parsed[2 + i];
  *n_out = n;
  *rounds_out = (int)parsed[1];
  *salt_out = (int)parsed[n + 2];
  *bias_out = (int)parsed[n + 3];
  return true;
}

static void derive_case_params_checked(const char *name, int seed, int idx,
                                       bool fast, bool insane, int *n_out,
                                       int *rounds_out, int *values_out,
                                       int *salt_out, int *bias_out) {
  derive_case_params_fallback(name, seed, idx, fast, insane, n_out,
                              rounds_out, values_out, salt_out, bias_out);
#ifdef NY_TOOL_READ_WORKER
  if (!ny_use_read_worker || !name)
    return;
  FILE *reference = tmpfile();
  if (!reference)
    return;
  bool ok = fprintf(reference, "%d\n%d\n", *n_out, *rounds_out) > 0;
  for (int i = 0; i < *n_out && ok; ++i)
    ok = fprintf(reference, "%d\n", values_out[i]) > 0;
  ok = ok && fprintf(reference, "%d\n%d\n", *salt_out, *bias_out) > 0;
  FILE *batch = ok ? ny_read_begin() : NULL;
  if (!batch) {
    fclose(reference);
    return;
  }
  char seed_b[32], idx_b[32];
  snprintf(seed_b, sizeof(seed_b), "%d", seed);
  snprintf(idx_b, sizeof(idx_b), "%d", idx);
  ok = ny_read_field(batch, name) && ny_read_field(batch, seed_b) &&
       ny_read_field(batch, idx_b) && ny_read_field(batch, fast ? "1" : "0") &&
       ny_read_field(batch, insane ? "1" : "0");
  char *out = ok ? ny_read_verified(batch, "fuzz-case", reference) : NULL;
  fclose(batch);
  fclose(reference);
  if (!out)
    return;
  int n = 0, rounds = 0, values[96], salt = 0, bias = 0;
  bool parsed = parse_case_params(out, &n, &rounds, values, &salt, &bias);
  free(out);
  if (!parsed)
    return;
  *n_out = n;
  *rounds_out = rounds;
  for (int i = 0; i < n; ++i)
    values_out[i] = values[i];
  *salt_out = salt;
  *bias_out = bias;
#else
  (void)name;
  (void)seed;
  (void)idx;
  (void)fast;
  (void)insane;
#endif
}

static void init_gen_case(gen_case_t *c, const gen_shape_t *shape, int idx,
                          int seed, const char *profile,
                          const char *requested_generator, bool fast,
                          bool insane) {
  memset(c, 0, sizeof(*c));
  c->shape = shape;
  c->seed = seed + idx;
  c->index = idx;
  snprintf(c->profile, sizeof(c->profile), "%s", profile);
  char method_b[32], source_b[96], prefix_b[32], emission_b[96], sched_b[32];
  fuzz_worker_corpus_meta(requested_generator, shape, idx, "smart", method_b,
                          sizeof(method_b), source_b, sizeof(source_b), prefix_b,
                          sizeof(prefix_b), c->name, sizeof(c->name), emission_b,
                          sizeof(emission_b), sched_b, sizeof(sched_b));
  snprintf(c->generator, sizeof(c->generator), "%s", method_b);
  snprintf(c->method, sizeof(c->method), "%s", method_b);
  snprintf(c->source_kind, sizeof(c->source_kind), "%s", source_b);
  snprintf(c->emission_shape, sizeof(c->emission_shape), "%s", emission_b);
  c->insane = insane;
  derive_case_params_checked(shape->name, seed, idx, fast, insane, &c->n,
                             &c->rounds, c->values, &c->salt, &c->bias);
}

static bool write_case_file(const char *path,
                            void (*emit)(FILE *, const gen_case_t *),
                            const gen_case_t *c) {
  FILE *f = fopen(path, "wb");
  if (!f)
    return false;
  emit(f, c);
  bool ok = ferror(f) == 0;
  if (fclose(f) != 0)
    ok = false;
  return ok;
}

static void case_repro_command(const gen_case_t *c, char *out, size_t out_sz) {
  snprintf(out, out_sz,
           "./build/nytrix synth print --lang both --shape %s --generator %s "
           "--seed %d%s --out build/repro",
           c->shape->name, c->generator, c->seed, c->insane ? " --insane" : "");
}

static void write_case_ir(FILE *f, const gen_case_t *c) {
  char repro[512];
  case_repro_command(c, repro, sizeof(repro));
  fprintf(f, "{\n  \"ir_version\": 2,\n  \"name\": ");
  json_str(f, c->name);
  fprintf(f, ",\n  \"seed\": %d,\n  \"shape\": ", c->seed);
  json_str(f, c->shape->name);
  fprintf(f, ",\n  \"family\": ");
  json_str(f, c->shape->family);
  fprintf(f, ",\n  \"profile\": ");
  json_str(f, c->profile);
  fprintf(f, ",\n  \"generator\": ");
  json_str(f, c->generator);
  fprintf(f, ",\n  \"generator_kind\": ");
  json_str(f, c->generator);
  fprintf(f, ",\n  \"method\": ");
  json_str(f, c->method);
  fprintf(f, ",\n  \"source_kind\": ");
  json_str(f, c->source_kind);
  fprintf(f,
          ",\n  \"emitter_engine\": \"nytrix_core\",\n  \"insane\": %s,\n  "
          "\"features\": %s,\n  \"shape_source\": ",
          c->insane ? "true" : "false",
          c->shape->features[0] ? c->shape->features : "[]");
  json_str(f, c->shape->source);
  fprintf(f, ",\n  \"shape_hash\": ");
  json_str(f, c->shape->hash);
  fprintf(f, ",\n  \"shape_dsl_version\": 1,\n  \"template\": ");
  json_str(f, c->shape->name);
  fprintf(f, ",\n  \"repro_command\": ");
  json_str(f, repro);
  fprintf(f, ",\n  \"n\": %d,\n  \"rounds\": %d,\n  \"values\": [", c->n,
          c->rounds);
  for (int i = 0; i < c->n; ++i) {
    if (i)
      fputs(", ", f);
    fprintf(f, "%d", c->values[i]);
  }
  fprintf(f,
          "],\n  \"salt\": %d,\n  \"bias\": %d,\n  \"ast\": {},\n  \"safety\": "
          "{\"native_generator\": true, \"bounded_loops\": true, "
          "\"positive_mod_divisors\": true, \"array_bounds\": "
          "\"proven-inbounds-or-defaulted\", \"signed_overflow\": "
          "\"small-range\"},\n  \"effects\": {},\n  \"ast_summary\": {},\n  "
          "\"ir_ast_summary\": {},\n  \"validation\": {\"ok\": true, "
          "\"errors\": []}\n}\n",
          c->salt, c->bias);
}

static bool write_ir_file(const char *path, const gen_case_t *c) {
  FILE *f = fopen(path, "wb");
  if (!f)
    return false;
  write_case_ir(f, c);
  bool ok = ferror(f) == 0;
  if (fclose(f) != 0)
    ok = false;
  return ok;
}

int cmd_generate_batch(int argc, char **argv) {
  const char *shape_dir =
      arg_value(argc, argv, "--shape-dir", "etc/labs/tests/shapes");
  const char *profile = arg_value(argc, argv, "--profile", "balanced");
  const char *out_dir =
      arg_value(argc, argv, "--out", "build/generated/native");
  const char *generator = arg_value(argc, argv, "--generator", "mixed");
  const char *shape_name = arg_value(argc, argv, "--shape", "");
  const char *schedule =
      fuzz_worker_schedule(arg_value(argc, argv, "--schedule", "smart"));
  const char *method = fuzz_canonical_generator_method(generator);
  int seed = atoi(arg_value(argc, argv, "--seed", "1337"));
  int cases = atoi(arg_value(argc, argv, "--cases", "8"));
  bool fast = arg_flag(argc, argv, "--fast");
  bool insane = arg_flag(argc, argv, "--insane");
  bool list_shapes =
      arg_flag(argc, argv, "--list") || arg_flag(argc, argv, "--list-shapes");
  if (cases < 1)
    cases = 1;
  gen_shapes_t all;
  memset(&all, 0, sizeof(all));
  fuzz_walk_shape_files(shape_dir, visit_gen_shape, &all);
  gen_shape_t pool[128];
  int pool_n = collect_shapes(&all, pool, 128, generator, shape_name);
  if (list_shapes) {
    (void)rank_or_sort_shapes(pool, pool_n, 1, seed, profile, generator,
                              schedule, fast, NULL);
    print_shape_list_json(&all, pool, pool_n, shape_dir, profile, generator,
                          shape_name, method, schedule);
    return 0;
  }
  if (pool_n <= 0) {
    printf("{\"ok\":false,\"error\":\"no-shapes\",\"shape_dir\":");
    json_str(stdout, shape_dir);
    printf(",\"generator\":");
    json_str(stdout, generator);
    printf(",\"shape\":");
    json_str(stdout, shape_name);
    printf("}\n");
    return 1;
  }
  if (fast && cases > pool_n)
    cases = pool_n;
  if (!ny_mkdir_p(out_dir)) {
    printf("{\"ok\":false,\"error\":\"mkdir-failed\",\"out_dir\":");
    json_str(stdout, out_dir);
    printf("}\n");
    return 1;
  }

  printf("{\"ok\":true,\"engine\":\"nytrix_core\",\"out_dir\":");
  json_str(stdout, out_dir);
  printf(",\"profile\":");
  json_str(stdout, profile);
  printf(",\"generator\":");
  json_str(stdout, method);
  printf(",\"generator_kind\":");
  json_str(stdout, method);
  printf(",\"method\":");
  json_str(stdout, method);
  printf(",\"schedule\":");
  json_str(stdout, schedule);
  printf(",\"seed\":%d,\"insane\":%s,\"cases\":[", seed,
         insane ? "true" : "false");
  int *choices = NULL;
  (void)rank_or_sort_shapes(pool, pool_n, cases, seed, profile, generator,
                            schedule, fast, &choices);
  int emitted = 0;
  for (int i = 0; i < cases; ++i) {
    const gen_shape_t *shape = choices ? &pool[choices[i]]
        : choose_shape(pool, pool_n, i, seed, profile, fast, schedule, generator);
    if (!shape)
      continue;
    gen_case_t c;
    init_gen_case(&c, shape, i, seed, profile, generator, fast, insane);
    char *case_dir = NULL, *c_path = NULL, *ny_path = NULL, *ir_path = NULL;
    bool path_ok =
        asprintf(&case_dir, "%s/%s", out_dir, c.name) >= 0 &&
        asprintf(&c_path, "%s/%s.c", case_dir, c.name) >= 0 &&
        asprintf(&ny_path, "%s/%s.ny", case_dir, c.name) >= 0 &&
        asprintf(&ir_path, "%s/%s.nytrix.json", case_dir, c.name) >= 0;
    if (!path_ok || !ny_mkdir_p(case_dir) ||
        !write_case_file(c_path, emit_c_case, &c) ||
        !write_case_file(ny_path, emit_ny_case, &c) ||
        !write_ir_file(ir_path, &c)) {
      printf("%s{\"ok\":false,\"case\":", emitted ? "," : "");
      json_str(stdout, c.name);
      printf(",\"error\":\"write-failed\"}");
      free(case_dir);
      free(c_path);
      free(ny_path);
      free(ir_path);
      emitted++;
      continue;
    }
    printf("%s{\"ok\":true,\"name\":", emitted ? "," : "");
    json_str(stdout, c.name);
    printf(",\"seed\":%d,\"shape\":", c.seed);
    json_str(stdout, c.shape->name);
    printf(",\"family\":");
    json_str(stdout, c.shape->family);
    printf(",\"generator\":");
    json_str(stdout, c.generator);
    printf(",\"generator_kind\":");
    json_str(stdout, c.generator);
    printf(",\"method\":");
    json_str(stdout, c.method);
    printf(",\"schedule\":");
    json_str(stdout, schedule);
    printf(",\"source_kind\":");
    json_str(stdout, c.source_kind);
    printf(",\"insane\":%s", c.insane ? "true" : "false");
    printf(",\"features\":%s,\"shape_source\":",
           c.shape->features[0] ? c.shape->features : "[]");
    json_str(stdout, c.shape->source);
    printf(",\"shape_hash\":");
    json_str(stdout, c.shape->hash);
    printf(",\"shape_dsl_version\":1,\"template\":");
    json_str(stdout, c.shape->name);
    char repro[512];
    case_repro_command(&c, repro, sizeof(repro));
    printf(",\"repro_command\":");
    json_str(stdout, repro);
    printf(",\"c_source\":");
    json_str(stdout, c_path);
    printf(",\"ny_source\":");
    json_str(stdout, ny_path);
    printf(",\"nytrix_ir\":");
    json_str(stdout, ir_path);
    printf("}");
    free(case_dir);
    free(c_path);
    free(ny_path);
    free(ir_path);
    emitted++;
  }
  printf("],\"generated\":%d,\"selected_shape_count\":%d,\"shape_count\":%d}\n",
         emitted, pool_n, all.count);
  free(choices);
  return 0;
}
