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
  if (n == 0)
    return true;
  size_t bs_s[257];
  int64_t bl_s[256];
  size_t *bs = bs_s;
  int64_t *bl = bl_s;
  size_t blk_cap = 256;
  bool blk_heap = false;
  size_t blocks = 0;
  size_t label_count = 0;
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
    if (starts_block || label) {
      if (blocks == blk_cap) {
        size_t new_cap = 0;
        if (!ny_size_mul_ok(blk_cap, 2u, &new_cap) || new_cap > SIZE_MAX - 1u) {
          if (blk_heap) {
            free(bs);
            free(bl);
          }
          return false;
        }
        size_t *new_bs = ny_malloc_array(new_cap + 1u, sizeof(*new_bs));
        int64_t *new_bl = ny_malloc_array(new_cap, sizeof(*new_bl));
        if (!new_bs || !new_bl) {
          free(new_bs);
          free(new_bl);
          if (blk_heap) {
            free(bs);
            free(bl);
          }
          return false;
        }
        memcpy(new_bs, bs, blocks * sizeof(*new_bs));
        memcpy(new_bl, bl, blocks * sizeof(*new_bl));
        if (blk_heap) {
          free(bs);
          free(bl);
        }
        bs = new_bs;
        bl = new_bl;
        blk_cap = new_cap;
        blk_heap = true;
      }
      bs[blocks] = i;
      bl[blocks] = label ? inst->imm : -1;
      ++blocks;
    }
    starts_block =
        inst->op == NYIR_BR || inst->op == NYIR_BR_IF ||
        inst->op == NYIR_BR_INDIRECT || inst->op == NYIR_RET ||
        (inst->op == NYIR_INLINE_ASM &&
         (inst->imm == -14 || inst->imm == -82 || inst->imm == -83));
    if (inst->op == NYIR_BR_INDIRECT)
      has_indirect_branch = true;
    if (label) {
      ++label_count;
      if (inst->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)
        ++indirect_targets;
    }
  }
  if (blocks == 0) {
    if (blk_heap) {
      free(bs);
      free(bl);
    }
    return true;
  }
  bs[blocks] = n;
  if (blocks == 1 && !has_indirect_branch) {
    int64_t lbl = bl[0];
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
    if (blk_heap) {
      free(bs);
      free(bl);
    }
    return false;
  }
  nyr_label_map_t labels = {0};
  if (!cfg_label_map_init(&labels, bl, blocks)) {
    if (blk_heap) {
      free(bs);
      free(bl);
    }
    return false;
  }
  size_t b = 0;
  if (label_count > 0) {
    for (b = 0; b < blocks; ++b) {
      if (f->data[bs[b]].op == NYIR_LABEL &&
          !cfg_label_map_insert(&labels, bl[b], b)) {
        cfg_label_map_free(&labels);
        if (blk_heap) {
          free(bs);
          free(bl);
        }
        return false;
      }
    }
  }
  size_t successor_cap = 0;
  if (!ny_size_mul_ok(blocks, successor_stride, &successor_cap)) {
    cfg_label_map_free(&labels);
    if (blk_heap) {
      free(bs);
      free(bl);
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
      free(bl);
    }
    cfg_label_map_free(&labels);
    return false;
  }
  size_t indirect_targets_s[64];
  size_t *indirect_target_blocks = NULL;
  bool indirect_heap = false;
  size_t indirect_target_len = 0;
  bool indirect_target_missing = false;
  if (has_indirect_branch && indirect_targets > 0) {
    indirect_heap = indirect_targets > 64;
    indirect_target_blocks =
        indirect_heap
            ? ny_malloc_array(indirect_targets, sizeof(*indirect_target_blocks))
            : indirect_targets_s;
    if (!indirect_target_blocks) {
      if (succ_heap) {
        free(successors);
        free(successor_counts);
      }
      if (blk_heap) {
        free(bs);
        free(bl);
      }
      cfg_label_map_free(&labels);
      return false;
    }
    for (size_t target = 0; target < blocks; ++target) {
      const nyr_inst_t *label = &f->data[bs[target]];
      if (label->op != NYIR_LABEL ||
          !(label->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))
        continue;
      int to = cfg_label_map_find(&labels, label->imm);
      if (to < 0) {
        indirect_target_missing = true;
        break;
      }
      indirect_target_blocks[indirect_target_len++] = (size_t)to;
    }
  }
  size_t edge_count = 0;
  const nyr_inst_t *prev_term = NULL;
  for (b = 0; b < blocks; ++b) {
    size_t end = cfg_last_non_nop(f, bs[b], bs[b + 1]);
    const nyr_inst_t *term = end > bs[b] ? &f->data[end - 1] : NULL;
    if (term && term->op == NYIR_BR_INDIRECT) {
      /*
       * Successors are the label addresses that this function can produce.
       * A C computed goto to an address from another function is undefined.
       */
      if (indirect_target_missing) {
        if (indirect_heap)
          free(indirect_target_blocks);
        if (succ_heap) {
          free(successors);
          free(successor_counts);
        }
        if (blk_heap) {
          free(bs);
          free(bl);
        }
        cfg_label_map_free(&labels);
        return false;
      }
      for (size_t t = 0; t < indirect_target_len; ++t) {
        if (!cfg_add_successor(successors, successor_counts, successor_stride,
                               b, indirect_target_blocks[t])) {
          if (indirect_heap)
            free(indirect_target_blocks);
          if (succ_heap) {
            free(successors);
            free(successor_counts);
          }
          if (blk_heap) {
            free(bs);
            free(bl);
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
        if (indirect_heap)
          free(indirect_target_blocks);
        if (succ_heap) {
          free(successors);
          free(successor_counts);
        }
        if (blk_heap) {
          free(bs);
          free(bl);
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
      dead_nop_island =
          prev_term &&
          (prev_term->op == NYIR_BR || prev_term->op == NYIR_BR_INDIRECT ||
           prev_term->op == NYIR_RET ||
           (prev_term->op == NYIR_INLINE_ASM &&
            (prev_term->imm == -14 || prev_term->imm == -82 ||
             prev_term->imm == -83)));
    }
    if (!dead_nop_island &&
        (!term || (term->op != NYIR_BR && term->op != NYIR_BR_INDIRECT &&
                   term->op != NYIR_RET))) {
      if (b + 1 < blocks &&
          !cfg_add_successor(successors, successor_counts,
                             successor_stride, b, b + 1)) {
        if (indirect_heap)
          free(indirect_target_blocks);
        if (succ_heap) {
          free(successors);
          free(successor_counts);
        }
        if (blk_heap) {
          free(bs);
          free(bl);
        }
        cfg_label_map_free(&labels);
        return false;
      }
    }
    edge_count += successor_counts[b];
    prev_term = term;
  }
  if (indirect_heap)
    free(indirect_target_blocks);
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
      free(bl);
    }
    return false;
  }
  cfg->block_count = blocks;
  memcpy(cfg->block_start, bs, blocks * sizeof(*bs));
  memcpy(cfg->block_end, bs + 1, blocks * sizeof(*bs));
  memcpy(cfg->block_label, bl, blocks * sizeof(*bl));
  if (label_capacity)
    memcpy(cfg->label_slots, labels.slots,
           label_capacity * sizeof(*labels.slots));
  cfg_label_map_free(&labels);
  if (blk_heap) {
    free(bs);
    free(bl);
  }
  size_t *inst_block = cfg->inst_block;
  const size_t *block_start = cfg->block_start;
  const size_t *block_end = cfg->block_end;
  for (b = 0; b < blocks; ++b) {
    size_t start = block_start[b];
    size_t end = block_end[b];
    for (size_t i = start; i < end; ++i)
      inst_block[i] = b;
  }
  size_t *succ_offsets = cfg->succ_offsets;
  size_t *pred_offsets = cfg->pred_offsets;
  size_t *succ_blocks = cfg->succ_blocks;
  size_t *pred_blocks = cfg->pred_blocks;
  memset(pred_offsets, 0, (blocks + 1u) * sizeof(*pred_offsets));
  size_t running_succ = 0;
  succ_offsets[0] = 0;
  for (size_t from = 0; from < blocks; ++from) {
    size_t cnt = successor_counts[from];
    const size_t *row = &successors[from * successor_stride];
    for (size_t i = 0; i < cnt; ++i) {
      size_t to = row[i];
      succ_blocks[running_succ + i] = to;
      ++pred_offsets[to + 1];
    }
    running_succ += cnt;
    succ_offsets[from + 1] = running_succ;
  }
  if (succ_heap) {
    free(successors);
    free(successor_counts);
  }
  for (size_t block = 0; block < blocks; ++block)
    pred_offsets[block + 1] += pred_offsets[block];
  size_t pred_next_s[256];
  size_t *pred_next =
      blk_heap ? ny_malloc_array(blocks, sizeof(*pred_next)) : pred_next_s;
  if (!pred_next) {
    nyr_cfg_free(cfg);
    return false;
  }
  memcpy(pred_next, pred_offsets, blocks * sizeof(*pred_next));
  for (size_t from = 0; from < blocks; ++from) {
    size_t edge_end = succ_offsets[from + 1];
    for (size_t edge = succ_offsets[from]; edge < edge_end; ++edge)
      pred_blocks[pred_next[succ_blocks[edge]]++] = from;
  }
  if (blk_heap)
    free(pred_next);
  if (!need_dominance) {
    size_t reach_work_s[256];
    size_t *reach_work =
        blk_heap ? ny_malloc_array(blocks, sizeof(*reach_work)) : reach_work_s;
    if (!reach_work) {
      nyr_cfg_free(cfg);
      return false;
    }
    bool *reachable = cfg->reachable;
    size_t reach_len = 0;
    reachable[0] = true;
    reach_work[reach_len++] = 0;
    for (size_t i = 0; i < reach_len; ++i) {
      size_t from = reach_work[i];
      size_t edge_end = succ_offsets[from + 1];
      for (size_t edge = succ_offsets[from]; edge < edge_end; ++edge) {
        size_t to = succ_blocks[edge];
        if (!reachable[to]) {
          reachable[to] = true;
          reach_work[reach_len++] = to;
        }
      }
    }
    if (blk_heap)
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
  size_t *rpo_scratch = NULL;
  size_t *rpo_blocks = rpo_blocks_s;
  size_t *rpo_position = rpo_position_s;
  if (blk_heap) {
    size_t rpo_scratch_len = 0;
    if (!ny_size_mul_ok(blocks, 2u, &rpo_scratch_len)) {
      nyr_cfg_free(cfg);
      return false;
    }
    rpo_scratch = ny_malloc_array(rpo_scratch_len, sizeof(*rpo_scratch));
    if (!rpo_scratch) {
      nyr_cfg_free(cfg);
      return false;
    }
    rpo_blocks = rpo_scratch;
    rpo_position = rpo_scratch + blocks;
  }
  size_t rpo_len = 0;
  if (!nyr_cfg_reverse_postorder_into(cfg, rpo_blocks, &rpo_len,
                                      cfg->reachable)) {
    if (blk_heap)
      free(rpo_scratch);
    nyr_cfg_free(cfg);
    return false;
  }
  int *idom = cfg->idom;
  const bool *reachable = cfg->reachable;
  for (b = 0; b < blocks; ++b)
    idom[b] = -1;
  /*
   * The RPO walk also populated reachable.
   */
  for (size_t order = 0; order < rpo_len; ++order)
    rpo_position[rpo_blocks[order]] = order;
  idom[0] = 0;
  bool first_pass = true;
  bool changed;
  do {
    changed = false;
    bool saw_unprocessed_reachable_pred = false;
    for (size_t order = 1; order < rpo_len; ++order) {
      b = rpo_blocks[order];
      int dominator = -1;
      size_t edge_end = pred_offsets[b + 1];
      for (size_t edge = pred_offsets[b]; edge < edge_end; ++edge) {
        size_t p = pred_blocks[edge];
        if (idom[p] < 0) {
          if (first_pass && reachable[p])
            saw_unprocessed_reachable_pred = true;
          continue;
        }
        if (dominator < 0) {
          dominator = (int)p;
        } else {
          size_t left = (size_t)dominator, right = p;
          size_t left_pos = rpo_position[left];
          size_t right_pos = rpo_position[right];
          while (left_pos != right_pos) {
            while (left_pos > right_pos) {
              left = (size_t)idom[left];
              left_pos = rpo_position[left];
            }
            while (right_pos > left_pos) {
              right = (size_t)idom[right];
              right_pos = rpo_position[right];
            }
          }
          dominator = (int)left;
        }
        if (dominator == 0 && !first_pass)
          break;
      }
      if (idom[b] != dominator) {
        idom[b] = dominator;
        changed = true;
      }
    }
    if (first_pass) {
      first_pass = false;
      if (!saw_unprocessed_reachable_pred)
        break;
    }
  } while (changed);
  if (blk_heap)
    free(rpo_scratch);
  idom[0] = -1;

  int first_child_s[256], next_sib_s[256], stk_node_s[256], stk_child_s[256];
  int *dom_scratch = NULL;
  int *first_child = first_child_s;
  int *next_sib = next_sib_s;
  int *stk_node = stk_node_s;
  int *stk_child = stk_child_s;
  if (blk_heap) {
    size_t dom_scratch_len = 0;
    if (!ny_size_mul_ok(blocks, 4u, &dom_scratch_len)) {
      nyr_cfg_free(cfg);
      return false;
    }
    dom_scratch = ny_malloc_array(dom_scratch_len, sizeof(*dom_scratch));
    if (!dom_scratch) {
      nyr_cfg_free(cfg);
      return false;
    }
    first_child = dom_scratch;
    next_sib = dom_scratch + blocks;
    stk_node = dom_scratch + blocks * 2u;
    stk_child = dom_scratch + blocks * 3u;
  }
  for (b = 0; b < blocks; ++b)
    first_child[b] = -1;
  for (b = 1; b < blocks; ++b) {
    int p = idom[b];
    if (reachable[b] && p >= 0 && (size_t)p < blocks) {
      next_sib[b] = first_child[p];
      first_child[p] = (int)b;
    }
  }
  uint32_t *dom_tin = cfg->dom_tin;
  uint32_t *dom_tout = cfg->dom_tout;
  uint32_t timer = 0;
  size_t sp = 0;
  dom_tin[0] = ++timer;
  stk_node[sp] = 0;
  stk_child[sp] = first_child[0];
  ++sp;
  while (sp > 0) {
    int c = stk_child[sp - 1];
    if (c >= 0) {
      stk_child[sp - 1] = next_sib[c];
      dom_tin[c] = ++timer;
      stk_node[sp] = c;
      stk_child[sp] = first_child[c];
      ++sp;
    } else {
      dom_tout[stk_node[sp - 1]] = timer;
      --sp;
    }
  }
  if (blk_heap)
    free(dom_scratch);

  bool *backedge_edges = cfg->backedge_edges;
  for (size_t pred = 0; pred < blocks; ++pred) {
    size_t edge_end = succ_offsets[pred + 1];
    for (size_t edge = succ_offsets[pred]; edge < edge_end; ++edge)
      backedge_edges[edge] = nyr_cfg_dominates(cfg, succ_blocks[edge], pred);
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
   * Enabled by default (measured -1.41s on editor.ny cold AOT build).
   * NYTRIX_NO_CFG_CACHE=1 (or NYTRIX_CFG_CACHE=0) disables it for A/B.
   */
  const char *off = getenv("NYTRIX_NO_CFG_CACHE");
  const char *on = getenv("NYTRIX_CFG_CACHE");
  cfg_cache.enabled = !(off && *off && strcmp(off, "0") != 0) &&
                      !(on && strcmp(on, "0") == 0);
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

static const unsigned char k_cfg_key_kind[NYIR_OP_COUNT] = {
    [NYIR_NOP] = 1,
    [NYIR_LABEL] = 2,
    [NYIR_BR] = 4,
    [NYIR_BR_IF] = 5,
    [NYIR_BR_INDIRECT] = 6,
    [NYIR_RET] = 7,
    [NYIR_INLINE_ASM] = 8,
};

static inline unsigned char cfg_key_kind(const nyr_inst_t *in) {
  unsigned op = (unsigned)in->op;
  if (op >= (unsigned)NYIR_OP_COUNT)
    return 0;
  unsigned char k = k_cfg_key_kind[op];
  if (!k)
    return 0;
  if (k == 2)
    return (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN) ? 3 : 2;
  if (k == 8)
    return (in->imm == -14 || in->imm == -82 || in->imm == -83) ? 8 : 0;
  return k;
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
  if (!cfg_cache.enabled || !f || !cfg || f->len < 32 || f->len > 65536) {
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
  if (!dominance && cfg_cache_matches(&cfg_cache.entry[1], f) &&
      cfg_copy_eager(&cfg_cache.entry[1].graph, cfg)) {
    if (cfg_cache.profile)
      atomic_fetch_add_explicit(&cfg_hits, 1, memory_order_relaxed);
    return true;
  }
  if (cfg_cache.profile)
    atomic_fetch_add_explicit(&cfg_misses, 1, memory_order_relaxed);
  if (!nyr_cfg_build_impl(f, cfg, dominance))
    return false;
  if (cfg->block_count < 3)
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

bool nyr_prune_phis_with_cfg_changes(nyr_func_t *f, const nyr_cfg_t *borrowed,
                                     bool *changed) {
  if (changed)
    *changed = false;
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
      if (changed)
        *changed = true;
      continue;
    }
    if (out != phi->phi_incoming_len) {
      phi->phi_incoming_len = out;
      if (changed)
        *changed = true;
    }
  }
  if (!borrowed)
    nyr_cfg_free(&cfg);
  return true;
}

bool nyr_prune_phis_with_cfg(nyr_func_t *f, const nyr_cfg_t *borrowed) {
  return nyr_prune_phis_with_cfg_changes(f, borrowed, NULL);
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
     * Fill PHI operands on successors by scanning only actual PHIs at block head.
     */
    for (size_t edge = cfg->succ_offsets[b];
         edge < cfg->succ_offsets[b + 1] && ok; ++edge) {
      size_t s = cfg->succ_blocks[edge];
      size_t pi = cfg->block_start[s];
      if (pi < cfg->block_end[s] && f->data[pi].op == NYIR_LABEL)
        ++pi;
      for (; pi < cfg->block_end[s] && f->data[pi].op == NYIR_PHI; ++pi) {
        nyr_inst_t *phi = &f->data[pi];
        if (!(phi->flags & NYIR_INST_F_MEM2REG_PHI))
          continue;
        if (phi->imm < 0 || (size_t)phi->imm >= locals || !promote[phi->imm])
          continue;
        size_t l = (size_t)phi->imm;
        int zero_for_l =
            zero_for_local(types, l, zero_v, zero_f64_v, zero_f32_v);
        int val =
            stacks[l].len ? stacks[l].data[stacks[l].len - 1] : zero_for_l;
        if (!phi_set_incoming(phi, cfg->block_label[b], val)) {
          if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
            ny_dbg_heuristic_event(
                "MEM2REG_PHI",
                "rename failed: local=%zu pred_block=%zu pred_label=%lld "
                "successor_block=%zu phi_inst=%zu incoming=%zu",
                l, b, (long long)cfg->block_label[b], s, pi,
                phi->phi_incoming_len);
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

static int mem2reg_cmp_block_desc(const void *a, const void *b) {
  size_t x = *(const size_t *)a;
  size_t y = *(const size_t *)b;
  return (x < y) - (x > y);
}

static bool mem2reg_build_df_csr(const nyr_cfg_t *cfg, size_t **offsets_out,
                                 size_t **blocks_out) {
  const size_t n = cfg->block_count;
  *offsets_out = NULL;
  *blocks_out = NULL;
  if (!n)
    return true;
  size_t *counts = ny_calloc_array(n, sizeof(*counts));
  size_t *offsets = ny_calloc_array(n + 1u, sizeof(*offsets));
  uint32_t *mark = ny_calloc_array(n, sizeof(*mark));
  size_t *blocks = NULL;
  if (!counts || !offsets || !mark) {
    free(counts);
    free(offsets);
    free(mark);
    return false;
  }
  for (size_t b = 0; b < n; ++b) {
    size_t pred_count = cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
    if (pred_count < 2)
      continue;
    uint32_t stamp = (uint32_t)(b + 1u);
    for (size_t edge = cfg->pred_offsets[b]; edge < cfg->pred_offsets[b + 1];
         ++edge) {
      int runner = (int)cfg->pred_blocks[edge];
      while (runner >= 0 && runner != cfg->idom[b]) {
        size_t r = (size_t)runner;
        if (mark[r] != stamp) {
          mark[r] = stamp;
          ++counts[r];
        }
        runner = cfg->idom[runner];
      }
    }
  }
  size_t total = 0;
  for (size_t i = 0; i < n; ++i) {
    offsets[i] = total;
    if (counts[i] > SIZE_MAX - total) {
      free(counts);
      free(offsets);
      free(mark);
      return false;
    }
    total += counts[i];
  }
  offsets[n] = total;
  if (total) {
    blocks = ny_malloc_array(total, sizeof(*blocks));
    if (!blocks) {
      free(counts);
      free(offsets);
      free(mark);
      return false;
    }
    memcpy(counts, offsets, n * sizeof(*counts));
    memset(mark, 0, n * sizeof(*mark));
    for (size_t b = 0; b < n; ++b) {
      size_t pred_count = cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
      if (pred_count < 2)
        continue;
      uint32_t stamp = (uint32_t)(b + 1u);
      for (size_t edge = cfg->pred_offsets[b]; edge < cfg->pred_offsets[b + 1];
           ++edge) {
        int runner = (int)cfg->pred_blocks[edge];
        while (runner >= 0 && runner != cfg->idom[b]) {
          size_t r = (size_t)runner;
          if (mark[r] != stamp) {
            mark[r] = stamp;
            blocks[counts[r]++] = b;
          }
          runner = cfg->idom[runner];
        }
      }
    }
  }
  free(counts);
  free(mark);
  *offsets_out = offsets;
  *blocks_out = blocks;
  return true;
}

static bool mem2reg_place_phis(nyr_func_t *f, nyr_cfg_t *cfg,
                               bool *promote, size_t locals,
                               const nyr_type_map_t *types,
                               size_t *requested_promotions,
                               size_t *placed_count_out,
                               bool *any_multiblock_out) {
  const size_t n = cfg->block_count;
  if (placed_count_out)
    *placed_count_out = 0;
  if (any_multiblock_out)
    *any_multiblock_out = false;
  if (!n || !*requested_promotions)
    return true;
  size_t *heads = ny_calloc_array(locals, sizeof(*heads));
  size_t *phi_heads = ny_calloc_array(n, sizeof(*phi_heads));
  mem2reg_access_t *access = ny_calloc_array(f->len, sizeof(*access));
  uint32_t *gen_slab = NULL;
  if (n <= SIZE_MAX / 4u)
    gen_slab = ny_calloc_array(n * 4u, sizeof(*gen_slab));
  size_t *queue = ny_malloc_array(n, sizeof(*queue));
  size_t *def_blocks = ny_malloc_array(n, sizeof(*def_blocks));
  size_t *use_blocks = ny_malloc_array(n, sizeof(*use_blocks));
  size_t *placed_blocks = ny_malloc_array(n, sizeof(*placed_blocks));
  size_t *df_offsets = NULL;
  size_t *df_blocks = NULL;
  mem2reg_pending_phi_t *pending = NULL;
  size_t count = 0, cap = 0;
  bool df_ready = false;
  uint32_t gen = 0;
  bool ok = false;
  if (!heads || !phi_heads || !access || !gen_slab || !queue || !def_blocks ||
      !use_blocks || !placed_blocks)
    goto done;
  uint32_t *def_gen = gen_slab;
  uint32_t *use_gen = gen_slab + n;
  uint32_t *live_gen = gen_slab + n * 2u;
  uint32_t *placed_gen = gen_slab + n * 3u;
  /*
   * One-based list indices; zero is the empty-list sentinel. Reverse
   * construction preserves program order for upward-exposed uses and avoids
   * relying on cfg->inst_block after earlier in-place label splices.
   */
  for (size_t b = n; b-- > 0;) {
    size_t bstart = cfg->block_start[b];
    for (size_t i = cfg->block_end[b]; i-- > bstart;) {
      const nyr_inst_t *in = &f->data[i];
      if ((in->op != NYIR_LOAD_LOCAL && in->op != NYIR_STORE_LOCAL) ||
          in->imm < 0 || (size_t)in->imm >= locals || !promote[in->imm])
        continue;
      access[i] = (mem2reg_access_t){heads[in->imm], b,
                                     in->op == NYIR_STORE_LOCAL};
      heads[in->imm] = i + 1;
    }
  }
  for (size_t l = 0; l < locals; ++l) {
    if (!promote[l])
      continue;
    size_t first_at = heads[l];
    if (!first_at)
      continue;
    if (gen == UINT32_MAX) {
      memset(gen_slab, 0, n * 4u * sizeof(*gen_slab));
      gen = 0;
    }
    ++gen;
    size_t first_block = access[first_at - 1].block;
    bool multi_block = false;
    size_t def_len = 0, use_len = 0;
    for (size_t at = first_at; at; at = access[at - 1].next) {
      const mem2reg_access_t *a = &access[at - 1];
      size_t blk = a->block;
      if (blk != first_block)
        multi_block = true;
      if (a->store) {
        if (def_gen[blk] != gen) {
          def_gen[blk] = gen;
          def_blocks[def_len++] = blk;
        }
      } else if (def_gen[blk] != gen && use_gen[blk] != gen) {
        use_gen[blk] = gen;
        use_blocks[use_len++] = blk;
      }
    }
    if (!def_len || !use_len || !multi_block)
      continue;
    if (any_multiblock_out)
      *any_multiblock_out = true;
    if (!df_ready) {
      if (!mem2reg_build_df_csr(cfg, &df_offsets, &df_blocks))
        goto done;
      df_ready = true;
    }
    /*
     * Backward worklist for the least liveness solution. Each block enters
     * at most once; a local definition kills predecessor propagation.
     */
    size_t tail = 0;
    for (size_t ui = 0; ui < use_len; ++ui) {
      size_t b = use_blocks[ui];
      live_gen[b] = gen;
      queue[tail++] = b;
    }
    for (size_t q = 0; q < tail; ++q) {
      size_t b = queue[q];
      for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1]; ++e) {
        size_t pred = cfg->pred_blocks[e];
        if (def_gen[pred] != gen && live_gen[pred] != gen) {
          live_gen[pred] = gen;
          queue[tail++] = pred;
        }
      }
    }
    /*
     * Iterated dominance frontier over compact CSR adjacency, pruned by live-in.
     */
    tail = 0;
    for (size_t di = 0; di < def_len; ++di)
      queue[tail++] = def_blocks[di];
    size_t placed_len = 0;
    for (size_t q = 0; q < tail; ++q) {
      size_t x = queue[q];
      for (size_t fi = df_offsets[x]; fi < df_offsets[x + 1]; ++fi) {
        size_t y = df_blocks[fi];
        if (live_gen[y] != gen || placed_gen[y] == gen)
          continue;
        placed_gen[y] = gen;
        placed_blocks[placed_len++] = y;
        if (def_gen[y] != gen)
          queue[tail++] = y;
      }
    }
    if (!placed_len)
      continue;
    /*
     * Match the previous deterministic value allocation and PHI order.
     */
    if (placed_len <= 32) {
      for (size_t i = 1; i < placed_len; ++i) {
        size_t key = placed_blocks[i];
        size_t j = i;
        while (j > 0 && placed_blocks[j - 1] < key) {
          placed_blocks[j] = placed_blocks[j - 1];
          --j;
        }
        placed_blocks[j] = key;
      }
    } else {
      qsort(placed_blocks, placed_len, sizeof(*placed_blocks),
            mem2reg_cmp_block_desc);
    }
    for (size_t pi = 0; pi < placed_len; ++pi) {
      size_t b = placed_blocks[pi];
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
      size_t new_start = out;
      size_t at = cfg->block_start[b];
      if (at < cfg->block_end[b] && f->data[at].op == NYIR_LABEL)
        data[out++] = f->data[at++];
      for (size_t k = phi_heads[b]; k; k = pending[k - 1].next)
        data[out++] = pending[k - 1].inst;
      size_t len = cfg->block_end[b] - at;
      memcpy(data + out, f->data + at, len * sizeof(*data));
      out += len;
      cfg->block_start[b] = new_start;
      cfg->block_end[b] = out;
    }
    if (out != new_len) {
      free(data);
      goto done;
    }
    free(f->data);
    f->data = data;
    f->len = f->cap = new_len;
  }
  if (placed_count_out)
    *placed_count_out = count;
  ok = true;
done:
  if (!ok)
    for (size_t i = 0; i < count; ++i)
      free(pending[i].inst.phi_incoming);
  free(pending);
  free(df_blocks);
  free(df_offsets);
  free(placed_blocks);
  free(use_blocks);
  free(def_blocks);
  free(queue);
  free(gen_slab);
  free(access);
  free(phi_heads);
  free(heads);
  return ok;
}

static bool nyr_mem2reg_verify_enabled(void) {
  static _Atomic int force_verify = -1;
  int cached = force_verify;
  if (cached < 0) {
    const char *v = getenv("NYTRIX_VERIFY_MEM2REG");
    cached = (v && v[0] && v[0] != '0') ? 1 : 0;
    force_verify = cached;
  }
  return cached != 0;
}

bool nyr_mem2reg_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = true;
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
  if (!local_count) {
    if (any_change)
      *any_change = false;
    return true;
  }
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
  if (!has_candidate) {
    free(local_flags);
    if (any_change)
      *any_change = false;
    return true;
  }
  bool do_verify = nyr_mem2reg_verify_enabled();
  bool backup_valid = false;
  bool need_verify = do_verify;
  nyr_func_t backup = {0};
  size_t locals = local_count;
  nyr_type_map_t types = {0};
  nyr_cfg_t cfg = {0};
  bool *promote = NULL;
  nyr_inst_t *entry_inserts = NULL;
  size_t entry_insert_len = 0;
  size_t entry_insert_cap = 0;
  bool *param_seed_seen = NULL;
  nyr_inst_t *param_seeds = NULL;
  if (!nyr_type_map_init(&types, f, locals))
    goto oom;
  promote = ny_calloc_array(locals, sizeof(*promote));
  if (locals && !promote)
    goto oom;
  bool has_f64_promote = false;
  bool has_f32_promote = false;
  size_t requested_promotions = 0;
  /*
   * Every non-address-taken local belongs in SSA.  Loads without a prior
   * definition use the language's typed zero/parameter seed, and stores with
   * no reads disappear as dead definitions. Cytron PHI placement handles
   * joins and loop backedges without imposing a reducible-CFG restriction.
   *
   * A slot named by a DWARF variable keeps its memory form: promoting it to
   * SSA deletes the store the debugger reads, erasing the variable from the
   * object while its DIE still claims a location. Only --debug-locals opts
   * into this cost, and only for slots the frontend actually described.
   */
  for (size_t l = 0; l < locals; ++l) {
    unsigned char flags = local_flags[l];
    bool addr_taken = (flags & 1u) != 0;
    bool has_load = (flags & 2u) != 0;
    bool has_store = (flags & 4u) != 0;
    bool read_only_parameter = l < f->param_count && has_load && !has_store;
    if (!addr_taken && !read_only_parameter && (has_load || has_store) &&
        !nyr_ir_func_debug_slot(f, (int)l)) {
      promote[l] = true;
      requested_promotions++;
      if (types.local_f64 && types.local_f64[l])
        has_f64_promote = true;
      if (types.local_f32 && types.local_f32[l])
        has_f32_promote = true;
    }
  }
  if (has_f64_promote || has_f32_promote) {
    int nv = f->next_value > 0 ? f->next_value : 0;
    int *load_local_of = nv ? malloc((size_t)nv * sizeof(*load_local_of)) : NULL;
    if (nv && !load_local_of)
      goto oom;
    for (int v = 0; v < nv; ++v)
      load_local_of[v] = -1;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 &&
          (size_t)in->imm < locals && promote[in->imm] &&
          ((types.local_f64 && types.local_f64[in->imm]) ||
           (types.local_f32 && types.local_f32[in->imm])) &&
          in->dst >= 0 && in->dst < nv) {
        load_local_of[in->dst] = (int)in->imm;
      } else if (in->op == NYIR_STORE_LOCAL && in->imm >= 0 &&
                 (size_t)in->imm < locals && promote[in->imm] &&
                 ((types.local_f64 && types.local_f64[in->imm]) ||
                  (types.local_f32 && types.local_f32[in->imm])) &&
                 in->scalar_class != NYIR_SCALAR_F64 &&
                 in->scalar_class != NYIR_SCALAR_F32) {
        promote[in->imm] = false;
      }
    }
    bool prop_changed = true;
    for (int iter = 0; prop_changed && iter < 8; ++iter) {
      prop_changed = false;
      for (size_t i = 0; i < f->len; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->dst < 0 || in->dst >= nv || load_local_of[in->dst] >= 0)
          continue;
        int src_local = -1;
        if (in->op == NYIR_COPY && in->a >= 0 && in->a < nv) {
          src_local = load_local_of[in->a];
        } else if (in->op == NYIR_SELECT_I64) {
          if (in->b >= 0 && in->b < nv && load_local_of[in->b] >= 0)
            src_local = load_local_of[in->b];
          else if (in->c >= 0 && in->c < nv && load_local_of[in->c] >= 0)
            src_local = load_local_of[in->c];
        } else if (in->op == NYIR_PHI && in->phi_incoming) {
          for (size_t k = 0; k < in->phi_incoming_len; ++k) {
            int pv = in->phi_incoming[k].value;
            if (pv >= 0 && pv < nv && load_local_of[pv] >= 0) {
              src_local = load_local_of[pv];
              break;
            }
          }
        }
        if (src_local >= 0) {
          load_local_of[in->dst] = src_local;
          prop_changed = true;
        }
      }
    }
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_STORE_I64 && in->c >= 0 && in->c < nv &&
          load_local_of[in->c] >= 0 &&
          in->scalar_class != NYIR_SCALAR_F64 &&
          in->scalar_class != NYIR_SCALAR_F32) {
        promote[load_local_of[in->c]] = false;
      } else if (in->op == NYIR_STORE_LOCAL && in->a >= 0 && in->a < nv &&
                 load_local_of[in->a] >= 0 && in->imm >= 0 &&
                 (size_t)in->imm < locals &&
                 !(types.local_f64 && types.local_f64[in->imm]) &&
                 !(types.local_f32 && types.local_f32[in->imm])) {
        promote[load_local_of[in->a]] = false;
      } else if (in->op == NYIR_CALL) {
        int args[NYIR_CALL_MAX_ARGS];
        int argc = 0;
        if (nyr_call_args(in, nv, args, NYIR_CALL_MAX_ARGS, &argc, NULL, 0)) {
          for (int ai = 0; ai < argc; ++ai) {
            int v = args[ai];
            if (v < 0 || v >= nv || load_local_of[v] < 0)
              continue;
            nyr_scalar_class_t formal = nyr_call_arg_class_get(in, (size_t)ai);
            if (formal != NYIR_SCALAR_F64 && formal != NYIR_SCALAR_F32)
              promote[load_local_of[v]] = false;
          }
        }
      }
    }
    free(load_local_of);
    has_f64_promote = false;
    has_f32_promote = false;
    requested_promotions = 0;
    for (size_t l = 0; l < locals; ++l) {
      if (!promote[l])
        continue;
      requested_promotions++;
      if (types.local_f64 && types.local_f64[l])
        has_f64_promote = true;
      if (types.local_f32 && types.local_f32[l])
        has_f32_promote = true;
    }
  }
  need_verify = do_verify;
  if (need_verify) {
    if (!nyr_ir_func_clone(f, &backup))
      goto oom;
    backup_valid = true;
  }
  /*
   * Give entry a concrete predecessor label for phi metadata.
   */
  if (f->len && f->data[0].op != NYIR_LABEL) {
    nyr_inst_t label = {
        .op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .imm = next_label(f)};
    if (!insert_inst(f, 0, label))
      goto oom;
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
      int64_t pre_lbl = next_label(f);
      nyr_inst_t label = {
          .op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .imm = pre_lbl};
      nyr_inst_t branch = {
          .op = NYIR_BR, .dst = -1, .a = -1, .b = -1, .imm = entry_label};
      if (!insert_inst(f, 0, label) || !insert_inst(f, 1, branch))
        goto oom;
    }
  }
  /*
   * Collect all entry-block constant/parameter seeds before building the CFG
   * once. This avoids repeated O(N) entry shifts and extra CFG rebuilds.
   */
  entry_insert_cap = (size_t)3 + f->param_count;
  entry_inserts = ny_malloc_array(entry_insert_cap, sizeof(*entry_inserts));
  if (!entry_inserts)
    goto oom;
  int zero_v = entry_zero_value(f, NYIR_CONST_I64);
  if (zero_v < 0) {
    zero_v = f->next_value++;
    entry_inserts[entry_insert_len++] = (nyr_inst_t){
        .op = NYIR_CONST_I64, .dst = zero_v, .a = -1, .b = -1, .imm = 0};
  }
  int zero_f64_v = -1;
  if (has_f64_promote) {
    zero_f64_v = entry_zero_value(f, NYIR_CONST_F64);
    if (zero_f64_v < 0) {
      zero_f64_v = f->next_value++;
      entry_inserts[entry_insert_len++] = (nyr_inst_t){
          .op = NYIR_CONST_F64, .dst = zero_f64_v, .a = -1, .b = -1, .imm = 0};
    }
  }
  int zero_f32_v = -1;
  if (has_f32_promote) {
    zero_f32_v = entry_zero_value(f, NYIR_CONST_F32);
    if (zero_f32_v < 0) {
      zero_f32_v = f->next_value++;
      entry_inserts[entry_insert_len++] = (nyr_inst_t){
          .op = NYIR_CONST_F32, .dst = zero_f32_v, .a = -1, .b = -1, .imm = 0};
    }
  }
  size_t seed_param_count =
      f->param_count < locals ? f->param_count : locals;
  if (seed_param_count) {
    param_seed_seen = ny_calloc_array(seed_param_count, sizeof(*param_seed_seen));
    param_seeds = ny_calloc_array(seed_param_count, sizeof(*param_seeds));
    if (!param_seed_seen || !param_seeds)
      goto oom;
    size_t remaining = 0;
    for (size_t local = 0; local < seed_param_count; ++local) {
      unsigned char flags = local_flags[local];
      if (!(flags & 1u) && (flags & 2u) && (flags & 4u))
        ++remaining;
    }
    for (size_t i = 0; remaining && i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_LOAD_LOCAL || in->imm < 0 ||
          (size_t)in->imm >= seed_param_count)
        continue;
      size_t local = (size_t)in->imm;
      unsigned char flags = local_flags[local];
      if (param_seed_seen[local] || (flags & 1u) || !(flags & 2u) ||
          !(flags & 4u))
        continue;
      param_seed_seen[local] = true;
      param_seeds[local] = *in;
      --remaining;
    }
    /*
     * Insert in reverse order to match sequential prepend at entry_at.
     */
    for (size_t local = seed_param_count; local-- > 0;) {
      if (!param_seed_seen[local])
        continue;
      nyr_inst_t seed = param_seeds[local];
      seed.dst = f->next_value++;
      entry_inserts[entry_insert_len++] = seed;
    }
    free(param_seed_seen);
    free(param_seeds);
    param_seed_seen = NULL;
    param_seeds = NULL;
  }
  free(local_flags);
  local_flags = NULL;
  if (entry_insert_len) {
    if (entry_insert_len > SIZE_MAX - f->len)
      goto oom;
    size_t entry_at = (f->len && f->data[0].op == NYIR_LABEL) ? 1 : 0;
    size_t new_len = f->len + entry_insert_len;
    if (new_len > f->cap) {
      size_t cap = f->cap ? f->cap : 32;
      while (cap < new_len) {
        if (cap > SIZE_MAX / 2u) {
          cap = new_len;
          break;
        }
        cap *= 2u;
      }
      nyr_inst_t *grown = ny_realloc_array(f->data, cap, sizeof(*grown));
      if (!grown)
        goto oom;
      f->data = grown;
      f->cap = cap;
    }
    memmove(&f->data[entry_at + entry_insert_len], &f->data[entry_at],
            (f->len - entry_at) * sizeof(*f->data));
    memcpy(&f->data[entry_at], entry_inserts,
           entry_insert_len * sizeof(*f->data));
    f->len = new_len;
  }
  free(entry_inserts);
  entry_inserts = NULL;
  if (!nyr_cfg_build(f, &cfg))
    goto oom;
  /*
   * Every block that can feed a PHI needs a stable label.  Loop bodies and
   * other fall-through regions may be CFG blocks without a LABEL in the
   * instruction stream; assign fresh labels in one pass before PHI placement.
   */
  size_t missing_labels = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_label[b] < 0)
      ++missing_labels;
  if (missing_labels) {
    if (missing_labels > SIZE_MAX - f->len)
      goto oom;
    int64_t fresh_label = next_label(f);
    size_t new_len = f->len + missing_labels;
    nyr_inst_t *data = ny_calloc_array(new_len, sizeof(*data));
    if (!data)
      goto oom;
    size_t out = 0;
    for (size_t b = 0; b < cfg.block_count; ++b) {
      size_t new_start = out;
      if (cfg.block_label[b] < 0) {
        int64_t lbl = fresh_label++;
        data[out++] = (nyr_inst_t){.op = NYIR_LABEL,
                                   .dst = -1,
                                   .a = -1,
                                   .b = -1,
                                   .imm = lbl};
        cfg.block_label[b] = lbl;
      }
      size_t start = cfg.block_start[b];
      size_t len = cfg.block_end[b] - start;
      if (len) {
        memcpy(data + out, f->data + start, len * sizeof(*data));
        out += len;
      }
      cfg.block_start[b] = new_start;
      cfg.block_end[b] = out;
    }
    if (out != new_len) {
      free(data);
      goto oom;
    }
    free(f->data);
    f->data = data;
    f->len = f->cap = new_len;
    cfg.label_capacity = 0;
  }
  size_t placed_phis = 0;
  bool any_multiblock = false;
  if (!mem2reg_place_phis(f, &cfg, promote, locals, &types,
                          &requested_promotions, &placed_phis, &any_multiblock))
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
    for (size_t b = 0; b < cfg.block_count; ++b) {
      if (cfg.reachable[b])
        continue;
      for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
        nyr_inst_t *in = &f->data[i];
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
    }
  if (ok)
    for (size_t i = 0; i < f->len; ++i)
      f->data[i].flags &= ~NYIR_INST_F_MEM2REG_PHI;
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) && requested_promotions)
    ny_dbg_heuristic_event("MEM2REG",
                           "attempt locals=%zu promoted=%zu rename=%s", locals,
                           requested_promotions, ok ? "ok" : "failed");
  free(promote);
  nyr_type_map_free(&types);
  nyr_cfg_free(&cfg);
  if (ok) {
    nyr_refresh_metadata(f);
    if (!need_verify)
      return true;
    if (placed_phis == 0 && !any_multiblock) {
      if (backup_valid)
        nyr_ir_func_free(&backup);
      return true;
    }
    char verify_err[256] = {0};
    if (nyr_ir_verify(f, verify_err, sizeof(verify_err))) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) && requested_promotions)
        ny_dbg_heuristic_event("MEM2REG", "committed promoted=%zu",
                               requested_promotions);
      if (backup_valid)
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
    if (backup_valid) {
      nyr_ir_func_free(f);
      *f = backup;
    }
    return true;
  }
  if (backup_valid) {
    nyr_ir_func_free(f);
    *f = backup;
  }
  return true;
oom:
  free(local_flags);
  free(param_seed_seen);
  free(param_seeds);
  free(entry_inserts);
  free(promote);
  nyr_type_map_free(&types);
  nyr_cfg_free(&cfg);
  if (backup_valid) {
    nyr_ir_func_free(f);
    *f = backup;
  }
  return false;
}

bool nyr_mem2reg(nyr_func_t *f) {
  bool changed = false;
  return nyr_mem2reg_with_changes(f, &changed);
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

bool nyr_memory_ssa_forward_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = true;
  if (!f || f->len == 0) {
    if (any_change)
      *any_change = false;
    return true;
  }
  size_t local_n = nyr_max_local(f);
  if (!local_n) {
    if (any_change)
      *any_change = false;
    return true;
  }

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
    if (any_change)
      *any_change = false;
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
   *
   * A slot written with values of different machine classes (the `str` or
   * `f64` arm of `cond ? buf : out` feeding an `any` argument) must stay in
   * memory: a PHI joining them hands the backend one register class for
   * both, and the str arm was then passed in xmm0 (gui drag fields
   * crashed in rt_cstr_len).
   */
  size_t class_n = f->next_value > 0 ? (size_t)f->next_value : 0;
  unsigned char *value_class = class_n ? calloc(class_n, 1) : NULL;
  for (size_t i = 0; value_class && i < f->len; ++i) {
    int d = f->data[i].dst;
    if (d >= 0 && (size_t)d < class_n)
      value_class[d] = (unsigned char)f->data[i].scalar_class;
  }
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
      if (all_def && disagree && value_class) {
        unsigned char seen = 0;
        for (size_t e = cfg.pred_offsets[bi]; e < cfg.pred_offsets[bi + 1];
             ++e) {
          size_t pred = cfg.pred_blocks[e];
          int v = reachable[pred] ? exit_def[pred * local_n + l] : -1;
          unsigned char c =
              v >= 0 && (size_t)v < class_n ? value_class[v] : 0;
          if (!c)
            continue;
          if (seen && c != seen) {
            all_def = false;
            break;
          }
          seen = c;
        }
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
        free(value_class);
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
        free(value_class);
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
        free(value_class);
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

  free(value_class);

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
    if (any_change)
      *any_change = false;
    return true;
  }
  nyr_ir_func_free(&backup);
  if (any_change)
    *any_change = forwarded_load || needs_phi;
  return true;
}

bool nyr_memory_ssa_forward(nyr_func_t *f) {
  bool changed = false;
  return nyr_memory_ssa_forward_with_changes(f, &changed);
}
