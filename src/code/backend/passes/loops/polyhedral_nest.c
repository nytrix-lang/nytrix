/*
 * Affine loop-nest analysis and adjacent counted-loop fusion.
 *
 * The fusion transform merges two consecutive counted loops with identical
 * trip counts into one loop whose body executes both iterations.  This is
 * the safe subset of PLUTO-style fusion: it fires only on the canonical
 * structured shape, refuses any loop whose body stores to memory or calls,
 * and bails whenever the CFG deviates from the pattern below.
 *
 * Canonical shape fused by this pass:
 *
 *   P1: setup            BR h1
 *   H1: phis; cmp1       BR_IF c1 -> B1      fallthrough -> gap -> P2
 *   B1/K1: body1         BR h1               (latch retargeted to B2)
 *   gap: trivial BR-only blocks on the exit path
 *   P2: setup            BR h2               (retargeted to X)
 *   H2: phis; cmp2       BR_IF c2 -> B2      fallthrough -> X
 *   B2/K2: body2         BR h2               (retargeted to h1)
 *   X: post-loop code
 *
 * After fusion the merged header carries L1's phis plus L2's non-IV phis,
 * the IV phi of L2 is replaced by L1's IV (identical init/step/trip), and
 * the backedge flows K1 -> B2 .. K2 -> H1.  Loop-carried accumulators of
 * L2 stay correct because their header PHIs move with the merge; values
 * defined in B2 could not have escaped to X in the original SSA either,
 * since only header PHIs dominate the exit.
 *
 * References:
 *  Bondhugula, Hartono, Ramanujam, Sadayappan - "A Practical Automatic
 *   Polyhedral Parallelizer and Locality Optimizer" (PLDI 2008).
 *  Kennedy & McKinley - "Optimizing for Parallelism and Data Locality"
 *   (ICS 1992).  Fusion legality under dependences.
 *  Cooper & Torczon - Engineering a Compiler, 2nd Ed., Ch.8 §8.5.
 */
#include "code/backend/passes/verify/loop.h"
#include "code/backend/passes/util.h"
#include <limits.h>
#include <stdlib.h>
#include <string.h>

#define NY_AFFINE_MAX_ACCESS 32

typedef struct {
  int64_t coeffs; /* coefficient of the loop IV */
  int64_t constant;
  bool is_write;
} affine_access_t;

typedef struct {
  affine_access_t accesses[NY_AFFINE_MAX_ACCESS];
  size_t count;
} access_pattern_t;

/*
 * Recover the affine form `coeffs * iv + constant` of a scalar value when
 * one exists.  Returns false for anything nonlinear or unrelated to the IV.
 */
static bool extract_affine(const nyr_func_t *f, const int *defs, int value,
                           int64_t iv, affine_access_t *out) {
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *in = &f->data[defs[value]];

  memset(out, 0, sizeof(*out));
  switch (in->op) {
  case NYIR_CONST_I64:
    out->constant = in->imm;
    return true;
  case NYIR_PHI:
    /*
     * A header PHI is exactly the IV when its destination is the IV.
     */
    if (in->dst == iv) {
      out->coeffs = 1;
      return true;
    }
    return false;
  default:
    break;
  }
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) {
    affine_access_t a = {0}, b = {0};
    if (!extract_affine(f, defs, in->a, iv, &a) ||
        !extract_affine(f, defs, in->b, iv, &b))
      return false;
    bool add = in->op == NYIR_ADD_I64;
    out->coeffs = add ? a.coeffs + b.coeffs : a.coeffs - b.coeffs;
    out->constant = add ? a.constant + b.constant : a.constant - b.constant;
    return true;
  }
  if (in->op == NYIR_MUL_I64) {
    affine_access_t a = {0}, b = {0};
    if (!extract_affine(f, defs, in->a, iv, &a) ||
        !extract_affine(f, defs, in->b, iv, &b))
      return false;
    if (a.coeffs == 0 && b.coeffs != 0) {
      out->coeffs = b.coeffs * a.constant;
      out->constant = b.constant * a.constant;
      return true;
    }
    if (b.coeffs == 0 && a.coeffs != 0) {
      out->coeffs = a.coeffs * b.constant;
      out->constant = a.constant * b.constant;
      return true;
    }
    return false;
  }
  return false;
}

/*
 * Collect the memory accesses of one natural loop.  Accesses whose
 * addresses are not provably affine in the loop IV count conservatively
 * as writes so they block fusion.
 */
static void find_loop_accesses(const nyr_func_t *f, const int *defs,
                               const nyr_cfg_t *cfg, const bool *in_loop,
                               const nyr_scev_loop_t *loop,
                               access_pattern_t *pattern) {
  memset(pattern, 0, sizeof(*pattern));
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!in_loop[block])
      continue;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      bool store = in->op == NYIR_STORE_I64;
      bool load = in->op == NYIR_LOAD_I64;
      if (!store && !load)
        continue;
      affine_access_t access = {0};
      if (extract_affine(f, defs, in->a, loop->iv, &access) &&
          access.coeffs != 0)
        access.is_write = store;
      else
        access.is_write = true;
      if (pattern->count < NY_AFFINE_MAX_ACCESS)
        pattern->accesses[pattern->count++] = access;
    }
  }
}

static size_t block_for_label(const nyr_cfg_t *cfg, int64_t label) {
  size_t b = 0;
  if (nyr_cfg_block_for_label(cfg, label, &b))
    return b;
  return SIZE_MAX;
}

/*
 * One-past-the-last-real-instruction index of a block.
 */
static size_t pred_count(const nyr_cfg_t *cfg, size_t block) {
  return cfg->pred_offsets[block + 1] - cfg->pred_offsets[block];
}

static bool pred_is(const nyr_cfg_t *cfg, size_t block, size_t want) {
  for (size_t p = cfg->pred_offsets[block]; p < cfg->pred_offsets[block + 1];
       ++p)
    if (cfg->pred_blocks[p] == want)
      return true;
  return false;
}

/*
 * A trivial block holds only its LABEL, NOPs, and one unconditional BR.
 * Returns the successor block through `next` when the shape matches.
 */
static bool trivial_br_block(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t block, size_t *next) {
  size_t last = nyr_block_last_non_nop(f, cfg, block);
  if (last <= cfg->block_start[block])
    return false;
  const nyr_inst_t *term = &f->data[last - 1];
  if (term->op != NYIR_BR || term->imm < 0)
    return false;
  for (size_t i = cfg->block_start[block]; i + 1 < last; ++i)
    if (f->data[i].op != NYIR_LABEL && f->data[i].op != NYIR_NOP)
      return false;
  size_t target = block_for_label(cfg, term->imm);
  if (target == SIZE_MAX || target == block)
    return false;
  *next = target;
  return true;
}

/*
 * Effects that disqualify an instruction from living inside a fused loop.
 */
#define AFFINE_FORBIDDEN_EFFECTS                                               \
  (NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_CALL |     \
   NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP | NYIR_EFFECT_VOLATILE |         \
   NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO | \
   NYIR_EFFECT_THREAD | NYIR_EFFECT_FFI | NYIR_EFFECT_FENV)

/*
 * Calls, traps, and control effects make interleaving unsafe.
 */
static bool loops_call_free(const nyr_func_t *f, const nyr_cfg_t *cfg,
                            const bool *in1, const bool *in2) {
  for (size_t pass = 0; pass < 2; ++pass) {
    const bool *in_loop = pass == 0 ? in1 : in2;
    for (size_t b = 0; b < cfg->block_count; ++b) {
      if (!in_loop[b])
        continue;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op == NYIR_NOP || in->op == NYIR_LABEL || in->op == NYIR_PHI ||
            in->op == NYIR_BR || in->op == NYIR_BR_IF)
          continue;
        if (in->op == NYIR_RET)
          return false;
        if (nyr_effective_effects(in) & AFFINE_FORBIDDEN_EFFECTS)
          return false;
      }
    }
  }
  return true;
}

typedef struct {
  nyr_phi_incoming_t *incoming;
  size_t len;
  int dst;
} saved_phi_t;

static void saved_phi_free(saved_phi_t *phi) { free(phi->incoming); }

/*
 * Deep-copy a PHI so it can be re-emitted elsewhere after discarding.
 */
static bool saved_phi_copy(const nyr_inst_t *in, saved_phi_t *out) {
  out->incoming = malloc(in->phi_incoming_len * sizeof(*out->incoming));
  if (!out->incoming)
    return false;
  memcpy(out->incoming, in->phi_incoming,
         in->phi_incoming_len * sizeof(*out->incoming));
  out->len = in->phi_incoming_len;
  out->dst = in->dst;
  return true;
}

/*
 * Splice `inst` into the stream at `pos`, shifting everything else up.
 */
static bool insert_inst(nyr_func_t *f, size_t pos, const nyr_inst_t *inst) {
  if (!nir_ensure_inst_space(f, 1))
    return false;
  memmove(&f->data[pos + 1], &f->data[pos], (f->len - pos) * sizeof(*f->data));
  f->data[pos] = *inst;
  f->len++;
  return true;
}

static bool emit_saved_phi(nyr_func_t *f, size_t pos, const saved_phi_t *phi) {
  nyr_phi_incoming_t *incoming = malloc(phi->len * sizeof(*incoming));
  if (!incoming)
    return false;
  memcpy(incoming, phi->incoming, phi->len * sizeof(*incoming));
  nyr_inst_t inst = {.op = NYIR_PHI, .dst = phi->dst};
  inst.phi_incoming = incoming;
  inst.phi_incoming_len = phi->len;
  if (!insert_inst(f, pos, &inst)) {
    free(incoming);
    return false;
  }
  return true;
}

/*
 * Fuse one adjacent pair of counted loops.  Returns true when the function
 * was rewritten; leaves it untouched on every bail-out.
 */
static bool fuse_adjacent_pair(nyr_func_t *f, const nyr_scev_info_t *info) {
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  bool *mask1 = NULL, *mask2 = NULL;
  saved_phi_t moved[NY_AFFINE_MAX_ACCESS];
  size_t moved_count = 0;
  bool committed = false;
  bool ok = false;

  if (!defs || !nyr_cfg_build(f, &cfg))
    goto out;
  mask1 = calloc(cfg.block_count, sizeof(*mask1));
  mask2 = calloc(cfg.block_count, sizeof(*mask2));
  if (!mask1 || !mask2)
    goto out;

  for (size_t li = 0; li < info->count && !committed; ++li) {
    const nyr_scev_loop_t *l1 = &info->loops[li];
    if (!l1->trip_count_known || l1->trip_count < 1)
      continue;
    for (size_t lj = 0; lj < info->count && !committed; ++lj) {
      const nyr_scev_loop_t *l2 = &info->loops[lj];
      if (lj == li || l2->header_block == l1->header_block)
        continue;
      /*
       * Identical iteration space: same count, start, and stride.
       */
      if (!l2->trip_count_known || l2->trip_count != l1->trip_count)
        continue;
      if (!l1->init_is_const || !l2->init_is_const || l2->init != l1->init ||
          l2->step != l1->step)
        continue;

      size_t h1b = l1->header_block, k1b = l1->latch_block,
             p1b = l1->preheader_block;
      size_t h2b = l2->header_block, k2b = l2->latch_block,
             p2b = l2->preheader_block;
      if (k2b == k1b || p1b == SIZE_MAX || p2b == SIZE_MAX)
        continue;
      int64_t h1l = cfg.block_label[h1b], h2l = cfg.block_label[h2b];
      int64_t p1l = cfg.block_label[p1b], p2l = cfg.block_label[p2b];

      /*
       * Guard shapes: both headers end in BR_IF whose taken edge enters
       * the loop and whose fallthrough begins the next region.
       */
      size_t g1i = nyr_block_last_non_nop(f, &cfg, h1b);
      size_t g2i = nyr_block_last_non_nop(f, &cfg, h2b);
      if (g1i >= f->len || g2i >= f->len)
        continue;
      if (g1i <= cfg.block_start[h1b] || g2i <= cfg.block_start[h2b])
        continue;
      const nyr_inst_t *guard1 = &f->data[g1i - 1];
      const nyr_inst_t *guard2 = &f->data[g2i - 1];
      if (guard1->op != NYIR_BR_IF || guard2->op != NYIR_BR_IF)
        continue;
      if (block_for_label(&cfg, guard1->imm) == SIZE_MAX)
        continue;
      size_t b2b = block_for_label(&cfg, guard2->imm);
      if (b2b == SIZE_MAX)
        continue;
      int64_t b2l = cfg.block_label[b2b];

      /*
       * Latch shapes: both latches close with BR back to their header.
       */
      size_t t1i = nyr_block_last_non_nop(f, &cfg, k1b);
      size_t t2i = nyr_block_last_non_nop(f, &cfg, k2b);
      if (t1i <= cfg.block_start[k1b] || t2i <= cfg.block_start[k2b])
        continue;
      if (f->data[t1i - 1].op != NYIR_BR || f->data[t1i - 1].imm != h1l)
        continue;
      if (f->data[t2i - 1].op != NYIR_BR || f->data[t2i - 1].imm != h2l)
        continue;

      /*
       * Adjacency: guard1's fallthrough reaches P2 across trivial
       * branch-only blocks, and nothing else feeds P2.
       */
      size_t entry = cfg.inst_block[g1i];
      size_t cur = entry;
      size_t hops = 0;
      while (cur != p2b && hops++ < 8) {
        size_t next;
        if (!trivial_br_block(f, &cfg, cur, &next)) {
          cur = SIZE_MAX;
          break;
        }
        cur = next;
      }
      if (cur != p2b || pred_count(&cfg, p2b) != 1)
        continue;

      /*
       * H2 must be entered only from P2 and its own latch, and H1 only
       * from its preheader and a single latch (multi-latch loops would
       * leave dangling backedges after the terminator rewrite).
       */
      if (pred_count(&cfg, h2b) != 2 || !pred_is(&cfg, h2b, p2b) ||
          !pred_is(&cfg, h2b, k2b))
        continue;
      if (pred_count(&cfg, h1b) != 2 || !pred_is(&cfg, h1b, p1b))
        continue;

      /*
       * Exit target X: guard2's fallthrough, labeled and phi-free (the
       * rerouted exit chain makes P2 an extra X predecessor).
       */
      size_t xb = cfg.inst_block[g2i];
      int64_t xl = cfg.block_label[xb];
      if (xl < 0)
        continue;
      bool x_has_phi = false;
      for (size_t i = cfg.block_start[xb]; i < cfg.block_end[xb]; ++i)
        if (f->data[i].op == NYIR_PHI)
          x_has_phi = true;
      if (x_has_phi)
        continue;

      /*
       * Legality: no calls or traps anywhere, and the affine access scan
       * must not surface writes or unanalyzable addresses.
       */
      if (!nyr_cfg_natural_loop_blocks(&cfg, k1b, h1b, mask1,
                                       cfg.block_count) ||
          !nyr_cfg_natural_loop_blocks(&cfg, k2b, h2b, mask2, cfg.block_count))
        continue;
      if (!loops_call_free(f, &cfg, mask1, mask2))
        continue;
      access_pattern_t pat1, pat2;
      find_loop_accesses(f, defs, &cfg, mask1, l1, &pat1);
      find_loop_accesses(f, defs, &cfg, mask2, l2, &pat2);
      bool any_write = false;
      for (size_t a = 0; a < pat1.count; ++a)
        any_write |= pat1.accesses[a].is_write;
      for (size_t a = 0; a < pat2.count; ++a)
        any_write |= pat2.accesses[a].is_write;
      if (any_write)
        continue;

      /*
       * P2 setup must be constants so hoisting cannot break dominance.
       */
      bool setup_ok = true;
      for (size_t i = cfg.block_start[p2b]; i + 1 < cfg.block_end[p2b]; ++i) {
        if (f->data[i].op == NYIR_LABEL || f->data[i].op == NYIR_NOP)
          continue;
        if (f->data[i].op != NYIR_CONST_I64)
          setup_ok = false;
      }
      if (!setup_ok)
        continue;

      /*
       * Commit.  Snapshot phase first: moved PHI entries are relabeled so
       * their entry edge reads P1 (the merged guard input), and P2's
       * constants are remembered for re-emission above H1.
       */
      int64_t cst_imm[NY_AFFINE_MAX_ACCESS];
      int cst_dst[NY_AFFINE_MAX_ACCESS];
      size_t cst_count = 0;
      for (size_t i = cfg.block_start[p2b]; i + 1 < cfg.block_end[p2b]; ++i) {
        if (f->data[i].op != NYIR_CONST_I64)
          continue;
        if (cst_count == NY_AFFINE_MAX_ACCESS) {
          setup_ok = false;
          break;
        }
        cst_dst[cst_count] = f->data[i].dst;
        cst_imm[cst_count] = f->data[i].imm;
        cst_count++;
      }
      if (!setup_ok)
        continue;

      for (size_t i = cfg.block_start[h2b]; i < g2i - 1; ++i) {
        if (f->data[i].op != NYIR_PHI)
          continue;
        if (moved_count == NY_AFFINE_MAX_ACCESS ||
            !saved_phi_copy(&f->data[i], &moved[moved_count]))
          goto out;
        moved_count++;
      }
      for (size_t m = 0; m < moved_count; ++m)
        for (size_t k = 0; k < moved[m].len; ++k)
          if (moved[m].incoming[k].predecessor_label == p2l)
            moved[m].incoming[k].predecessor_label = p1l;

      /*
       * L2's IV trajectory equals L1's; route every use to L1's IV.
       */
      if (!nyr_replace_all_uses(f, l2->iv, l1->iv))
        goto out;

      /*
       * Discard phase: index-stable NOP fills only.  cmp2 stays alive as
       * a dead definition, which is legal SSA; its branch becomes an
       * unconditional jump to the exit so the abandoned H2 shell stays
       * terminated.
       */
      for (size_t i = cfg.block_start[h2b]; i < g2i - 1; ++i)
        if (f->data[i].op == NYIR_PHI)
          nyr_inst_discard(&f->data[i]);
      nyr_inst_discard(&f->data[g2i - 1]);
      f->data[g2i - 1].op = NYIR_BR;
      f->data[g2i - 1].imm = xl;
      f->data[g2i - 1].effects = nyr_inst_effects(&f->data[g2i - 1]);
      for (size_t i = cfg.block_start[p2b]; i + 1 < cfg.block_end[p2b]; ++i)
        if (f->data[i].op != NYIR_LABEL)
          nyr_inst_discard(&f->data[i]);

      /*
       * Terminator edits by label: collapse the exit chain onto X and
       * close the merged cycle K1 -> B2 .. K2 -> H1.
       */
      cur = entry;
      hops = 0;
      while (cur != p2b && hops++ < 8) {
        size_t next;
        size_t last = nyr_block_last_non_nop(f, &cfg, cur);
        if (!trivial_br_block(f, &cfg, cur, &next))
          break;
        f->data[last - 1].imm = xl;
        cur = next;
      }
      size_t p2t = nyr_block_last_non_nop(f, &cfg, p2b);
      if (p2t > cfg.block_start[p2b] && f->data[p2t - 1].op == NYIR_BR)
        f->data[p2t - 1].imm = xl;
      f->data[t1i - 1].imm = b2l; /* latch1 continues into body2 */
      f->data[t2i - 1].imm = h1l; /* latch2 closes the merged loop */

      /*
       * L1's backedge now arrives from K2 (latch 2): every non-entry
       * incoming on H1's PHIs retargets to K2's label. Relabeling to
       * B2 was only correct when loop 2's body was a single block;
       * with a multi-block body the machine lowerer found no incoming
       * matching the actual K2 -> H1 edge and aborted the build.
       */
      int64_t k2l = cfg.block_label[k2b];
      if (k2l < 0)
        continue;
      for (size_t i = cfg.block_start[h1b] + 1; i < cfg.block_end[h1b]; ++i) {
        if (f->data[i].op != NYIR_PHI)
          break;
        for (size_t k = 0; k < f->data[i].phi_incoming_len; ++k)
          if (f->data[i].phi_incoming[k].predecessor_label != p1l)
            f->data[i].phi_incoming[k].predecessor_label = k2l;
      }

      /*
       * Insertion phase, higher positions first so earlier targets stay
       * valid without recomputation.  The moved PHIs land right after
       * H1's existing PHIs; P2's constants land just before P1's BR.
       */
      size_t phi_ins = cfg.block_start[h1b] + 1;
      while (phi_ins < f->len && f->data[phi_ins].op == NYIR_PHI)
        phi_ins++;
      size_t p1t = nyr_block_last_non_nop(f, &cfg, p1b);
      size_t cst_pos = p1t - 1;
      if (phi_ins > cst_pos) {
        for (size_t m = moved_count; m > 0; --m)
          if (!emit_saved_phi(f, phi_ins, &moved[m - 1]))
            goto out;
        for (size_t c = cst_count; c > 0; --c)
          if (!insert_inst(f, cst_pos,
                           &(nyr_inst_t){.op = NYIR_CONST_I64,
                                         .dst = cst_dst[c - 1],
                                         .imm = cst_imm[c - 1]}))
            goto out;
      } else {
        for (size_t c = cst_count; c > 0; --c)
          if (!insert_inst(f, cst_pos,
                           &(nyr_inst_t){.op = NYIR_CONST_I64,
                                         .dst = cst_dst[c - 1],
                                         .imm = cst_imm[c - 1]}))
            goto out;
        for (size_t m = moved_count; m > 0; --m)
          if (!emit_saved_phi(f, phi_ins, &moved[m - 1]))
            goto out;
      }

      committed = true;
      ok = true;
    }
  }

out:
  for (size_t m = 0; m < moved_count; ++m)
    saved_phi_free(&moved[m]);
  free(mask1);
  free(mask2);
  free(defs);
  nyr_cfg_free(&cfg);
  return ok;
}

typedef struct {
  int value;
  int sign;
} affine_address_term_t;

static bool affine_address_wrapping(const nyr_inst_t *in) {
  return !(in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME |
                         NYIR_INST_F_ASSUME)) &&
         (in->scalar_class == NYIR_SCALAR_UNKNOWN ||
          in->scalar_class == NYIR_SCALAR_I64_RAW ||
          in->scalar_class == NYIR_SCALAR_POINTER);
}

static int affine_address_root_copy(const nyr_func_t *f, const int *defs,
                                    int value) {
  for (int depth = 0; f && defs && value >= 0 && value < f->next_value &&
                      defs[value] >= 0 && depth < 32;
       ++depth) {
    const nyr_inst_t *in = &f->data[(size_t)defs[value]];
    if (in->op != NYIR_COPY || !affine_address_wrapping(in))
      break;
    value = in->a;
  }
  return value;
}

/*
 * A value used to form a hoistable row base must be available on every entry
 * to the loop, including after an early conditional exit on another path.
 */
static bool affine_address_dominates_header(const nyr_func_t *f,
                                            const nyr_cfg_t *cfg,
                                            const int *defs,
                                            const bool *members, int value,
                                            size_t header) {
  value = affine_address_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= f->len)
    return false;
  size_t block = cfg->inst_block[(size_t)defs[value]];
  return block < cfg->block_count && !members[block] &&
         nyr_cfg_dominates(cfg, block, header);
}

/*
 * A literal synthesized in the loop body is just as safe to hoist as an
 * entry constant: it has no observable effects and retains the same value on
 * every iteration. Its definition must still dominate the rewritten use.
 */
static bool affine_address_hoistable_invariant(
    const nyr_func_t *f, const nyr_cfg_t *cfg, const int *defs,
    const bool *members, int value, size_t header, size_t use_pc) {
  if (affine_address_dominates_header(f, cfg, defs, members, value, header))
    return true;
  value = affine_address_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= use_pc)
    return false;
  size_t def_block = cfg->inst_block[(size_t)defs[value]];
  size_t use_block = cfg->inst_block[use_pc];
  return def_block < cfg->block_count && use_block < cfg->block_count &&
         members[def_block] && f->data[(size_t)defs[value]].op == NYIR_CONST_I64 &&
         nyr_cfg_dominates(cfg, def_block, use_block);
}

static bool affine_address_const(const nyr_func_t *f, const int *defs,
                                 int value, int64_t *out) {
  value = affine_address_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= f->len ||
      f->data[(size_t)defs[value]].op != NYIR_CONST_I64)
    return false;
  *out = f->data[(size_t)defs[value]].imm;
  return true;
}

/*
 * SCEV deliberately rejects loops whose control does not have the canonical
 * single-exit header test. For a count-zero fallback, prove a narrower shape:
 * one loop-carried unit-step PHI, at least two exiting edges, and a guard that
 * dominates the latch and bounds the IV before it can wrap. The split is
 * control-flow neutral, so early returns on an exit path remain untouched.
 */
static bool affine_address_multi_exit_iv(const nyr_func_t *f,
                                         const nyr_cfg_t *cfg,
                                         const int *defs,
                                         const bool *members, size_t header,
                                         size_t latch, int iv) {
  if (header >= cfg->block_count || latch >= cfg->block_count ||
      !cfg->reachable[header] || !members[header] || !members[latch] ||
      !nyr_cfg_dominates(cfg, header, latch))
    return false;
  size_t latch_end = nyr_block_last_non_nop(f, cfg, latch);
  if (latch_end <= cfg->block_start[latch] ||
      f->data[latch_end - 1].op != NYIR_BR ||
      f->data[latch_end - 1].imm != cfg->block_label[header])
    return false;

  size_t preheader = SIZE_MAX;
  for (size_t e = cfg->pred_offsets[header];
       e < cfg->pred_offsets[header + 1]; ++e) {
    size_t pred = cfg->pred_blocks[e];
    if (members[pred]) {
      if (pred != latch)
        return false;
    } else if (preheader == SIZE_MAX) {
      preheader = pred;
    } else {
      return false;
    }
  }
  if (preheader == SIZE_MAX || cfg->block_label[preheader] < 0 ||
      cfg->block_label[latch] < 0)
    return false;

  const nyr_inst_t *phi = NULL;
  for (size_t pc = cfg->block_start[header]; pc < cfg->block_end[header];
       ++pc)
    if (f->data[pc].op == NYIR_PHI && f->data[pc].dst == iv) {
      phi = &f->data[pc];
      break;
    }
  if (!phi || phi->phi_incoming_len != 2)
    return false;
  int init = -1, next = -1;
  for (size_t i = 0; i < phi->phi_incoming_len; ++i) {
    const nyr_phi_incoming_t *edge = &phi->phi_incoming[i];
    if (edge->predecessor_label == cfg->block_label[preheader])
      init = edge->value;
    else if (edge->predecessor_label == cfg->block_label[latch])
      next = edge->value;
    else
      return false;
  }
  if (init < 0 || next < 0 ||
      !affine_address_dominates_header(f, cfg, defs, members, init, header))
    return false;
  next = affine_address_root_copy(f, defs, next);
  if (next < 0 || next >= f->next_value || defs[next] < 0 ||
      (size_t)defs[next] >= f->len)
    return false;
  size_t next_pc = (size_t)defs[next];
  size_t next_block = cfg->inst_block[next_pc];
  if (next_block >= cfg->block_count || !members[next_block] ||
      !nyr_cfg_dominates(cfg, next_block, latch))
    return false;
  const nyr_inst_t *inc = &f->data[next_pc];
  if (!affine_address_wrapping(inc) ||
      (inc->op != NYIR_ADD_I64 && inc->op != NYIR_SUB_I64))
    return false;
  int step_value = -1;
  int64_t sign = 1;
  if (affine_address_root_copy(f, defs, inc->a) == iv)
    step_value = inc->b, sign = inc->op == NYIR_ADD_I64 ? 1 : -1;
  else if (inc->op == NYIR_ADD_I64 &&
           affine_address_root_copy(f, defs, inc->b) == iv)
    step_value = inc->a;
  int64_t step = 0;
  if (step_value < 0 || !affine_address_const(f, defs, step_value, &step) ||
      !affine_address_dominates_header(f, cfg, defs, members, step_value,
                                       header) ||
      (step != 1 && step != -1))
    return false;
  step *= sign;

  size_t exits = 0;
  bool bounded = false;
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!members[block])
      continue;
    if (!nyr_cfg_dominates(cfg, header, block))
      return false;
    size_t end = nyr_block_last_non_nop(f, cfg, block);
    for (size_t pc = cfg->block_start[block]; pc < end; ++pc)
      if (f->data[pc].op == NYIR_BR_INDIRECT)
        return false;
    for (size_t e = cfg->succ_offsets[block];
         e < cfg->succ_offsets[block + 1]; ++e) {
      size_t exit_block = cfg->succ_blocks[e];
      if (members[exit_block])
        continue;
      ++exits;
    }
    if (end <= cfg->block_start[block] ||
        f->data[end - 1].op != NYIR_BR_IF ||
        !nyr_cfg_dominates(cfg, block, latch))
      continue;
    const nyr_inst_t *branch = &f->data[end - 1];
    size_t inside = block_for_label(cfg, branch->imm);
    if (inside == SIZE_MAX || !members[inside])
      continue;
    bool has_exit = false;
    for (size_t e = cfg->succ_offsets[block];
         e < cfg->succ_offsets[block + 1]; ++e)
      has_exit |= !members[cfg->succ_blocks[e]];
    if (!has_exit || block == next_block ||
        !nyr_cfg_dominates(cfg, block, next_block))
      continue;
    int cmp_value = affine_address_root_copy(f, defs, branch->a);
    if (cmp_value < 0 || cmp_value >= f->next_value ||
        defs[cmp_value] < 0 || (size_t)defs[cmp_value] >= end)
      continue;
    const nyr_inst_t *cmp = &f->data[(size_t)defs[cmp_value]];
    int64_t limit = 0;
    if (cmp->op != NYIR_CMP_I64 ||
        affine_address_root_copy(f, defs, cmp->a) != iv ||
        !affine_address_dominates_header(f, cfg, defs, members, cmp->b,
                                         header) ||
        !affine_address_const(f, defs, cmp->b, &limit))
      continue;
    /*
     * A true in-loop edge makes every backedge satisfy a strict bound.
     * The recurrence cannot wrap before the false edge leaves the loop.
     */
    if ((step == 1 && (cmp->cmp == NYIR_CMP_LT ||
                       (cmp->cmp == NYIR_CMP_LE && limit < INT64_MAX))) ||
        (step == -1 && (cmp->cmp == NYIR_CMP_GT ||
                        (cmp->cmp == NYIR_CMP_GE && limit > INT64_MIN))))
      bounded = true;
  }
  return exits >= 2 && bounded;
}

static bool affine_address_collect_terms(const nyr_func_t *f, const int *defs,
                                         const nyr_cfg_t *cfg,
                                         const bool *in_loop, int value, int iv,
                                         int sign, affine_address_term_t *terms,
                                         size_t *term_count,
                                         int *iv_coefficient,
                                         bool allow_loop_constants,
                                         unsigned depth) {
  if (!f || !defs || !cfg || !in_loop || !terms || !term_count ||
      !iv_coefficient || depth > 24)
    return false;
  value = affine_address_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  if (value == iv) {
    *iv_coefficient += sign;
    return *iv_coefficient >= -1 && *iv_coefficient <= 1;
  }
  size_t def = (size_t)defs[value];
  size_t block = cfg->inst_block[def];
  if (block >= cfg->block_count || !in_loop[block] ||
      (allow_loop_constants && f->data[def].op == NYIR_CONST_I64)) {
    if (*term_count >= 32)
      return false;
    terms[(*term_count)++] =
        (affine_address_term_t){.value = value, .sign = sign};
    return true;
  }
  const nyr_inst_t *in = &f->data[def];
  if (!affine_address_wrapping(in) ||
      (in->op != NYIR_ADD_I64 && in->op != NYIR_SUB_I64))
    return false;
  return affine_address_collect_terms(f, defs, cfg, in_loop, in->a, iv, sign,
                                      terms, term_count, iv_coefficient,
                                      allow_loop_constants, depth + 1) &&
         affine_address_collect_terms(f, defs, cfg, in_loop, in->b, iv,
                                      in->op == NYIR_ADD_I64 ? sign : -sign,
                                      terms, term_count, iv_coefficient,
                                      allow_loop_constants, depth + 1);
}

static nyr_inst_t affine_address_inst(nyr_op_t op, int dst, int a, int b) {
  return (nyr_inst_t){
      .op = op, .dst = dst, .a = a, .b = b, .c = -1, .d = -1, .e = -1, .f = -1};
}

/*
 * Split either `base + ((inv + iv) << scale)` or `base + ((x << scale) + disp)`
 * inside `members` into an invariant `NYIR_INST_F_AFFINE_ADDR_BASE` add plus a
 * loop-local scaled offset. Both forms preserve the address modulo 2^64 via
 * wrapping ADD/SUB/SHL associativity and distributivity.
 */
static bool affine_address_try_split_for_iv(
    nyr_func_t *f, const nyr_cfg_t *cfg, const int *defs, const bool *members,
    size_t pc, int addr_a, int addr_b, int iv, bool allow_prescaled,
    size_t strict_header, bool *out_rewritten) {
  *out_rewritten = false;
  for (size_t base_side = 0; base_side < 2 && !*out_rewritten; ++base_side) {
    int base = base_side == 0 ? addr_a : addr_b;
    int byte_offset = base_side == 0 ? addr_b : addr_a;
    base = affine_address_root_copy(f, defs, base);
    byte_offset = affine_address_root_copy(f, defs, byte_offset);
    if (base < 0 || base >= f->next_value || defs[base] < 0 ||
        (size_t)defs[base] >= pc || byte_offset < 0 ||
        byte_offset >= f->next_value || defs[byte_offset] < 0 ||
        (size_t)defs[byte_offset] >= pc)
      continue;
    size_t base_block = cfg->inst_block[(size_t)defs[base]];
    if (base_block >= cfg->block_count || members[base_block] ||
        (strict_header != SIZE_MAX &&
         !affine_address_dominates_header(f, cfg, defs, members, base,
                                          strict_header)))
      continue;
    const nyr_inst_t *scale = &f->data[(size_t)defs[byte_offset]];
    if (!affine_address_wrapping(scale))
      continue;
    if (allow_prescaled && (scale->op == NYIR_ADD_I64 ||
                            scale->op == NYIR_SUB_I64)) {
      bool subtract = scale->op == NYIR_SUB_I64;
      for (int disp_side = subtract ? 1 : 0; disp_side < 2; ++disp_side) {
        int disp = affine_address_root_copy(
            f, defs, disp_side == 0 ? scale->a : scale->b);
        int scaled = affine_address_root_copy(
            f, defs, disp_side == 0 ? scale->b : scale->a);
        if (disp < 0 || disp >= f->next_value || defs[disp] < 0 ||
            (size_t)defs[disp] >= pc || scaled < 0 ||
            scaled >= f->next_value || defs[scaled] < 0 ||
            (size_t)defs[scaled] >= pc)
          continue;
        size_t disp_block = cfg->inst_block[(size_t)defs[disp]];
        size_t scaled_block = cfg->inst_block[(size_t)defs[scaled]];
        if (disp_block >= cfg->block_count || members[disp_block] ||
            scaled_block >= cfg->block_count || !members[scaled_block])
          continue;
        if (strict_header != SIZE_MAX &&
            !affine_address_dominates_header(f, cfg, defs, members, disp,
                                             strict_header))
          continue;
        const nyr_inst_t *sh = &f->data[(size_t)defs[scaled]];
        if (sh->op != NYIR_SHL_I64 || !affine_address_wrapping(sh))
          continue;
        int sv = affine_address_root_copy(f, defs, sh->b);
        if (sv < 0 || sv >= f->next_value || defs[sv] < 0 ||
            (size_t)defs[sv] >= pc ||
            f->data[(size_t)defs[sv]].op != NYIR_CONST_I64)
          continue;
        int64_t sh_imm = f->data[(size_t)defs[sv]].imm;
        if (sh_imm < 1 || sh_imm > 3 ||
            (size_t)f->next_value > (size_t)INT_MAX - 2)
          continue;
        if (f->len > SIZE_MAX / sizeof(*f->data) - 2)
          return false;
        if (!nir_ensure_inst_space(f, 2))
          return false;
        int row_base = f->next_value++;
        nyr_inst_t make_row_base =
            affine_address_inst(subtract ? NYIR_SUB_I64 : NYIR_ADD_I64,
                                row_base, base, disp);
        make_row_base.flags |= NYIR_INST_F_AFFINE_ADDR_BASE;
        if (!insert_inst(f, pc, &make_row_base))
          return false;
        int split_address = f->next_value++;
        nyr_inst_t make_address =
            affine_address_inst(NYIR_ADD_I64, split_address, row_base, scaled);
        if (!insert_inst(f, pc + 1, &make_address))
          return false;
        f->data[pc + 2].a = split_address;
        *out_rewritten = true;
        break;
      }
      continue;
    }
    if (iv < 0 || scale->op != NYIR_SHL_I64)
      continue;
    int64_t shift = 0;
    int shift_value = affine_address_root_copy(f, defs, scale->b);
    if (shift_value < 0 || shift_value >= f->next_value ||
        defs[shift_value] < 0 || (size_t)defs[shift_value] >= pc ||
        f->data[(size_t)defs[shift_value]].op != NYIR_CONST_I64)
      continue;
    shift = f->data[(size_t)defs[shift_value]].imm;
    if (shift < 1 || shift > 3 ||
        (strict_header != SIZE_MAX &&
         !affine_address_hoistable_invariant(
             f, cfg, defs, members, shift_value, strict_header, pc)))
      continue;
    affine_address_term_t terms[32];
    size_t term_count = 0;
    int iv_coefficient = 0;
    if (!affine_address_collect_terms(f, defs, cfg, members, scale->a, iv, 1,
                                      terms, &term_count, &iv_coefficient,
                                      strict_header != SIZE_MAX, 0) ||
        iv_coefficient != 1 || term_count == 0)
      continue;
    if (strict_header != SIZE_MAX) {
      bool invariant = true;
      for (size_t t = 0; t < term_count; ++t)
        invariant &= affine_address_hoistable_invariant(
            f, cfg, defs, members, terms[t].value, strict_header, pc);
      if (!invariant)
        continue;
    }
    /*
     * Start the invariant sum at a positive term, or subtract the entire
     * sum of negative terms from the base. All arithmetic wraps at 64 bits.
     */
    bool subtract_row = false;
    if (terms[0].sign < 0) {
      size_t positive = 1;
      while (positive < term_count && terms[positive].sign < 0)
        ++positive;
      if (positive < term_count) {
        affine_address_term_t tmp = terms[0];
        terms[0] = terms[positive];
        terms[positive] = tmp;
      } else {
        subtract_row = true;
        for (size_t t = 0; t < term_count; ++t)
          terms[t].sign = 1;
      }
    }
    size_t required = term_count + 3;
    if ((size_t)f->next_value > (size_t)INT_MAX - required)
      continue;
    if (f->len > SIZE_MAX / sizeof(*f->data) - required)
      return false;
    if (!nir_ensure_inst_space(f, required))
      return false;
    int invariant = -1;
    size_t insert_count = 0;
    for (size_t t = 0; t < term_count; ++t) {
      if (invariant < 0) {
        invariant = terms[t].value;
        continue;
      }
      int dst = f->next_value++;
      nyr_inst_t combine = affine_address_inst(
          terms[t].sign > 0 ? NYIR_ADD_I64 : NYIR_SUB_I64, dst, invariant,
          terms[t].value);
      combine.flags |= NYIR_INST_F_AFFINE_ADDR_BASE;
      if (!insert_inst(f, pc + insert_count, &combine))
        return false;
      invariant = dst;
      ++insert_count;
    }
    if (invariant < 0 || (term_count > 1 && insert_count != term_count - 1))
      continue;
    int row_bytes = f->next_value++;
    nyr_inst_t row_scale =
        affine_address_inst(NYIR_SHL_I64, row_bytes, invariant, shift_value);
    row_scale.flags |= NYIR_INST_F_AFFINE_ADDR_BASE;
    if (!insert_inst(f, pc + insert_count, &row_scale))
      return false;
    ++insert_count;
    int row_base = f->next_value++;
    nyr_inst_t make_row_base =
        affine_address_inst(subtract_row ? NYIR_SUB_I64 : NYIR_ADD_I64,
                            row_base, base, row_bytes);
    make_row_base.flags |= NYIR_INST_F_AFFINE_ADDR_BASE;
    if (!insert_inst(f, pc + insert_count, &make_row_base))
      return false;
    ++insert_count;
    int iv_bytes = f->next_value++;
    nyr_inst_t scale_iv =
        affine_address_inst(NYIR_SHL_I64, iv_bytes, iv, shift_value);
    if (!insert_inst(f, pc + insert_count, &scale_iv))
      return false;
    ++insert_count;
    int split_address = f->next_value++;
    nyr_inst_t make_address =
        affine_address_inst(NYIR_ADD_I64, split_address, row_base, iv_bytes);
    if (!insert_inst(f, pc + insert_count, &make_address))
      return false;
    ++insert_count;
    f->data[pc + insert_count].a = split_address;
    *out_rewritten = true;
  }
  return true;
}

/*
 * Split `(base + ((row + iv + displacement) << scale))` into an invariant
 * row base and a scaled induction offset.  LICM then hoists the row base out
 * of the inner loop, allowing native addressing modes to use the column IV
 * directly.  The rewrite uses only wrapping integer ADD/SUB/SHL operations,
 * so reassociating their affine sum preserves the address modulo 2^64.
 */
static bool affine_address_split_loop_iv(nyr_func_t *f, const nyr_cfg_t *cfg,
                                         const nyr_scev_info_t *info,
                                         const int *defs) {
  if (!f || !cfg || !info || !defs)
    return false;
  if (cfg->block_count == 0)
    return true;
  /*
   * Do not cache these controls: a backend regression may run both routes in
   * the same process, and the fallback is optional on every invocation.
   */
  const char *disable_split = getenv("NYTRIX_NO_AFFINE_MULTI_EXIT_SPLIT");
  bool no_multi_exit_split = disable_split && *disable_split &&
                             strcmp(disable_split, "0") != 0;
  const char *disable_only = getenv("NYTRIX_NO_AFFINE_MULTI_EXIT_ONLY");
  bool no_multi_exit_only = disable_only && *disable_only &&
                            strcmp(disable_only, "0") != 0;
  if (!info->count && (no_multi_exit_split || no_multi_exit_only))
    return true;
  if (info->count > SIZE_MAX / cfg->block_count)
    return false;
  bool *loop_members = info->count
                           ? calloc(info->count * cfg->block_count,
                                    sizeof(*loop_members))
                           : NULL;
  bool *loop_valid =
      info->count ? calloc(info->count, sizeof(*loop_valid)) : NULL;
  if (info->count && (!loop_members || !loop_valid)) {
    free(loop_members);
    free(loop_valid);
    return false;
  }
  for (size_t li = 0; li < info->count; ++li) {
    const nyr_scev_loop_t *loop = &info->loops[li];
    if (loop->iv < 0 || loop->header_block >= cfg->block_count)
      continue;
    loop_valid[li] = nyr_cfg_natural_loop_blocks(
        cfg, loop->latch_block, loop->header_block,
        &loop_members[li * cfg->block_count], cfg->block_count);
  }
  /*
   * Multi-exit natural loops (such as insertion sort's `j >= 0 && a[j] > key`)
   * are omitted by single-exit SCEV, leaving `a + ((j + 1) << 3)` unsplit.
   * NYTRIX_NO_AFFINE_MULTI_EXIT_SPLIT=1 restricts splitting to SCEV loops.
   */
  bool *members = calloc(cfg->block_count, sizeof(*members));
  if (!members) {
    free(loop_members);
    free(loop_valid);
    return false;
  }
  if (!info->count) {
    /*
     * Most count-zero functions have no suitable backedge. Reject them once
     * instead of rescanning every CFG edge for each memory instruction.
     */
    bool candidate_found = false;
    for (size_t latch = 0;
         latch < cfg->block_count && !candidate_found; ++latch) {
      for (size_t e = cfg->succ_offsets[latch];
           e < cfg->succ_offsets[latch + 1] && !candidate_found; ++e) {
        size_t header = cfg->succ_blocks[e];
        if (!nyr_cfg_is_backedge(cfg, latch, header) ||
            !nyr_cfg_natural_loop_blocks(cfg, latch, header, members,
                                         cfg->block_count))
          continue;
        for (size_t hi = cfg->block_start[header];
             hi < cfg->block_end[header] && !candidate_found; ++hi) {
          const nyr_inst_t *phi = &f->data[hi];
          candidate_found = phi->op == NYIR_PHI && phi->dst >= 0 &&
                            affine_address_multi_exit_iv(
                                f, cfg, defs, members, header, latch, phi->dst);
        }
      }
    }
    if (!candidate_found) {
      free(members);
      return true;
    }
  }
  size_t original_len = f->len;
  for (size_t pc = original_len; pc-- > 0;) {
    nyr_inst_t *mem = &f->data[pc];
    if ((mem->op != NYIR_LOAD_I64 && mem->op != NYIR_STORE_I64) || mem->a < 0 ||
        (size_t)mem->a >= (size_t)f->next_value || defs[mem->a] < 0)
      continue;
    size_t use_block = cfg->inst_block[pc];
    if (use_block >= cfg->block_count)
      continue;
    int address_value = affine_address_root_copy(f, defs, mem->a);
    if (address_value < 0 || address_value >= f->next_value ||
        defs[address_value] < 0)
      continue;
    const nyr_inst_t *address = &f->data[(size_t)defs[address_value]];
    if (address->op != NYIR_ADD_I64 || !affine_address_wrapping(address))
      continue;
    int addr_a = address->a;
    int addr_b = address->b;
    bool rewritten = false;
    for (size_t li = 0; li < info->count && !rewritten; ++li) {
      const nyr_scev_loop_t *loop = &info->loops[li];
      if (!loop_valid[li])
        continue;
      if (!loop_members[li * cfg->block_count + use_block])
        continue;
      if (!affine_address_try_split_for_iv(f, cfg, defs,
                                           &loop_members[li * cfg->block_count],
                                           pc, addr_a, addr_b, loop->iv,
                                           !no_multi_exit_split, SIZE_MAX,
                                           &rewritten)) {
        free(members);
        free(loop_members);
        free(loop_valid);
        return false;
      }
    }
    if (!rewritten && !no_multi_exit_split) {
      for (size_t latch = cfg->block_count; latch-- > 0 && !rewritten;) {
        for (size_t e = cfg->succ_offsets[latch];
             e < cfg->succ_offsets[latch + 1] && !rewritten; ++e) {
          size_t header = cfg->succ_blocks[e];
          if (!nyr_cfg_is_backedge(cfg, latch, header) ||
              cfg->block_start[header] >= pc ||
              !nyr_cfg_natural_loop_blocks(cfg, latch, header, members,
                                           cfg->block_count) ||
              !members[use_block])
            continue;
          for (size_t hi = cfg->block_start[header];
               hi < cfg->block_end[header] && hi < pc && !rewritten; ++hi) {
            if (f->data[hi].op != NYIR_PHI || f->data[hi].dst < 0)
              continue;
            /*
             * With no SCEV loops, only the proven multi-exit recurrence is
             * eligible. It must terminate via a dominating guard before the
             * IV can wrap, and every hoistable operand must dominate header.
             */
            if (!info->count &&
                !affine_address_multi_exit_iv(f, cfg, defs, members, header,
                                              latch, f->data[hi].dst))
              continue;
            if (!affine_address_try_split_for_iv(f, cfg, defs, members, pc,
                                                 addr_a, addr_b,
                                                 f->data[hi].dst,
                                                 info->count != 0,
                                                 info->count ? SIZE_MAX : header,
                                                 &rewritten)) {
              free(members);
              free(loop_members);
              free(loop_valid);
              return false;
            }
          }
        }
      }
    }
  }
  free(members);
  free(loop_members);
  free(loop_valid);
  return true;
}

bool nyr_affine_nest(nyr_func_t *f) {
  if (!f || f->len == 0)
    return true;
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  nyr_scev_info_t address_info = {0};
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_scev_analyze(f, &address_info)) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&address_info);
    return false;
  }
  bool ok = affine_address_split_loop_iv(f, &cfg, &address_info, defs);
  size_t loop_count = address_info.count;
  free(defs);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&address_info);
  /*
   * Address splitting does not change control flow or trip counts.
   */
  if (!ok || loop_count < 2)
    return ok;
  for (int round = 0; round < 8; ++round) {
    nyr_scev_info_t info = {0};
    if (!nyr_scev_analyze(f, &info))
      return false;
    if (info.count < 2) {
      nyr_scev_free(&info);
      break;
    }
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(f, &candidate)) {
      nyr_scev_free(&info);
      return false;
    }
    bool fused = fuse_adjacent_pair(&candidate, &info);
    nyr_scev_free(&info);
    char err[256];
    if (!fused || !nyr_ir_verify(&candidate, err, sizeof(err))) {
      nyr_ir_func_free(&candidate);
      break;
    }
    nyr_ir_func_free(f);
    *f = candidate;
  }
  return true;
}
