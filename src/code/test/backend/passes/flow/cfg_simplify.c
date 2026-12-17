/*
 * Driver for nyr_cfg_simplify: CFG cleanup.
 *
 * Regression guard for the PHI-safety gate on trampoline threading:
 * the fixture's X block (label 30) is a branch-only trampoline sitting
 * between loop1's guard fallthrough and P2 — exactly the shape the
 * threading path wants to collapse.  Collapsing must never reroute an
 * edge into a block whose PHIs would gain a wrong predecessor label,
 * so both runs below (before and after fusion) must stay verifier-clean
 * and evaluate identically.
 */
#include "code/backend/passes/verify/loop.h"
#include "code/backend/passes/flow/cfg_cache.h"
#include "code/backend/passes/util.h"
#include "opt.h"

static bool false_branch_preserves_debug(void) {
  static const char source[] = "cfg-simplify-origin.ny";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0);
  size_t branch_at = f.len;
  nyr_opt_br_if(&f, zero, 10);
  f.data[branch_at].debug =
      (nyr_debug_loc_t){.file = source, .line = 5, .column = 9};
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 10);
  int taken = nyr_opt_const(&f, 17);
  nyr_opt_ret(&f, taken);
  nyr_opt_label(&f, 20);
  int fallthrough = nyr_opt_const(&f, 29);
  nyr_opt_ret(&f, fallthrough);

  bool ok = nyr_opt_verify(&f, "cfg/debug-before") &&
            nyr_opt_eval(&f, "cfg/debug-before") == 29 &&
            nyr_cfg_simplify(&f) && nyr_opt_verify(&f, "cfg/debug-after") &&
            nyr_opt_eval(&f, "cfg/debug-after") == 29 &&
            f.data[branch_at].op == NYIR_NOP &&
            f.data[branch_at].debug.file == source &&
            f.data[branch_at].debug.line == 5 &&
            f.data[branch_at].debug.column == 9;
  if (!ok)
    fprintf(stderr,
            "[cfg] false-branch rewrite lost debug location or result\n");
  nyr_ir_func_free(&f);
  return ok;
}

static bool sparse_labels_thread_without_linear_scans(void) {
  const int64_t first = 4096;
  nyr_func_t f;
  nyr_opt_begin(&f);
  size_t entry_branch = f.len;
  nyr_opt_br(&f, first);
  nyr_opt_label(&f, first);
  nyr_opt_br(&f, first + 1);
  nyr_opt_label(&f, first + 1);
  nyr_opt_br(&f, first + 2);
  nyr_opt_label(&f, first + 2);
  int result = nyr_opt_const(&f, 37);
  nyr_opt_ret(&f, result);

  bool ok = nyr_opt_verify(&f, "cfg/sparse-before") &&
            nyr_opt_eval(&f, "cfg/sparse-before") == 37 &&
            nyr_cfg_simplify(&f) && nyr_opt_verify(&f, "cfg/sparse-after") &&
            nyr_opt_eval(&f, "cfg/sparse-after") == 37 &&
            f.data[entry_branch].op == NYIR_BR &&
            f.data[entry_branch].imm == first + 2;
  if (!ok)
    fprintf(stderr,
            "[cfg] sparse-label lookup failed to thread branches safely\n");
  nyr_ir_func_free(&f);
  return ok;
}

static bool dominators_handle_loops_and_unreachable_blocks(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  int condition = nyr_opt_const(&f, 1);
  nyr_opt_br_if(&f, condition, 20);
  nyr_opt_br(&f, 15);
  nyr_opt_label(&f, 15);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 20);
  nyr_opt_ret(&f, condition);
  nyr_opt_label(&f, 99);
  nyr_opt_ret(&f, condition);

  nyr_cfg_t cfg = {0};
  size_t *rpo = NULL;
  size_t rpo_len = 0;
  bool ok = nyr_cfg_build(&f, &cfg) &&
            nyr_cfg_reverse_postorder(&cfg, &rpo, &rpo_len);
  size_t header = SIZE_MAX;
  size_t latch = SIZE_MAX;
  size_t exit = SIZE_MAX;
  size_t dead = SIZE_MAX;
  size_t entry = 0;
  size_t reachable_count = 0;
  if (ok) {
    for (size_t block = 0; block < cfg.block_count; ++block) {
      reachable_count += cfg.reachable[block];
      if (cfg.block_label[block] == 10)
        header = block;
      else if (cfg.block_label[block] == 15)
        latch = block;
      else if (cfg.block_label[block] == 20)
        exit = block;
      else if (cfg.block_label[block] == 99)
        dead = block;
    }
    bool saw_entry = false;
    for (size_t i = 0; i < rpo_len; ++i)
      saw_entry |= rpo[i] == entry;
    ok = header != SIZE_MAX && latch != SIZE_MAX && exit != SIZE_MAX &&
         dead != SIZE_MAX && saw_entry && rpo_len == reachable_count &&
         cfg.reachable[header] && cfg.reachable[latch] && cfg.reachable[exit] &&
         !cfg.reachable[dead] && nyr_cfg_dominates(&cfg, entry, header) &&
         nyr_cfg_dominates(&cfg, header, latch) &&
         nyr_cfg_dominates(&cfg, header, exit) &&
         !nyr_cfg_dominates(&cfg, latch, exit) &&
         nyr_cfg_dominates(&cfg, dead, dead) && cfg.idom[dead] == -1;
  }
  if (!ok)
    fprintf(stderr,
            "[cfg] dominators mishandled loop or unreachable block "
            "(blocks=%zu rpo=%zu entry=%zu header=%zu latch=%zu exit=%zu "
            "dead=%zu)\n",
            cfg.block_count, rpo_len, entry, header, latch, exit, dead);
  free(rpo);
  nyr_cfg_free(&cfg);
  nyr_ir_func_free(&f);
  return ok;
}

static bool dominators_use_rpo_for_large_reverse_chains(int64_t last_label) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int result = nyr_opt_const(&f, 42);
  nyr_opt_br(&f, last_label);
  for (int64_t label = 1; label <= last_label; ++label) {
    nyr_opt_label(&f, label);
    if (label == 1)
      nyr_opt_ret(&f, result);
    else
      nyr_opt_br(&f, label - 1);
  }

  nyr_cfg_t cfg = {0};
  size_t *rpo = NULL;
  size_t rpo_len = 0;
  bool ok = nyr_cfg_build(&f, &cfg) &&
            nyr_cfg_reverse_postorder(&cfg, &rpo, &rpo_len) &&
            cfg.block_count == (size_t)last_label + 1 &&
            rpo_len == cfg.block_count;
  if (ok) {
    for (size_t order = 0; order < rpo_len; ++order) {
      size_t expected = order == 0 ? 0 : (size_t)last_label + 1 - order;
      if (rpo[order] != expected) {
        fprintf(stderr, "[cfg] rpo[%zu]=%zu expected=%zu\n", order, rpo[order],
                expected);
        ok = false;
        break;
      }
    }
    for (size_t block = 0; ok && block < cfg.block_count; ++block) {
      if (!cfg.reachable[block] || !nyr_cfg_dominates(&cfg, 0, block)) {
        fprintf(stderr, "[cfg] block %zu is unreachable or not dominated\n",
                block);
        ok = false;
      }
    }
    for (int64_t label = 1; ok && label <= last_label; ++label) {
      int expected_idom = (int)(label == last_label ? 0 : label + 1);
      if (cfg.idom[label] != expected_idom) {
        fprintf(stderr, "[cfg] idom[%lld]=%d expected=%d\n", (long long)label,
                cfg.idom[label], expected_idom);
        ok = false;
      }
    }
  }
  if (!ok)
    fprintf(stderr, "[cfg] reverse-chain dominance RPO was not preserved\n");
  free(rpo);
  nyr_cfg_free(&cfg);
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * Exercise both stack and heap index construction, sparse labels, the
 * implicit unlabeled entry, absent labels, and repeated CFG rebuilding.
 */
static bool indexed_sparse_labels(void) {
  const int64_t base = INT64_C(1) << 42;
  nyr_func_t f;
  nyr_opt_begin(&f);
  int result = nyr_opt_const(&f, 42);
  nyr_opt_br(&f, base);
  for (size_t i = 0; i < 160; ++i) {
    nyr_opt_label(&f, base + (int64_t)i * 65537);
    if (i == 159)
      nyr_opt_ret(&f, result);
    else
      nyr_opt_br(&f, base + (int64_t)(i + 1) * 65537);
  }
  nyr_cfg_t cfg = {0};
  bool ok = true;
  for (int topology = 0; topology < 2 && ok; ++topology) {
    ok = topology ? nyr_cfg_build_topology(&f, &cfg) : nyr_cfg_build(&f, &cfg);
    size_t block = SIZE_MAX;
    ok = ok && cfg.block_count == 161 && cfg.label_capacity != 0 &&
         nyr_cfg_block_for_label(&cfg, -1, &block) && block == 0;
    for (size_t i = 0; i < 160 && ok; ++i)
      ok = nyr_cfg_block_for_label(&cfg, base + (int64_t)i * 65537, &block) &&
           block == i + 1;
    block = 99;
    ok = ok && !nyr_cfg_block_for_label(&cfg, base + 1, &block) && block == 99;
  }
  nyr_cfg_free(&cfg);
  nyr_ir_func_free(&f);
  if (!ok)
    fprintf(stderr, "[cfg] retained sparse-label index failed\n");
  return ok;
}

/*
 * Compare cached results against independent canonical builds, including
 * direct mutations that never call an IR insertion helper.
 */
static bool same_cfg(const nyr_cfg_t *a, const nyr_cfg_t *b, size_t n) {
  if (a->block_count != b->block_count) return false;
  size_t blocks = a->block_count;
  size_t edges = a->succ_offsets[blocks];
  if (edges != b->succ_offsets[blocks]) return false;
#define SAME(field, count) (!(count) || !memcmp(a->field, b->field, (count) * sizeof(*a->field)))
  bool ok = SAME(block_start, blocks) && SAME(block_end, blocks) &&
      SAME(block_label, blocks) && SAME(inst_block, n) &&
      SAME(reachable, blocks) && SAME(succ_offsets, blocks+1) &&
      SAME(pred_offsets, blocks+1) && SAME(succ_blocks, edges) &&
      SAME(pred_blocks, edges) && (!!a->idom == !!b->idom);
  if (a->idom && b->idom)
    ok &= SAME(idom, blocks) && SAME(dom_tin, blocks) &&
          SAME(dom_tout, blocks) && SAME(backedge_edges, edges);
#undef SAME
  return ok;
}

static bool cfg_cache_exact_invalidation(void) {
  const char *env = getenv("NYTRIX_CFG_CACHE");
  char *saved = env ? strdup(env) : NULL;
  if ((env && !saved) || nyr_opt_setenv("NYTRIX_CFG_CACHE", "1") != 0) {
    free(saved);
    return false;
  }
  nyr_func_t f;
  nyr_opt_begin(&f);
  int result = nyr_opt_const(&f, 42);
  size_t entry = f.len;
  nyr_opt_br(&f, 1000);
  for (size_t i = 0; i < 80; ++i) {
    nyr_opt_label(&f, 1000 + (int64_t)i);
    if (i == 79) nyr_opt_ret(&f, result);
    else nyr_opt_br(&f, 1001 + (int64_t)i);
  }
  nyr_cfg_t cached = {0}, reference = {0};
  bool ok = true;
  for (int topology = 0; topology < 2 && ok; ++topology) {
    bool (*build)(const nyr_func_t *, nyr_cfg_t *) = topology
        ? nyr_cfg_build_topology : nyr_cfg_build;
    for (int change = 0; change < 5 && ok; ++change) {
      if (change == 1) f.data[0].imm ^= 1; /* ordinary operand: reuse */
      if (change == 2) f.data[entry].imm = 1001; /* same-length branch edit */
      if (change == 3) f.data[entry].op = NYIR_NOP; /* boundary disappears */
      if (change == 4) {
        f.data[entry].op = NYIR_BR_INDIRECT;
        f.data[entry + 1].flags |= NYIR_INST_F_LABEL_ADDRESS_TAKEN;
      }
      ok = build(&f, &reference);
      nyr_cfg_cache_begin();
      ok = ok && build(&f, &cached) && same_cfg(&cached, &reference, f.len);
      if (ok) {
        /*
         * A caller owns its returned slab and may mutate reachability.
         */
        cached.reachable[0] = false;
        ok = build(&f, &cached) && same_cfg(&cached, &reference, f.len);
      }
      nyr_cfg_cache_end();
    }
    f.data[entry].op = NYIR_BR;
    f.data[entry].imm = 1000;
    f.data[entry + 1].flags &= ~NYIR_INST_F_LABEL_ADDRESS_TAKEN;
  }
  /*
   * Keep the same scope through a direct branch edit so a cache hit must
   * invalidate rather than relying on scope teardown.
   */
  nyr_cfg_cache_begin();
  ok = ok && nyr_cfg_build(&f, &cached);
  f.data[entry].imm = 1001;
  ok = ok && nyr_cfg_build(&f, &cached) && !cached.reachable[1];
  nyr_cfg_cache_end();
  nyr_cfg_free(&cached);
  nyr_cfg_free(&reference);
  nyr_ir_func_free(&f);
  int restore = saved ? nyr_opt_setenv("NYTRIX_CFG_CACHE", saved)
                      : nyr_opt_unsetenv("NYTRIX_CFG_CACHE");
  free(saved);
  ok = ok && restore == 0;
  if (!ok) fprintf(stderr, "[cfg] cache reuse/invalidation failed\n");
  return ok;
}

static bool single_block_cfg_initialization(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  nyr_opt_label(&f, 42);
  nyr_opt_br(&f, 42);
  nyr_cfg_t cfg = {0};
  bool ok = true;
  for (int topology = 0; topology < 2 && ok; ++topology) {
    ok = topology ? nyr_cfg_build_topology(&f, &cfg) : nyr_cfg_build(&f, &cfg);
    ok = ok && cfg.block_count == 1 && cfg.reachable[0] &&
         cfg.block_start[0] == 0 && cfg.block_end[0] == f.len &&
         cfg.succ_offsets[0] == 0 && cfg.succ_offsets[1] == 1 &&
         cfg.pred_offsets[0] == 0 && cfg.pred_offsets[1] == 1 &&
         cfg.succ_blocks[0] == 0 && cfg.pred_blocks[0] == 0;
    for (size_t i = 0; ok && i < f.len; ++i)
      ok = cfg.inst_block[i] == 0;
    if (!topology)
      ok = ok && cfg.idom[0] == -1 && cfg.dom_tin[0] == 1 &&
           cfg.dom_tout[0] == 1 && !cfg.backedge_edges[0];
  }
  nyr_cfg_free(&cfg);
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  if (!cfg_cache_exact_invalidation() || !indexed_sparse_labels() ||
      !false_branch_preserves_debug() ||
      !sparse_labels_thread_without_linear_scans() ||
      !dominators_handle_loops_and_unreachable_blocks() ||
      !dominators_use_rpo_for_large_reverse_chains(63) ||
      !dominators_use_rpo_for_large_reverse_chains(383) ||
      !single_block_cfg_initialization())
    return 1;
  /*
   * Before fusion: trampolines exist, headers still have PHIs.
   */
  nyr_func_t f;
  nyr_opt_build_two_loops(&f, 3, 3);
  if (!nyr_opt_verify(&f, "cfg/verify-before"))
    return 1;
  long long before = nyr_opt_eval(&f, "cfg/before");
  nyr_cfg_simplify(&f);
  if (!nyr_opt_verify(&f, "cfg/verify-mid"))
    return 1;
  long long mid = nyr_opt_eval(&f, "cfg/mid");

  /*
   * After fusion: moved PHIs make the merged header extra sensitive to
   * predecessor-label rewrites.
   */
  if (!nyr_affine_nest(&f)) {
    fprintf(stderr, "[cfg] fusion setup failed\n");
    return 1;
  }
  nyr_cfg_simplify(&f);
  if (!nyr_opt_verify(&f, "cfg/verify-after"))
    return 1;
  long long after = nyr_opt_eval(&f, "cfg/after");
  if (nyr_opt_want_dump())
    nyr_dump(stdout, &f, "after-cfg");
  nyr_ir_func_free(&f);
  nyr_opt_check("cfg", before, mid, 209);
  nyr_opt_check("cfg-fused", before, after, 209);
  return 0;
}
