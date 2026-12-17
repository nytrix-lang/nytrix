/*
 * NYIR SSA builder: constructs static-single-assignment form from
 * lowered IR with dominance frontiers and phi-node insertion.
 */
#include "code/backend/passes/flow/cfg_cache.h"
#include "base/compat.h"
#include "base/debug.h"
#include "base/trace.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <limits.h>
#include <stdatomic.h>
#include <nyr/ir.h>
#include <stdlib.h>
#include <string.h>

/*
 * CFG construction deliberately lives with NYIR instead of a backend: SSA,
 * verifier tooling, and future allocators all need the same edge semantics.
 */
#define NYR_LABEL_MAP_STACK_CAP 128u

typedef struct {
  const int64_t *labels;
  size_t *slots;
  size_t cap;
  size_t slots_s[NYR_LABEL_MAP_STACK_CAP];
} nyr_label_map_t;

static size_t cfg_label_hash(int64_t label, size_t cap) {
  uint64_t x = (uint64_t)label;
  x ^= x >> 33;
  x *= UINT64_C(0xff51afd7ed558ccd);
  x ^= x >> 33;
  x *= UINT64_C(0xc4ceb9fe1a85ec53);
  x ^= x >> 33;
  return (size_t)x & (cap - 1);
}

static void cfg_label_map_free(nyr_label_map_t *map) {
  if (map->slots && map->slots != map->slots_s)
    free(map->slots);
  map->slots = NULL;
  map->cap = 0;
}

static bool cfg_label_map_init(nyr_label_map_t *map, const int64_t *labels,
                                size_t count) {
  if (count > SIZE_MAX / 2)
    return false;
  size_t cap = 16;
  while (cap < count * 2) {
    if (cap > SIZE_MAX / 2)
      return false;
    cap *= 2;
  }
  map->labels = labels;
  map->slots = cap <= NYR_LABEL_MAP_STACK_CAP
                   ? map->slots_s : ny_calloc_array(cap, sizeof(*map->slots));
  if (!map->slots)
    return false;
  if (map->slots == map->slots_s)
    memset(map->slots, 0, cap * sizeof(*map->slots));
  map->cap = cap;
  return true;
}

static bool cfg_label_map_insert(nyr_label_map_t *map, int64_t label,
                                 size_t block) {
  size_t slot = cfg_label_hash(label, map->cap);
  for (size_t probe = 0; probe < map->cap; ++probe) {
    size_t entry = map->slots[slot];
    if (!entry) {
      map->slots[slot] = block + 1;
      return true;
    }
    if (map->labels[entry - 1] == label)
      return false;
    slot = (slot + 1) & (map->cap - 1);
  }
  return false;
}

static size_t cfg_label_lookup(const int64_t *labels, const size_t *slots,
                               size_t cap, int64_t label) {
  size_t slot = cfg_label_hash(label, cap);
  for (size_t probe = 0; probe < cap; ++probe) {
    size_t entry = slots[slot];
    if (!entry)
      return SIZE_MAX;
    if (labels[entry - 1] == label)
      return entry - 1;
    slot = (slot + 1) & (cap - 1);
  }
  return SIZE_MAX;
}

static int cfg_label_map_find(const nyr_label_map_t *map, int64_t label) {
  size_t b = cfg_label_lookup(map->labels, map->slots, map->cap, label);
  return b <= INT_MAX ? (int)b : -1;
}

bool nyr_cfg_block_for_label(const nyr_cfg_t *cfg, int64_t label,
                             size_t *out_block) {
  if (!cfg)
    return false;
  if (label >= 0 && cfg->label_capacity) {
    size_t b = cfg_label_lookup(cfg->block_label, cfg->label_slots,
                                cfg->label_capacity, label);
    if (b == SIZE_MAX)
      return false;
    if (out_block)
      *out_block = b;
    return true;
  }
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (cfg->block_label[b] == label) {
      if (out_block)
        *out_block = b;
      return true;
    }
  return false;
}

static bool cfg_add_successor(size_t *successors, size_t *counts, size_t stride,
                              size_t from, size_t to) {
  if (!successors || !counts)
    return false;
  for (size_t i = 0; i < counts[from]; ++i)
    if (successors[from * stride + i] == to)
      return true;
  if (counts[from] >= stride)
    return false;
  successors[from * stride + counts[from]++] = to;
  return true;
}

static void cfg_bit_set(uint64_t *bits, size_t words, size_t row,
                        size_t column) {
  bits[row * words + column / 64] |= UINT64_C(1) << (column % 64);
}

static bool cfg_slab_add(size_t *total, size_t count, size_t elem_size) {
  size_t bytes = 0;
  if (!ny_size_mul_ok(count, elem_size, &bytes) || bytes > SIZE_MAX - *total)
    return false;
  *total += bytes;
  return true;
}

static bool cfg_alloc_slab(nyr_cfg_t *cfg, size_t blocks, size_t n,
                           size_t edge_count, bool need_dominance,
                           size_t label_capacity) {
  size_t total = 0;
  if (!cfg_slab_add(&total, blocks, sizeof(*cfg->block_start)) ||
      !cfg_slab_add(&total, blocks, sizeof(*cfg->block_end)) ||
      !cfg_slab_add(&total, blocks, sizeof(*cfg->block_label)) ||
      !cfg_slab_add(&total, label_capacity, sizeof(*cfg->label_slots)) ||
      !cfg_slab_add(&total, n, sizeof(*cfg->inst_block)) ||
      !cfg_slab_add(&total, blocks + 1u, sizeof(*cfg->succ_offsets)) ||
      !cfg_slab_add(&total, blocks + 1u, sizeof(*cfg->pred_offsets)) ||
      !cfg_slab_add(&total, edge_count, sizeof(*cfg->succ_blocks)) ||
      !cfg_slab_add(&total, edge_count, sizeof(*cfg->pred_blocks)))
    return false;
  if (need_dominance) {
    if (!cfg_slab_add(&total, blocks, sizeof(*cfg->idom)) ||
        !cfg_slab_add(&total, blocks, sizeof(*cfg->dom_tin)) ||
        !cfg_slab_add(&total, blocks, sizeof(*cfg->dom_tout)))
      return false;
  }
  if (!cfg_slab_add(&total, blocks, sizeof(*cfg->reachable)))
    return false;
  if (need_dominance && edge_count &&
      !cfg_slab_add(&total, edge_count, sizeof(*cfg->backedge_edges)))
    return false;

  /*
   * Builders overwrite the structural arrays in full. Only initialize the
   * analysis bits that are read before being assigned (unreachable blocks).
   * In particular, inst_block can be much larger than the graph itself.
   */
  char *slab = malloc(total ? total : 1);
  if (!slab)
    return false;
  char *p = slab;
  cfg->slab = slab;
  cfg->block_start = (size_t *)p;
  p += blocks * sizeof(*cfg->block_start);
  cfg->block_end = (size_t *)p;
  p += blocks * sizeof(*cfg->block_end);
  cfg->block_label = (int64_t *)p;
  p += blocks * sizeof(*cfg->block_label);
  if (label_capacity) {
    cfg->label_slots = (size_t *)p;
    cfg->label_capacity = label_capacity;
    p += label_capacity * sizeof(*cfg->label_slots);
  }
  if (n) {
    cfg->inst_block = (size_t *)p;
    p += n * sizeof(*cfg->inst_block);
  } else {
    cfg->inst_block = NULL;
  }
  cfg->succ_offsets = (size_t *)p;
  p += (blocks + 1u) * sizeof(*cfg->succ_offsets);
  cfg->pred_offsets = (size_t *)p;
  p += (blocks + 1u) * sizeof(*cfg->pred_offsets);
  if (edge_count) {
    cfg->succ_blocks = (size_t *)p;
    p += edge_count * sizeof(*cfg->succ_blocks);
    cfg->pred_blocks = (size_t *)p;
    p += edge_count * sizeof(*cfg->pred_blocks);
  } else {
    cfg->succ_blocks = NULL;
    cfg->pred_blocks = NULL;
  }
  if (need_dominance) {
    cfg->idom = (int *)p;
    p += blocks * sizeof(*cfg->idom);
    cfg->dom_tin = (uint32_t *)p;
    p += blocks * sizeof(*cfg->dom_tin);
    cfg->dom_tout = (uint32_t *)p;
    p += blocks * sizeof(*cfg->dom_tout);
  }
  cfg->reachable = (bool *)p;
  memset(cfg->reachable, 0, blocks * sizeof(*cfg->reachable));
  if (need_dominance) {
    memset(cfg->dom_tin, 0, blocks * sizeof(*cfg->dom_tin));
    memset(cfg->dom_tout, 0, blocks * sizeof(*cfg->dom_tout));
  }
  p += blocks * sizeof(*cfg->reachable);
  if (need_dominance && edge_count)
    cfg->backedge_edges = (bool *)p;
  return true;
}

void nyr_cfg_free(nyr_cfg_t *cfg) {
  if (!cfg)
    return;
  free(cfg->slab);
  free(cfg->dominators);
  free(cfg->frontiers);
  *cfg = (nyr_cfg_t){0};
}

static bool nyr_cfg_reverse_postorder_into(const nyr_cfg_t *cfg,
                                           size_t *rpo_out, size_t *out_len,
                                           bool *reachable) {
  size_t count = cfg->block_count;
  bool seen_s[256];
  size_t stack_s[256], next_succ_s[256];
  bool heap = count > 256;
  bool *seen = reachable ? reachable :
      (heap ? ny_calloc_array(count, sizeof(*seen)) : seen_s);
  size_t *stack = heap ? ny_malloc_array(count, sizeof(*stack)) : stack_s;
  size_t *next_succ =
      heap ? ny_malloc_array(count, sizeof(*next_succ)) : next_succ_s;
  if (!heap && !reachable)
    memset(seen_s, 0, count * sizeof(*seen_s));
  if (!seen || !stack || !next_succ) {
    if (heap) {
      if (!reachable) free(seen);
      free(stack);
      free(next_succ);
    }
    return false;
  }
  size_t depth = 0;
  size_t post_len = 0;
  stack[depth++] = 0;
  next_succ[0] = 0;
  seen[0] = true;
  while (depth > 0) {
    size_t block = stack[depth - 1];
    size_t next = next_succ[depth - 1];
    size_t succ_len = cfg->succ_offsets[block + 1] - cfg->succ_offsets[block];
    if (next < succ_len) {
      size_t succ = cfg->succ_blocks[cfg->succ_offsets[block] + next];
      next_succ[depth - 1] = next + 1;
      if (!seen[succ]) {
        seen[succ] = true;
        stack[depth] = succ;
        next_succ[depth] = 0;
        ++depth;
      }
      continue;
    }
    rpo_out[count - 1 - post_len++] = block;
    --depth;
  }
  /*
   * Write RPO directly from the end. Only a graph with unreachable blocks
   * needs a final move, and no separate postorder array is necessary.
   */
  if (post_len != count)
    memmove(rpo_out, rpo_out + count - post_len, post_len * sizeof(*rpo_out));
  if (heap) {
    if (!reachable) free(seen);
    free(stack);
    free(next_succ);
  }
  *out_len = post_len;
  return true;
}

bool nyr_cfg_reverse_postorder(const nyr_cfg_t *cfg, size_t **out_blocks,
                               size_t *out_len) {
  if (!out_blocks || !out_len)
    return false;
  *out_blocks = NULL;
  *out_len = 0;
  if (!cfg || cfg->block_count == 0)
    return true;
  size_t *rpo = ny_malloc_array(cfg->block_count, sizeof(*rpo));
  if (!rpo)
    return false;
  size_t post_len = 0;
  if (!nyr_cfg_reverse_postorder_into(cfg, rpo, &post_len, NULL)) {
    free(rpo);
    return false;
  }
  *out_blocks = rpo;
  *out_len = post_len;
  return true;
}

static size_t cfg_last_non_nop(const nyr_func_t *f, size_t start, size_t end) {
  while (end > start && f->data[end - 1].op == NYIR_NOP)
    --end;
  return end;
}

static bool nyr_cfg_build_impl(const nyr_func_t *f, nyr_cfg_t *cfg,
                               bool need_dominance) {
  if (!f || !cfg)
    return false;
  nyr_cfg_free(cfg);
  size_t n = f->len;
  bool boundary_s[2049];
  bool boundary_heap = n > sizeof(boundary_s) / sizeof(*boundary_s);
  bool *boundary =
      boundary_heap ? ny_malloc_array(n, sizeof(*boundary)) : boundary_s;
  if (!boundary)
    return false;
  size_t blocks = 0;
  /*
   * A computed goto has one edge to every address-taken label. Keep ordinary
   * CFGs in their two-edge representation, and expand only when needed.
   */
  size_t indirect_targets = 0;
  bool has_indirect_branch = false;
  bool starts_block = true;
  for (size_t i = 0; i < n; ++i) {
    const nyr_inst_t *inst = &f->data[i];
    bool label = inst->op == NYIR_LABEL;
    boundary[i] = starts_block || label;
    blocks += boundary[i];
    starts_block =
        inst->op == NYIR_BR || inst->op == NYIR_BR_IF ||
        inst->op == NYIR_BR_INDIRECT || inst->op == NYIR_RET ||
        (inst->op == NYIR_INLINE_ASM &&
         (inst->imm == -14 || inst->imm == -82 || inst->imm == -83));
    has_indirect_branch |= inst->op == NYIR_BR_INDIRECT;
    if (label && (inst->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))
      ++indirect_targets;
  }
  if (blocks == 0) {
    if (boundary_heap)
      free(boundary);
    return true;
  }
  if (blocks == 1 && !has_indirect_branch) {
    if (boundary_heap)
      free(boundary);
    int64_t lbl = f->data[0].op == NYIR_LABEL ? f->data[0].imm : -1;
    size_t end = cfg_last_non_nop(f, 0, n);
    const nyr_inst_t *term = end > 0 ? &f->data[end - 1] : NULL;
    size_t edge_count = 0;
    if (lbl >= 0 && term &&
        (term->op == NYIR_BR || term->op == NYIR_BR_IF ||
         (term->op == NYIR_INLINE_ASM &&
          (term->imm == -14 || term->imm == -82 || term->imm == -83)))) {
      int64_t target_label = term->op == NYIR_INLINE_ASM ? term->c : term->imm;
      if (target_label == lbl)
        edge_count = 1;
    }
    if (!cfg_alloc_slab(cfg, 1, n, edge_count, need_dominance, 0))
      return false;
    cfg->block_count = 1;
    cfg->block_start[0] = 0;
    cfg->block_end[0] = n;
    cfg->block_label[0] = lbl;
    cfg->reachable[0] = true;
    memset(cfg->inst_block, 0, n * sizeof(*cfg->inst_block));
    cfg->succ_offsets[0] = cfg->pred_offsets[0] = 0;
    cfg->succ_offsets[1] = edge_count;
    cfg->pred_offsets[1] = edge_count;
    if (edge_count) {
      cfg->succ_blocks[0] = cfg->pred_blocks[0] = 0;
      if (need_dominance)
        cfg->backedge_edges[0] = false; /* preserve single-block CFG convention */
    }
    if (need_dominance) {
      cfg->idom[0] = -1;
      cfg->dom_tin[0] = 1;
      cfg->dom_tout[0] = 1;
    }
    return true;
  }
  size_t successor_stride = has_indirect_branch ? indirect_targets + 2 : 2;
  if (blocks > SIZE_MAX - 63 ||
      successor_stride < indirect_targets ||
      blocks > SIZE_MAX / successor_stride) {
    if (boundary_heap)
      free(boundary);
    return false;
  }
  size_t bs_s[256], be_s[256], so_s[257], po_s[257];
  int64_t bl_s[256];
  bool blk_heap = blocks > 256;
  size_t *bs = blk_heap ? ny_malloc_array(blocks, sizeof(*bs)) : bs_s;
  size_t *be = blk_heap ? ny_malloc_array(blocks, sizeof(*be)) : be_s;
  int64_t *bl = blk_heap ? ny_malloc_array(blocks, sizeof(*bl)) : bl_s;
  size_t *so = blk_heap ? ny_calloc_array(blocks + 1u, sizeof(*so)) : so_s;
  size_t *po = blk_heap ? ny_calloc_array(blocks + 1u, sizeof(*po)) : po_s;
  if (!blk_heap) {
    memset(so_s, 0, (blocks + 1u) * sizeof(*so_s));
    memset(po_s, 0, (blocks + 1u) * sizeof(*po_s));
  }
  if (!bs || !be || !bl || !so || !po) {
    if (boundary_heap)
      free(boundary);
    if (blk_heap) {
      free(bs);
      free(be);
      free(bl);
      free(so);
      free(po);
    }
    return false;
  }
  size_t b = 0;
  for (size_t i = 0; i < n; ++i)
    if (boundary[i])
      bs[b++] = i;
  for (b = 0; b < blocks; ++b) {
    be[b] = b + 1 < blocks ? bs[b + 1] : n;
    bl[b] = f->data[bs[b]].op == NYIR_LABEL ? f->data[bs[b]].imm : -1;
  }
  if (boundary_heap)
    free(boundary);
  nyr_label_map_t labels = {0};
  if (!cfg_label_map_init(&labels, bl, blocks)) {
    if (blk_heap) {
      free(bs);
      free(be);
      free(bl);
      free(so);
      free(po);
    }
    return false;
  }
  for (b = 0; b < blocks; ++b) {
    if (f->data[bs[b]].op == NYIR_LABEL &&
        !cfg_label_map_insert(&labels, bl[b], b)) {
      cfg_label_map_free(&labels);
      if (blk_heap) {
        free(bs);
        free(be);
        free(bl);
        free(so);
        free(po);
      }
      return false;
    }
  }
  size_t successor_cap = 0;
  if (!ny_size_mul_ok(blocks, successor_stride, &successor_cap)) {
    cfg_label_map_free(&labels);
    if (blk_heap) {
      free(bs);
      free(be);
      free(bl);
      free(so);
      free(po);
    }
    return false;
  }
  size_t successors_s[512], successor_counts_s[256];
  bool succ_heap = blocks > 256 || successor_stride != 2;
  size_t *successors =
      succ_heap ? ny_malloc_array(successor_cap, sizeof(*successors))
                : successors_s;
  size_t *successor_counts =
      succ_heap ? ny_calloc_array(blocks, sizeof(*successor_counts))
                : successor_counts_s;
  if (!succ_heap) {
    memset(successor_counts_s, 0, blocks * sizeof(*successor_counts_s));
  }
  if (!successors || !successor_counts) {
    if (succ_heap) {
      free(successors);
      free(successor_counts);
    }
    if (blk_heap) {
      free(bs);
      free(be);
      free(bl);
      free(so);
      free(po);
    }
    cfg_label_map_free(&labels);
    return false;
  }
  for (b = 0; b < blocks; ++b) {
    size_t end = cfg_last_non_nop(f, bs[b], be[b]);
    const nyr_inst_t *term = end > bs[b] ? &f->data[end - 1] : NULL;
    if (term && term->op == NYIR_BR_INDIRECT) {
      /*
       * Successors are the label addresses that this function can produce.
       * A C computed goto to an address from another function is undefined.
       */
      for (size_t target = 0; target < blocks; ++target) {
        const nyr_inst_t *label = &f->data[bs[target]];
        if (label->op != NYIR_LABEL ||
            !(label->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))
          continue;
        int to = cfg_label_map_find(&labels, label->imm);
        if (to < 0 || !cfg_add_successor(successors, successor_counts,
                                         successor_stride, b, (size_t)to)) {
          if (succ_heap) {
            free(successors);
            free(successor_counts);
          }
          if (blk_heap) {
            free(bs);
            free(be);
            free(bl);
            free(so);
            free(po);
          }
          cfg_label_map_free(&labels);
          return false;
        }
      }
    }
    if (term &&
        (term->op == NYIR_BR || term->op == NYIR_BR_IF ||
         (term->op == NYIR_INLINE_ASM &&
          (term->imm == -14 || term->imm == -82 || term->imm == -83)))) {
      int64_t target_label = term->op == NYIR_INLINE_ASM ? term->c : term->imm;
      int to = cfg_label_map_find(&labels, target_label);
      if (to >= 0 &&
          !cfg_add_successor(successors, successor_counts,
                             successor_stride, b, (size_t)to)) {
        if (succ_heap) {
          free(successors);
          free(successor_counts);
        }
        if (blk_heap) {
          free(bs);
          free(be);
          free(bl);
          free(so);
          free(po);
        }
        cfg_label_map_free(&labels);
        return false;
      }
    }
    /*
     * A label-less block holding only NOPs after an unconditional terminator
     * (erased arms, DCE holes) is unreachable. Giving it a fallthrough edge
     * would make it a phantom predecessor of the next label, breaking
     * single-predecessor bridges and join PHI edge counts.
     */
    bool dead_nop_island = false;
    if (!term && b > 0 && bl[b] < 0) {
      size_t prev_end = cfg_last_non_nop(f, bs[b - 1], be[b - 1]);
      const nyr_inst_t *prev =
          prev_end > bs[b - 1] ? &f->data[prev_end - 1] : NULL;
      dead_nop_island =
          prev && (prev->op == NYIR_BR || prev->op == NYIR_BR_INDIRECT ||
                   prev->op == NYIR_RET ||
                   (prev->op == NYIR_INLINE_ASM &&
                    (prev->imm == -14 || prev->imm == -82 ||
                     prev->imm == -83)));
    }
    if (!dead_nop_island &&
        (!term || (term->op != NYIR_BR && term->op != NYIR_BR_INDIRECT &&
                   term->op != NYIR_RET))) {
      if (b + 1 < blocks &&
          !cfg_add_successor(successors, successor_counts,
                             successor_stride, b, b + 1)) {
        if (succ_heap) {
          free(successors);
          free(successor_counts);
        }
        if (blk_heap) {
          free(bs);
          free(be);
          free(bl);
          free(so);
          free(po);
        }
        cfg_label_map_free(&labels);
        return false;
      }
    }
  }
  for (size_t from = 0; from < blocks; ++from) {
    so[from + 1] = successor_counts[from];
    for (size_t i = 0; i < successor_counts[from]; ++i)
      ++po[successors[from * successor_stride + i] + 1];
  }
  for (size_t block = 0; block < blocks; ++block) {
    so[block + 1] += so[block];
    po[block + 1] += po[block];
  }
  size_t edge_count = so[blocks];
  /*
   * Small CFGs are cheaper to search linearly. Larger ones retain the
   * already-built hash index, without another allocation or rehash.
   */
  size_t label_capacity = blocks > 8 ? labels.cap : 0;
  if (!cfg_alloc_slab(cfg, blocks, n, edge_count, need_dominance,
                      label_capacity)) {
    cfg_label_map_free(&labels);
    if (succ_heap) {
      free(successors);
      free(successor_counts);
    }
    if (blk_heap) {
      free(bs);
      free(be);
      free(bl);
      free(so);
      free(po);
    }
    return false;
  }
  cfg->block_count = blocks;
  memcpy(cfg->block_start, bs, blocks * sizeof(*bs));
  memcpy(cfg->block_end, be, blocks * sizeof(*be));
  memcpy(cfg->block_label, bl, blocks * sizeof(*bl));
  if (label_capacity)
    memcpy(cfg->label_slots, labels.slots,
           label_capacity * sizeof(*labels.slots));
  cfg_label_map_free(&labels);
  memcpy(cfg->succ_offsets, so, (blocks + 1u) * sizeof(*so));
  memcpy(cfg->pred_offsets, po, (blocks + 1u) * sizeof(*po));
  if (blk_heap) {
    free(bs);
    free(be);
    free(bl);
    free(so);
    free(po);
  }
  for (b = 0; b < blocks; ++b) {
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i)
      cfg->inst_block[i] = b;
  }
  size_t pred_next_s[256];
  size_t *pred_next =
      succ_heap ? ny_malloc_array(blocks, sizeof(*pred_next)) : pred_next_s;
  if (!pred_next) {
    if (succ_heap) {
      free(successors);
      free(successor_counts);
    }
    nyr_cfg_free(cfg);
    return false;
  }
  memcpy(pred_next, cfg->pred_offsets, blocks * sizeof(*pred_next));
  for (size_t from = 0; from < blocks; ++from)
    for (size_t i = 0; i < successor_counts[from]; ++i) {
      size_t to = successors[from * successor_stride + i];
      cfg->succ_blocks[cfg->succ_offsets[from] + i] = to;
      cfg->pred_blocks[pred_next[to]++] = from;
    }
  if (succ_heap) {
    free(successors);
    free(successor_counts);
    free(pred_next);
  }
  if (!need_dominance) {
    size_t reach_work_s[256];
    size_t *reach_work =
        succ_heap ? ny_malloc_array(blocks, sizeof(*reach_work)) : reach_work_s;
    if (!reach_work) {
      nyr_cfg_free(cfg);
      return false;
    }
    size_t reach_len = 0;
    cfg->reachable[0] = true;
    reach_work[reach_len++] = 0;
    for (size_t i = 0; i < reach_len; ++i) {
      size_t from = reach_work[i];
      for (size_t edge = cfg->succ_offsets[from];
           edge < cfg->succ_offsets[from + 1]; ++edge) {
        size_t to = cfg->succ_blocks[edge];
        if (!cfg->reachable[to]) {
          cfg->reachable[to] = true;
          reach_work[reach_len++] = to;
        }
      }
    }
    if (succ_heap)
      free(reach_work);
    return true;
  }
  /*
   * Solve immediate dominators in reverse postorder by intersecting ancestor
   * chains (Cooper-Harvey-Kennedy), then compute O(B) Euler-tour timestamps
   * (dom_tin / dom_tout) on the dominator tree for O(1) dominance queries
   * without allocating O(B^2) bitset matrices. Dominance frontiers are built
   * lazily only when mem2reg actually inserts PHIs.
   */
  size_t rpo_blocks_s[256], rpo_position_s[256];
  size_t *rpo_blocks =
      succ_heap ? ny_malloc_array(blocks, sizeof(*rpo_blocks)) : rpo_blocks_s;
  size_t *rpo_position = succ_heap
                             ? ny_malloc_array(blocks, sizeof(*rpo_position))
                             : rpo_position_s;
  size_t rpo_len = 0;
  if (!rpo_blocks || !rpo_position ||
      !nyr_cfg_reverse_postorder_into(cfg, rpo_blocks, &rpo_len, cfg->reachable)) {
    if (succ_heap) {
      free(rpo_position);
      free(rpo_blocks);
    }
    nyr_cfg_free(cfg);
    return false;
  }
  for (b = 0; b < blocks; ++b)
    cfg->idom[b] = -1;
  /*
   * The RPO walk also populated reachable.
   */
  for (size_t order = 0; order < rpo_len; ++order)
    rpo_position[rpo_blocks[order]] = order;
  cfg->idom[0] = 0;
  bool changed;
  do {
    changed = false;
    for (size_t order = 1; order < rpo_len; ++order) {
      b = rpo_blocks[order];
      int dominator = -1;
      for (size_t edge = cfg->pred_offsets[b]; edge < cfg->pred_offsets[b + 1];
           ++edge) {
        size_t p = cfg->pred_blocks[edge];
        if (cfg->idom[p] < 0)
          continue;
        if (dominator < 0) {
          dominator = (int)p;
        } else {
          size_t left = (size_t)dominator, right = p;
          while (left != right) {
            while (rpo_position[left] > rpo_position[right])
              left = (size_t)cfg->idom[left];
            while (rpo_position[right] > rpo_position[left])
              right = (size_t)cfg->idom[right];
          }
          dominator = (int)left;
        }
      }
      if (cfg->idom[b] != dominator) {
        cfg->idom[b] = dominator;
        changed = true;
      }
    }
  } while (changed);
  if (succ_heap) {
    free(rpo_position);
    free(rpo_blocks);
  }
  cfg->idom[0] = -1;

  int first_child_s[256], next_sib_s[256], stk_node_s[256], stk_child_s[256];
  int *first_child =
      succ_heap ? ny_malloc_array(blocks, sizeof(*first_child)) : first_child_s;
  int *next_sib =
      succ_heap ? ny_malloc_array(blocks, sizeof(*next_sib)) : next_sib_s;
  int *stk_node =
      succ_heap ? ny_malloc_array(blocks, sizeof(*stk_node)) : stk_node_s;
  int *stk_child =
      succ_heap ? ny_malloc_array(blocks, sizeof(*stk_child)) : stk_child_s;
  if (!first_child || !next_sib || !stk_node || !stk_child) {
    if (succ_heap) {
      free(first_child);
      free(next_sib);
      free(stk_node);
      free(stk_child);
    }
    nyr_cfg_free(cfg);
    return false;
  }
  for (b = 0; b < blocks; ++b) {
    first_child[b] = -1;
    next_sib[b] = -1;
  }
  for (b = 1; b < blocks; ++b) {
    int p = cfg->idom[b];
    if (cfg->reachable[b] && p >= 0 && (size_t)p < blocks) {
      next_sib[b] = first_child[p];
      first_child[p] = (int)b;
    }
  }
  uint32_t timer = 0;
  size_t sp = 0;
  cfg->dom_tin[0] = ++timer;
  stk_node[sp] = 0;
  stk_child[sp] = first_child[0];
  ++sp;
  while (sp > 0) {
    int c = stk_child[sp - 1];
    if (c >= 0) {
      stk_child[sp - 1] = next_sib[c];
      cfg->dom_tin[c] = ++timer;
      stk_node[sp] = c;
      stk_child[sp] = first_child[c];
      ++sp;
    } else {
      cfg->dom_tout[stk_node[sp - 1]] = timer;
      --sp;
    }
  }
  if (succ_heap) {
    free(first_child);
    free(next_sib);
    free(stk_node);
    free(stk_child);
  }

  for (size_t pred = 0; pred < blocks; ++pred)
    for (size_t edge = cfg->succ_offsets[pred];
         edge < cfg->succ_offsets[pred + 1]; ++edge) {
      size_t succ = cfg->succ_blocks[edge];
      cfg->backedge_edges[edge] = nyr_cfg_dominates(cfg, succ, pred);
    }
  return true;
}

static bool nyr_cfg_build_frontiers(nyr_cfg_t *cfg) {
  if (!cfg || cfg->block_count == 0)
    return true;
  if (cfg->frontiers)
    return true;
  size_t blocks = cfg->block_count;
  cfg->frontier_words = (blocks + 63) / 64;
  if (cfg->frontier_words > SIZE_MAX / blocks)
    return false;
  cfg->frontiers =
      ny_calloc_array(blocks * cfg->frontier_words, sizeof(*cfg->frontiers));
  if (!cfg->frontiers)
    return false;
  for (size_t b = 0; b < blocks; ++b) {
    size_t pred_count = cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
    if (pred_count < 2)
      continue;
    for (size_t edge = cfg->pred_offsets[b]; edge < cfg->pred_offsets[b + 1];
         ++edge) {
      size_t p = cfg->pred_blocks[edge];
      int runner = (int)p;
      while (runner >= 0 && runner != cfg->idom[b]) {
        cfg_bit_set(cfg->frontiers, cfg->frontier_words, (size_t)runner, b);
        runner = cfg->idom[runner];
      }
    }
  }
  return true;
}

/*
 * Optimizer-scoped, thread-local cache. The IR still permits direct writes,
 * so a generation alone cannot establish validity. Compare the exact fields
 * read by cfg_build_impl; ordinary non-control operands are irrelevant.
 * Callers receive their own slab: passes may edit reachability/labels and
 * lazily allocate frontiers, without changing the saved graph.
 */

typedef struct {
  int64_t argument;
  unsigned char kind;
} cfg_key_inst_t;

typedef struct {
  const nyr_func_t *function;
  size_t len, capacity;
  cfg_key_inst_t *key;
  nyr_cfg_t graph;
} cfg_cache_entry_t;

static _Thread_local struct {
  unsigned depth;
  bool enabled, profile;
  cfg_cache_entry_t entry[2];
} cfg_cache;
static _Atomic uint64_t cfg_hits, cfg_misses, cfg_uncached;
static atomic_flag cfg_profile_registered = ATOMIC_FLAG_INIT;

static void cfg_profile_report(void) {
  fprintf(stderr, "NYPROFILE analysis=cfg hits=%llu misses=%llu uncached=%llu\n",
          (unsigned long long)atomic_load_explicit(&cfg_hits, memory_order_relaxed),
          (unsigned long long)atomic_load_explicit(&cfg_misses, memory_order_relaxed),
          (unsigned long long)atomic_load_explicit(&cfg_uncached, memory_order_relaxed));
}

void nyr_cfg_cache_begin(void) {
  if (cfg_cache.depth++)
    return;
  /*
   * Experimental until exact validation + slab copying consistently beats
   * rebuilding. No caching overhead is required on the normal route.
   */
  const char *on = getenv("NYTRIX_CFG_CACHE");
  cfg_cache.enabled = on && strcmp(on, "1") == 0;
  const char *profile = getenv("NYTRIX_PROFILE_COMPILER_PASSES");
  cfg_cache.profile = profile && *profile && strcmp(profile, "0") != 0;
  if (cfg_cache.profile && !atomic_flag_test_and_set_explicit(
                              &cfg_profile_registered, memory_order_relaxed))
    atexit(cfg_profile_report);
}

void nyr_cfg_cache_end(void) {
  if (!cfg_cache.depth || --cfg_cache.depth)
    return;
  for (size_t i = 0; i < 2; ++i) {
    cfg_cache_entry_t *entry = &cfg_cache.entry[i];
    nyr_cfg_free(&entry->graph);
    free(entry->key);
    *entry = (cfg_cache_entry_t){0};
  }
  cfg_cache.enabled = cfg_cache.profile = false;
}

static inline unsigned char cfg_key_kind(const nyr_inst_t *in) {
  switch (in->op) {
  case NYIR_NOP: return 1;
  case NYIR_LABEL: return (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN) ? 3 : 2;
  case NYIR_BR: return 4;
  case NYIR_BR_IF: return 5;
  case NYIR_BR_INDIRECT: return 6;
  case NYIR_RET: return 7;
  case NYIR_INLINE_ASM:
    return (in->imm == -14 || in->imm == -82 || in->imm == -83) ? 8 : 0;
  default: return 0;
  }
}

static inline int64_t cfg_key_argument(const nyr_inst_t *in, unsigned char kind) {
  if (kind >= 2 && kind <= 5)
    return in->imm;
  return kind == 8 ? in->c : 0;
}

static bool cfg_cache_matches(const cfg_cache_entry_t *entry,
                              const nyr_func_t *f) {
  if (entry->function != f || entry->len != f->len || !entry->graph.slab)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    unsigned char kind = cfg_key_kind(in);
    if (kind != entry->key[i].kind ||
        (kind >= 2 && cfg_key_argument(in, kind) != entry->key[i].argument))
      return false;
  }
  return true;
}

/*
 * The canonical builder owns one slab containing every eager analysis array.
 * Copy and rebase its pointers, not the lazily derived bitsets.
 */
static bool cfg_copy_eager(const nyr_cfg_t *from, nyr_cfg_t *to) {
  if (!from->slab || !from->block_count || from->dominators || from->frontiers)
    return false;
  const char *base = from->slab;
  const char *end = from->backedge_edges
      ? (const char *)(from->backedge_edges + from->succ_offsets[from->block_count])
      : (const char *)(from->reachable + from->block_count);
  size_t bytes = (size_t)(end - base);
  char *copy = malloc(bytes);
  if (!copy)
    return false;
  memcpy(copy, base, bytes);
  nyr_cfg_free(to);
  *to = *from;
  to->slab = copy;
#define REBASE(field) do { if (from->field) to->field = (void *)(copy + ((const char *)from->field - base)); } while (0)
  REBASE(block_start); REBASE(block_end); REBASE(block_label);
  REBASE(inst_block); REBASE(succ_offsets); REBASE(succ_blocks);
  REBASE(pred_offsets); REBASE(pred_blocks); REBASE(reachable);
  REBASE(backedge_edges); REBASE(idom); REBASE(dom_tin); REBASE(dom_tout);
  REBASE(label_slots);
#undef REBASE
  return true;
}

static bool cfg_build_cached(const nyr_func_t *f, nyr_cfg_t *cfg,
                             bool dominance) {
  /*
   * Bound cache overhead for tiny bodies and extreme generated IR.
   */
  if (!cfg_cache.enabled || !f || !cfg || f->len < 128 || f->len > 65536) {
    if (cfg_cache.profile)
      atomic_fetch_add_explicit(&cfg_uncached, 1, memory_order_relaxed);
    return nyr_cfg_build_impl(f, cfg, dominance);
  }
  cfg_cache_entry_t *entry = &cfg_cache.entry[dominance ? 1 : 0];
  if (cfg_cache_matches(entry, f) && cfg_copy_eager(&entry->graph, cfg)) {
    if (cfg_cache.profile)
      atomic_fetch_add_explicit(&cfg_hits, 1, memory_order_relaxed);
    return true;
  }
  if (cfg_cache.profile)
    atomic_fetch_add_explicit(&cfg_misses, 1, memory_order_relaxed);
  if (!nyr_cfg_build_impl(f, cfg, dominance))
    return false;
  if (cfg->block_count < 8)
    return true;
  if (entry->capacity < f->len) {
    cfg_key_inst_t *key = realloc(entry->key, f->len * sizeof(*key));
    if (!key)
      return true;
    entry->key = key;
    entry->capacity = f->len;
  }
  if (!cfg_copy_eager(cfg, &entry->graph))
    return true;
  for (size_t i = 0; i < f->len; ++i) {
    unsigned char kind = cfg_key_kind(&f->data[i]);
    entry->key[i].kind = kind;
    entry->key[i].argument = cfg_key_argument(&f->data[i], kind);
  }
  entry->function = f;
  entry->len = f->len;
  return true;
}

bool nyr_cfg_build(const nyr_func_t *f, nyr_cfg_t *cfg) {
  return cfg_build_cached(f, cfg, true);
}

bool nyr_cfg_build_topology(const nyr_func_t *f, nyr_cfg_t *cfg) {
  return cfg_build_cached(f, cfg, false);
}

bool nyr_prune_phis_with_cfg(nyr_func_t *f, const nyr_cfg_t *borrowed) {
  if (!f)
    return false;
  bool has_phi = false;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_PHI) {
      has_phi = true;
      break;
    }
  if (!has_phi)
    return true;
  nyr_cfg_t cfg = {0};
  /*
   * Phi pruning only needs block membership and predecessor edges. Building
   * dominators and frontiers here repeats expensive work that this pass never
   * queries, especially on generated CFGs with many join blocks.
   */
  if (borrowed)
    cfg = *borrowed;
  else if (!nyr_cfg_build_topology(f, &cfg))
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    size_t block = cfg.inst_block[i];
    size_t out = 0;
    size_t incoming_pred = 0;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      int64_t label = phi->phi_incoming[k].predecessor_label;
      bool live = false;
      for (size_t e = cfg.pred_offsets[block]; e < cfg.pred_offsets[block + 1];
           ++e) {
        size_t pred = cfg.pred_blocks[e];
        if (cfg.block_label[pred] == label) {
          live = true;
          incoming_pred = pred;
          break;
        }
      }
      if (live)
        phi->phi_incoming[out++] = phi->phi_incoming[k];
    }
    if (out == 0) {
      if (!borrowed)
        nyr_cfg_free(&cfg);
      return false;
    }
    /*
     * A PHI may read an incoming definition from a later block in the
     * instruction stream. A plain copy requires a preceding definition.
     */
    if (out == 1 && incoming_pred < block) {
      int src = phi->phi_incoming[0].value;
      nir_make_copy(phi, src);
      continue;
    }
    phi->phi_incoming_len = out;
  }
  if (!borrowed)
    nyr_cfg_free(&cfg);
  return true;
}

bool nyr_prune_phis(nyr_func_t *f) {
  return nyr_prune_phis_with_cfg(f, NULL);
}

bool nyr_cfg_dominates(const nyr_cfg_t *cfg, size_t dominator, size_t block) {
  if (!cfg || dominator >= cfg->block_count || block >= cfg->block_count ||
      !cfg->dom_tin || !cfg->dom_tout)
    return false;
  if (dominator == block)
    return true;
  uint32_t d_in = cfg->dom_tin[dominator];
  uint32_t b_in = cfg->dom_tin[block];
  if (!d_in || !b_in)
    return false;
  return d_in <= b_in && cfg->dom_tout[block] <= cfg->dom_tout[dominator];
}

bool nyr_cfg_is_backedge(const nyr_cfg_t *cfg, size_t predecessor,
                         size_t successor) {
  if (!cfg || predecessor >= cfg->block_count || successor >= cfg->block_count)
    return false;
  for (size_t edge = cfg->succ_offsets[predecessor];
       edge < cfg->succ_offsets[predecessor + 1]; ++edge)
    if (cfg->succ_blocks[edge] == successor)
      return cfg->backedge_edges[edge];
  return false;
}

bool nyr_cfg_natural_loop_blocks(const nyr_cfg_t *cfg, size_t latch,
                                 size_t header, bool *member,
                                 size_t member_count) {
  if (!cfg || !member || member_count < cfg->block_count ||
      latch >= cfg->block_count || header >= cfg->block_count ||
      !nyr_cfg_is_backedge(cfg, latch, header))
    return false;
  memset(member, 0, cfg->block_count * sizeof(*member));
  size_t small_work[256];
  size_t *work = cfg->block_count <= 256 ? small_work :
      ny_malloc_array(cfg->block_count, sizeof(*work));
  if (!work)
    return false;
  size_t len = 0;
  member[header] = true;
  if (latch != header) {
    member[latch] = true;
    work[len++] = latch;
  }
  while (len) {
    size_t block = work[--len];
    for (size_t e = cfg->pred_offsets[block]; e < cfg->pred_offsets[block + 1];
         ++e) {
      size_t pred = cfg->pred_blocks[e];
      if (member[pred] || !nyr_cfg_dominates(cfg, header, pred))
        continue;
      member[pred] = true;
      if (pred != header)
        work[len++] = pred;
    }
  }
  if (work != small_work)
    free(work);
  return true;
}

static bool insert_inst(nyr_func_t *f, size_t at, nyr_inst_t in) {
  if (f->len == f->cap) {
    size_t cap = f->cap ? f->cap * 2 : 32;
    nyr_inst_t *data = ny_realloc_array(f->data, cap, sizeof(*data));
    if (!data)
      return false;
    f->data = data;
    f->cap = cap;
  }
  memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->data[at] = in;
  ++f->len;
  return true;
}

static int64_t next_label(const nyr_func_t *f) {
  int64_t max = 0;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_LABEL && f->data[i].imm >= max)
      max = f->data[i].imm + 1;
  return max;
}

/*
 * Find a zero in the entry block only. A function-wide constant search can
 * return a value from a branch that does not dominate the fallback use.
 */
static int entry_zero_value(const nyr_func_t *f, nyr_op_t op) {
  if (!f)
    return -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (i > 0 && in->op == NYIR_LABEL)
      break;
    if (in->op == NYIR_BR || in->op == NYIR_BR_IF || in->op == NYIR_RET)
      break;
    if (in->op == op && in->imm == 0 && in->dst >= 0)
      return in->dst;
  }
  return -1;
}

static int phi_at(const nyr_func_t *f, const nyr_cfg_t *cfg, size_t b,
                  int local) {
  size_t i = cfg->block_start[b];
  if (i < cfg->block_end[b] && f->data[i].op == NYIR_LABEL)
    ++i;
  for (; i < cfg->block_end[b] && f->data[i].op == NYIR_PHI; ++i)
    if ((f->data[i].flags & NYIR_INST_F_MEM2REG_PHI) && f->data[i].imm == local)
      return (int)i;
  return -1;
}
static int zero_for_local(const nyr_type_map_t *types, size_t local, int zero_v,
                          int zero_f64_v, int zero_f32_v) {
  if (types && types->local_f64 && types->local_f64[local])
    return zero_f64_v >= 0 ? zero_f64_v : zero_v;
  if (types && types->local_f32 && types->local_f32[local])
    return zero_f32_v >= 0 ? zero_f32_v : zero_v;
  return zero_v;
}

static bool phi_set_incoming(nyr_inst_t *phi, int64_t predecessor_label,
                             int value) {
  if (!phi || !phi->phi_incoming)
    return false;
  for (size_t i = 0; i < phi->phi_incoming_len; ++i) {
    if (phi->phi_incoming[i].predecessor_label != predecessor_label)
      continue;
    phi->phi_incoming[i].value = value;
    return true;
  }
  return false;
}

typedef struct {
  int *data;
  size_t len, cap;
} value_stack_t;
static bool stack_push(value_stack_t *s, int v) {
  if (s->len == s->cap) {
    size_t cap = s->cap ? s->cap * 2 : 8;
    int *p = ny_realloc_array(s->data, cap, sizeof(*p));
    if (!p)
      return false;
    s->data = p;
    s->cap = cap;
  }
  s->data[s->len++] = v;
  return true;
}

/*
 * Each push belongs to the active dominator subtree. Undoing those pushes
 * on exit prevents a sibling's stores from becoming another sibling's facts.
 */
static bool rename_push(value_stack_t *stacks, size_t *undo, size_t *undo_len,
                        size_t local, int value) {
  if (!stack_push(&stacks[local], value))
    return false;
  undo[(*undo_len)++] = local;
  return true;
}

typedef struct {
  size_t block, undo_base;
  bool exit;
} rename_frame_t;

/*
 * Iterative dominator-tree DFS avoids both C recursion and a dense
 * block-by-local exit-value table. PHI operands are filled on each CFG edge
 * using its predecessor's state, including loop backedges.
 */
static bool rename_ssa(nyr_func_t *f, const nyr_cfg_t *cfg, bool *promote,
                       size_t locals, int zero_v, const nyr_type_map_t *types,
                       int zero_f64_v, int zero_f32_v) {
  if (!f || !cfg)
    return false;
  if (!cfg->block_count)
    return true;
  size_t frame_cap;
  if (!ny_size_mul_ok(cfg->block_count, 2, &frame_cap))
    return false;
  size_t *first_child = ny_malloc_array(cfg->block_count, sizeof(*first_child));
  size_t *next_child = ny_malloc_array(cfg->block_count, sizeof(*next_child));
  size_t *undo = ny_malloc_array(f->len ? f->len : 1, sizeof(*undo));
  rename_frame_t *frames = ny_malloc_array(frame_cap, sizeof(*frames));
  value_stack_t *stacks = ny_calloc_array(locals, sizeof(*stacks));
  if (!first_child || !next_child || !undo || !frames || (locals && !stacks)) {
    free(first_child);
    free(next_child);
    free(undo);
    free(frames);
    free(stacks);
    return false;
  }
  for (size_t b = 0; b < cfg->block_count; ++b)
    first_child[b] = next_child[b] = SIZE_MAX;
  for (size_t b = 1; b < cfg->block_count; ++b) {
    int parent = cfg->idom ? cfg->idom[b] : -1;
    if (parent < 0)
      continue;
    next_child[b] = first_child[parent];
    first_child[parent] = b;
  }
  size_t frame_len = 1, undo_len = 0;
  frames[0] = (rename_frame_t){.block = 0};
  bool ok = true;
  while (frame_len && ok) {
    rename_frame_t frame = frames[--frame_len];
    size_t b = frame.block;
    if (frame.exit) {
      while (undo_len > frame.undo_base)
        --stacks[undo[--undo_len]].len;
      continue;
    }
    size_t undo_base = undo_len;
    size_t start = cfg->block_start[b], end = cfg->block_end[b];
    for (size_t i = start; i < end && ok; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_PHI && (in->flags & NYIR_INST_F_MEM2REG_PHI) &&
          in->imm >= 0 && (size_t)in->imm < locals && promote[in->imm]) {
        if (!rename_push(stacks, undo, &undo_len, in->imm, in->dst))
          ok = false;
      } else if (in->op == NYIR_STORE_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < locals && promote[in->imm]) {
        if (in->a < 0 || !rename_push(stacks, undo, &undo_len, in->imm, in->a))
          ok = false;
        else
          nyr_inst_discard(in);
      } else if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < locals && promote[in->imm]) {
        if (stacks[in->imm].len) {
          nir_make_copy(in, stacks[in->imm].data[stacks[in->imm].len - 1]);
        } else if ((size_t)in->imm < f->param_count) {
          if (!rename_push(stacks, undo, &undo_len, in->imm, in->dst))
            ok = false;
        } else {
          int zero_for_l = zero_for_local(types, (size_t)in->imm, zero_v,
                                          zero_f64_v, zero_f32_v);
          nir_make_copy(in, zero_for_l);
        }
      }
    }
    if (!ok)
      break;

    /*
     * Fill PHI operands on successors.
     */
    for (size_t edge = cfg->succ_offsets[b];
         edge < cfg->succ_offsets[b + 1] && ok; ++edge) {
      size_t s = cfg->succ_blocks[edge];
      for (size_t l = 0; l < locals; ++l) {
        if (!promote[l])
          continue;
        int pi = phi_at(f, cfg, s, (int)l);
        if (pi < 0)
          continue;
        int zero_for_l =
            zero_for_local(types, l, zero_v, zero_f64_v, zero_f32_v);
        int val =
            stacks[l].len ? stacks[l].data[stacks[l].len - 1] : zero_for_l;
        if (!phi_set_incoming(&f->data[pi], cfg->block_label[b], val)) {
          if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
            ny_dbg_heuristic_event(
                "MEM2REG_PHI",
                "rename failed: local=%zu pred_block=%zu pred_label=%lld "
                "successor_block=%zu phi_inst=%d incoming=%zu",
                l, b, (long long)cfg->block_label[b], s, pi,
                f->data[pi].phi_incoming_len);
          ok = false;
          break;
        }
      }
    }
    if (!ok)
      break;
    frames[frame_len++] =
        (rename_frame_t){.block = b, .undo_base = undo_base, .exit = true};
    for (size_t child = first_child[b]; child != SIZE_MAX;
         child = next_child[child])
      frames[frame_len++] = (rename_frame_t){.block = child};
  }
  /*
   * Dominator DFS starts at entry and intentionally skips unreachable code.
   * Such blocks can still appear as syntactic predecessors in dead tails, so
   * complete their PHI slots with a typed zero. Their values are unobservable
   * at runtime, while the verifier still requires a well formed incoming set.
   */
  if (ok)
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI || !(phi->flags & NYIR_INST_F_MEM2REG_PHI) ||
          phi->imm < 0 || (size_t)phi->imm >= locals)
        continue;
      int zero = zero_for_local(types, (size_t)phi->imm, zero_v, zero_f64_v,
                                zero_f32_v);
      for (size_t k = 0; k < phi->phi_incoming_len; ++k)
        if (phi->phi_incoming[k].value < 0)
          phi->phi_incoming[k].value = zero;
    }
  for (size_t l = 0; l < locals; ++l)
    free(stacks[l].data);
  free(stacks);
  free(undo);
  free(frames);
  free(first_child);
  free(next_child);
  return ok;
}

static bool nyr_mem2reg_rollback(nyr_func_t *f, nyr_func_t *backup) {
  nyr_ir_func_free(f);
  *f = *backup;
  memset(backup, 0, sizeof(*backup));
  return false;
}

static _Thread_local bool nyr_mem2reg_phi_enabled = true;

void nyr_set_mem2reg_phi_enabled(bool enable) {
  nyr_mem2reg_phi_enabled = enable;
}

/*
 * Sparse per-local access lists and a single batched PHI splice.  Local
 * access indices refer to the unchanged CFG throughout placement, so neither
 * PHI insertion nor a different local can invalidate the analysis.
 */
typedef struct {
  size_t next, block;
  bool store;
} mem2reg_access_t;

typedef struct {
  nyr_inst_t inst;
  size_t next;
} mem2reg_pending_phi_t;

static bool mem2reg_place_phis(nyr_func_t *f, const nyr_cfg_t *cfg,
                               bool *promote, size_t locals,
                               const nyr_type_map_t *types,
                               size_t *requested_promotions) {
  enum { DEF = 1, USE = 2, LIVE = 4, PLACED = 8 };
  const size_t n = cfg->block_count;
  if (!n || !*requested_promotions)
    return true;
  size_t *heads = ny_calloc_array(locals, sizeof(*heads));
  size_t *phi_heads = ny_calloc_array(n, sizeof(*phi_heads));
  mem2reg_access_t *access = ny_calloc_array(f->len, sizeof(*access));
  unsigned char *state = ny_calloc_array(n, sizeof(*state));
  size_t *queue = ny_calloc_array(n, sizeof(*queue));
  mem2reg_pending_phi_t *pending = NULL;
  size_t count = 0, cap = 0;
  bool ok = false;
  if (!heads || !phi_heads || !access || !state || !queue)
    goto done;
  /*
   * One-based list indices; zero is the empty-list sentinel. Reverse
   * construction preserves program order for upward-exposed uses.
   */
  for (size_t i = f->len; i-- > 0;) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op != NYIR_LOAD_LOCAL && in->op != NYIR_STORE_LOCAL) ||
        in->imm < 0 || (size_t)in->imm >= locals || !promote[in->imm])
      continue;
    access[i] = (mem2reg_access_t){heads[in->imm], cfg->inst_block[i],
                                 in->op == NYIR_STORE_LOCAL};
    heads[in->imm] = i + 1;
  }
  for (size_t l = 0; l < locals; ++l) {
    if (!promote[l])
      continue;
    memset(state, 0, n * sizeof(*state));
    for (size_t at = heads[l]; at; at = access[at - 1].next) {
      const mem2reg_access_t *a = &access[at - 1];
      if (a->store)
        state[a->block] |= DEF;
      else if (!(state[a->block] & DEF))
        state[a->block] |= USE;
    }
    /*
     * Backward worklist for the least liveness solution. Each block enters
     * at most once; a local definition kills predecessor propagation.
     */
    size_t tail = 0;
    for (size_t b = 0; b < n; ++b)
      if (state[b] & USE) {
        state[b] |= LIVE;
        queue[tail++] = b;
      }
    for (size_t q = 0; q < tail; ++q) {
      size_t b = queue[q];
      for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1]; ++e) {
        size_t pred = cfg->pred_blocks[e];
        if (!(state[pred] & (DEF | LIVE))) {
          state[pred] |= LIVE;
          queue[tail++] = pred;
        }
      }
    }
    /*
     * Iterated dominance frontier, pruned by the computed live-in set.
     */
    tail = 0;
    for (size_t b = 0; b < n; ++b)
      if (state[b] & DEF)
        queue[tail++] = b;
    for (size_t q = 0; q < tail; ++q) {
      size_t x = queue[q];
      const uint64_t *row = cfg->frontiers + x * cfg->frontier_words;
      for (size_t wi = 0; wi < cfg->frontier_words; ++wi) {
        uint64_t bits = row[wi];
        while (bits) {
          size_t y = wi * 64 + (size_t)__builtin_ctzll(bits);
          bits &= bits - 1;
          if (y >= n || !(state[y] & LIVE) || (state[y] & PLACED))
            continue;
          state[y] |= PLACED;
          if (!(state[y] & DEF))
            queue[tail++] = y;
        }
      }
    }
    /*
     * Match the previous deterministic value allocation and PHI order.
     */
    for (size_t b = n; b-- > 0;) {
      if (!(state[b] & PLACED))
        continue;
      size_t preds = cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
      if (!preds)
        continue;
      if (!nyr_mem2reg_phi_enabled) {
        promote[l] = false;
        --*requested_promotions;
        break;
      }
      if (f->next_value == INT_MAX)
        goto done;
      if (count == cap) {
        size_t next = cap ? cap * 2 : 32;
        if (next < cap)
          goto done;
        mem2reg_pending_phi_t *grown =
            ny_realloc_array(pending, next, sizeof(*pending));
        if (!grown)
          goto done;
        pending = grown;
        cap = next;
      }
      nyr_inst_t phi = {
          .op = NYIR_PHI, .dst = f->next_value++,
          .a = -1, .b = -1, .imm = (int64_t)l,
          .flags = NYIR_INST_F_MEM2REG_PHI,
          .scalar_class = types->local_f64 && types->local_f64[l]
                              ? NYIR_SCALAR_F64
                          : types->local_f32 && types->local_f32[l]
                              ? NYIR_SCALAR_F32 : NYIR_SCALAR_UNKNOWN,
          .phi_incoming_len = preds};
      phi.phi_incoming = ny_calloc_array(preds, sizeof(*phi.phi_incoming));
      if (!phi.phi_incoming)
        goto done;
      for (size_t e = 0; e < preds; ++e) {
        size_t pred = cfg->pred_blocks[cfg->pred_offsets[b] + e];
        if (cfg->block_label[pred] < 0) {
          free(phi.phi_incoming);
          goto done;
        }
        phi.phi_incoming[e] = (nyr_phi_incoming_t){
            .predecessor_label = cfg->block_label[pred], .value = -1};
      }
      pending[count] = (mem2reg_pending_phi_t){phi, phi_heads[b]};
      phi_heads[b] = ++count;
    }
  }
  if (count) {
    if (count > SIZE_MAX - f->len)
      goto done;
    size_t new_len = f->len + count;
    nyr_inst_t *data = ny_calloc_array(new_len, sizeof(*data));
    if (!data)
      goto done;
    size_t out = 0;
    for (size_t b = 0; b < n; ++b) {
      size_t at = cfg->block_start[b];
      if (at < cfg->block_end[b] && f->data[at].op == NYIR_LABEL)
        data[out++] = f->data[at++];
      for (size_t k = phi_heads[b]; k; k = pending[k - 1].next)
        data[out++] = pending[k - 1].inst;
      size_t len = cfg->block_end[b] - at;
      memcpy(data + out, f->data + at, len * sizeof(*data));
      out += len;
    }
    if (out != new_len) {
      free(data);
      goto done;
    }
    free(f->data);
    f->data = data;
    f->len = f->cap = new_len;
  }
  ok = true;
done:
  if (!ok)
    for (size_t i = 0; i < count; ++i)
      free(pending[i].inst.phi_incoming);
  free(pending);
  free(queue);
  free(state);
  free(access);
  free(phi_heads);
  free(heads);
  return ok;
}

bool nyr_mem2reg(nyr_func_t *f) {
  if (!f)
    return false;
  size_t local_count = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
         in->op == NYIR_ADDR_LOCAL) &&
        in->imm >= 0 && (size_t)in->imm + 1 > local_count)
      local_count = (size_t)in->imm + 1;
  }
  if (!local_count)
    return true;
  unsigned char *local_flags =
      ny_calloc_array(local_count, sizeof(*local_flags));
  if (!local_flags)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->imm < 0 || (size_t)in->imm >= local_count)
      continue;
    if (in->op == NYIR_ADDR_LOCAL)
      local_flags[in->imm] |= 1u;
    else if (in->op == NYIR_LOAD_LOCAL)
      local_flags[in->imm] |= 2u;
    else if (in->op == NYIR_STORE_LOCAL)
      local_flags[in->imm] |= 4u;
  }
  bool has_candidate = false;
  for (size_t local = 0; local < local_count && !has_candidate; ++local) {
    unsigned char flags = local_flags[local];
    bool read_only_parameter =
        local < f->param_count && (flags & 2u) && !(flags & 4u);
    if (!(flags & 1u) && !read_only_parameter && (flags & 6u))
      has_candidate = true;
  }
  free(local_flags);
  if (!has_candidate)
    return true;
  nyr_func_t backup = {0};
  if (!nyr_ir_func_clone(f, &backup))
    return false;
  /*
   * Give entry a concrete predecessor label for phi metadata.
   */
  if (f->len && f->data[0].op != NYIR_LABEL) {
    nyr_inst_t label = {
        .op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .imm = next_label(f)};
    if (!insert_inst(f, 0, label))
      return nyr_mem2reg_rollback(f, &backup);
  }
  /*
   * An entry label may also be a loop header in local-memory IR. Parameter
   * seeds and undefined-local constants must execute only on function entry,
   * not on its backedges. Give that header a distinct initial predecessor.
   */
  if (f->len && f->data[0].op == NYIR_LABEL) {
    int64_t entry_label = f->data[0].imm;
    bool backedge = false;
    for (size_t i = 1; i < f->len; ++i)
      if ((f->data[i].op == NYIR_BR || f->data[i].op == NYIR_BR_IF) &&
          f->data[i].imm == entry_label) {
        backedge = true;
        break;
      }
    if (backedge) {
      nyr_inst_t label = {
          .op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .imm = next_label(f)};
      nyr_inst_t branch = {
          .op = NYIR_BR, .dst = -1, .a = -1, .b = -1, .imm = entry_label};
      if (!insert_inst(f, 0, label) || !insert_inst(f, 1, branch)) {
        return nyr_mem2reg_rollback(f, &backup);
      }
    }
  }
  /*
   * The undefined-local fallback is an IR zero, and every PHI predecessor
   * must be dominated by its definition. A function-wide first-zero search
   * is invalid when that constant lives in a later branch or loop body. Keep
   * a dedicated canonical zero in the entry block.
   */
  int zero_v = entry_zero_value(f, NYIR_CONST_I64);
  if (zero_v < 0) {
    zero_v = f->next_value++;
    nyr_inst_t zero_inst = {
        .op = NYIR_CONST_I64, .dst = zero_v, .a = -1, .b = -1, .imm = 0};
    size_t entry_at = (f->len && f->data[0].op == NYIR_LABEL) ? 1 : 0;
    if (!insert_inst(f, entry_at, zero_inst))
      return nyr_mem2reg_rollback(f, &backup);
  }
  int zero_f64_v = -1;
  int zero_f32_v = -1;
  /*
   * A parameter is defined on entry even if its first source load is at a
   * join. Seed its incoming value before renaming so an untouched predecessor
   * cannot acquire the undefined-local zero fallback. Preserve the original
   * load's representation rather than guessing it from the source type.
   */
  for (size_t local = 0; local < f->param_count; ++local) {
    bool addressed = false, loaded = false, stored = false;
    nyr_inst_t seed = {0};
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->imm != (int64_t)local)
        continue;
      if (in->op == NYIR_ADDR_LOCAL)
        addressed = true;
      else if (in->op == NYIR_LOAD_LOCAL && !loaded) {
        seed = *in;
        loaded = true;
      } else if (in->op == NYIR_STORE_LOCAL)
        stored = true;
    }
    if (addressed || !loaded || !stored)
      continue;
    seed.dst = f->next_value++;
    size_t at = (f->len && f->data[0].op == NYIR_LABEL) ? 1 : 0;
    if (!insert_inst(f, at, seed))
      return nyr_mem2reg_rollback(f, &backup);
  }
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    nyr_cfg_free(&cfg);
    return nyr_mem2reg_rollback(f, &backup);
  }
  /*
   * Every block that can feed a PHI needs a stable label.  Loop bodies and
   * other fall-through regions may be CFG blocks without a LABEL in the
   * instruction stream; assign fresh labels before PHI placement.
   */
  for (size_t b = cfg.block_count; b-- > 0;) {
    if (cfg.block_label[b] >= 0)
      continue;
    nyr_inst_t label = {
        .op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .imm = next_label(f)};
    if (!insert_inst(f, cfg.block_start[b], label)) {
      nyr_cfg_free(&cfg);
      return nyr_mem2reg_rollback(f, &backup);
    }
  }
  if (cfg.block_count > 0) {
    nyr_cfg_free(&cfg);
    if (!nyr_cfg_build(f, &cfg))
      return nyr_mem2reg_rollback(f, &backup);
  }
  size_t locals = 0;
  for (size_t i = 0; i < f->len; ++i)
    if ((f->data[i].op == NYIR_LOAD_LOCAL ||
         f->data[i].op == NYIR_STORE_LOCAL ||
         f->data[i].op == NYIR_ADDR_LOCAL) &&
        f->data[i].imm >= 0 && (size_t)f->data[i].imm + 1 > locals)
      locals = (size_t)f->data[i].imm + 1;
  nyr_type_map_t types = {0};
  bool *promote = NULL, *addr = NULL, *has_load = NULL, *has_store = NULL;
  if (!nyr_type_map_init(&types, f, locals))
    goto oom;
  promote = ny_calloc_array(locals, sizeof(*promote));
  addr = ny_calloc_array(locals, sizeof(*addr));
  has_load = ny_calloc_array(locals, sizeof(*has_load));
  has_store = ny_calloc_array(locals, sizeof(*has_store));
  if ((locals && (!promote || !addr || !has_load || !has_store)))
    goto oom;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->imm < 0 || (size_t)in->imm >= locals)
      continue;
    if (in->op == NYIR_ADDR_LOCAL)
      addr[in->imm] = true;
    else if (in->op == NYIR_LOAD_LOCAL)
      has_load[in->imm] = true;
    else if (in->op == NYIR_STORE_LOCAL)
      has_store[in->imm] = true;
  }
  /*
   * Every non-address-taken local belongs in SSA.  Loads without a prior
   * definition use the language's typed zero/parameter seed, and stores with
   * no reads disappear as dead definitions. Cytron PHI placement handles
   * joins and loop backedges without imposing a reducible-CFG restriction.
   */
  bool has_f64_promote = false;
  bool has_f32_promote = false;
  size_t requested_promotions = 0;
  /*
   * A slot named by a DWARF variable keeps its memory form: promoting it to
   * SSA deletes the store the debugger reads, erasing the variable from the
   * object while its DIE still claims a location. Only --debug-locals opts
   * into this cost, and only for slots the frontend actually described.
   */
  for (size_t l = 0; l < locals; ++l) {
    bool read_only_parameter =
        l < f->param_count && has_load[l] && !has_store[l];
    if (!addr[l] && !read_only_parameter &&
        (has_load[l] || has_store[l]) &&
        !nyr_ir_func_debug_slot(f, (int)l)) {
      promote[l] = true;
      requested_promotions++;
      if (types.local_f64 && types.local_f64[l])
        has_f64_promote = true;
      if (types.local_f32 && types.local_f32[l])
        has_f32_promote = true;
    }
  }
  if (has_f64_promote) {
    zero_f64_v = entry_zero_value(f, NYIR_CONST_F64);
    if (zero_f64_v < 0) {
      zero_f64_v = f->next_value++;
      nyr_inst_t zero_f64_inst = {
          .op = NYIR_CONST_F64, .dst = zero_f64_v, .a = -1, .b = -1, .imm = 0};
      size_t at = (f->len && f->data[0].op == NYIR_LABEL) ? 1 : 0;
      if (!insert_inst(f, at, zero_f64_inst)) {
        free(promote);
        free(addr);
        free(has_load);
        free(has_store);
        nyr_type_map_free(&types);
        nyr_cfg_free(&cfg);
        return nyr_mem2reg_rollback(f, &backup);
      }
    }
  }
  if (has_f32_promote) {
    zero_f32_v = entry_zero_value(f, NYIR_CONST_F32);
    if (zero_f32_v < 0) {
      zero_f32_v = f->next_value++;
      nyr_inst_t zero_f32_inst = {
          .op = NYIR_CONST_F32, .dst = zero_f32_v, .a = -1, .b = -1, .imm = 0};
      size_t at = (f->len && f->data[0].op == NYIR_LABEL) ? 1 : 0;
      if (!insert_inst(f, at, zero_f32_inst)) {
        free(promote);
        free(addr);
        free(has_load);
        free(has_store);
        nyr_type_map_free(&types);
        nyr_cfg_free(&cfg);
        return nyr_mem2reg_rollback(f, &backup);
      }
    }
  }
  /*
   * The typed zero constants above were inserted into the entry block after
   * the CFG was built, shifting every later instruction. Rebuild it so PHI
   * placement for the first promoted local sees the real block ranges.
   */
  if (has_f64_promote || has_f32_promote) {
    nyr_cfg_free(&cfg);
    if (!nyr_cfg_build(f, &cfg))
      goto oom;
  }
  if (!nyr_cfg_build_frontiers(&cfg))
    goto oom;
  if (!mem2reg_place_phis(f, &cfg, promote, locals, &types,
                          &requested_promotions))
    goto oom;
  nyr_cfg_free(&cfg);
  if (!nyr_cfg_build(f, &cfg))
    goto oom;
  bool ok = rename_ssa(f, &cfg, promote, locals, zero_v, &types, zero_f64_v,
                       zero_f32_v);
  /*
   * Dominator renaming starts at entry and leaves unreachable blocks alone.
   * Their values cannot affect execution, so finish eligible local cleanup
   * there too: replace unreadable local state with its typed zero and erase
   * dead stores. This guarantees promoted slots do not survive in dead tails.
   */
  if (ok)
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      size_t block = cfg.inst_block ? cfg.inst_block[i] : SIZE_MAX;
      if (block < cfg.block_count && cfg.reachable[block])
        continue;
      if (in->imm < 0 || (size_t)in->imm >= locals || !promote[in->imm])
        continue;
      if (in->op == NYIR_LOAD_LOCAL) {
        int zero = zero_for_local(&types, (size_t)in->imm, zero_v, zero_f64_v,
                                  zero_f32_v);
        nir_make_copy(in, zero);
      } else if (in->op == NYIR_STORE_LOCAL) {
        nyr_inst_discard(in);
      }
    }
  if (ok)
    for (size_t i = 0; i < f->len; ++i)
      f->data[i].flags &= ~NYIR_INST_F_MEM2REG_PHI;
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) && requested_promotions)
    ny_dbg_heuristic_event("MEM2REG",
                           "attempt locals=%zu promoted=%zu rename=%s", locals,
                           requested_promotions, ok ? "ok" : "failed");
  free(promote);
  free(addr);
  free(has_load);
  free(has_store);
  nyr_type_map_free(&types);
  nyr_cfg_free(&cfg);
  if (ok) {
    nyr_refresh_metadata(f);
    char verify_err[256] = {0};
    if (nyr_ir_verify(f, verify_err, sizeof(verify_err))) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) && requested_promotions)
        ny_dbg_heuristic_event("MEM2REG", "committed promoted=%zu",
                               requested_promotions);
      nyr_ir_func_free(&backup);
      return true;
    }
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event(
          "MEM2REG", "rollback: generated SSA failed verification: %s",
          verify_err[0] ? verify_err : "unspecified verifier failure");
    /*
     * Unsupported CFG shapes must retain local memory form. Returning false
     * means allocation failure to the pass runner, not "no transformation".
     */
    nyr_ir_func_free(f);
    *f = backup;
    return true;
  }
  nyr_ir_func_free(f);
  *f = backup;
  return true;
oom:
  free(promote);
  free(addr);
  free(has_load);
  free(has_store);
  nyr_type_map_free(&types);
  nyr_cfg_free(&cfg);
  nyr_ir_func_free(f);
  *f = backup;
  return false;
}

/*
 * MemorySSA for NYIR locals (and a single global memory chain).
 *
 * Each STORE_LOCAL creates a new version of that local. LOAD_LOCAL
 * reads the dominating version. CALL / unknown memory ops clobber the
 * global chain and, conservatively, all locals that may escape.
 *
 * Forwarding rewrites LOADs to COPYs of the store value when the
 * version is a concrete store in the same straight-line region (or
 * after single-pred labels without intervening clobber). Multi-pred
 * joins clobber until full memory PHIs land.
 */
typedef struct {
  int *local_def; /* value id that last stored each local, or -1 */
  size_t local_n;
  int mem_def; /* last general memory def (for NYIR_STORE_I64) */
} ny_mssa_state_t;

typedef struct {
  int value;
  size_t local;
} ny_mssa_local_phi_t;

static bool ny_mssa_phi_for_local(const ny_mssa_local_phi_t *phis,
                                  size_t phi_count, int value, size_t local) {
  for (size_t i = 0; i < phi_count; ++i)
    if (phis[i].value == value && phis[i].local == local)
      return true;
  return false;
}

bool nyr_memory_ssa_forward(nyr_func_t *f) {
  if (!f || f->len == 0)
    return true;
  size_t local_n = nyr_max_local(f);
  if (!local_n)
    return true;

  /*
   * A local whose address was taken (ADDR_LOCAL) may be written through a
   * general memory store (STORE_I64).  Any such store invalidates every
   * address-taken local's forwarded value; without this, a LOAD_LOCAL after
   * a pointer store would be rewritten to the stale pre-store value.
   * addr_taken is function-wide (not per-encounter) so a STORE_I64 that
   * appears before its ADDR_LOCAL in program order still clobbers it.
   */
  bool *addr_taken = calloc(local_n, sizeof(bool));
  if (!addr_taken)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_ADDR_LOCAL && f->data[i].imm >= 0 &&
        (size_t)f->data[i].imm < local_n)
      addr_taken[f->data[i].imm] = true;
  }
  bool has_unaddressed_load = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 &&
        (size_t)in->imm < local_n && !addr_taken[in->imm]) {
      has_unaddressed_load = true;
      break;
    }
  }
  if (!has_unaddressed_load) {
    free(addr_taken);
    return true;
  }

  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg) || cfg.block_count == 0) {
    nyr_cfg_free(&cfg);
    /*
     * Fall back: straight-line only forwarding.
     */
    int *def = ny_malloc_array(local_n, sizeof(int));
    if (!def) {
      free(addr_taken);
      return false;
    }
    for (size_t i = 0; i < local_n; ++i)
      def[i] = -1;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL || in->op == NYIR_BR_IF || in->op == NYIR_CALL) {
        for (size_t l = 0; l < local_n; ++l)
          def[l] = -1;
      } else if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n) {
        def[in->imm] = -1;
      } else if (in->op == NYIR_STORE_I64) {
        for (size_t l = 0; l < local_n; ++l)
          if (addr_taken[l])
            def[l] = -1;
      } else if (in->op == NYIR_STORE_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n && in->a >= 0) {
        def[in->imm] = in->a;
      } else if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n && def[in->imm] >= 0 &&
                 in->dst >= 0) {
        nir_make_copy(in, def[in->imm]);
      }
    }
    free(def);
    free(addr_taken);
    return true;
  }

  /*
   * This forwarder computes joins in one RPO walk; loop-carried definitions
   * need an iterative MemorySSA fixed point instead.  Keep those locals in
   * memory rather than forwarding a body-only PHI into a loop exit.
   */
  for (size_t b = 0; b < cfg.block_count; ++b) {
    for (size_t edge = cfg.succ_offsets[b]; edge < cfg.succ_offsets[b + 1];
         ++edge) {
      if (nyr_cfg_is_backedge(&cfg, b, cfg.succ_blocks[edge])) {
        nyr_cfg_free(&cfg);
        free(addr_taken);
        return true;
      }
    }
  }

  /*
   * exit_def[b*local_n + l] = value id of local l at end of block b, or -1.
   */
  size_t exit_def_count = 0;
  if (!ny_size_mul_ok(cfg.block_count, local_n, &exit_def_count)) {
    free(addr_taken);
    nyr_cfg_free(&cfg);
    return false;
  }
  int *exit_def = ny_malloc_array(exit_def_count, sizeof(*exit_def));
  int *cur = ny_malloc_array(local_n, sizeof(*cur));
  ny_mssa_local_phi_t *local_phis =
      ny_malloc_array(exit_def_count, sizeof(*local_phis));
  size_t local_phi_count = 0;
  size_t *rpo = NULL;
  size_t rpo_n = 0;
  if (!exit_def || !cur || !local_phis ||
      !nyr_cfg_reverse_postorder(&cfg, &rpo, &rpo_n)) {
    free(exit_def);
    free(cur);
    free(local_phis);
    free(rpo);
    free(addr_taken);
    nyr_cfg_free(&cfg);
    return false;
  }
  bool *reachable = ny_calloc_array(cfg.block_count, sizeof(*reachable));
  if (!reachable) {
    free(exit_def);
    free(cur);
    free(local_phis);
    free(rpo);
    free(addr_taken);
    nyr_cfg_free(&cfg);
    return false;
  }
  for (size_t ri = 0; ri < rpo_n; ++ri)
    reachable[rpo[ri]] = true;
  for (size_t i = 0; i < exit_def_count; ++i)
    exit_def[i] = -1;
  /*
   * Pass 1: compute exit_def for values that agree by identity.
   */
  for (size_t ri = 0; ri < rpo_n; ++ri) {
    size_t b = rpo[ri];
    size_t pc = cfg.pred_offsets[b + 1] - cfg.pred_offsets[b];
    for (size_t l = 0; l < local_n; ++l) {
      int agreed = -2;
      if (pc == 0) {
        cur[l] = -1;
        continue;
      }
      for (size_t e = cfg.pred_offsets[b]; e < cfg.pred_offsets[b + 1]; ++e) {
        size_t p = cfg.pred_blocks[e];
        if (!reachable[p])
          continue;
        int v = exit_def[p * local_n + l];
        if (agreed == -2)
          agreed = v;
        else if (agreed != v)
          agreed = -1;
      }
      /*
       * Equal constants from different predecessors still have distinct SSA
       * definitions. Keep the join unknown here; pass 2 creates a PHI so the
       * incoming values remain valid on every predecessor edge.
       */
      cur[l] = agreed == -2 ? -1 : agreed;
    }
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_CALL) {
        for (size_t l = 0; l < local_n; ++l)
          cur[l] = -1;
      } else if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n) {
        cur[in->imm] = -1;
      } else if (in->op == NYIR_STORE_I64) {
        for (size_t l = 0; l < local_n; ++l)
          if (addr_taken[l])
            cur[l] = -1;
      } else if (in->op == NYIR_STORE_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n && in->a >= 0) {
        cur[in->imm] = in->a;
      }
    }
    for (size_t l = 0; l < local_n; ++l)
      exit_def[b * local_n + l] = cur[l];
  }

  bool needs_labels = false;
  bool needs_phi = false;
  for (size_t bi = 0; bi < cfg.block_count && !needs_labels; ++bi) {
    size_t pc = cfg.pred_offsets[bi + 1] - cfg.pred_offsets[bi];
    if (pc < 2)
      continue;
    for (size_t l = 0; l < local_n && !needs_labels; ++l) {
      bool all_def = true;
      bool disagree = false;
      int first = -2;
      size_t reachable_pred_count = 0;
      for (size_t e = cfg.pred_offsets[bi]; e < cfg.pred_offsets[bi + 1]; ++e) {
        size_t pred = cfg.pred_blocks[e];
        if (!reachable[pred])
          continue;
        ++reachable_pred_count;
        int value = exit_def[pred * local_n + l];
        if (value < 0) {
          all_def = false;
          break;
        }
        if (first == -2)
          first = value;
        else if (first != value)
          disagree = true;
      }
      if (!all_def || !disagree || reachable_pred_count < 2)
        continue;
      needs_phi = true;
      bool labels_ok = cfg.block_label[bi] >= 0;
      for (size_t e = cfg.pred_offsets[bi];
           labels_ok && e < cfg.pred_offsets[bi + 1]; ++e)
        labels_ok = cfg.block_label[cfg.pred_blocks[e]] >= 0;
      needs_labels = !labels_ok;
    }
  }
  nyr_func_t backup = {0};
  if (needs_phi && !nyr_ir_func_clone(f, &backup)) {
    free(exit_def);
    free(cur);
    free(local_phis);
    free(rpo);
    free(reachable);
    free(addr_taken);
    nyr_cfg_free(&cfg);
    nyr_ir_func_free(&backup);
    return false;
  }
  if (needs_labels) {
    /*
     * Materialize labels only when a real local-memory PHI needs them.
     * Straight-line/equal-definition forwarding does not require labels.
     */
    for (size_t b = cfg.block_count; b-- > 0;) {
      if (cfg.block_label[b] >= 0)
        continue;
      int64_t label_id = next_label(f);
      nyr_inst_t label = {
          .op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .imm = label_id};
      size_t at = cfg.block_start[b];
      if (!insert_inst(f, at, label)) {
        free(exit_def);
        free(cur);
        free(local_phis);
        free(rpo);
        free(reachable);
        free(addr_taken);
        nyr_cfg_free(&cfg);
        nyr_ir_func_free(&backup);
        return false;
      }
      for (size_t bb = 0; bb < cfg.block_count; ++bb) {
        if (bb != b && cfg.block_start[bb] >= at)
          cfg.block_start[bb]++;
        if (bb == b || cfg.block_end[bb] > at)
          cfg.block_end[bb]++;
      }
      cfg.block_label[b] = label_id;
      cfg.label_capacity = 0;
    }
  }

  /*
   * Pass 2: insert real PHIs when every pred has a concrete def, all pred
   * labels are known, and values disagree. Recognize only local-memory PHIs
   * explicitly created by this pass; ordinary value PHIs also use `imm` and
   * must not be mistaken for a local slot. Process high→low so indices stay
   * valid.
   */
  for (size_t bi = cfg.block_count; bi-- > 0;) {
    size_t pc = cfg.pred_offsets[bi + 1] - cfg.pred_offsets[bi];
    if (pc < 2 || cfg.block_label[bi] < 0)
      continue;
    bool labels_ok = true;
    for (size_t e = cfg.pred_offsets[bi]; e < cfg.pred_offsets[bi + 1]; ++e)
      if (cfg.block_label[cfg.pred_blocks[e]] < 0)
        labels_ok = false;
    if (!labels_ok)
      continue;
    for (size_t l = 0; l < local_n; ++l) {
      bool all_def = true;
      int first = -2;
      bool disagree = false;
      size_t reachable_pred_count = 0;
      for (size_t e = cfg.pred_offsets[bi]; e < cfg.pred_offsets[bi + 1]; ++e) {
        size_t pred = cfg.pred_blocks[e];
        if (!reachable[pred])
          continue;
        reachable_pred_count++;
        int v = exit_def[pred * local_n + l];
        if (v < 0) {
          all_def = false;
          break;
        }
        if (first == -2)
          first = v;
        else if (first != v)
          disagree = true;
      }
      if (!all_def || !disagree || reachable_pred_count < 2)
        continue;
      size_t at = cfg.block_start[bi];
      while (at < cfg.block_end[bi] && f->data[at].op == NYIR_LABEL)
        at++;
      bool have = false;
      for (size_t i = at; i < cfg.block_end[bi] && f->data[i].op == NYIR_PHI;
           ++i)
        if (ny_mssa_phi_for_local(local_phis, local_phi_count, f->data[i].dst,
                                  l)) {
          have = true;
          break;
        }
      if (have)
        continue;
      int phi_dst = f->next_value++;
      nyr_inst_t phi = {
          .op = NYIR_PHI, .dst = phi_dst, .a = -1, .b = -1, .imm = (int64_t)l};
      phi.phi_incoming_len = pc;
      phi.phi_incoming = ny_calloc_array(pc, sizeof(*phi.phi_incoming));
      if (!phi.phi_incoming) {
        free(exit_def);
        free(cur);
        free(local_phis);
        free(rpo);
        free(reachable);
        free(addr_taken);
        nyr_cfg_free(&cfg);
        nyr_ir_func_free(&backup);
        return false;
      }
      size_t pi = 0;
      for (size_t e = cfg.pred_offsets[bi]; e < cfg.pred_offsets[bi + 1]; ++e) {
        size_t p = cfg.pred_blocks[e];
        phi.phi_incoming[pi].predecessor_label = cfg.block_label[p];
        phi.phi_incoming[pi].value =
            reachable[p] ? exit_def[p * local_n + l] : first;
        pi++;
      }
      if (!insert_inst(f, at, phi)) {
        free(phi.phi_incoming);
        free(exit_def);
        free(cur);
        free(local_phis);
        free(rpo);
        free(reachable);
        free(addr_taken);
        nyr_cfg_free(&cfg);
        nyr_ir_func_free(&backup);
        return false;
      }
      if (local_phi_count >= exit_def_count) {
        free(exit_def);
        free(cur);
        free(local_phis);
        free(rpo);
        free(reachable);
        free(addr_taken);
        nyr_cfg_free(&cfg);
        nyr_ir_func_free(&backup);
        return false;
      }
      local_phis[local_phi_count++] =
          (ny_mssa_local_phi_t){.value = phi_dst, .local = l};
      for (size_t bb = 0; bb < cfg.block_count; ++bb) {
        if (cfg.block_start[bb] >= at)
          cfg.block_start[bb]++;
        if (cfg.block_end[bb] >= at)
          cfg.block_end[bb]++;
      }
      if (cfg.block_end[bi] <= at)
        cfg.block_end[bi] = at + 1;
      /*
       * Seed exit_def so successors of this block see the PHI.
       */
      exit_def[bi * local_n + l] = phi_dst;
    }
  }

  /*
   * Pass 3: forward loads using joins + PHIs.
   */
  size_t value_count = f->next_value > 0 ? (size_t)f->next_value : 0;
  int64_t *local_phi_for_value =
      ny_malloc_array(value_count, sizeof(*local_phi_for_value));
  if (value_count && !local_phi_for_value) {
    free(exit_def);
    free(cur);
    free(local_phis);
    free(rpo);
    free(reachable);
    free(addr_taken);
    nyr_cfg_free(&cfg);
    nyr_ir_func_free(&backup);
    return false;
  }
  for (size_t i = 0; i < value_count; ++i)
    local_phi_for_value[i] = -1;
  for (size_t i = 0; i < local_phi_count; ++i) {
    int value = local_phis[i].value;
    if (value >= 0 && (size_t)value < value_count)
      local_phi_for_value[value] = (int64_t)local_phis[i].local;
  }
  free(local_phis);

  bool forwarded_load = false;
  for (size_t ri = 0; ri < rpo_n; ++ri) {
    size_t b = rpo[ri];
    size_t pc = cfg.pred_offsets[b + 1] - cfg.pred_offsets[b];
    for (size_t l = 0; l < local_n; ++l) {
      int agreed = -2;
      if (pc == 0) {
        cur[l] = -1;
        continue;
      }
      for (size_t e = cfg.pred_offsets[b]; e < cfg.pred_offsets[b + 1]; ++e) {
        size_t pred = cfg.pred_blocks[e];
        if (!reachable[pred])
          continue;
        int v = exit_def[pred * local_n + l];
        if (agreed == -2)
          agreed = v;
        else if (agreed != v)
          agreed = -1;
      }
      cur[l] = agreed == -2 ? -1 : agreed;
    }
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_PHI && in->dst >= 0 && (size_t)in->dst < value_count &&
          local_phi_for_value[in->dst] >= 0 &&
          (size_t)local_phi_for_value[in->dst] < local_n) {
        cur[local_phi_for_value[in->dst]] = in->dst;
      } else if (in->op == NYIR_CALL) {
        for (size_t l = 0; l < local_n; ++l)
          cur[l] = -1;
      } else if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n) {
        cur[in->imm] = -1;
      } else if (in->op == NYIR_STORE_I64) {
        for (size_t l = 0; l < local_n; ++l)
          if (addr_taken[l])
            cur[l] = -1;
      } else if (in->op == NYIR_STORE_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n && in->a >= 0) {
        cur[in->imm] = in->a;
      } else if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < local_n && cur[in->imm] >= 0 &&
                 in->dst >= 0 && in->dst != cur[in->imm]) {
        nir_make_copy(in, cur[in->imm]);
        forwarded_load = true;
      }
    }
    for (size_t l = 0; l < local_n; ++l)
      exit_def[b * local_n + l] = cur[l];
  }

  free(exit_def);
  free(cur);
  free(rpo);
  free(local_phi_for_value);
  free(reachable);
  free(addr_taken);
  nyr_cfg_free(&cfg);
  if (needs_phi && !forwarded_load) {
    nyr_ir_func_free(f);
    *f = backup;
    return true;
  }
  nyr_ir_func_free(&backup);
  return true;
}
