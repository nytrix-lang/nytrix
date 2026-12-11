/* Markdown rendering of the recorded benchmark rows and diagnostics. */
enum { BR_MIN_SAMPLES = 3, BR_TOP = 5 };
static const double br_noise_multiplier = 2.0;

typedef enum {
  BR_NYR, BR_LLVM, BR_C, BR_GCC, BR_NYC, BR_ROUTES
} BenchReportRoute;

typedef struct {
  const char *name, *checksum;
  double ms, noise, compile_ms;
  int runs, rc, failures, fixture_timer, wrapper_timer, fallback, unstable;
} BenchReportSample;

static BenchReportSample bench_report_sample(const BenchRow *r,
                                             BenchReportRoute route) {
#define BR_SAMPLE(label, p, wrapper, fallback)                                    \
  (BenchReportSample){label, r->p##_checksum, r->p##_ms, r->p##_noise_pct,        \
      r->p##_compile_ms, r->p##_runs, r->p##_rc, r->p##_failures,                 \
      r->p##_fixture_timer, wrapper, fallback, r->p##_unstable}
  switch (route) {
  case BR_NYR: return BR_SAMPLE("NYR", ny, r->ny_wrapper_timer, r->ny_timer_fallback);
  case BR_LLVM: return BR_SAMPLE("LLVM", llvm, r->llvm_wrapper_timer, r->llvm_timer_fallback);
  case BR_C: return BR_SAMPLE("C", c, !r->c_fixture_timer, 0);
  case BR_GCC: return BR_SAMPLE("GCC", gcc, !r->gcc_fixture_timer, r->gcc_timer_fallback);
  case BR_NYC: return BR_SAMPLE("NYC", nyc, !r->nyc_fixture_timer, r->nyc_timer_fallback);
  default: return (BenchReportSample){0};
  }
#undef BR_SAMPLE
}

/* The report is deliberately more conservative than the console's display
 * filter: do not rank cross-timer comparisons, timer-floor results, or a
 * failed route.  Do not change any existing comparability/gate predicate.
 */
static bool bench_report_sample_valid(BenchReportSample s) {
  return s.runs > 0 && !s.rc && !s.failures && !s.fallback && !s.unstable &&
         s.checksum && *s.checksum && isfinite(s.ms) && bench_ratio_signal(s.ms);
}

static bool bench_report_pair_valid(BenchReportSample a, BenchReportSample b) {
  return bench_report_sample_valid(a) && bench_report_sample_valid(b) &&
         a.fixture_timer == b.fixture_timer &&
         !(a.fixture_timer && a.wrapper_timer) &&
         !(b.fixture_timer && b.wrapper_timer) &&
         (a.fixture_timer || (a.wrapper_timer && b.wrapper_timer)) &&
         !strcmp(a.checksum, b.checksum);
}

typedef enum {
  BR_FAILURE, BR_GAP, BR_BUDGET, BR_RECHECK, BR_CONTROL, BR_PARITY
} BenchReportKind;

typedef struct {
  const BenchRow *row;
  size_t id;
  BenchReportKind kind;
  BenchReportRoute best;
  double ratio, lost_ms, noise_ms;
  bool noise_clear, compile_hotspot;
  const char *reason;
} BenchReportItem;

static BenchReportItem bench_report_classify(const BenchRow *r, size_t id,
                                            double focus_pct) {
  BenchReportItem item = {.row = r, .id = id, .kind = BR_RECHECK,
                         .best = BR_ROUTES, .reason = "no comparable reference"};
  BenchReportSample ny = bench_report_sample(r, BR_NYR), best = {0};
  if (bench_row_correctness_failed(r)) {
    item.kind = BR_FAILURE;
    item.reason = "execution or checksum failure";
    return item;
  }
  if (bench_timer_floor_name(r->name)) {
    item.kind = BR_CONTROL;
    item.reason = "timer control";
    return item;
  }
  for (int i = BR_LLVM; i < BR_ROUTES; ++i) {
    BenchReportSample s = bench_report_sample(r, (BenchReportRoute)i);
    if (bench_report_pair_valid(ny, s) &&
        (item.best == BR_ROUTES || s.ms < best.ms)) {
      best = s;
      item.best = (BenchReportRoute)i;
    }
  }
  if (item.best != BR_ROUTES) {
    item.ratio = ny.ms / best.ms;
    item.lost_ms = ny.ms - best.ms;
    /* noise_pct is 1.4826*MAD/median, not a confidence interval. */
    item.noise_ms = br_noise_multiplier * (ny.ms * ny.noise + best.ms * best.noise) / 100.0;
    item.noise_clear = ny.runs >= BR_MIN_SAMPLES && best.runs >= BR_MIN_SAMPLES &&
        isfinite(item.noise_ms) && ny.noise >= 0.0 && best.noise >= 0.0 &&
        item.lost_ms > item.noise_ms;
  }
  if (r->budget_failed) {
    item.kind = BR_BUDGET;
    item.reason = "fixture budget miss";
  } else if (bench_row_unstable(r)) {
    item.reason = "unstable samples";
  } else if (ny.fallback || r->llvm_timer_fallback) {
    item.reason = "timer fallback present";
  } else if (bench_row_low_signal(r) || !bench_ratio_signal(ny.ms)) {
    item.reason = "timer floor or low-time route";
  } else if ((r->native_llvm_confirmation_seen &&
              r->native_llvm_confirmation_passed) ||
             (r->native_c_confirmation_seen &&
              r->native_c_confirmation_passed)) {
    /* A passed isolated confirmation supplies a ratio, not two replacement
     * medians. Never multiply one old median by that ratio to invent time.
     * A failed confirmation leaves the row to the ordinary gap ranking. */
    item.reason = r->native_c_confirmation_seen &&
                          !r->native_llvm_confirmation_seen
                      ? "isolated C confirmation"
                      : "isolated LLVM confirmation";
  } else if (item.best != BR_ROUTES) {
    if (ny.runs < BR_MIN_SAMPLES || best.runs < BR_MIN_SAMPLES || !isfinite(item.noise_ms) ||
        ny.noise < 0.0 || best.noise < 0.0) {
      item.reason = "insufficient samples or missing noise estimate";
    } else if (item.lost_ms <= 0.0 || item.ratio < 1.0 + focus_pct / 100.0) {
      item.kind = BR_PARITY;
      item.reason = "below focus threshold";
    } else if (!item.noise_clear) {
      item.reason = "gap within noise";
    } else {
      item.kind = BR_GAP;
      item.reason = "above focus and noise thresholds";
    }
  }
  return item;
}

static int bench_report_order(const void *av, const void *bv) {
  const BenchReportItem *a = av, *b = bv;
  if (a->kind != b->kind)
    return a->kind < b->kind ? -1 : 1;
  if (a->lost_ms != b->lost_ms)
    return a->lost_ms > b->lost_ms ? -1 : 1;
  int path = strcmp(a->row->path, b->row->path);
  return path ? path : (a->id > b->id) - (a->id < b->id);
}

static const char *bench_report_kind_name(BenchReportKind kind) {
  switch (kind) {
  case BR_FAILURE: return "FAIL";
  case BR_GAP: return "gap";
  case BR_BUDGET: return "budget";
  case BR_RECHECK: return "recheck";
  case BR_CONTROL: return "control";
  default: return "below threshold";
  }
}

/* Escape arbitrary fixture paths, diagnostics and checksums in table cells
 * and headings.  No Markdown or HTML from source files becomes markup. */
static void bench_report_cell(FILE *f, const char *s) {
  if (!s || !*s) {
    fputs("n/a", f);
    return;
  }
  for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
    switch (*p) {
    case '&': fputs("&amp;", f); break;
    case '<': fputs("&lt;", f); break;
    case '>': fputs("&gt;", f); break;
    case '|': case '\\': case '`': case '*': case '_': case '[': case ']':
    case '#': case '~': fputc('\\', f); fputc(*p, f); break;
    default: fputc(*p < 32 || *p == 127 ? ' ' : *p, f); break;
    }
  }
}

static void bench_report_time(FILE *f, double ms, bool available) {
  char text[32];
  if (!available || !isfinite(ms) || ms < 0.0) {
    fputs("n/a", f);
    return;
  }
  bench_ms_text(ms, true, text, sizeof(text));
  fputs(text, f);
}

static void bench_report_ratio(FILE *f, uint64_t a, uint64_t b, bool available) {
  if (available && b)
    fprintf(f, "%.2fx", (double)a / (double)b);
  else
    fputs("n/a", f);
}

static void bench_report_metadata(FILE *f, const BenchEnvironment *env,
                                  const char *json_path, double focus_pct,
                                  bool failed, bool gates_failed) {
  fputs("# Nytrix benchmark report\n\n", f);
  fprintf(f, "**Result:** %s | **Performance gates:** %s\n\n",
          failed ? "FAIL" : "PASS", gates_failed ? "failed" : "no enforced failure");
  fputs("- Compiler revision: ", f); bench_report_cell(f, env->compiler_revision);
  fputs("; binary fingerprint: ", f); bench_report_cell(f, env->compiler_binary_fnv64);
  fputs(".\n- Host: ", f); bench_report_cell(f, env->cpu_model);
  fputs("; target: ", f); bench_report_cell(f, env->target);
  fputs("; engine: ", f); bench_report_cell(f, bench_engine_label(env->engine));
  fputs("; opt/profile/tier/cache: ", f); bench_report_cell(f, env->opt_level);
  fputc('/', f); bench_report_cell(f, env->profile); fputc('/', f);
  bench_report_cell(f, env->tier); fputc('/', f); bench_report_cell(f, env->cache);
  fprintf(f, ".\n- Sampling: %d runs + %d warmups; workers %d (fixtures), %d (routes).\n",
          env->samples, env->warmups, env->fixture_workers, env->route_workers);
  fputs("- Host C: ", f); bench_report_cell(f, env->c_compiler_version);
  fputs("; flags: ", f); bench_report_cell(f, env->c_flags);
  fputs(".\n- GCC: ", f); bench_report_cell(f, env->gcc_compiler_version);
  fputs("; flags: ", f); bench_report_cell(f, env->gcc_flags);
  fputs(".\n- NYC: ", f); bench_report_cell(f, env->nyc_compiler_version);
  fputs("; flags: ", f); bench_report_cell(f, env->nyc_flags);
  fputs(".\n- Measurement data: embedded below", f);
  if (json_path && *json_path) { fputs("; JSON output: ", f); bench_report_cell(f, json_path); }
  fprintf(f, ".\n- Focus threshold: %.0f%%; noise margin: %gx combined robust MAD; minimum samples: %d.\n"
          "- Counter scope: separate AOT process runs (NYR / LLVM).\n\n",
          focus_pct, br_noise_multiplier, BR_MIN_SAMPLES);
}

/* Keep compile work independent of execution gaps. Use the actual measured
 * optimization phase when present, never treat a warm-cache total as a pass
 * profile. Rank up to five non-failing fixtures by that phase. */
static void bench_report_compile_focus(FILE *f, BenchReportItem *items, size_t n) {
  fputs("\n## Compile hotspots\n\n"
        "NYR optimization-phase medians, descending.\n\n"
        "| Fixture | Optimization | NYR compile | LLVM compile |\n"
        "| --- | ---: | ---: | ---: |\n", f);
  size_t shown = 0;
  for (; shown < BR_TOP; ++shown) {
    size_t pick = n;
    for (size_t i = 0; i < n; ++i) {
      double ms = items[i].row->ny_opt_ms;
      if (items[i].kind == BR_FAILURE || items[i].compile_hotspot ||
          !isfinite(ms) || ms <= 0.0)
        continue;
      if (pick == n || ms > items[pick].row->ny_opt_ms)
        pick = i;
    }
    if (pick == n) break;
    BenchReportItem *it = &items[pick];
    const BenchRow *r = it->row;
    it->compile_hotspot = true;
    fprintf(f, "| [F%zu](#fixture-%zu) ", it->id, it->id);
    bench_report_cell(f, r->path);
    fputs(" | ", f); bench_report_time(f, r->ny_opt_ms, true);
    fputs(" | ", f); bench_report_time(f, r->ny_compile_ms, r->ny_compile_ms > 0.0);
    fputs(" | ", f); bench_report_time(f, r->llvm_compile_ms, r->llvm_compile_ms > 0.0);
    fputs(" |\n", f);
  }
  if (!shown) fputs("\nOptimization-phase timings unavailable.\n", f);
}

static void bench_report_summary(FILE *f, const BenchReportItem *items, size_t n) {
  size_t counts[BR_PARITY + 1] = {0};
  double total_gap = 0.0, top_gap = 0.0;
  size_t gap_count = 0;
  for (size_t i = 0; i < n; ++i) {
    counts[items[i].kind]++;
    if (items[i].kind == BR_GAP) {
      total_gap += items[i].lost_ms;
      if (gap_count++ < BR_TOP) top_gap += items[i].lost_ms;
    }
  }
  fprintf(f, "## Summary\n\n%zu fixtures: **%zu correctness failures**, "
          "**%zu ranked gaps**, %zu budget misses, %zu to recheck, "
          "%zu timer controls, %zu below threshold.\n\n", n, counts[BR_FAILURE],
          counts[BR_GAP], counts[BR_BUDGET], counts[BR_RECHECK],
          counts[BR_CONTROL], counts[BR_PARITY]);
  if (total_gap > 0.0) {
    fprintf(f, "Sum of ranked losses: **%.3f ms**; top-%d share: **%.1f%%**.\n\n",
            total_gap, BR_TOP, 100.0 * top_gap / total_gap);
  }
  fputs("## Runtime gaps\n\n", f);
  fputs("| Fixture | NYR | Best reference | Lost ms | Ratio | 2x noise ms | Insns / LLVM | Cycles / LLVM |\n"
        "| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: |\n", f);
  for (size_t i = 0; i < n; ++i) {
    const BenchReportItem *it = &items[i];
    if (it->kind != BR_GAP) continue;
    const BenchRow *r = it->row;
    BenchReportSample best = bench_report_sample(r, it->best);
    fprintf(f, "| [F%zu](#fixture-%zu) ", it->id, it->id);
    bench_report_cell(f, r->path);
    fputs(" | ", f); bench_report_time(f, r->ny_ms, true);
    fprintf(f, " | %s ", best.name); bench_report_time(f, best.ms, true);
    fprintf(f, " | %.6g | %.2fx | %.6g | ", it->lost_ms, it->ratio, it->noise_ms);
    bool counters = r->ny_hw_counters_seen && r->llvm_hw_counters_seen;
    bench_report_ratio(f, r->ny_hw_instructions, r->llvm_hw_instructions, counters);
    fputs(" | ", f); bench_report_ratio(f, r->ny_hw_cycles, r->llvm_hw_cycles, counters);
    fputs(" |\n", f);
  }
  if (!gap_count) fputs("\nNo gaps above the focus and noise thresholds.\n", f);
  fputs("\n## Excluded comparisons\n\n"
        "| Fixture | Status | Reason | Original ratio | Confirmed ratio |\n"
        "| --- | --- | --- | ---: | ---: |\n", f);
  for (size_t i = 0; i < n; ++i) {
    const BenchReportItem *it = &items[i];
    if (it->kind != BR_FAILURE && it->kind != BR_BUDGET && it->kind != BR_RECHECK)
      continue;
    fprintf(f, "| [F%zu](#fixture-%zu) ", it->id, it->id);
    bench_report_cell(f, it->row->path);
    fprintf(f, " | %s | %s | ", bench_row_status(it->row), it->reason);
    if (it->best != BR_ROUTES) fprintf(f, "%.2fx", it->ratio);
    else fputs("n/a", f);
    fputs(" | ", f);
    /* An isolated re-run adjudicates a parallel timing spike; show every
     * confirmation the run recorded, with the route it measured. */
    bool any = false;
    if (it->row->native_llvm_confirmation_seen) {
      fprintf(f, "LLVM %.2fx (%s)",
              it->row->native_llvm_confirmation_ratio,
              it->row->native_llvm_confirmation_passed ? "passed" : "not passed");
      any = true;
    }
    if (it->row->native_c_confirmation_seen) {
      fprintf(f, "%sC %.2fx (%s)", any ? "; " : "",
              it->row->native_c_confirmation_ratio,
              it->row->native_c_confirmation_passed ? "passed" : "not passed");
      any = true;
    }
    if (!any) fputs("n/a", f);
    fputs(" |\n", f);
  }
  if (!counts[BR_FAILURE] && !counts[BR_BUDGET] && !counts[BR_RECHECK])
    fputs("\nNo correctness, budget or measurement exclusions.\n", f);
  fputs("\n## All measured fixtures\n\n"
        "Runtime medians; n/a = unavailable.\n\n"
        "| Fixture | Status | NYR | LLVM | C | GCC | NYC | NYR compile | LLVM compile | Insns/LLVM | Cycles/LLVM |\n"
        "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n", f);
  for (size_t i = 0; i < n; ++i) {
    const BenchReportItem *it = &items[i];
    fprintf(f, "| [F%zu](#fixture-%zu) ", it->id, it->id);
    bench_report_cell(f, it->row->path);
    fprintf(f, " | %s |", bench_report_kind_name(it->kind));
    for (int route = 0; route < BR_ROUTES; ++route) {
      BenchReportSample s = bench_report_sample(it->row, (BenchReportRoute)route);
      fputc(' ', f); bench_report_time(f, s.ms, s.runs > 0); fputs(" |", f);
    }
    fputc(' ', f); bench_report_time(f, it->row->ny_compile_ms, it->row->ny_compile_ms > 0.0);
    fputs(" | ", f); bench_report_time(f, it->row->llvm_compile_ms, it->row->llvm_compile_ms > 0.0);
    bool counters = it->row->ny_hw_counters_seen && it->row->llvm_hw_counters_seen;
    fputs(" | ", f); bench_report_ratio(f, it->row->ny_hw_instructions,
                                      it->row->llvm_hw_instructions, counters);
    fputs(" | ", f); bench_report_ratio(f, it->row->ny_hw_cycles,
                                      it->row->llvm_hw_cycles, counters);
    fputs(" |\n", f);
  }
}

/* The diagnostic compiler's textual pass table is per optimization unit.
 * Pick one complete table with the largest reported total; never add the
 * overlapping before/after-inline snapshots or infer hidden pass times. */
typedef struct {
  char name[64];
  double ms;
  char sign;
  size_t max_delta, repeats;
} BenchReportPass;

typedef struct {
  double total_ms;
  size_t tables, before, after, quiet_rows;
  double quiet_ms;
  bool has_shape;
  BenchReportPass top[BR_TOP];
} BenchReportPasses;

static void bench_report_top_pass(BenchReportPasses *p, const BenchReportPass *pass) {
  for (size_t i = 0; i < sizeof(p->top) / sizeof(p->top[0]); ++i) {
    if (!p->top[i].name[0] || pass->ms > p->top[i].ms) {
      for (size_t j = sizeof(p->top) / sizeof(p->top[0]) - 1; j > i; --j)
        p->top[j] = p->top[j - 1];
      p->top[i] = *pass;
      break;
    }
  }
}

static BenchReportPasses bench_report_passes(const char *text) {
  BenchReportPasses best = {0}, current = {0};
  bool active = false;
  BenchReportPass *by_name = NULL;
  size_t names = 0, capacity = 0;
  if (!text) return best;
  bool full = strstr(text, "\npass-record ") != NULL || !strncmp(text, "pass-record ", 12);
  for (const char *line = text; *line;) {
    const char *end = strchr(line, '\n');
    size_t len = end ? (size_t)(end - line) : strlen(line);
    char buf[256];
    size_t used = len < sizeof(buf) - 1 ? len : sizeof(buf) - 1;
    memcpy(buf, line, used); buf[used] = 0;
    size_t before, after;
    BenchReportPass record = {0};
    char status[16];
    double full_total;
    if (sscanf(buf, "pass-record %63s %15s %lf i%zu->%zu", record.name,
               status, &record.ms, &before, &after) == 5 && isfinite(record.ms) && record.ms >= 0.0) {
      if (!active) current = (BenchReportPasses){.before = before, .has_shape = true};
      active = true;
      current.after = after;
      record.sign = after < before ? '-' : after > before ? '+' : '=';
      record.max_delta = after < before ? before - after : after - before;
      record.repeats = 1;
      if (!strcmp(status, "ok")) {
        size_t k = 0;
        while (k < names && strcmp(by_name[k].name, record.name)) ++k;
        if (k == names && names == capacity) {
          size_t cap = capacity ? capacity * 2 : 32;
          BenchReportPass *grown = cap > capacity && cap <= SIZE_MAX / sizeof(*grown) ?
              realloc(by_name, cap * sizeof(*grown)) : NULL;
          if (!grown) { free(by_name); return (BenchReportPasses){0}; }
          by_name = grown; capacity = cap;
        }
        if (k == names) by_name[names++] = record;
        else {
          by_name[k].ms += record.ms;
          ++by_name[k].repeats;
          if (record.max_delta > by_name[k].max_delta)
            by_name[k].max_delta = record.max_delta;
          if (record.sign != by_name[k].sign) by_name[k].sign = '~';
        }
      }
    } else if (sscanf(buf, "pass-total %lf ms", &full_total) == 1 && active &&
               isfinite(full_total) && full_total >= 0.0) {
      for (size_t k = 0; k < names; ++k) bench_report_top_pass(&current, &by_name[k]);
      names = 0;
      size_t count = best.tables + 1;
      if (!best.tables || full_total > best.total_ms) { best = current; best.total_ms = full_total; }
      best.tables = count;
      active = false; current = (BenchReportPasses){0};
    } else if (!full && sscanf(buf, "nyr optimize %zu\342\206\222%zu inst", &before, &after) == 2) {
      current = (BenchReportPasses){.before = before, .after = after, .has_shape = true};
      active = true;
    } else if (!full && !strncmp(buf, "nyr passes ", 11)) {
      if (!active) current = (BenchReportPasses){0};
      active = true;
    } else if (!full && active && buf[0] == ' ' && buf[1] == ' ') {
      BenchReportPass pass = {0};
      double ms;
      int matched = 0;
      if (sscanf(buf, " total %lf ms%n", &ms, &matched) == 1 && matched &&
          isfinite(ms) && ms >= 0.0) {
        size_t count = best.tables + 1;
        if (!best.tables || ms > best.total_ms) {
          best = current;
          best.total_ms = ms;
        }
        best.tables = count;
        active = false;
        current = (BenchReportPasses){0};
      } else if (sscanf(buf, " (quiet: %zu row", &current.quiet_rows) == 1 &&
                 !strncmp(buf, "  (quiet: ", 10)) {
        const char *comma = strchr(buf, ',');
        if (comma && sscanf(comma, ", %lfms", &ms) == 1 && isfinite(ms) && ms >= 0.0)
          current.quiet_ms = ms;
      } else if (sscanf(buf, " %63s %lf %c%zu", pass.name, &pass.ms,
                        &pass.sign, &pass.max_delta) == 4 &&
                 (pass.sign == '+' || pass.sign == '-' || pass.sign == '=') &&
                 isfinite(pass.ms) && pass.ms >= 0.0 &&
                 (isalpha((unsigned char)pass.name[0]) || pass.name[0] == '_')) {
        const char *count = strstr(buf, "(\303\227");
        if (count) (void)sscanf(count, "(\303\227%zu)", &pass.repeats);
        bench_report_top_pass(&current, &pass);
      }
    }
    line += len + (end != NULL);
  }
  free(by_name);
  return best;
}

/* Split the captured trace into contiguous units, preserving every byte of
 * printable evidence once. Unknown output stays in its original unit. */
enum {
  /* One optimization unit's NYIR listing, and one fixture's whole trace,
   * are capped so a single generated dump cannot dominate the report.
   * Full untruncated captures stay available via NYTRIX_BENCH_DEBUG_FILTER
   * or a targeted single-fixture run. */
  BR_TRACE_UNIT_CAP = 64 * 1024,
  BR_TRACE_TOTAL_CAP = 96 * 1024,
  BR_LLVM_IR_CAP = 48 * 1024,
  BR_TRACE_MAX_UNITS = 512
};

typedef struct {
  size_t start, len;
  bool mixed, superseded;
  size_t final_unit;
  char name[128];
} BenchReportTraceUnit;

/* The unit name is the final `nyr <name> Nv Ni` line inside the unit. */
static void bench_report_trace_unit_name(const char *text, size_t len,
                                         char *name, size_t namecap) {
  name[0] = 0;
  for (const char *p = text; p < text + len;) {
    const char *e = memchr(p, '\n', (size_t)(text + len - p));
    size_t n = e ? (size_t)(e - p) : (size_t)(text + len - p);
    if (n >= 4 && !memcmp(p, "nyr ", 4)) {
      char fn[128];
      int vals;
      size_t insts;
      if (sscanf(p, "nyr %127s %dv %zui", fn, &vals, &insts) == 3 &&
          strcmp(fn, "<before>") != 0)
        snprintf(name, namecap, "%s", fn);
    }
    p += n + (e != NULL);
  }
}

static void bench_report_trace_unit(FILE *f, const char *text, size_t len,
                                    size_t ordinal, bool mixed, size_t cap) {
  if (!len) return;
  char heading[256];
  if (mixed) {
    char fn[128];
    if (sscanf(text, "== %127s", fn) == 1 || sscanf(text, "=[mixed] %127s", fn) == 1)
      snprintf(heading, sizeof(heading), "Machine emission %zu: %s", ordinal, fn);
    else
      snprintf(heading, sizeof(heading), "Machine emission %zu (MIR / native)", ordinal);
  } else {
    char name[128] = "";
    size_t passes = 0, before = 0, after = 0;
    double total = 0.0;
    for (const char *p = text; p < text + len;) {
      const char *e = memchr(p, '\n', (size_t)(text + len - p));
      size_t n = e ? (size_t)(e - p) : (size_t)(text + len - p);
      if (n >= 12 && !memcmp(p, "pass-record ", 12)) ++passes;
      if (n >= 4 && !memcmp(p, "nyr ", 4)) {
        char fn[128]; int vals; size_t insts;
        if (sscanf(p, "nyr %127s %dv %zui", fn, &vals, &insts) == 3) {
          if (!strcmp(fn, "<before>")) before = insts;
          else { snprintf(name, sizeof(name), "%s", fn); after = insts; }
        }
      }
      if (n >= 11 && !memcmp(p, "pass-total ", 11)) (void)sscanf(p + 11, "%lf", &total);
      p += n + (e != NULL);
    }
    if (passes && name[0])
      snprintf(heading, sizeof(heading), "NYIR %zu: %s (%zu -> %zu inst; %zu passes; %.3f ms)",
               ordinal, name, before, after, passes, total);
    else if (passes)
      snprintf(heading, sizeof(heading), "NYIR %zu: %zu pass records (%.3f ms)", ordinal, passes, total);
    else
      snprintf(heading, sizeof(heading), "Compiler output %zu%s%s", ordinal,
               name[0] ? ": " : "", name);
  }
  bench_report_block_n_cap(f, heading, "text", text, len, cap);
}

static void bench_report_trace(FILE *f, const char *text) {
  if (!text || !*text) {
    bench_report_block(f, "Native diagnostic output", "text", text);
    return;
  }
  /* The diagnostic compile captures every unit twice (pre- and post-inline
   * pipeline snapshots).  Keep only the final capture per function name so
   * the report carries each function's evidence once. */
  BenchReportTraceUnit *units = calloc(BR_TRACE_MAX_UNITS, sizeof(*units));
  if (!units) {
    bench_report_block_n_cap(f, "NYIR trace (uncapped fallback)", "text", text,
                             strlen(text), BR_TRACE_TOTAL_CAP);
    return;
  }
  size_t count = 0;
  bool overflow = false;
  size_t start = 0;
  bool mixed = false;
  const size_t total_len = strlen(text);
  for (const char *p = text; *p && !overflow;) {
    const char *end = strchr(p, '\n');
    size_t n = end ? (size_t)(end - p) : strlen(p);
    bool before = n >= 12 && !memcmp(p, "nyr <before>", 12);
    bool machine = (n >= 9 && !memcmp(p, "=[mixed] ", 9)) ||
                   (n >= 3 && !memcmp(p, "== ", 3));
    if ((before || machine) && (size_t)(p - text) != start) {
      if (count == BR_TRACE_MAX_UNITS) { overflow = true; break; }
      units[count].start = start;
      units[count].len = (size_t)(p - text) - start;
      units[count].mixed = mixed;
      ++count;
    }
    if (before || machine) {
      start = (size_t)(p - text);
      mixed = machine;
    }
    p += n + (end != NULL);
  }
  if (!overflow && total_len > start) {
    if (count == BR_TRACE_MAX_UNITS) overflow = true;
    else {
      units[count].start = start;
      units[count].len = total_len - start;
      units[count].mixed = mixed;
      ++count;
    }
  }
  for (size_t i = 0; i < count; ++i)
    bench_report_trace_unit_name(text + units[i].start, units[i].len,
                                 units[i].name, sizeof(units[i].name));
  /* Later units with the same function name supersede earlier snapshots. */
  for (size_t i = 0; i < count; ++i) {
    if (!units[i].name[0] || units[i].mixed) continue;
    for (size_t j = i + 1; j < count; ++j) {
      if (units[j].name[0] && !strcmp(units[j].name, units[i].name)) {
        units[i].superseded = true;
        units[i].final_unit = j;
        break;
      }
    }
  }
  fputs("\n<details><summary>NYIR, CFG and pass trace</summary>\n", f);
  size_t ordinal = 0, budget = BR_TRACE_TOTAL_CAP;
  for (size_t i = 0; i < count; ++i) {
    BenchReportTraceUnit *u = &units[i];
    if (u->superseded) {
      fprintf(f, "\nNYIR capture for `%s` superseded by unit %zu "
                 "(final pipeline snapshot kept).\n", u->name,
              u->final_unit + 1);
      continue;
    }
    if (budget < 4096) {
      fprintf(f, "\nCompiler output %zu (%s): omitted, trace byte budget "
                 "exhausted.\n", ++ordinal, u->name[0] ? u->name : "unnamed");
      continue;
    }
    size_t cap = u->len < budget ? u->len : budget;
    ++ordinal;
    bench_report_trace_unit(f, text + u->start, u->len, ordinal, u->mixed, cap);
    budget -= cap;
  }
  if (overflow)
    fprintf(f, "\nTrace exceeded %zu units; remaining output omitted.\n",
            (size_t)BR_TRACE_MAX_UNITS);
  fputs("\n</details>\n", f);
  free(units);
}

static char *bench_report_capture_ir(const BenchEnvironment *env, const char *bin,
                                     const char *ny_path, int *rc, BenchReportCapture *state) {
  char object[PATH_MAX], profile[96], tier[96];
  *rc = -1;
  if (make_test_capture_path(object, sizeof(object), "bench-report-object") < 0)
    return NULL;
  snprintf(profile, sizeof(profile), "--opt-profile=%s", env->profile);
  snprintf(tier, sizeof(tier), "--native-tier=%s", env->tier);
  /* Mixed NYIR/MIR/native disassembly dominates report size (about 37 text
   * bytes per byte of native code) without explaining a runtime gap, so the
   * default capture is IR plus pass records only.  Set
   * NYTRIX_BENCH_REPORT_MIXED=1 to keep the correlated disassembly. */
  bool want_mixed = getenv("NYTRIX_BENCH_REPORT_MIXED") != NULL;
  const char *debug_filter = getenv("NYTRIX_BENCH_DEBUG_FILTER");
  char filter_arg[1024];
  char *extra[10];
  int extra_n = 0;
  if (want_mixed) extra[extra_n++] = (char *)"--mixed-disasm";
  extra[extra_n++] = (char *)"--nyr-dump=full";
  extra[extra_n++] = (char *)"-emit-only";
  extra[extra_n++] = (char *)"-o";
  extra[extra_n++] = object;
  extra[extra_n++] = profile;
  extra[extra_n++] = tier;
  extra[extra_n++] = (char *)"--color=never";
  if (debug_filter && *debug_filter) {
    int fn = snprintf(filter_arg, sizeof(filter_arg), "%s%s",
                      strncmp(debug_filter, "--dbg-filter=", 13) ? "--dbg-filter=" : "",
                      debug_filter);
    if (fn < 0 || (size_t)fn >= sizeof(filter_arg)) {
      remove(object);
      return NULL;
    }
    extra[extra_n++] = filter_arg;
  }
  extra[extra_n] = NULL;
  /* A fresh emit-only native diagnostic compile: do not execute the workload
   * again and do not conflate these pass timings with benchmark samples. */
  char *argv[40];
  int n = bench_ny_argv(argv, bin, env->opt_level, "opt", "native", env->target);
  for (size_t i = 0; extra[i] && n < 38; ++i) argv[n++] = extra[i];
  argv[n++] = (char *)ny_path;
  argv[n] = NULL;
  char capture[PATH_MAX];
  if (make_test_capture_path(capture, sizeof(capture), "bench-report-ir") < 0) {
    remove(object);
    return NULL;
  }
  *rc = bench_report_run_capture(state, "NYR full IR / MIR / assembly", argv, capture);
  char *text = read_whole_file(capture);
  remove(capture);
  remove(object);
  return text;
}

static void bench_report_detail(FILE *f, const BenchReportItem *it,
                                const BenchEnvironment *env, const char *bin, BenchReportCapture *state) {
  const BenchRow *r = it->row;
  fprintf(f, "\n<a id=\"fixture-%zu\"></a>\n### F%zu ", it->id, it->id);
  bench_report_cell(f, r->path);
  fprintf(f, " — %s\n\n<details><summary>Measurements and compiler artifacts</summary>\n\n", bench_report_kind_name(it->kind));
  fputs("| Route | Median | Samples | Noise | Timer | rc / failures | Checksum |\n"
        "| --- | ---: | ---: | ---: | --- | --- | --- |\n", f);
  for (int route = 0; route < BR_ROUTES; ++route) {
    BenchReportSample s = bench_report_sample(r, (BenchReportRoute)route);
    fprintf(f, "| %s | ", s.name); bench_report_time(f, s.ms, s.runs > 0);
    fprintf(f, " | %d | ", s.runs);
    if (s.runs >= BR_MIN_SAMPLES && isfinite(s.noise) && s.noise >= 0.0) fprintf(f, "%.2f%%", s.noise);
    else fputs("n/a", f);
    fprintf(f, " | %s | %d / %d | ", s.fallback ? "fallback" :
            s.fixture_timer ? "fixture" : s.runs && s.wrapper_timer ? "wrapper" : "n/a",
            s.rc, s.failures);
    bench_report_cell(f, s.checksum); fputs(" |\n", f);
  }
  if (r->native_llvm_confirmation_seen)
    fprintf(f, "\nIsolated LLVM confirmation: %.2fx (%s); original medians unchanged.\n",
            r->native_llvm_confirmation_ratio,
            r->native_llvm_confirmation_passed ? "passed" : "not passed");
  if (r->gcc_note[0]) { fputs("\nGCC: ", f); bench_report_cell(f, r->gcc_note); fputc('\n', f); }
  if (r->nyc_note[0]) { fputs("\nNYC: ", f); bench_report_cell(f, r->nyc_note); fputc('\n', f); }
  if (r->ny_hw_counters_seen || r->llvm_hw_counters_seen) {
    fputs("\nCounters (AOT process, NYR / LLVM): ", f);
#define BR_COUNTER(label, field) do {                                              \
    fputs(label, f);                                                               \
    if (r->ny_hw_counters_seen) fprintf(f, "%" PRIu64, r->ny_hw_##field);          \
    else fputs("n/a", f);                                                          \
    fputc('/', f);                                                                 \
    if (r->llvm_hw_counters_seen) fprintf(f, "%" PRIu64, r->llvm_hw_##field);      \
    else fputs("n/a", f);                                                          \
  } while (0)
    BR_COUNTER("instructions ", instructions); BR_COUNTER("; cycles ", cycles);
    BR_COUNTER("; branches ", branches);
    BR_COUNTER("; branch misses ", branch_misses); BR_COUNTER("; cache misses ", cache_misses);
#undef BR_COUNTER
    if (r->ny_hw_counters_seen && r->llvm_hw_counters_seen && r->ny_hw_cycles && r->llvm_hw_cycles)
      fprintf(f, "; IPC %.2f/%.2f", (double)r->ny_hw_instructions / r->ny_hw_cycles,
              (double)r->llvm_hw_instructions / r->llvm_hw_cycles);
    fputs(".\n", f);
  } else fputs("\nHardware counters unavailable.\n", f);
  if (r->ny_static_metrics_seen)
    fprintf(f, "Static metrics: spills/reloads %zu/%zu; vectorized/attempted %zu/%zu; "
            "direct/indirect calls %zu/%zu; bounds checks %zu; heap sites %zu; "
            "dynamic ops %zu; alias unresolved %zu.\n",
            r->ny_spills, r->ny_reloads, r->ny_vectorized, r->ny_vector_attempted,
            r->ny_direct_calls, r->ny_indirect_calls, r->ny_bounds_checks,
            r->ny_heap_allocations, r->ny_dynamic_ops, r->ny_alias_unresolved);
  if (r->ny_code_bytes_seen)
    fprintf(f, "Native code size: %zu bytes.\n", r->ny_code_bytes);
  if (r->ny_runtime_counters_seen)
    fprintf(f, "Runtime allocations/reallocations: %zu/%zu (separate counter run).\n",
            r->ny_runtime_alloc_count, r->ny_runtime_realloc_count);
  char *fixture = read_whole_file(r->path);
  bench_report_block(f, "Original fixture and expectations (.nshape)", "text", fixture);
  char *c = bench_c_block(r->path);
  char *wrapped = c ? bench_wrap_c_source(c) : NULL;
  if (wrapped)
    bench_report_block(f, "Compiled C source", "c", wrapped);
  free(wrapped); free(c);
  char *ny_path = bench_materialize_ny(r->path);
  char *ny = ny_path ? read_whole_file(ny_path) : NULL;
  bench_report_block(f, "Compiled Ny source", "ny", ny);
  free(ny); free(fixture);
  int rc = -1;
  char *log = ny_path ? bench_report_capture_ir(env, bin, ny_path, &rc, state) : NULL;
  fprintf(f, "\nNative diagnostic: %s (exit %d).\n",
          rc == 0 && log && *log ? "complete" : rc == NY_TEST_TIMEOUT_RC ? "timed out; partial capture" :
          "incomplete", rc);
  const char *filter = getenv("NYTRIX_BENCH_DEBUG_FILTER");
  if (filter && *filter) { fputs("Diagnostic filter: ", f); bench_report_cell(f, filter); fputs(".\n", f); }
  BenchReportPasses passes = bench_report_passes(log);
  if (!rc && passes.tables) {
    fprintf(f, "\nLargest diagnostic optimization unit: %.3f ms (%zu units captured)",
            passes.total_ms, passes.tables);
    if (passes.has_shape) fprintf(f, "; IR %zu to %zu instructions", passes.before, passes.after);
    fputs(". Highest-cost recorded passes (total time, largest instruction delta):", f);
    for (size_t i = 0; i < sizeof(passes.top) / sizeof(passes.top[0]) && passes.top[i].name[0]; ++i) {
      fputs(i ? ", " : " ", f); bench_report_cell(f, passes.top[i].name);
      fprintf(f, " %.2f ms (delta %c%zu", passes.top[i].ms, passes.top[i].sign, passes.top[i].max_delta);
      if (passes.top[i].repeats) fprintf(f, "; %zu runs", passes.top[i].repeats);
      fputc(')', f);
    }
    if (passes.quiet_rows) fprintf(f, "; %zu quiet rows %.2f ms", passes.quiet_rows, passes.quiet_ms);
    fputs(".\n", f);
  } else fputs("\nPass timings unavailable.\n", f);
  bench_report_trace(f, log);
  free(log);
  if (ny_path && r->llvm_runs > 0) {
    char ir[PATH_MAX] = "", capture[PATH_MAX] = "";
    if (make_test_capture_path(ir, sizeof(ir), "report-llvm-ir") >= 0 &&
        make_test_capture_path(capture, sizeof(capture), "report-llvm-log") >= 0) {
      /* Keep the optimized LLVM IR: it is the compact explanation of what
       * the reference backend saw.  Its assembly duplicates the IR at far
       * larger size and is not re-emitted here. */
      char flag[PATH_MAX + 32], profile[96], tier[96];
      snprintf(flag, sizeof(flag), "--emit-ir=%s", ir);
      snprintf(profile, sizeof(profile), "--opt-profile=%s", env->profile);
      snprintf(tier, sizeof(tier), "--native-tier=%s", env->tier);
      char *argv[40];
      int n = bench_ny_argv(argv, bin, env->opt_level, "opt", "mcjit", "llvm");
      argv[n++] = "-emit-only"; argv[n++] = profile; argv[n++] = tier;
      argv[n++] = flag; argv[n++] = "--color=never";
      argv[n++] = ny_path; argv[n] = NULL;
      int llvm_rc = bench_report_run_capture(state, "LLVM IR", argv, capture);
      fprintf(f, "\nLLVM diagnostic: %s (exit %d).\n",
              llvm_rc == 0 ? "complete" : llvm_rc == NY_TEST_TIMEOUT_RC ? "timed out; partial capture" :
              "incomplete", llvm_rc);
      char *ll = read_whole_file(ir);
      bench_report_block_n_cap(f, "Optimized LLVM IR", "llvm",
                               ll && *ll ? ll : NULL,
                               ll ? strlen(ll) : 0, BR_LLVM_IR_CAP);
      free(ll);
      char *llvm_log = read_whole_file(capture);
      if (llvm_log && *llvm_log) bench_report_block(f, "LLVM compiler diagnostics", "text", llvm_log);
      free(llvm_log);
    } else fputs("\nLLVM diagnostic capture unavailable.\n", f);
    if (*capture) remove(capture);
    if (*ir) remove(ir);
  }
  if (ny_path) { bench_remove_materialized(ny_path); free(ny_path); }
  fputs("\n</details>\n", f);
}

static bool bench_write_report(const char *path, const BenchTable *table,
                                             const BenchEnvironment *env,
                                             const char *bin, const char *json_path,
                                             bool failed, bool gates_failed, int timeout_sec) {
  if (!path || !*path || !table || !env) return false;
  char temporary[PATH_MAX], parent[PATH_MAX];
  unsigned long serial = bench_next_temp_id();
  if (snprintf(temporary, sizeof(temporary), "%s.tmp-%ld-%lu", path, (long)getpid(), serial) >= (int)sizeof(temporary))
    return false;
  snprintf(parent, sizeof(parent), "%s", path);
  char *slash = strrchr(parent, '/');
#ifdef _WIN32
  char *backslash = strrchr(parent, '\\');
  if (!slash || (backslash && backslash > slash)) slash = backslash;
#endif
  if (slash) {
    *slash = 0;
    if (*parent && !ny_mkdir_p(parent)) return false;
  }
  BenchReportItem *items = calloc(table->len ? table->len : 1, sizeof(*items));
  if (!items) return false;
  for (size_t i = 0; i < table->len; ++i)
    items[i] = bench_report_classify(&table->items[i], i + 1, bench_focus_pct);
  qsort(items, table->len, sizeof(*items), bench_report_order);
  FILE *f = fopen(temporary, "wb");
  if (!f) { free(items); return false; }
  BenchReportCapture captures = {.timeout_sec = timeout_sec > 0 ? timeout_sec : NY_BENCH_TIMEOUT_SEC};
  double start = now_ms();
  fflush(stdout);
  fprintf(stderr, "[report] Generating %zu fixture diagnostics in %s\n",
          table->len, temporary);
  fflush(stderr);
  bench_report_metadata(f, env, json_path, bench_focus_pct, failed, gates_failed);
  bench_report_summary(f, items, table->len);
  bench_report_compile_focus(f, items, table->len);
  fputs("\n## Measurement data\n", f);
  FILE *raw = tmpfile();
  bool raw_ok = raw != NULL;
  char *json = NULL;
  if (raw) {
    bench_write_json(raw, table, env);
    raw_ok = !ferror(raw) && fflush(raw) == 0 && fseek(raw, 0, SEEK_END) == 0;
    long size = raw_ok ? ftell(raw) : -1;
    if (size >= 0 && (uintmax_t)size < SIZE_MAX && fseek(raw, 0, SEEK_SET) == 0) {
      json = malloc((size_t)size + 1);
      if (json && fread(json, 1, (size_t)size, raw) == (size_t)size)
        json[size] = 0;
      else { free(json); json = NULL; }
    }
    if (fclose(raw) != 0) raw_ok = false;
  }
  raw_ok = raw_ok && json != NULL;
  bench_report_block(f, "Measurements JSON", "json", json);
  free(json);
  fputs("\n## Fixture diagnostics\n\n"
        "Separate emit-only compilation; diagnostic pass timings are not runtime samples. "
        "Full compiler artifacts are captured only for ranked gaps, budget misses and "
        "correctness failures - the rows worth acting on. Every other fixture is listed "
        "with its classification only; its measurements stay in the JSON above.\n", f);
  bool write_ok = raw_ok;
  for (size_t i = 0; i < table->len && write_ok; ++i) {
    if (ferror(f) || fflush(f) != 0) { write_ok = false; break; }
    BenchReportItem *it = &items[i];
    bool actionable = it->kind == BR_GAP || it->kind == BR_BUDGET ||
                      it->kind == BR_FAILURE;
    fprintf(stderr, "[report] %zu/%zu %s%s\n", i + 1, table->len,
            it->row->path, actionable ? "" : " (classification only)");
    fflush(stderr);
    if (!actionable) {
      fprintf(f, "\n### F%zu ", it->id);
      bench_report_cell(f, it->row->path);
      fprintf(f, " — %s\n\nNo compiler artifacts captured: %s. Timings and "
                 "counters are in the tables and JSON above.\n",
              bench_report_kind_name(it->kind), it->reason);
      continue;
    }
    bench_report_detail(f, it, env, bin, &captures);
  }
  fprintf(f, "\n## Diagnostic capture status\n\n"
          "%zu commands; %zu nonzero exits (%zu timeouts). "
          "Measurement and acceptance results above are unchanged.\n",
          captures.attempted, captures.failed, captures.timed_out);
  bool ok = write_ok && !ferror(f);
  if (fclose(f) != 0) ok = false;
#ifdef _WIN32
  if (ok) ok = MoveFileExA(temporary, path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
#else
  if (ok) ok = rename(temporary, path) == 0;
#endif
  if (!ok) remove(temporary);
  free(items);
  if (ok) {
    printf("Wrote benchmark report: %s (%.2fs, %zu diagnostic commands, %zu failed, %zu timed out)\n",
           path, (now_ms() - start) / 1000.0, captures.attempted, captures.failed, captures.timed_out);
    fflush(stdout);
  }
  return ok && raw_ok;
}

/* Exercise classification independently of fixture names and actual hardware. */
static bool bench_compact_report_selftest(void) {
  BenchRow *rows = calloc(9, sizeof(*rows));
  if (!rows) return false;
  for (size_t i = 0; i < 9; ++i) {
    BenchRow *r = &rows[i];
    snprintf(r->name, sizeof(r->name), "same");
    snprintf(r->path, sizeof(r->path), "etc/labs/tests/bench/group%zu/same.nshape", i);
    r->checksum_ok = 1;
    r->ny_runs = r->llvm_runs = r->c_runs = 3;
    r->ny_fixture_timer = r->llvm_fixture_timer = r->c_fixture_timer = 1;
    r->ny_ms = 10.0; r->llvm_ms = 7.0; r->c_ms = 8.0;
    strcpy(r->ny_checksum, "42"); strcpy(r->llvm_checksum, "42"); strcpy(r->c_checksum, "42");
    r->ny_noise_pct = r->llvm_noise_pct = r->c_noise_pct = 1.0;
  }
  /* Faster but mismatched GCC is not a valid reference. NYC is eligible. */
  rows[0].gcc_runs = rows[0].nyc_runs = 3;
  rows[0].gcc_fixture_timer = rows[0].nyc_fixture_timer = 1;
  rows[0].gcc_ms = 1.0; rows[0].nyc_ms = 5.0;
  strcpy(rows[0].gcc_checksum, "wrong"); strcpy(rows[0].nyc_checksum, "42");
  rows[1].ny_ms = 100.0; rows[1].llvm_ms = 80.0; rows[1].c_ms = 81.0;
  rows[2].ny_failures = 1;
  rows[3].ny_noise_pct = 40.0;
  rows[4].ny_ms = 0.00005;
  rows[5].ny_fixture_timer = 0; rows[5].ny_wrapper_timer = 1;
  rows[6].native_llvm_confirmation_seen = 1;
  rows[6].native_llvm_confirmation_passed = 1;
  rows[6].native_llvm_confirmation_ratio = 1.01;
  rows[7].ny_ms = 7.0; rows[7].ny_opt_ms = 25.0;
  rows[8].ny_ms = 7.0; rows[8].budget_failed = 1;
  BenchReportItem items[9];
  for (size_t i = 0; i < 9; ++i) items[i] = bench_report_classify(&rows[i], i + 1, 10.0);
  bool ok = items[0].kind == BR_GAP && items[0].best == BR_NYC &&
      items[0].lost_ms == 5.0 && items[1].kind == BR_GAP &&
      items[2].kind == BR_FAILURE && items[3].kind == BR_RECHECK &&
      items[4].kind == BR_RECHECK && items[5].kind == BR_RECHECK &&
      items[6].kind == BR_RECHECK && items[7].kind == BR_PARITY &&
      items[8].kind == BR_BUDGET;
  qsort(items, 9, sizeof(items[0]), bench_report_order);
  ok = ok && items[0].id == 3 && items[1].id == 2 && items[2].id == 1;
  const char *passes =
      "nyr optimize 30\342\206\22220 inst (-10)\n"
      "nyr optimize ops copy:3->1\n"
      "nyr passes  time_ms inst delta change\n"
      "  dce 1.00 -5 #### (x1)\n"
      "  total 1.50 ms\n"
      "nyr optimize 100\342\206\22250 inst (-50)\n"
      "  cse 1.20 -2 ## (x1)\n"
      "  mem2reg* 7.20 +4 ## (\303\2272)\n"
      "  (quiet: 3 rows, 0.70ms: some passes)\n"
      "  total 9.10 ms\n"
      "nyr optimize 500\342\206\222200 inst (-300)\n"
      "  unfinished 99.00 -1 # (x1)\n";
  BenchReportPasses summary = bench_report_passes(passes);
  ok = ok && summary.tables == 2 && summary.total_ms == 9.10 && summary.has_shape &&
       summary.before == 100 && summary.after == 50 && summary.quiet_rows == 3 &&
       summary.quiet_ms == 0.70 && summary.top[0].max_delta == 4 &&
       summary.top[0].repeats == 2 &&
       !strcmp(summary.top[0].name, "mem2reg*") &&
       !strcmp(summary.top[1].name, "cse") && !summary.top[2].name[0];
  const char *full_passes =
      "nyr <before> 3v 9i\n"
      "pass-record dce ok 0.250000 i9->4 v3->2 b1->1\n"
      "pass-record cse skip 0.000000 i4->4 v2->2 b1->1\n"
      "pass-total 0.250000 ms\n"
      "nyr first 2v 4i\n"
      "nyr <before> 6v 20i\n"
      "pass-record mem2reg ok 1.000000 i20->24 v6->7 b1->1\n"
      "pass-record mem2reg ok 0.500000 i24->25 v7->8 b1->1\n"
      "pass-total 1.500000 ms\n"
      "nyr second 8v 25i\n"
      "nyr <before> 1v 1i\npass-record unfinished ok 99.0 i1->1 v1->1 b1->1\n";
  summary = bench_report_passes(full_passes);
  ok = ok && summary.tables == 2 && summary.total_ms == 1.5 && summary.before == 20 &&
       summary.after == 25 && !strcmp(summary.top[0].name, "mem2reg") &&
       summary.top[0].ms == 1.5 && summary.top[0].repeats == 2 &&
       !summary.top[1].name[0];
  FILE *artifact = tmpfile();
  if (artifact) {
    char long_text[16384]; memset(long_text, 'a', sizeof(long_text) - 1);
    memcpy(long_text, "````\n", 5);
    memcpy(long_text + sizeof(long_text) - 10, "LAST-BYTE", 9);
    long_text[sizeof(long_text) - 1] = 0;
    bench_report_block(artifact, "A < B", "text", long_text);
    bench_report_trace(artifact, full_passes);
    ok = ok && !ferror(artifact) && fflush(artifact) == 0 && fseek(artifact, 0, SEEK_SET) == 0;
    char result[24576]; size_t got = fread(result, 1, sizeof(result) - 1, artifact);
    result[got] = 0;
    ok = ok && strstr(result, "A &lt; B") && strstr(result, "`````text\n````\n") &&
         strstr(result, "LAST-BYTE") && strstr(result, "NYIR 1: first") &&
         strstr(result, "NYIR 2: second") && strstr(result, "pass-record unfinished");
    fclose(artifact);
  } else ok = false;
  FILE *f = tmpfile();
  if (f) {
    bench_report_summary(f, items, 9);
    bench_report_compile_focus(f, items, 9);
    bench_report_cell(f, "|<unsafe>\n`text`");
    ok = ok && !ferror(f) && fflush(f) == 0 && fseek(f, 0, SEEK_SET) == 0;
    char text[16384]; size_t len = fread(text, 1, sizeof(text) - 1, f);
    text[len] = 0;
    const char *first = strstr(text, "group1/same.nshape");
    const char *second = strstr(text, "group0/same.nshape");
    ok = ok && first && second && first < second && strstr(text, "group7/same.nshape") &&
         strstr(text, "\\|&lt;unsafe&gt; \\`text\\`") && strstr(text, "1 correctness failures");
    fclose(f);
  } else ok = false;
#ifndef _WIN32
  /* A timed-out diagnostic may own child processes. Verify the whole
   * group is terminated and the next capture still runs. */
  char first_path[PATH_MAX] = "", next_path[PATH_MAX] = "";
  if (make_test_capture_path(first_path, sizeof(first_path), "report-timeout") == 0 &&
      make_test_capture_path(next_path, sizeof(next_path), "report-next") == 0) {
    BenchReportCapture state = {.timeout_sec = 1};
    char *first_argv[] = {"/bin/sh", "-c", "printf 'partial\\n'; (sleep 2; printf 'late\\n') & wait", NULL};
    char *next_argv[] = {"/bin/sh", "-c", "sleep 2; printf 'next\\n'", NULL};
    int first_rc = bench_report_run_capture(&state, "timeout selftest", first_argv, first_path);
    state.timeout_sec = 5;
    int next_rc = bench_report_run_capture(&state, "continuation selftest", next_argv, next_path);
    char *partial = read_whole_file(first_path), *next = read_whole_file(next_path);
    ok = ok && first_rc == NY_TEST_TIMEOUT_RC && next_rc == 0 &&
         partial && strstr(partial, "partial") && !strstr(partial, "late") &&
         next && strstr(next, "next") && state.attempted == 2 &&
         state.failed == 1 && state.timed_out == 1;
    free(partial); free(next);
  } else ok = false;
  if (*first_path) remove(first_path);
  if (*next_path) remove(next_path);
#endif
  free(rows);
  fprintf(stderr, "compact benchmark report selftest: %s\n", ok ? "passed" : "failed");
  return ok;
}
