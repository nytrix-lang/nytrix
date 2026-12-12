/* Markdown rendering of the recorded benchmark rows and diagnostics. */
enum { BR_MIN_SAMPLES = 3, BR_TOP = 5, BR_ACTION_TOP = 10 };
static const double br_noise_multiplier = 2.0;
/*
 * Report gating, separate from the runner's acceptance gates:
 *  - a fixture whose NYR median is below the report floor (100 us) is shown
 *    in the raw table but never ranked or dumped: at that scale startup,
 *    timer and cache effects dominate the code-generation signal;
 *  - a gap is a ranked action item only with NYR >= 1 ms and lost >= 0.1 ms,
 *    or when it is among the BR_ACTION_TOP largest losses.
 * NYTRIX_BENCH_REPORT_FLOOR_US overrides the floor (0 disables it).
 */
static const double br_action_min_ny_ms = 1.0;
static const double br_action_min_lost_ms = 0.1;

static double bench_report_floor_ms(void) {
  const char *env = getenv("NYTRIX_BENCH_REPORT_FLOOR_US");
  if (env && *env) {
    char *end = NULL;
    double us = strtod(env, &end);
    if (end && !*end && us >= 0.0) return us / 1000.0;
  }
  return 0.1;
}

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

/* Label why a pair is not comparable. Only called after
 * bench_report_pair_valid() rejected it; it never decides validity. */
static const char *bench_report_pair_reason(BenchReportSample a, BenchReportSample b) {
  BenchReportSample side[2] = {a, b};
  for (int i = 0; i < 2; ++i) {
    BenchReportSample s = side[i];
    if (s.runs <= 0) return "not run";
    if (s.rc || s.failures) return "failed";
    if (s.fallback) return "fallback";
    if (s.unstable) return "unstable";
    if (!s.checksum || !*s.checksum) return "no checksum";
    if (!isfinite(s.ms) || !bench_ratio_signal(s.ms)) return "low-time";
  }
  if (a.fixture_timer != b.fixture_timer || (a.fixture_timer && a.wrapper_timer) ||
      (b.fixture_timer && b.wrapper_timer) ||
      (!a.fixture_timer && !(a.wrapper_timer && b.wrapper_timer)))
    return "wrapper";
  if (strcmp(a.checksum, b.checksum)) return "mismatch";
  return "not comparable";
}

/* One kind per fixture, so the summary counts always sum to the total.
 * RECHECK is only for measurable gaps that a rerun could settle; rows that
 * can never be compared and rows already adjudicated by a passed isolated
 * confirmation have their own kinds. */
typedef enum {
  BR_FAILURE, BR_GAP, BR_BUDGET, BR_RECHECK, BR_CONFIRMED, BR_OUTLIER,
  BR_MINOR, BR_NOCOMPARE, BR_CONTROL, BR_PARITY, BR_KINDS
} BenchReportKind;

typedef struct {
  const BenchRow *row;
  size_t id;
  BenchReportKind kind;
  BenchReportRoute best, second;
  double ratio, lost_ms, noise_ms, second_ms;
  bool noise_clear, compile_hotspot;
  const char *reason;
} BenchReportItem;

/* NYR/route ratio when that pair passes the ranking gate, otherwise NAN. */
static double bench_report_route_ratio(const BenchRow *r, BenchReportRoute route) {
  BenchReportSample ny = bench_report_sample(r, BR_NYR), s = bench_report_sample(r, route);
  return bench_report_pair_valid(ny, s) ? ny.ms / s.ms : NAN;
}

/* The best reference is one route; when it is more than 2x faster than the
 * next valid route it is an outlier worth naming next to the headline. */
static bool bench_report_outlier(const BenchReportItem *it) {
  if (it->best == BR_ROUTES || it->second == BR_ROUTES) return false;
  BenchReportSample best = bench_report_sample(it->row, it->best);
  return best.ms > 0.0 && it->second_ms > 2.0 * best.ms;
}

static BenchReportItem bench_report_classify(const BenchRow *r, size_t id,
                                            double focus_pct) {
  BenchReportItem item = {.row = r, .id = id, .kind = BR_NOCOMPARE,
                         .best = BR_ROUTES, .second = BR_ROUTES,
                         .reason = "no comparable reference"};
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
    if (!bench_report_pair_valid(ny, s)) continue;
    if (item.best == BR_ROUTES || s.ms < best.ms) {
      if (item.best != BR_ROUTES) { item.second = item.best; item.second_ms = best.ms; }
      best = s;
      item.best = (BenchReportRoute)i;
    } else if (item.second == BR_ROUTES || s.ms < item.second_ms) {
      item.second = (BenchReportRoute)i;
      item.second_ms = s.ms;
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
    item.kind = BR_RECHECK;
    item.reason = "unstable samples";
  } else if (ny.fallback || r->llvm_timer_fallback) {
    item.reason = "timer fallback present";
  } else if (bench_row_low_signal(r)) {
    /* Same predicate as the row status "low-time". */
    item.reason = "a route below the 100 ns timer floor";
  } else if (!bench_ratio_signal(ny.ms)) {
    /* Status may still read "ok": its gate is 100 ns, a ratio needs 500 ns. */
    item.reason = "NYR below the 500 ns ratio floor";
  } else if (ny.ms < bench_report_floor_ms()) {
    item.reason = "NYR below the 100 us report floor";
  } else if ((r->native_llvm_confirmation_seen &&
              r->native_llvm_confirmation_passed) ||
             (r->native_c_confirmation_seen &&
              r->native_c_confirmation_passed)) {
    /* A passed isolated confirmation supplies a ratio, not two replacement
     * medians. Never multiply one old median by that ratio to invent time.
     * A failed confirmation leaves the row to the ordinary gap ranking. */
    item.kind = BR_CONFIRMED;
    item.reason = r->native_c_confirmation_seen &&
                          !r->native_llvm_confirmation_seen
                      ? "isolated C confirmation passed"
                      : "isolated LLVM confirmation passed";
  } else if (item.best != BR_ROUTES) {
    if (ny.runs < BR_MIN_SAMPLES || best.runs < BR_MIN_SAMPLES || !isfinite(item.noise_ms) ||
        ny.noise < 0.0 || best.noise < 0.0) {
      item.kind = BR_RECHECK;
      item.reason = "insufficient samples or missing noise estimate";
    } else if (item.lost_ms <= 0.0 || item.ratio < 1.0 + focus_pct / 100.0) {
      item.kind = BR_PARITY;
      item.reason = "within focus threshold or faster";
    } else if (!item.noise_clear) {
      item.kind = BR_RECHECK;
      item.reason = "gap within noise";
    } else if (bench_report_outlier(&item)) {
      /* One reference far ahead of every other route usually measures a
       * folded or removed workload, not a code-generation gap. */
      item.kind = BR_OUTLIER;
      item.reason = "single-route outlier: best reference over 2x faster than the next";
    } else {
      item.kind = BR_GAP;
      item.reason = "above focus and noise thresholds";
    }
  } else {
    /* Name the first reason the nearest reference was rejected. */
    for (int i = BR_LLVM; i < BR_ROUTES; ++i) {
      BenchReportSample s = bench_report_sample(r, (BenchReportRoute)i);
      if (s.runs <= 0) continue;
      const char *why = bench_report_pair_reason(ny, s);
      item.reason = !strcmp(why, "wrapper") ? "timer kinds differ (wrapper vs fixture)" :
                    !strcmp(why, "mismatch") ? "reference checksum differs" :
                    !strcmp(why, "low-time") ? "reference below the 500 ns ratio floor" :
                    "no comparable reference";
      break;
    }
  }
  return item;
}

/*
 * Keep ranked gaps actionable: a gap stays ranked when NYR >= 1 ms and it
 * loses >= 0.1 ms, or when it is among the BR_ACTION_TOP largest losses.
 * The rest are demoted to BR_MINOR (listed, never dumped).
 */
static void bench_report_gate(BenchReportItem *items, size_t n) {
  for (size_t i = 0; i < n; ++i) {
    BenchReportItem *it = &items[i];
    if (it->kind != BR_GAP) continue;
    size_t rank = 0; /* gaps losing strictly more, ties by id */
    for (size_t j = 0; j < n; ++j)
      if (j != i && items[j].kind == BR_GAP &&
          (items[j].lost_ms > it->lost_ms ||
           (items[j].lost_ms == it->lost_ms && items[j].id < it->id)))
        ++rank;
    bool meaningful = it->row->ny_ms >= br_action_min_ny_ms &&
                      it->lost_ms >= br_action_min_lost_ms;
    if (!meaningful && rank >= BR_ACTION_TOP) {
      it->kind = BR_MINOR;
      it->reason = "below the action threshold (NYR < 1 ms or lost < 0.1 ms) and outside the top 10";
    }
  }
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
  case BR_RECHECK: return "recheck (gap within noise)";
  case BR_CONFIRMED: return "confirmed by isolated rerun";
  case BR_OUTLIER: return "outlier reference";
  case BR_MINOR: return "minor gap";
  case BR_NOCOMPARE: return "not comparable";
  case BR_CONTROL: return "control";
  default: return "parity";
  }
}

/* Escape arbitrary fixture paths, diagnostics and checksums in table cells
 * and headings.  No Markdown or HTML from source files becomes markup. */
static void bench_report_cell(FILE *f, const char *s) {
  if (!s || !*s) {
    fputs("n/a", f);
    return;
  }
  size_t root_len = 0;
  const char *root = bench_report_root(&root_len);
  for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
    if (root_len > 1 && !strncmp((const char *)p, root, root_len) &&
        p[root_len] == '/') {
      fputc('.', f);
      p += root_len - 1;
      continue;
    }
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

static void bench_report_heading(FILE *f, const char *id, const char *title) {
  fprintf(f, "\n<a id=\"%s\"></a>\n## %s\n\n", id, title);
}

static bool bench_report_has_opt(const BenchReportItem *items, size_t n) {
  for (size_t i = 0; i < n; ++i)
    if (items[i].kind != BR_FAILURE && isfinite(items[i].row->ny_opt_ms) &&
        items[i].row->ny_opt_ms > 0.0)
      return true;
  return false;
}

/* A comparison enters the scoreboard only when the pair passes the ranking
 * gate and the row is neither failed, a timer control, non-comparable, nor
 * one whose original medians an isolated rerun has already overruled. */
static bool bench_report_scored(const BenchReportItem *it) {
  return it->kind != BR_FAILURE && it->kind != BR_CONTROL &&
         it->kind != BR_NOCOMPARE && it->kind != BR_CONFIRMED;
}

typedef struct {
  double log_sum[3];
  size_t n[3], win, parity, loss, within2x, gaps;
  double total_gap, top_gap;
} BenchReportScore;

static BenchReportScore bench_report_score(const BenchReportItem *items, size_t n,
                                           double focus_pct) {
  BenchReportScore sc = {0};
  double band = 1.0 + focus_pct / 100.0;
  for (size_t i = 0; i < n; ++i) {
    const BenchReportItem *it = &items[i];
    if (it->kind == BR_GAP) {
      sc.total_gap += it->lost_ms;
      if (sc.gaps++ < BR_TOP) sc.top_gap += it->lost_ms;
    }
    if (!bench_report_scored(it)) continue;
    double ratio[3] = {bench_report_route_ratio(it->row, BR_C),
                       bench_report_route_ratio(it->row, BR_LLVM),
                       it->best != BR_ROUTES ? it->ratio : NAN};
    for (int k = 0; k < 3; ++k)
      if (isfinite(ratio[k]) && ratio[k] > 0.0) {
        sc.log_sum[k] += log(ratio[k]);
        sc.n[k]++;
      }
    if (!isfinite(ratio[2]) || ratio[2] <= 0.0) continue;
    if (ratio[2] >= band) sc.loss++;
    else if (ratio[2] <= 1.0 / band) sc.win++;
    else sc.parity++;
    if (ratio[2] <= 2.0) sc.within2x++;
  }
  return sc;
}

static void bench_report_geomean_cell(FILE *f, const BenchReportScore *sc, int k) {
  if (sc->n[k]) fprintf(f, "%.2fx", exp(sc->log_sum[k] / (double)sc->n[k]));
  else fputs("n/a", f);
}

static void bench_report_opt_ratio(FILE *f, double ratio) {
  if (!isfinite(ratio)) fputs("n/a", f);
  else if (ratio < 0.01) fputs("&lt;0.01x", f);
  else fprintf(f, "%.2fx", ratio);
}

/* Largest/smallest median over every route that ran; >= 10x usually means
 * one compiler removed or folded the work rather than generated faster code. */
static double bench_report_spread(const BenchRow *r) {
  double lo = INFINITY, hi = 0.0;
  for (int route = 0; route < BR_ROUTES; ++route) {
    BenchReportSample s = bench_report_sample(r, (BenchReportRoute)route);
    if (s.runs > 0 && isfinite(s.ms) && s.ms > 0.0) {
      if (s.ms < lo) lo = s.ms;
      if (s.ms > hi) hi = s.ms;
    }
  }
  return hi > 0.0 && isfinite(lo) ? hi / lo : 0.0;
}

static void bench_report_metadata(FILE *f, const BenchEnvironment *env,
                                  const char *json_path, double focus_pct,
                                  bool failed, int gate_state,
                                  const BenchReportItem *items, size_t n) {
  size_t failures = 0;
  for (size_t i = 0; i < n; ++i) failures += items[i].kind == BR_FAILURE;
  bool hotspots = bench_report_has_opt(items, n);
  fputs("<a id=\"top\"></a>\n\n# Nytrix benchmark report\n\n", f);
  fprintf(f, "**Correctness:** %s (%zu failing fixture%s) | **Performance gates:** %s | "
          "**Run verdict:** %s\n\n", failures ? "FAIL" : "PASS", failures,
          failures == 1 ? "" : "s",
          gate_state > 0 ? "failed" : gate_state == 0 ? "passed" :
          gate_state == -1 ? "not enforced for this selection" :
          "not recorded (rebuilt from JSON)", failed ? "FAIL" : "PASS");
  fprintf(f, "Contents: [Scoreboard](#sec-scoreboard) · [Provenance](#sec-provenance) · "
          "[Summary](#sec-summary) · [Runtime gaps](#sec-runtime-gaps) · "
          "[Excluded comparisons](#sec-excluded) · [All measured fixtures](#sec-all-fixtures) · %s"
          "[Measurement data](#sec-measurement-data) · [Fixture diagnostics](#sec-fixture-diagnostics)\n\n",
          hotspots ? "[Compile hotspots](#sec-compile-hotspots) · " : "");
  fputs("Routes: **NYR** = Nytrix native backend (the compiler under test); "
        "**LLVM** = Nytrix through its LLVM backend; **C** = clang on the fixture's C source; "
        "**GCC** = gcc on the same C source; **NYC** = Nytrix C frontend on that C source "
        "through the NYR backend. **Best reference** = the fastest of LLVM/C/GCC/NYC whose "
        "comparison with NYR passes the validity gate. Ratios are NYR/reference: above 1.00x "
        "NYR is slower, below 1.00x NYR is faster.\n", f);
  BenchReportScore sc = bench_report_score(items, n, focus_pct);
  bench_report_heading(f, "sec-scoreboard", "Scoreboard");
  fputs("| Reference | Valid comparisons | Geomean NYR/ref |\n| --- | ---: | ---: |\n", f);
  fprintf(f, "| C (clang) | %zu | ", sc.n[0]); bench_report_geomean_cell(f, &sc, 0);
  fprintf(f, " |\n| LLVM | %zu | ", sc.n[1]); bench_report_geomean_cell(f, &sc, 1);
  fprintf(f, " |\n| Best of LLVM/C/GCC/NYC | %zu | ", sc.n[2]); bench_report_geomean_cell(f, &sc, 2);
  fputs(" |\n\n", f);
  fprintf(f, "Against the best reference: **%zu wins** (NYR at least %.0f%% faster), "
          "**%zu at parity**, **%zu losses** (NYR at least %.0f%% slower); %zu of %zu within 2x.\n\n",
          sc.win, focus_pct, sc.parity, sc.loss, focus_pct, sc.within2x, sc.n[2]);
  if (sc.total_gap > 0.0)
    fprintf(f, "Noise-cleared ranked gaps: %zu fixtures, **%.3f ms** lost in total; "
            "top-%d share **%.1f%%**.\n\n", sc.gaps, sc.total_gap, BR_TOP,
            100.0 * sc.top_gap / sc.total_gap);
  else
    fputs("Noise-cleared ranked gaps: none.\n\n", f);
  fprintf(f, "Formula: geomean = exp(mean(ln(NYR/ref))) over fixtures whose NYR/ref pair passes "
          "the ranking gate (both routes ran without failure, fallback or instability, same "
          "checksum, same timer kind, both medians at least 500 ns). Failed rows, timer controls, "
          "non-comparable rows and rows overruled by an isolated rerun are excluded. Win/parity/"
          "loss use the %.0f%% focus band without the noise test; ranked gaps below also require "
          "the gap to exceed %gx combined robust MAD.\n", focus_pct, br_noise_multiplier);
  if (sc.gaps) {
    fputs("\nTop actions (largest noise-cleared losses):\n\n", f);
    size_t shown = 0;
    for (size_t i = 0; i < n && shown < BR_TOP; ++i) {
      const BenchReportItem *it = &items[i];
      if (it->kind != BR_GAP) continue;
      BenchReportSample best = bench_report_sample(it->row, it->best);
      fprintf(f, "%zu. [F%zu](#fixture-%zu) ", ++shown, it->id, it->id);
      bench_report_cell(f, it->row->name);
      fprintf(f, ": %.3f ms lost vs %s (%.2fx); vs LLVM ", it->lost_ms, best.name, it->ratio);
      bench_report_opt_ratio(f, bench_report_route_ratio(it->row, BR_LLVM));
      fputs(", vs C ", f);
      bench_report_opt_ratio(f, bench_report_route_ratio(it->row, BR_C));
      if (bench_report_outlier(it))
        fprintf(f, "; %s is more than 2x faster than the next reference",
                best.name);
      fputs(".\n", f);
    }
  }
  bench_report_heading(f, "sec-provenance", "Provenance");
  fputs("- Compiler revision: ", f); bench_report_cell(f, env->compiler_revision);
  fputs("; version: ", f); bench_report_cell(f, env->compiler_version);
  fputs("; binary fingerprint: ", f); bench_report_cell(f, env->compiler_binary_fnv64);
  fputs(".\n- Working tree: ", f); bench_report_cell(f, env->tree_state);
  if (env->tree_modified >= 0)
    fprintf(f, " (%d modified or staged, %d untracked)", env->tree_modified, env->tree_untracked);
  fputs("; `git diff HEAD` fingerprint: ", f); bench_report_cell(f, env->tree_diff_fnv64);
  fputs(".\n- Command: ", f); bench_report_cell(f, env->command_line);
  fputs(".\n- NYTRIX\\_\\*/NY\\_\\* environment: ", f); bench_report_cell(f, env->env_flags);
  fputs(".\n- Host: ", f); bench_report_cell(f, env->cpu_model);
  if (env->host_cpus > 0) fprintf(f, " (%d logical CPUs)", env->host_cpus);
  fputs("; virtualization: ", f); bench_report_cell(f, env->virtualization);
  fputs("; target: ", f); bench_report_cell(f, env->target);
  fputs("; engine: ", f); bench_report_cell(f, bench_engine_label(env->engine));
  fputs("; opt/profile/tier/cache: ", f); bench_report_cell(f, env->opt_level);
  fputc('/', f); bench_report_cell(f, env->profile); fputc('/', f);
  bench_report_cell(f, env->tier); fputc('/', f); bench_report_cell(f, env->cache);
  fprintf(f, ".\n- Sampling: %d run%s + %d warmup%s; workers %d (fixtures), %d (routes).\n",
          env->samples, env->samples == 1 ? "" : "s", env->warmups,
          env->warmups == 1 ? "" : "s", env->fixture_workers, env->route_workers);
  fputs("- LLVM route runtime: ", f); bench_report_cell(f, env->llvm_runtime);
  fputs(".\n- Host C: ", f); bench_report_cell(f, env->c_compiler_version);
  fputs("; flags: ", f); bench_report_cell(f, env->c_flags);
  fputs(".\n- GCC: ", f); bench_report_cell(f, env->gcc_compiler_version);
  fputs("; flags: ", f); bench_report_cell(f, env->gcc_flags);
  fputs(".\n- NYC: ", f); bench_report_cell(f, env->nyc_compiler_version);
  fputs("; flags: ", f); bench_report_cell(f, env->nyc_flags);
  if (json_path && *json_path) { fputs(".\n- Measurement data: ", f); bench_report_cell(f, json_path); }
  else fputs(".\n- Measurement data: embedded below", f);
  fprintf(f, ".\n- Thresholds: focus %.0f%%; noise margin %gx combined robust MAD; minimum samples %d; "
          "timer floor 100 ns (row status low-time); ratio floor 500 ns (both sides of every "
          "ranked ratio).\n"
          "- Counter scope: separate AOT process runs (NYR / LLVM).\n",
          focus_pct, br_noise_multiplier, BR_MIN_SAMPLES);
  if (!hotspots)
    fputs("- Compile hotspots: omitted; this run recorded no NYR optimization-phase timing, "
          "and a warm-cache compile total is not a pass profile.\n", f);
}

/* Keep compile work independent of execution gaps. Use the actual measured
 * optimization phase when present, never treat a warm-cache total as a pass
 * profile. Rank up to five non-failing fixtures by that phase; without any
 * such timing the section is omitted rather than printed empty. */
static void bench_report_compile_focus(FILE *f, BenchReportItem *items, size_t n) {
  if (!bench_report_has_opt(items, n)) return;
  bench_report_heading(f, "sec-compile-hotspots", "Compile hotspots");
  fputs("NYR optimization-phase medians, descending.\n\n"
        "| Fixture | Optimization | NYR compile | LLVM compile |\n"
        "| --- | ---: | ---: | ---: |\n", f);
  for (size_t shown = 0; shown < BR_TOP; ++shown) {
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
}

/* Short validity tag for the all-fixtures table. */
static const char *bench_report_tag(const BenchReportItem *it) {
  switch (it->kind) {
  case BR_FAILURE: return "n/a (failed)";
  case BR_CONTROL: return "n/a (timer control)";
  case BR_CONFIRMED: return "isolated rerun";
  case BR_NOCOMPARE:
    if (strstr(it->reason, "fallback")) return "n/a (fallback)";
    if (strstr(it->reason, "report floor")) return "n/a (under 100 us)";
    if (strstr(it->reason, "floor")) return "n/a (low-time)";
    if (strstr(it->reason, "wrapper")) return "n/a (wrapper)";
    if (strstr(it->reason, "checksum")) return "n/a (mismatch)";
    return "n/a (no reference)";
  default: return NULL;
  }
}

static void bench_report_summary(FILE *f, const BenchReportItem *items, size_t n,
                                 double focus_pct) {
  size_t counts[BR_KINDS] = {0};
  for (size_t i = 0; i < n; ++i) counts[items[i].kind]++;
  bench_report_heading(f, "sec-summary", "Summary");
  fprintf(f, "%zu fixtures: **%zu correctness failures**, **%zu ranked gaps**, "
          "%zu budget misses, %zu to recheck (gap within noise or too few samples), "
          "%zu confirmed by isolated rerun, %zu single-route outliers, %zu minor gaps "
          "(below 1 ms NYR or 0.1 ms lost, outside the top %d), %zu not comparable "
          "(under 100 us, low-time, timer kind, checksum or fallback), %zu timer control%s, "
          "%zu at parity (within %.0f%% or faster).\n",
          n, counts[BR_FAILURE], counts[BR_GAP], counts[BR_BUDGET], counts[BR_RECHECK],
          counts[BR_CONFIRMED], counts[BR_OUTLIER], counts[BR_MINOR], BR_ACTION_TOP,
          counts[BR_NOCOMPARE], counts[BR_CONTROL],
          counts[BR_CONTROL] == 1 ? "" : "s", counts[BR_PARITY], focus_pct);
  bench_report_heading(f, "sec-runtime-gaps", "Runtime gaps");
  fputs("Ranked by lost ms against the best reference. *vs LLVM* and *vs C* give the NYR ratio "
        "against those routes when that pair is valid. *Note* flags a best reference more than "
        "2x faster than the next valid route, and fixtures whose routes span 10x or more "
        "(usually folded or removed work, not code generation). Counter columns always compare NYR with LLVM, "
        "not with the best reference.\n\n", f);
  fputs("| Fixture | NYR | Best reference | Lost ms | Ratio | 2x noise ms | vs LLVM | vs C | Note | Insns NYR/LLVM | Cycles NYR/LLVM |\n"
        "| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | --- | ---: | ---: |\n", f);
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
    bench_report_opt_ratio(f, bench_report_route_ratio(r, BR_LLVM));
    fputs(" | ", f); bench_report_opt_ratio(f, bench_report_route_ratio(r, BR_C));
    fputs(" | ", f);
    if (bench_report_outlier(it)) {
      BenchReportSample next = bench_report_sample(r, it->second);
      fprintf(f, "outlier: next %s ", next.name);
      bench_report_time(f, it->second_ms, true);
      fprintf(f, " (%.2fx)", r->ny_ms / it->second_ms);
    }
    double spread = bench_report_spread(r);
    if (spread >= 10.0)
      fprintf(f, "%sroutes span %.0fx", bench_report_outlier(it) ? "; " : "", spread);
    fputs(" | ", f);
    bool counters = r->ny_hw_counters_seen && r->llvm_hw_counters_seen;
    bench_report_ratio(f, r->ny_hw_instructions, r->llvm_hw_instructions, counters);
    fputs(" | ", f); bench_report_ratio(f, r->ny_hw_cycles, r->llvm_hw_cycles, counters);
    fputs(" |\n", f);
  }
  if (!counts[BR_GAP]) fputs("\nNo gaps above the focus and noise thresholds.\n", f);
  bench_report_heading(f, "sec-excluded", "Excluded comparisons");
  fputs("Rows kept out of the ranking. *Row status* is the runner's status (its low-time gate is "
        "100 ns on any route); *Reason* is the report's, which also requires 500 ns on both sides "
        "of a ratio, 100 us of NYR time to rank at all, and NYR >= 1 ms with >= 0.1 ms lost "
        "(or a top-10 loss) to stay a ranked gap. A single-route outlier (best reference over 2x "
        "faster than the next) is listed here instead of in the gap list.\n\n"
        "| Fixture | Outcome | Row status | Reason | Original ratio | Confirmed ratio |\n"
        "| --- | --- | --- | --- | ---: | ---: |\n", f);
  size_t excluded = 0;
  for (size_t i = 0; i < n; ++i) {
    const BenchReportItem *it = &items[i];
    if (it->kind != BR_FAILURE && it->kind != BR_BUDGET && it->kind != BR_RECHECK &&
        it->kind != BR_CONFIRMED && it->kind != BR_OUTLIER && it->kind != BR_MINOR &&
        it->kind != BR_NOCOMPARE)
      continue;
    ++excluded;
    fprintf(f, "| [F%zu](#fixture-%zu) ", it->id, it->id);
    bench_report_cell(f, it->row->path);
    fprintf(f, " | %s | %s | %s | ", bench_report_kind_name(it->kind),
            bench_row_status(it->row), it->reason);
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
  if (!excluded)
    fputs("\nNo correctness, budget or measurement exclusions.\n", f);
  bench_report_heading(f, "sec-all-fixtures", "All measured fixtures");
  fputs("Runtime medians; n/a = not measured. **†** = this median is not comparable with NYR "
        "(failed, fallback, unstable, below the 500 ns ratio floor, different timer kind or "
        "checksum mismatch); it is shown as raw evidence and never ranked. On the NYR column "
        "† means NYR has no valid reference at all. *routes span Nx* marks fixtures whose "
        "measured routes differ by 10x or more: usually one compiler removed or folded the work, "
        "so even a valid ratio is not a code-generation comparison. *serial re-run* marks "
        "high-bandwidth fixtures (the `serial` feature) re-measured alone after the parallel "
        "pass.\n\n"
        "| Fixture | Outcome | NYR | LLVM | C | GCC | NYC | Comparison | NYR compile | LLVM compile | Insns NYR/LLVM | Cycles NYR/LLVM |\n"
        "| --- | --- | ---: | ---: | ---: | ---: | ---: | --- | ---: | ---: | ---: | ---: |\n", f);
  for (size_t i = 0; i < n; ++i) {
    const BenchReportItem *it = &items[i];
    BenchReportSample ny = bench_report_sample(it->row, BR_NYR);
    fprintf(f, "| [F%zu](#fixture-%zu) ", it->id, it->id);
    bench_report_cell(f, it->row->path);
    fprintf(f, " | %s |", bench_report_kind_name(it->kind));
    for (int route = 0; route < BR_ROUTES; ++route) {
      BenchReportSample s = bench_report_sample(it->row, (BenchReportRoute)route);
      fputc(' ', f); bench_report_time(f, s.ms, s.runs > 0);
      bool marked = s.runs > 0 &&
          (route == BR_NYR ? it->best == BR_ROUTES || it->kind == BR_FAILURE ||
                                 it->kind == BR_NOCOMPARE || it->kind == BR_CONTROL
                           : !bench_report_pair_valid(ny, s));
      fputs(marked ? " † |" : " |", f);
    }
    const char *tag = bench_report_tag(it);
    if (tag) fprintf(f, " %s", tag);
    else fprintf(f, " vs %s", bench_report_sample(it->row, it->best).name);
    double spread = bench_report_spread(it->row);
    if (spread >= 10.0) fprintf(f, "; routes span %.0fx", spread);
    if (it->row->serial_rerun) fputs("; serial re-run", f);
    fputc(' ', f); fputs("| ", f);
    bench_report_time(f, it->row->ny_compile_ms, it->row->ny_compile_ms > 0.0);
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

/* Returns a compacted copy of one NYIR unit, or NULL to keep it verbatim. */
static char *bench_report_compact_unit(const char *text, size_t len) {
  const char *mode = getenv("NYTRIX_BENCH_REPORT_TRACE");
  if (mode && !strcmp(mode, "full")) return NULL;
  const char *from = NULL;
  for (const char *p = text; p < text + len;) {
    const char *e = memchr(p, '\n', (size_t)(text + len - p));
    size_t n = e ? (size_t)(e - p) : (size_t)(text + len - p);
    if (n >= 13 && !memcmp(p, "nyr optimize ", 13)) { from = p; break; }
    p += n + (e != NULL);
  }
  if (!from) return NULL;
  size_t rest = (size_t)(text + len - from);
  char *out = malloc(rest + 1);
  if (!out) return NULL;
  size_t w = 0, omitted = 0;
  bool in_final = false, done = false;
  for (const char *p = from; p < text + len;) {
    const char *e = memchr(p, '\n', (size_t)(text + len - p));
    size_t n = e ? (size_t)(e - p) : (size_t)(text + len - p);
    /* Library functions compiled into the same unit follow the program
     * function's final listing without a `<before>` separator; count them
     * instead of copying their summaries. */
    if (done) {
      if (n >= 13 && !memcmp(p, "nyr optimize ", 13) &&
          (n < 17 || memcmp(p, "nyr optimize ops", 16)))
        ++omitted;
      p += n + (e != NULL);
      continue;
    }
    char fn[128];
    int vals;
    size_t insts;
    if (n >= 4 && !memcmp(p, "nyr ", 4) &&
        sscanf(p, "nyr %127s %dv %zui", fn, &vals, &insts) == 3 && strcmp(fn, "<before>"))
      in_final = true;
    else if (in_final && n > 0 && p[0] != ' ' && p[0] != '\t') {
      done = true;
      continue;
    }
    for (size_t i = 0; i < n; ++i) {
      /* ` @/any/path/file.ny:12:7` -> ` @12:7` */
      if (p[i] == '@' && i > 0 && p[i - 1] == ' ') {
        size_t t = i + 1;
        while (t < n && p[t] != ' ') ++t;
        size_t c2 = t;
        while (c2 > i + 1 && p[c2 - 1] != ':') --c2;
        size_t c1 = c2 > i + 2 ? c2 - 1 : c2;
        while (c1 > i + 1 && p[c1 - 1] != ':') --c1;
        bool slash = memchr(p + i + 1, '/', t - i - 1) != NULL;
        if (slash && c1 > i + 1 && c2 > c1 && t > c2) {
          out[w++] = '@';
          memcpy(out + w, p + c1, t - c1);
          w += t - c1;
          i = t - 1;
          continue;
        }
      }
      out[w++] = p[i];
    }
    if (e) out[w++] = '\n';
    p += n + (e != NULL);
  }
  out[w] = 0;
  if (omitted) {
    char note[96];
    int k = snprintf(note, sizeof(note), "(%zu library units compiled with it omitted)\n", omitted);
    char *grown = k > 0 ? realloc(out, w + (size_t)k + 1) : NULL;
    if (grown) {
      memcpy(grown + w, note, (size_t)k + 1);
      out = grown;
    }
  }
  return out;
}

static bool bench_report_line_has(const char *line, size_t n, const char *needle) {
  size_t k = strlen(needle);
  for (size_t i = 0; k <= n && i <= n - k; ++i)
    if (!memcmp(line + i, needle, k)) return true;
  return false;
}

/* Keeps only the program's own LLVM function definitions: standard-library
 * bodies (section "ny.std.text", core.* symbols), declarations and metadata
 * dominate the module and are identical in every report. Returns NULL when
 * filtering would not shrink the text. */
static char *bench_report_llvm_program(const char *ll) {
  if (!ll || !*ll) return NULL;
  size_t len = strlen(ll), w = 0, kept = 0, dropped = 0;
  char *out = malloc(len + 128);
  if (!out) return NULL;
  bool keep = false;
  for (const char *p = ll; *p;) {
    const char *e = strchr(p, '\n');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n >= 7 && !memcmp(p, "define ", 7)) {
      keep = !bench_report_line_has(p, n, "\"ny.std.") &&
             !bench_report_line_has(p, n, "@ny_fn_core.") &&
             !bench_report_line_has(p, n, "@core.");
      if (keep) ++kept; else ++dropped;
    }
    if (keep) {
      memcpy(out + w, p, n);
      w += n;
      out[w++] = '\n';
      if (n == 1 && p[0] == '}') {
        keep = false;
        out[w++] = '\n';
      }
    }
    p += n + (e != NULL);
  }
  if (!kept || w >= len) { free(out); return NULL; }
  /* Declarations, globals, attributes and metadata are dropped as well. */
  w += (size_t)snprintf(out + w, 128, "; %zu program functions shown, %zu library definitions omitted\n",
                        kept, dropped);
  out[w] = 0;
  return out;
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
  /* The pre-optimization listing and per-pass diffs are most of a unit's
   * bytes and rarely explain a gap. By default keep what does: the optimize
   * and op-count summaries, the pass table and the final NYIR, with source
   * paths shortened to line:column. NYTRIX_BENCH_REPORT_TRACE=full keeps the
   * complete trace. */
  char *compact = mixed ? NULL : bench_report_compact_unit(text, len);
  if (compact) {
    bench_report_block_n_cap(f, heading, "text", compact, strlen(compact), cap);
    free(compact);
    return;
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

/*
 * Per-fixture diagnostic artifacts. The main report keeps measurements,
 * counters and the pass summary; the bulky captures (fixture source, NYIR
 * trace, raw compiler logs, optimized LLVM IR) go to
 * build/bench-reports/artifacts/<group>-<fixture>/ and are linked.
 * NYTRIX_BENCH_REPORT_INLINE=1 (or ny-test --report-inline) embeds them.
 */
static bool bench_report_inline(void) {
  const char *env = getenv("NYTRIX_BENCH_REPORT_INLINE");
  return env && *env && strcmp(env, "0") != 0;
}

/* "<group>-<fixture>" from ".../bench/<group>/<fixture>.nshape". */
static void bench_report_fixture_slug(const char *path, char *out, size_t cap) {
  const char *base = strrchr(path, '/');
  base = base ? base + 1 : path;
  const char *group = NULL;
  size_t group_len = 0;
  if (base > path + 1) {
    const char *end = base - 1, *start = end;
    while (start > path && start[-1] != '/') --start;
    group = start;
    group_len = (size_t)(end - start);
  }
  size_t base_len = strlen(base);
  const char *dot = strrchr(base, '.');
  if (dot) base_len = (size_t)(dot - base);
  if (group && group_len)
    snprintf(out, cap, "%.*s-%.*s", (int)group_len, group, (int)base_len, base);
  else
    snprintf(out, cap, "%.*s", (int)base_len, base);
  for (char *c = out; *c; ++c)
    if (!isalnum((unsigned char)*c) && *c != '-' && *c != '_' && *c != '.') *c = '_';
}

/* Relative path from directory `from` to file `to` (both absolute). */
static void bench_report_relpath(const char *from, const char *to, char *out, size_t cap) {
  size_t from_len = strlen(from);
  while (from_len > 1 && from[from_len - 1] == '/') --from_len;
  /* Longest common directory prefix, ending on a component boundary. */
  size_t common = 0;
  for (size_t i = 0; i <= from_len; ++i) {
    bool from_end = i == from_len || from[i] == '/';
    bool to_end = to[i] == '/' || to[i] == 0;
    if (from_end && to_end && (i == from_len || to[i] == '/')) common = i;
    if (i == from_len || from[i] != to[i]) break;
  }
  size_t ups = 0;
  for (size_t i = common + 1; i < from_len; ++i)
    if (from[i] == '/' && i + 1 < from_len) ++ups;
  if (common < from_len) ++ups; /* the component after the common prefix */
  if (common == 0 && from_len == 1 && from[0] == '/') ups = 0;
  size_t n = 0;
  out[0] = 0;
  for (size_t u = 0; u < ups && n + 4 < cap; ++u) n += (size_t)snprintf(out + n, cap - n, "../");
  const char *rest = to + common;
  while (*rest == '/') ++rest;
  if (n < cap) snprintf(out + n, cap - n, "%s", rest);
}

typedef struct {
  char dir[PATH_MAX];      /* absolute artifact directory */
  char rel[PATH_MAX];      /* the same directory relative to the report */
  bool ok;
} BenchReportArtifacts;

static BenchReportArtifacts bench_report_artifacts_open(const char *fixture_path,
                                                        const char *report_dir) {
  BenchReportArtifacts a = {0};
  if (bench_report_inline() || !fixture_path) return a;
  size_t root_len = 0;
  const char *root = bench_report_root(&root_len);
  char slug[256];
  bench_report_fixture_slug(fixture_path, slug, sizeof(slug));
  if (snprintf(a.dir, sizeof(a.dir), "%s/build/bench-reports/artifacts/%s", root, slug) >=
          (int)sizeof(a.dir) ||
      !ny_mkdir_p(a.dir))
    return a;
  /* Lexical, not realpath: Markdown viewers resolve links against the path
   * the report was opened from, even when a directory is a symlink. */
  char from[PATH_MAX];
  const char *rd = report_dir && *report_dir ? report_dir : ".";
  while (rd[0] == '.' && rd[1] == '/') rd += 2;
  int fn = rd[0] == '/' ? snprintf(from, sizeof(from), "%s", rd)
           : !strcmp(rd, ".") ? snprintf(from, sizeof(from), "%s", root)
                              : snprintf(from, sizeof(from), "%s/%s", root, rd);
  if (fn > 0 && fn < (int)sizeof(from))
    bench_report_relpath(from, a.dir, a.rel, sizeof(a.rel));
  else
    snprintf(a.rel, sizeof(a.rel), "%s", a.dir);
  a.ok = true;
  return a;
}

/* Write `text` to <dir>/<name>; return whether it was written. */
static bool bench_report_artifact_text(const BenchReportArtifacts *a, const char *name,
                                       const char *text) {
  if (!a->ok || !text || !*text) return false;
  char path[PATH_MAX];
  if (snprintf(path, sizeof(path), "%s/%s", a->dir, name) >= (int)sizeof(path)) return false;
  FILE *out = fopen(path, "wb");
  if (!out) return false;
  bool ok = fwrite(text, 1, strlen(text), out) == strlen(text);
  return fclose(out) == 0 && ok;
}

/* Open <dir>/<name> for a Markdown artifact written with the block helpers. */
static FILE *bench_report_artifact_file(const BenchReportArtifacts *a, const char *name) {
  if (!a->ok) return NULL;
  char path[PATH_MAX];
  if (snprintf(path, sizeof(path), "%s/%s", a->dir, name) >= (int)sizeof(path)) return NULL;
  return fopen(path, "wb");
}

/* Collect artifact links; the section prints them on one line at its end. */
typedef struct { char text[4096]; size_t len; } BenchReportLinks;

static void bench_report_link(BenchReportLinks *links, const BenchReportArtifacts *a,
                              const char *label, const char *name) {
  if (links->len >= sizeof(links->text)) return;
  int n = snprintf(links->text + links->len, sizeof(links->text) - links->len,
                   "%s[%s](%s/%s)", links->len ? " · " : "", label, a->rel, name);
  if (n > 0) links->len += (size_t)n;
  if (links->len > sizeof(links->text)) links->len = sizeof(links->text);
}

static void bench_report_detail(FILE *f, const BenchReportItem *it,
                                const BenchEnvironment *env, const char *bin, BenchReportCapture *state,
                                const char *report_dir) {
  const BenchRow *r = it->row;
  BenchReportArtifacts art = bench_report_artifacts_open(r->path, report_dir);
  BenchReportLinks links = {0};
  fprintf(f, "\n<a id=\"fixture-%zu\"></a>\n### F%zu ", it->id, it->id);
  bench_report_cell(f, r->path);
  fprintf(f, " — %s\n\n[Back to top](#top) · %s.\n\n<details><summary>Measurements and compiler artifacts</summary>\n\n",
          bench_report_kind_name(it->kind), it->reason);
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
  if (art.ok && bench_report_artifact_text(&art, "fixture.nshape", fixture))
    bench_report_link(&links, &art, "fixture", "fixture.nshape");
  else
    bench_report_block(f, "Original fixture and expectations (.nshape)", "text", fixture);
  /* The fixture already holds both the Ny and the C source; the
   * materialized copies differ only by the generated timing wrapper. */
  char *ny_path = bench_materialize_ny(r->path);
  free(fixture);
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
  FILE *trace = art.ok ? bench_report_artifact_file(&art, "nyr-ir.md") : NULL;
  if (trace) {
    bench_report_trace(trace, log);
    bool traced = !ferror(trace);
    if (fclose(trace) != 0) traced = false;
    if (traced) bench_report_link(&links, &art, "NYR IR trace", "nyr-ir.md");
    if (bench_report_artifact_text(&art, "nyr-diagnostic.log", log))
      bench_report_link(&links, &art, "raw NYR log", "nyr-diagnostic.log");
  } else {
    bench_report_trace(f, log);
  }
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
      char *program = getenv("NYTRIX_BENCH_REPORT_TRACE") &&
                              !strcmp(getenv("NYTRIX_BENCH_REPORT_TRACE"), "full")
                          ? NULL
                          : bench_report_llvm_program(ll);
      const char *shown = program ? program : ll;
      if (art.ok && bench_report_artifact_text(&art, "llvm-ir.ll", shown))
        bench_report_link(&links, &art,
                          program ? "optimized LLVM IR (program functions)" : "optimized LLVM IR",
                          "llvm-ir.ll");
      else
        bench_report_block_n_cap(f, program ? "Optimized LLVM IR (program functions)" : "Optimized LLVM IR",
                                 "llvm", shown && *shown ? shown : NULL,
                                 shown ? strlen(shown) : 0, BR_LLVM_IR_CAP);
      free(program);
      free(ll);
      char *llvm_log = read_whole_file(capture);
      if (llvm_log && *llvm_log) {
        if (art.ok && bench_report_artifact_text(&art, "llvm-diagnostic.log", llvm_log))
          bench_report_link(&links, &art, "LLVM log", "llvm-diagnostic.log");
        else
          bench_report_block(f, "LLVM compiler diagnostics", "text", llvm_log);
      }
      free(llvm_log);
    } else fputs("\nLLVM diagnostic capture unavailable.\n", f);
    if (*capture) remove(capture);
    if (*ir) remove(ir);
  }
  if (ny_path) { bench_remove_materialized(ny_path); free(ny_path); }
  if (links.len) fprintf(f, "\nArtifacts: %s.\n", links.text);
  fputs("\n</details>\n", f);
}

static bool bench_write_report(const char *path, const BenchTable *table,
                                             const BenchEnvironment *env,
                                             const char *bin, const char *json_path,
                                             bool failed, int gate_state, int timeout_sec) {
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
  bench_report_gate(items, table->len);
  qsort(items, table->len, sizeof(*items), bench_report_order);
  FILE *f = fopen(temporary, "wb");
  if (!f) { free(items); return false; }
  BenchReportCapture captures = {.timeout_sec = timeout_sec > 0 ? timeout_sec : NY_BENCH_TIMEOUT_SEC};
  double start = now_ms();
  fflush(stdout);
  fprintf(stderr, "[report] Generating %zu fixture diagnostics in %s\n",
          table->len, temporary);
  fflush(stderr);
  bench_report_metadata(f, env, json_path, bench_focus_pct, failed, gate_state,
                        items, table->len);
  bench_report_summary(f, items, table->len, bench_focus_pct);
  bench_report_compile_focus(f, items, table->len);
  fputs("\n<a id=\"sec-measurement-data\"></a>\n## Measurement data\n", f);
  /* The JSON file already holds every measurement; embedding a second copy
   * only when no file was written keeps the report a fraction of the size.
   * NYTRIX_BENCH_REPORT_EMBED_JSON=1 embeds it regardless. */
  const char *embed_env = getenv("NYTRIX_BENCH_REPORT_EMBED_JSON");
  bool embed = !(json_path && *json_path) ||
               (embed_env && *embed_env && strcmp(embed_env, "0") != 0);
  if (!embed) {
    fputs("\nAll measurements: ", f);
    bench_report_cell(f, json_path);
    fputs(" (set NYTRIX\\_BENCH\\_REPORT\\_EMBED\\_JSON=1 to embed them here).\n", f);
  }
  FILE *raw = embed ? tmpfile() : NULL;
  bool raw_ok = !embed || raw != NULL;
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
  raw_ok = !embed || (raw_ok && json != NULL);
  if (embed) bench_report_block(f, "Measurements JSON", "json", json);
  free(json);
  /* Artifacts are the slow and large part of the report: capture them for
   * every failure and budget miss, but only for the largest ranked gaps.
   * NYTRIX_BENCH_REPORT_DETAIL=N changes the gap count (0 = every gap). */
  size_t detail_gaps = 10;
  const char *detail_env = getenv("NYTRIX_BENCH_REPORT_DETAIL");
  if (detail_env && *detail_env) {
    char *end = NULL;
    unsigned long v = strtoul(detail_env, &end, 10);
    if (end && !*end) detail_gaps = v ? (size_t)v : SIZE_MAX;
  }
  fputs("\n<a id=\"sec-fixture-diagnostics\"></a>\n## Fixture diagnostics\n\n"
        "Separate emit-only compilation; diagnostic pass timings are not runtime samples. "
        "Full compiler artifacts are captured for correctness failures, budget misses and ", f);
  if (detail_gaps == SIZE_MAX) fputs("every ranked gap", f);
  else fprintf(f, "the %zu largest ranked gaps (NYTRIX\\_BENCH\\_REPORT\\_DETAIL)", detail_gaps);
  fputs(". Every other fixture is listed with its classification only; its measurements "
        "are in the tables above and the JSON.\n", f);
  size_t gaps_detailed = 0, listed_others = 0;
  bool write_ok = raw_ok;
  char report_dir[PATH_MAX];
  {
    const char *last = strrchr(path, '/');
    if (last && last > path) snprintf(report_dir, sizeof(report_dir), "%.*s", (int)(last - path), path);
    else snprintf(report_dir, sizeof(report_dir), "%s", last ? "/" : ".");
  }
  for (size_t i = 0; i < table->len && write_ok; ++i) {
    if (ferror(f) || fflush(f) != 0) { write_ok = false; break; }
    BenchReportItem *it = &items[i];
    bool actionable = it->kind == BR_BUDGET || it->kind == BR_FAILURE ||
                      (it->kind == BR_GAP && gaps_detailed++ < detail_gaps);
    fprintf(stderr, "[report] %zu/%zu %s%s\n", i + 1, table->len,
            it->row->path, actionable ? "" : " (classification only)");
    fflush(stderr);
    if (!actionable) {
      /* One line per fixture keeps every #fixture-N link resolvable. */
      if (!listed_others++)
        fputs("\n### Other fixtures\n\nClassification only; timings and counters are in the "
              "tables above and the JSON.\n\n", f);
      fprintf(f, "- <a id=\"fixture-%zu\"></a>F%zu ", it->id, it->id);
      bench_report_cell(f, it->row->path);
      fprintf(f, ": %s (%s)\n", bench_report_kind_name(it->kind),
              it->kind == BR_GAP ? "outside the detailed largest gaps" : it->reason);
      continue;
    }
    bench_report_detail(f, it, env, bin, &captures, report_dir);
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
  enum { NROWS = 11 };
  BenchRow *rows = calloc(NROWS, sizeof(*rows));
  if (!rows) return false;
  for (size_t i = 0; i < NROWS; ++i) {
    BenchRow *r = &rows[i];
    snprintf(r->name, sizeof(r->name), "same");
    snprintf(r->path, sizeof(r->path), "etc/labs/tests/bench/group%zu/same.nshape", i);
    r->checksum_ok = 1;
    r->ny_runs = r->llvm_runs = r->c_runs = 3;
    r->ny_fixture_timer = r->llvm_fixture_timer = r->c_fixture_timer = 1;
    r->ny_ms = 10.0; r->llvm_ms = 7.0; r->c_ms = 8.0;
    snprintf(r->ny_checksum, sizeof(r->ny_checksum), "%s", "42"); snprintf(r->llvm_checksum, sizeof(r->llvm_checksum), "%s", "42"); snprintf(r->c_checksum, sizeof(r->c_checksum), "%s", "42");
    r->ny_noise_pct = r->llvm_noise_pct = r->c_noise_pct = 1.0;
  }
  /* Faster but mismatched GCC is not a valid reference. NYC is eligible. */
  rows[0].gcc_runs = rows[0].nyc_runs = 3;
  rows[0].gcc_fixture_timer = rows[0].nyc_fixture_timer = 1;
  rows[0].gcc_ms = 1.0; rows[0].nyc_ms = 5.0;
  snprintf(rows[0].gcc_checksum, sizeof(rows[0].gcc_checksum), "%s", "wrong"); snprintf(rows[0].nyc_checksum, sizeof(rows[0].nyc_checksum), "%s", "42");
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
  /* Above the 100 ns status gate, below the 500 ns ratio floor. */
  rows[9].ny_ms = 0.0003; rows[9].llvm_ms = 0.0002; rows[9].c_ms = 0.0003;
  /* A valid GCC reference far faster than every other route. */
  rows[10].gcc_runs = 3; rows[10].gcc_fixture_timer = 1; rows[10].gcc_ms = 1.0;
  rows[10].gcc_noise_pct = 1.0; snprintf(rows[10].gcc_checksum, sizeof(rows[10].gcc_checksum), "%s", "42");
  BenchReportItem items[NROWS];
  for (size_t i = 0; i < NROWS; ++i) items[i] = bench_report_classify(&rows[i], i + 1, 10.0);
  bool ok = items[0].kind == BR_GAP && items[0].best == BR_NYC &&
      items[0].lost_ms == 5.0 && items[1].kind == BR_GAP &&
      items[2].kind == BR_FAILURE && items[3].kind == BR_RECHECK &&
      items[4].kind == BR_NOCOMPARE && items[5].kind == BR_NOCOMPARE &&
      items[6].kind == BR_CONFIRMED && items[7].kind == BR_PARITY &&
      items[8].kind == BR_BUDGET && items[9].kind == BR_NOCOMPARE &&
      items[10].kind == BR_OUTLIER && items[10].best == BR_GCC &&
      strstr(items[10].reason, "single-route outlier") &&
      items[10].second == BR_LLVM && bench_report_outlier(&items[10]) &&
      !bench_report_outlier(&items[1]) &&
      !strcmp(bench_row_status(&rows[4]), "low-time") &&
      !strcmp(bench_row_status(&rows[9]), "ok") &&
      strstr(items[9].reason, "500 ns") && strstr(items[5].reason, "wrapper") &&
      fabs(bench_report_route_ratio(&rows[10], BR_LLVM) - 10.0 / 7.0) < 1e-12 &&
      isnan(bench_report_route_ratio(&rows[0], BR_GCC));
  /* Scoreboard: rows 1,2,4,8,9,11 are scored (failure, non-comparable and
   * confirmed rows are not). Expected values are derived from the fixture
   * medians above, not from the code under test. */
  BenchReportScore sc = bench_report_score(items, NROWS, 10.0);
  double gm_c = exp((3.0 * log(10.0 / 8.0) + log(100.0 / 81.0) + 2.0 * log(7.0 / 8.0)) / 6.0);
  double gm_best = exp((log(2.0) + log(1.25) + log(10.0 / 7.0) + log(10.0)) / 6.0);
  ok = ok && sc.n[0] == 6 && sc.n[1] == 6 && sc.n[2] == 6 &&
       fabs(exp(sc.log_sum[0] / 6.0) - gm_c) < 1e-12 &&
       fabs(exp(sc.log_sum[2] / 6.0) - gm_best) < 1e-12 &&
       sc.win == 0 && sc.parity == 2 && sc.loss == 4 && sc.within2x == 5 &&
       sc.gaps == 2 && fabs(sc.total_gap - 25.0) < 1e-12 &&
       fabs(sc.top_gap - 25.0) < 1e-12;
  qsort(items, NROWS, sizeof(items[0]), bench_report_order);
  ok = ok && items[0].id == 3 && items[1].id == 2 && items[2].id == 1;
  {
    /*
     * Report gating. A 0.5 ms NYR fixture losing 0.2 ms is below the action
     * threshold: the 10 largest such gaps stay ranked, the rest become minor;
     * a 5 ms fixture losing 1 ms stays ranked regardless of rank; a fixture
     * under the 100 us floor is never ranked even with a clear 2x loss.
     */
    enum { NG = 14 };
    BenchRow g[NG];
    memset(g, 0, sizeof(g));
    BenchReportItem gi[NG];
    for (size_t i = 0; i < NG; ++i) {
      BenchRow *r = &g[i];
      snprintf(r->name, sizeof(r->name), "g%zu", i);
      snprintf(r->path, sizeof(r->path), "etc/labs/tests/bench/gate/g%zu.nshape", i);
      r->checksum_ok = 1;
      r->ny_runs = r->llvm_runs = r->c_runs = 3;
      r->ny_fixture_timer = r->llvm_fixture_timer = r->c_fixture_timer = 1;
      snprintf(r->ny_checksum, sizeof(r->ny_checksum), "%s", "1"); snprintf(r->llvm_checksum, sizeof(r->llvm_checksum), "%s", "1"); snprintf(r->c_checksum, sizeof(r->c_checksum), "%s", "1");
      r->ny_noise_pct = r->llvm_noise_pct = r->c_noise_pct = 0.5;
      /* lost grows with i so the ranking is deterministic */
      r->ny_ms = 0.5; r->llvm_ms = 0.30 - 0.001 * (double)i; r->c_ms = 0.31;
    }
    g[12].ny_ms = 5.0; g[12].llvm_ms = 4.0; g[12].c_ms = 4.1;       /* large, smallest rank */
    g[13].ny_ms = 0.08; g[13].llvm_ms = 0.04; g[13].c_ms = 0.041;   /* under the floor */
    for (size_t i = 0; i < NG; ++i) gi[i] = bench_report_classify(&g[i], i + 1, 10.0);
    bench_report_gate(gi, NG);
    size_t ranked = 0, minor = 0;
    for (size_t i = 0; i < NG; ++i) {
      ranked += gi[i].kind == BR_GAP;
      minor += gi[i].kind == BR_MINOR;
    }
    /* g0..g11 are 12 small gaps plus g12: top 10 by lost = g12 + g11..g3 */
    ok = ok && gi[12].kind == BR_GAP && gi[13].kind == BR_NOCOMPARE &&
         strstr(gi[13].reason, "100 us") && ranked == 10 && minor == 3 &&
         gi[0].kind == BR_MINOR && gi[1].kind == BR_MINOR && gi[2].kind == BR_MINOR &&
         gi[3].kind == BR_GAP && gi[11].kind == BR_GAP &&
         !strcmp(bench_report_tag(&gi[13]), "n/a (under 100 us)");
    char slug[64], rel[PATH_MAX];
    bench_report_fixture_slug("/r/etc/labs/tests/bench/numeric/sha256.nshape", slug, sizeof(slug));
    ok = ok && !strcmp(slug, "numeric-sha256");
    bench_report_relpath("/r/tmp/promts", "/r/build/bench-reports/artifacts/x", rel, sizeof(rel));
    ok = ok && !strcmp(rel, "../../build/bench-reports/artifacts/x");
    bench_report_relpath("/r", "/r/build/a", rel, sizeof(rel));
    ok = ok && !strcmp(rel, "build/a");
    bench_report_relpath("/r/tmp", "/r/tmpx/a", rel, sizeof(rel));
    ok = ok && !strcmp(rel, "../tmpx/a");
    if (!ok) fprintf(stderr, "report gating selftest: ranked=%zu minor=%zu slug=%s rel=%s\n",
                     ranked, minor, slug, rel);
  }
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
  {
    const char *unit =
        "nyr <before>  3v 9i\n      0 v0 = i64 1 @/tmp/x/BEFORE.ny:1:1\n"
        "nyr optimize 9\342\206\2224 inst (-5) v3\342\206\2222\n"
        "nyr passes  time_ms  inst delta  change\n  dce  0.10  -5\n  total 0.10 ms\n"
        "nyr kernel  2v 4i\n      0 v0 = i64 8 [min=8] @/tmp/a b/c/f.ny:6:14\n"
        "      1 ret a=v0 @/tmp/q/f.ny:7:2\n";
    char *c = bench_report_compact_unit(unit, strlen(unit));
    ok = ok && c && !strstr(c, "BEFORE") && strstr(c, "nyr optimize") &&
         strstr(c, "[min=8] @6:14\n") == NULL && strstr(c, "ret a=v0 @7:2\n") &&
         strstr(c, "nyr kernel");
    free(c);
  }
  {
    const char *ll =
        "; ModuleID\ndefine i64 @rt_main() {\nentry:\n  ret i64 0\n}\n"
        "define i64 @ny_fn_core.str.len(i64 %0) section \"ny.std.text\" {\n  ret i64 1\n}\n"
        "define i64 @ny_fn_kernel(i64 %0) {\n  ret i64 %0\n}\n";
    char *prog = bench_report_llvm_program(ll);
    ok = ok && prog && strstr(prog, "@rt_main") && strstr(prog, "@ny_fn_kernel") &&
         !strstr(prog, "core.str.len") && strstr(prog, "2 program functions shown, 1 library");
    free(prog);
    const char *unit2 =
        "nyr optimize 4\342\206\2222 inst\nnyr main  1v 2i\n      0 ret\n"
        "nyr optimize 9\342\206\2225 inst\nnyr optimize ops x\nnyr passes  t\n";
    char *c2 = bench_report_compact_unit(unit2, strlen(unit2));
    ok = ok && c2 && strstr(c2, "0 ret") && !strstr(c2, "9\342\206\2225") &&
         strstr(c2, "(1 library units compiled with it omitted)");
    free(c2);
  }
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
    BenchEnvironment env = {0};
    snprintf(env.tree_state, sizeof(env.tree_state), "dirty");
    env.tree_modified = 3; env.tree_untracked = 1; env.samples = 3; env.warmups = 1;
    snprintf(env.env_flags, sizeof(env.env_flags), "NYTRIX_CALLER_SAVE_LOOP_GPR=1");
    snprintf(env.tree_diff_fnv64, sizeof(env.tree_diff_fnv64), "fnv1a64:0123");
    bench_report_metadata(f, &env, NULL, 10.0, false, -1, items, NROWS);
    bench_report_summary(f, items, NROWS, 10.0);
    bench_report_compile_focus(f, items, NROWS);
    {
      size_t rl = 0;
      const char *root = bench_report_root(&rl);
      char abs_path[PATH_MAX + 64];
      snprintf(abs_path, sizeof(abs_path), " %s/etc/x.nshape", root);
      bench_report_cell(f, abs_path);
    }
    bench_report_cell(f, "|<unsafe>\n`text`");
    bench_report_opt_ratio(f, 0.0037);
    ok = ok && !ferror(f) && fflush(f) == 0 && fseek(f, 0, SEEK_SET) == 0;
    static char text[65536]; size_t len = fread(text, 1, sizeof(text) - 1, f);
    text[len] = 0;
    const char *gaps = strstr(text, "## Runtime gaps");
    const char *first = gaps ? strstr(gaps, "group1/same.nshape") : NULL;
    const char *second = gaps ? strstr(gaps, "group0/same.nshape") : NULL;
    const char *all = strstr(text, "## All measured fixtures");
    const char *low = all ? strstr(all, "group4/same.nshape") : NULL;
    const char *wrap = all ? strstr(all, "group5/same.nshape") : NULL;
    const char *low_end = low ? strchr(low, '\n') : NULL;
    const char *wrap_end = wrap ? strchr(wrap, '\n') : NULL;
    char low_row[1024] = "", wrap_row[1024] = "";
    if (low && low_end) snprintf(low_row, sizeof(low_row), "%.*s", (int)(low_end - low), low);
    if (wrap && wrap_end) snprintf(wrap_row, sizeof(wrap_row), "%.*s", (int)(wrap_end - wrap), wrap);
    ok = ok && first && second && first < second && strstr(text, "group7/same.nshape") &&
         strstr(text, "\\|&lt;unsafe&gt; \\`text\\`&lt;0.01x") && strstr(text, "1 correctness failures") &&
         strstr(text, "11 fixtures:") && strstr(text, "**2 ranked gaps**") &&
         strstr(text, "1 single-route outliers") &&
         strstr(text, "1 to recheck") && strstr(text, "1 confirmed by isolated rerun") &&
         strstr(text, "3 not comparable") && strstr(text, "1 at parity") &&
         !strstr(text, "below threshold") && strstr(low_row, "†") &&
         strstr(low_row, "n/a (low-time)") && strstr(wrap_row, "n/a (wrapper)") &&
         strstr(text, "single-route outlier") && strstr(text, " ./etc/x.nshape") && strstr(text, "0 timer controls") && strstr(text, "## Compile hotspots") &&
         strstr(text, "dirty (3 modified or staged, 1 untracked)") &&
         strstr(text, "NYTRIX\\_CALLER\\_SAVE\\_LOOP\\_GPR=1") &&
         strstr(text, "**Correctness:** FAIL (1 failing fixture)") && strstr(text, "not enforced for this selection") &&
         strstr(text, "3 runs + 1 warmup;") && strstr(text, "| C (clang) | 6 |") &&
         strstr(text, "**0 wins**") && strstr(text, "**4 losses**");
    fclose(f);
  } else ok = false;
  /* Without any optimization-phase timing the section is omitted, not empty. */
  rows[6].ny_opt_ms = rows[7].ny_opt_ms = 0.0;
  FILE *empty = tmpfile();
  if (empty) {
    BenchEnvironment env = {0};
    bench_report_metadata(empty, &env, NULL, 10.0, false, 0, items, NROWS);
    bench_report_compile_focus(empty, items, NROWS);
    ok = ok && !ferror(empty) && fflush(empty) == 0 && fseek(empty, 0, SEEK_SET) == 0;
    static char text[32768]; size_t len = fread(text, 1, sizeof(text) - 1, empty);
    text[len] = 0;
    ok = ok && !strstr(text, "## Compile hotspots") && !strstr(text, "#sec-compile-hotspots") &&
         strstr(text, "Compile hotspots: omitted") && strstr(text, "**Performance gates:** passed") &&
         strstr(text, "**Correctness:** FAIL");
    fclose(empty);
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
