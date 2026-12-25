/*
 * Vector register tiling for 2-level reduction nests:
 *
 *   for (k = k0; k < K; k += ks) {          // H_out
 *     a_0..a_{S-1} = ...;                    // B_pre (broadcasts / B rows)
 *     for (c = c0; c < C_lim; c += 4)        // H_in -> B_in
 *       C[r + c : +4] += sum_s(a_s * B_s[c : +4]);
 *   }
 *
 * Keeps C[r + c : +4] in vector accumulators across all k iterations, tiling c
 * outside k by T = 4 vectors (or 2 when (C_lim - c0) % 16 != 0) and sinking
 * single-stage broadcasts/loads inside B_k right before the stage that uses
 * them. Peak live vector pressure in the hot k body is T + 2 <= 6 YMM regs,
 * avoiding repeated C load+store forwarding stalls without changing IEEE-754
 * evaluation order.
 *
 * Each rewrite operates on a cloned nyr_func_t and commits only if nyr_ir_verify
 * passes. NYTRIX_NO_VEC_REG_TILE=1 disables it; NYTRIX_TRACE_VEC_REG_TILE=1
 * traces matched/rejected nests.
 */
#include "code/backend/passes/util.h"
#include "code/backend/passes/verify/loop.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
  VRT_MAX_STAGES = 16,
  VRT_MAX_DONE = 64,
  VRT_MAX_TILE = 4,
};

typedef nyr_inst_buf_t vrt_buf_t;

static bool vrt_push(vrt_buf_t *b, nyr_inst_t in) {
  if (b->len == b->cap) {
    size_t nc = b->cap ? b->cap * 2 : 32;
    nyr_inst_t *nd = realloc(b->data, nc * sizeof(*nd));
    if (!nd) {
      nyr_inst_discard(&in);
      return false;
    }
    b->data = nd;
    b->cap = nc;
  }
  b->data[b->len++] = in;
  return true;
}

static nyr_inst_t vrt_make(nyr_op_t op, int dst, int a, int b, int64_t imm,
                           nyr_scalar_class_t cls) {
  nyr_inst_t in = {0};
  in.op = op;
  in.dst = dst;
  in.a = a;
  in.b = b;
  in.c = in.d = in.e = in.f = -1;
  in.imm = imm;
  in.cmp = NYIR_CMP_EQ;
  in.scalar_class = cls;
  in.effects = nyr_inst_effects(&in);
  return in;
}

static nyr_inst_t vrt_cmp(int dst, nyr_cmp_t cmp, int a, int b) {
  nyr_inst_t in = vrt_make(NYIR_CMP_I64, dst, a, b, 0, NYIR_SCALAR_I64_RAW);
  in.cmp = cmp;
  in.effects = nyr_inst_effects(&in);
  return in;
}

static bool vrt_push_phi2(vrt_buf_t *buf, int dst, int64_t l0, int v0,
                          int64_t l1, int v1, nyr_scalar_class_t cls,
                          size_t *out_idx) {
  nyr_inst_t phi = vrt_make(NYIR_PHI, dst, -1, -1, 0, cls);
  phi.phi_incoming = calloc(2, sizeof(*phi.phi_incoming));
  if (!phi.phi_incoming)
    return false;
  phi.phi_incoming_len = 2;
  phi.phi_incoming[0] =
      (nyr_phi_incoming_t){.predecessor_label = l0, .value = v0};
  phi.phi_incoming[1] =
      (nyr_phi_incoming_t){.predecessor_label = l1, .value = v1};
  phi.effects = nyr_inst_effects(&phi);
  if (out_idx)
    *out_idx = buf->len;
  return vrt_push(buf, phi);
}

static bool vrt_clone_inst(const nyr_inst_t *src, nyr_inst_t *dst) {
  *dst = *src;
  dst->extra_args = NULL;
  dst->arg_sizes = NULL;
  dst->phi_incoming = NULL;
  nyr_clear_derived_facts(dst);
  if (src->extra_args_len || src->arg_sizes)
    return false;
  if (src->phi_incoming_len) {
    dst->phi_incoming =
        malloc(src->phi_incoming_len * sizeof(*dst->phi_incoming));
    if (!dst->phi_incoming)
      return false;
    memcpy(dst->phi_incoming, src->phi_incoming,
           src->phi_incoming_len * sizeof(*dst->phi_incoming));
  }
  return true;
}

static size_t vrt_pred_count(const nyr_cfg_t *cfg, size_t b) {
  return cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
}

static size_t vrt_succ_count(const nyr_cfg_t *cfg, size_t b) {
  return cfg->succ_offsets[b + 1] - cfg->succ_offsets[b];
}

static const nyr_inst_t *vrt_last_non_nop(const nyr_func_t *f,
                                          const nyr_cfg_t *cfg, size_t blk,
                                          size_t *out_pc) {
  size_t end = nyr_block_last_non_nop(f, cfg, blk);
  if (end <= cfg->block_start[blk])
    return NULL;
  if (out_pc)
    *out_pc = end - 1;
  return &f->data[end - 1];
}

static bool vrt_split_cond_header(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    size_t hdr, int *out_cond,
                                    size_t *out_t_blk, size_t *out_f_exit_blk,
                                    size_t *out_f_target_blk,
                                    int64_t *out_f_target_label,
                                    size_t *out_brif_pc) {
  if (vrt_succ_count(cfg, hdr) != 2)
    return false;
  size_t end = nyr_block_last_non_nop(f, cfg, hdr);
  if (end <= cfg->block_start[hdr])
    return false;
  size_t i_last = end - 1;
  if (f->data[i_last].op == NYIR_BR_IF) {
    const nyr_inst_t *brif = &f->data[i_last];
    size_t t_blk = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, brif->imm, &t_blk))
      return false;
    size_t s0 = cfg->succ_blocks[cfg->succ_offsets[hdr]];
    size_t s1 = cfg->succ_blocks[cfg->succ_offsets[hdr] + 1];
    size_t fall_blk = (s0 == t_blk) ? s1 : s0;
    bool is_trampoline = (fall_blk == hdr + 1 && fall_blk != t_blk &&
                          vrt_pred_count(cfg, fall_blk) == 1 &&
                          vrt_succ_count(cfg, fall_blk) == 1 &&
                          cfg->block_label[fall_blk] < 0);
    if (is_trampoline) {
      const nyr_inst_t *f_br = NULL;
      for (size_t i = cfg->block_start[fall_blk]; i < cfg->block_end[fall_blk];
           ++i) {
        if (f->data[i].op == NYIR_NOP)
          continue;
        if (f->data[i].op == NYIR_BR && !f_br) {
          f_br = &f->data[i];
          continue;
        }
        is_trampoline = false;
        break;
      }
      if (is_trampoline && f_br) {
        *out_cond = brif->a;
        *out_t_blk = t_blk;
        *out_f_exit_blk = fall_blk;
        *out_f_target_blk = cfg->succ_blocks[cfg->succ_offsets[fall_blk]];
        *out_f_target_label = f_br->imm;
        *out_brif_pc = i_last;
        return true;
      }
    }
    if (cfg->block_label[fall_blk] < 0)
      return false;
    *out_cond = brif->a;
    *out_t_blk = t_blk;
    *out_f_exit_blk = SIZE_MAX;
    *out_f_target_blk = fall_blk;
    *out_f_target_label = cfg->block_label[fall_blk];
    *out_brif_pc = i_last;
    return true;
  }
  if (f->data[i_last].op == NYIR_BR && end >= cfg->block_start[hdr] + 2) {
    size_t i_brif = i_last - 1;
    while (i_brif > cfg->block_start[hdr] && f->data[i_brif].op == NYIR_NOP)
      --i_brif;
    const nyr_inst_t *brif = &f->data[i_brif];
    if (brif->op != NYIR_BR_IF)
      return false;
    size_t t_blk = SIZE_MAX, f_blk = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, brif->imm, &t_blk) ||
        !nyr_cfg_block_for_label(cfg, f->data[i_last].imm, &f_blk))
      return false;
    *out_cond = brif->a;
    *out_t_blk = t_blk;
    *out_f_exit_blk = SIZE_MAX;
    *out_f_target_blk = f_blk;
    *out_f_target_label = f->data[i_last].imm;
    *out_brif_pc = i_brif;
    return true;
  }
  return false;
}

static bool vrt_inst_reads_val(const nyr_inst_t *in, int val) {
  if (!in || val < 0)
    return false;
  if (in->a == val || in->b == val || in->c == val || in->d == val ||
      in->e == val || in->f == val)
    return true;
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    if (in->phi_incoming[k].value == val)
      return true;
  for (size_t k = 0; k < in->extra_args_len; ++k)
    if (in->extra_args[k] == val)
      return true;
  return false;
}

static void vrt_remap_inst_uses(nyr_inst_t *in, const int *map, int cap) {
#define VRT_MAP_OP(fld)                                                        \
  do {                                                                         \
    if ((fld) >= 0 && (fld) < cap && map[(fld)] >= 0)                          \
      (fld) = map[(fld)];                                                      \
  } while (0)
  VRT_MAP_OP(in->a);
  VRT_MAP_OP(in->b);
  VRT_MAP_OP(in->c);
  VRT_MAP_OP(in->d);
  VRT_MAP_OP(in->e);
  VRT_MAP_OP(in->f);
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    VRT_MAP_OP(in->phi_incoming[k].value);
  for (size_t k = 0; k < in->extra_args_len; ++k)
    VRT_MAP_OP(in->extra_args[k]);
#undef VRT_MAP_OP
}

static bool vrt_is_pure_inv_op(nyr_op_t op) {
  switch (op) {
  case NYIR_CONST_I64:
  case NYIR_CONST_F64:
  case NYIR_CONST_F32:
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
    return true;
  default:
    return false;
  }
}

static bool vrt_is_O_invariant(const nyr_func_t *f, const int *defs,
                               const nyr_cfg_t *cfg, const bool *in_O, int val,
                               unsigned depth) {
  if (val < 0 || val >= f->next_value || depth > 16)
    return false;
  int di = defs[val];
  if (di < 0)
    return true;
  size_t blk = cfg->inst_block[(size_t)di];
  if (!in_O[blk])
    return true;
  const nyr_inst_t *in = &f->data[(size_t)di];
  if (!vrt_is_pure_inv_op(in->op))
    return false;
  if (in->op == NYIR_CONST_I64 || in->op == NYIR_CONST_F64 ||
      in->op == NYIR_CONST_F32)
    return true;
  if (in->a >= 0 && !vrt_is_O_invariant(f, defs, cfg, in_O, in->a, depth + 1))
    return false;
  if (in->b >= 0 && !vrt_is_O_invariant(f, defs, cfg, in_O, in->b, depth + 1))
    return false;
  return true;
}

static bool vrt_same_inv_expr(const nyr_func_t *f, const int *defs, int a, int b,
                              unsigned depth) {
  a = nyr_strip_copy_chain(f, defs, a, 16);
  b = nyr_strip_copy_chain(f, defs, b, 16);
  if (a == b)
    return a >= 0;
  if (a < 0 || b < 0 || a >= f->next_value || b >= f->next_value || depth > 12)
    return false;
  int da = defs[a], db = defs[b];
  if (da < 0 || db < 0)
    return false;
  const nyr_inst_t *ia = &f->data[(size_t)da];
  const nyr_inst_t *ib = &f->data[(size_t)db];
  if (ia->op != ib->op || !vrt_is_pure_inv_op(ia->op))
    return false;
  if (ia->op == NYIR_CONST_I64)
    return ia->imm == ib->imm;
  if (ia->op == NYIR_CONST_F64 || ia->op == NYIR_CONST_F32)
    return ia->imm == ib->imm;
  if (vrt_same_inv_expr(f, defs, ia->a, ib->a, depth + 1) &&
      ((ia->b < 0 && ib->b < 0) ||
       vrt_same_inv_expr(f, defs, ia->b, ib->b, depth + 1)))
    return true;
  if ((ia->op == NYIR_ADD_I64 || ia->op == NYIR_MUL_I64) &&
      vrt_same_inv_expr(f, defs, ia->a, ib->b, depth + 1) &&
      vrt_same_inv_expr(f, defs, ia->b, ib->a, depth + 1))
    return true;
  return false;
}

static bool vrt_depends_on(const nyr_func_t *f, const int *defs,
                           const nyr_cfg_t *cfg, const bool *in_O, int val,
                           int target, unsigned depth) {
  if (val < 0 || val >= f->next_value || depth > 24)
    return false;
  if (val == target)
    return true;
  int di = defs[val];
  if (di < 0 || !in_O[cfg->inst_block[(size_t)di]])
    return false;
  const nyr_inst_t *in = &f->data[(size_t)di];
  if (in->op == NYIR_PHI)
    return false;
  if (vrt_depends_on(f, defs, cfg, in_O, in->a, target, depth + 1))
    return true;
  if (vrt_depends_on(f, defs, cfg, in_O, in->b, target, depth + 1))
    return true;
  if (vrt_depends_on(f, defs, cfg, in_O, in->c, target, depth + 1))
    return true;
  return false;
}

static bool vrt_is_iv_shl3(const nyr_func_t *f, const int *defs, int val,
                           int iv_c) {
  int v = nyr_strip_copy_chain(f, defs, val, 16);
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  int64_t sh = 0;
  return in->op == NYIR_SHL_I64 &&
         nyr_strip_copy_chain(f, defs, in->a, 16) == iv_c &&
         nyr_const_i64(f, defs, in->b, &sh) && sh == 3;
}

static bool vrt_extract_vec_addr(const nyr_func_t *f, const int *defs,
                                 const nyr_cfg_t *cfg, const bool *in_O,
                                 int addr_val, int iv_c, int c_ptr_phi,
                                 int c_ptr_init, int *out_base, int *out_off) {
  if (out_off)
    *out_off = -1;
  int v = nyr_strip_copy_chain(f, defs, addr_val, 16);
  if (c_ptr_phi >= 0 && v == c_ptr_phi) {
    *out_base = c_ptr_init;
    return true;
  }
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  if (in->op != NYIR_ADD_I64)
    return false;
  int cand_base = -1;
  if (vrt_is_iv_shl3(f, defs, in->b, iv_c))
    cand_base = in->a;
  else if (vrt_is_iv_shl3(f, defs, in->a, iv_c))
    cand_base = in->b;
  else if (out_off) {
    /*
     * Also allow (base + (iv << 3)) + inv_off (e.g. unrolled B rows).
     */
    for (int side = 0; side < 2; ++side) {
      int sub = nyr_strip_copy_chain(f, defs, side ? in->b : in->a, 16);
      int off = side ? in->a : in->b;
      if (sub < 0 || sub >= f->next_value || defs[sub] < 0)
        continue;
      if (vrt_depends_on(f, defs, cfg, in_O, off, iv_c, 0))
        continue;
      const nyr_inst_t *sin = &f->data[(size_t)defs[sub]];
      if (sin->op != NYIR_ADD_I64)
        continue;
      int sb = -1;
      if (vrt_is_iv_shl3(f, defs, sin->b, iv_c))
        sb = sin->a;
      else if (vrt_is_iv_shl3(f, defs, sin->a, iv_c))
        sb = sin->b;
      else
        continue;
      if (vrt_depends_on(f, defs, cfg, in_O, sb, iv_c, 0))
        continue;
      *out_base = sb;
      *out_off = off;
      return true;
    }
    return false;
  } else
    return false;
  if (vrt_depends_on(f, defs, cfg, in_O, cand_base, iv_c, 0))
    return false;
  *out_base = cand_base;
  return true;
}

static bool vrt_bpre_op_allowed(nyr_op_t op) {
  switch (op) {
  case NYIR_LABEL:
  case NYIR_NOP:
  case NYIR_BR:
  case NYIR_CONST_I64:
  case NYIR_CONST_F64:
  case NYIR_CONST_F32:
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_LOAD_I64:
  case NYIR_VEC4_SET1_F64:
    return true;
  default:
    return false;
  }
}

static bool vrt_bin_op_allowed(nyr_op_t op) {
  switch (op) {
  case NYIR_LABEL:
  case NYIR_NOP:
  case NYIR_BR:
  case NYIR_CONST_I64:
  case NYIR_CONST_F64:
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
  case NYIR_VEC4_LOAD_F64:
  case NYIR_VEC4_STORE_F64:
  case NYIR_VEC4_ADD_F64:
  case NYIR_VEC4_SUB_F64:
  case NYIR_VEC4_MUL_F64:
  case NYIR_VEC4_DIV_F64:
  case NYIR_VEC4_FMA_F64:
    return true;
  default:
    return false;
  }
}

static bool vrt_lout_op_allowed(nyr_op_t op) {
  switch (op) {
  case NYIR_LABEL:
  case NYIR_NOP:
  case NYIR_BR:
  case NYIR_CONST_I64:
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
    return true;
  default:
    return false;
  }
}

typedef struct {
  nyr_func_t *f;
  const nyr_cfg_t *cfg;
  const int *defs;
  const bool *in_O;
  size_t orig_cap;
  int iv_c;
  int c_ptr_phi;
  int c_ptr_init;
  int c_byte_off;
  int *bk_map;
  int *p_tile_map;
} vrt_emit_t;

static int vrt_emit_inv_slice(vrt_emit_t *ctx, vrt_buf_t *dst_buf, int *vmap,
                              size_t restrict_blk0, size_t restrict_blk1,
                              int val, int c_load_val, unsigned depth) {
  if (val < 0 || (size_t)val >= ctx->orig_cap)
    return val;
  if (vmap[val] >= 0)
    return vmap[val];
  if (depth > 32)
    return -1;
  int di = ctx->defs[val];
  if (di < 0)
    return val;
  size_t blk = ctx->cfg->inst_block[(size_t)di];
  if (!ctx->in_O[blk])
    return val;
  if (blk != restrict_blk0 && blk != restrict_blk1)
    return -1;
  const nyr_inst_t *orig = &ctx->f->data[(size_t)di];
  if (orig->op == NYIR_PHI || orig->op == NYIR_VEC4_LOAD_F64 ||
      val == c_load_val)
    return -1;
  int na = orig->a >= 0
               ? vrt_emit_inv_slice(ctx, dst_buf, vmap, restrict_blk0,
                                    restrict_blk1, orig->a, c_load_val,
                                    depth + 1)
               : -1;
  if (orig->a >= 0 && na < 0)
    return -1;
  int nb = orig->b >= 0
               ? vrt_emit_inv_slice(ctx, dst_buf, vmap, restrict_blk0,
                                    restrict_blk1, orig->b, c_load_val,
                                    depth + 1)
               : -1;
  if (orig->b >= 0 && nb < 0)
    return -1;
  int nc = orig->c >= 0
               ? vrt_emit_inv_slice(ctx, dst_buf, vmap, restrict_blk0,
                                    restrict_blk1, orig->c, c_load_val,
                                    depth + 1)
               : -1;
  if (orig->c >= 0 && nc < 0)
    return -1;
  nyr_inst_t c;
  if (!vrt_clone_inst(orig, &c))
    return -1;
  int ndst = ctx->f->next_value++;
  c.dst = ndst;
  /*
   * Keep the ephemeral lane-dependent operand (e.g., B vector load) in src0
   * for commutative vector multiply/add so linear-scan regalloc coalesces it
   * into dst immediately instead of holding an extra live broadcast register.
   */
  if ((orig->op == NYIR_VEC4_MUL_F64 || orig->op == NYIR_VEC4_ADD_F64) &&
      na >= 0 && nb >= 0 &&
      !vrt_depends_on(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, orig->a,
                      ctx->iv_c, 0) &&
      vrt_depends_on(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, orig->b,
                     ctx->iv_c, 0)) {
    c.a = nb;
    c.b = na;
  } else {
    c.a = na;
    c.b = nb;
  }
  c.c = nc;
  if (!vrt_push(dst_buf, c))
    return -1;
  vmap[val] = ndst;
  return ndst;
}

typedef struct {
  int b_orig_base;
  int row_c_ptr;
} vrt_row_ptr_t;

static int vrt_prepare_stage_loads(vrt_emit_t *ctx, vrt_buf_t *bk_buf,
                                   size_t bpre_blk, size_t bin_blk,
                                   int val, int c_load_val,
                                   vrt_row_ptr_t *row_ptrs, size_t *row_n,
                                   unsigned depth) {
  if (val < 0 || (size_t)val >= ctx->orig_cap || depth > 32)
    return 0;
  int di = ctx->defs[val];
  if (di < 0 || !ctx->in_O[ctx->cfg->inst_block[(size_t)di]])
    return 0;
  const nyr_inst_t *orig = &ctx->f->data[(size_t)di];
  if (orig->op == NYIR_PHI || val == c_load_val)
    return 0;
  if (!vrt_depends_on(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, val, ctx->iv_c,
                      0)) {
    return vrt_emit_inv_slice(ctx, bk_buf, ctx->bk_map, bpre_blk, bin_blk, val,
                              c_load_val, 0) < 0
               ? -1
               : 0;
  }
  if (orig->op == NYIR_VEC4_LOAD_F64) {
    int b_base = -1;
    int b_off = -1;
    if (!vrt_extract_vec_addr(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, orig->a,
                              ctx->iv_c, ctx->c_ptr_phi, ctx->c_ptr_init,
                              &b_base, &b_off))
      return -1;
    int mapped_base = vrt_emit_inv_slice(ctx, bk_buf, ctx->bk_map, bpre_blk,
                                         bin_blk, b_base, c_load_val, 0);
    if (mapped_base < 0)
      return -1;
    if (b_off >= 0 &&
        vrt_emit_inv_slice(ctx, bk_buf, ctx->bk_map, bpre_blk, bin_blk, b_off,
                           c_load_val, 0) < 0)
      return -1;
    bool seen = false;
    for (size_t k = 0; k < *row_n; ++k) {
      if (row_ptrs[k].b_orig_base == b_base) {
        seen = true;
        break;
      }
    }
    if (!seen) {
      if (*row_n >= 16)
        return -1;
      int ptr_c = ctx->f->next_value++;
      if (!vrt_push(bk_buf, vrt_make(NYIR_ADD_I64, ptr_c, mapped_base,
                                     ctx->c_byte_off, 0, NYIR_SCALAR_UNKNOWN)))
        return -1;
      row_ptrs[(*row_n)++] =
          (vrt_row_ptr_t){.b_orig_base = b_base, .row_c_ptr = ptr_c};
    }
    return 0;
  }
  if (orig->a >= 0 &&
      vrt_prepare_stage_loads(ctx, bk_buf, bpre_blk, bin_blk, orig->a,
                              c_load_val, row_ptrs, row_n, depth + 1) < 0)
    return -1;
  if (orig->b >= 0 &&
      vrt_prepare_stage_loads(ctx, bk_buf, bpre_blk, bin_blk, orig->b,
                              c_load_val, row_ptrs, row_n, depth + 1) < 0)
    return -1;
  if (orig->c >= 0 &&
      vrt_prepare_stage_loads(ctx, bk_buf, bpre_blk, bin_blk, orig->c,
                              c_load_val, row_ptrs, row_n, depth + 1) < 0)
    return -1;
  return 0;
}

static int vrt_emit_lane_val(vrt_emit_t *ctx, vrt_buf_t *bk_buf, int val,
                             size_t lane, const vrt_row_ptr_t *row_ptrs,
                             size_t row_n, int acc_orig, int acc_mapped,
                             int *lane_map, unsigned depth) {
  if (val < 0 || (size_t)val >= ctx->orig_cap || depth > 32)
    return val;
  if (val == acc_orig)
    return acc_mapped;
  if (lane_map[val] >= 0)
    return lane_map[val];
  if (ctx->bk_map[val] >= 0)
    return ctx->bk_map[val];
  int di = ctx->defs[val];
  if (di < 0 || !ctx->in_O[ctx->cfg->inst_block[(size_t)di]])
    return val;
  const nyr_inst_t *orig = &ctx->f->data[(size_t)di];
  if (orig->op == NYIR_VEC4_LOAD_F64) {
    int b_base = -1;
    int b_off = -1;
    if (!vrt_extract_vec_addr(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, orig->a,
                              ctx->iv_c, ctx->c_ptr_phi, ctx->c_ptr_init,
                              &b_base, &b_off))
      return -1;
    int ptr_c = -1;
    for (size_t k = 0; k < row_n; ++k) {
      if (row_ptrs[k].b_orig_base == b_base) {
        ptr_c = row_ptrs[k].row_c_ptr;
        break;
      }
    }
    if (ptr_c < 0)
      return -1;
    int addr = ptr_c;
    if (b_off >= 0) {
      int moff = ((size_t)b_off < ctx->orig_cap && ctx->bk_map[b_off] >= 0)
                     ? ctx->bk_map[b_off]
                     : b_off;
      addr = ctx->f->next_value++;
      if (!vrt_push(bk_buf, vrt_make(NYIR_ADD_I64, addr, ptr_c, moff, 0,
                                     NYIR_SCALAR_UNKNOWN)))
        return -1;
    }
    if (lane > 0) {
      int coff = ctx->f->next_value++;
      int base_addr = addr;
      addr = ctx->f->next_value++;
      if (!vrt_push(bk_buf, vrt_make(NYIR_CONST_I64, coff, -1, -1,
                                     (int64_t)(lane * 32u),
                                     NYIR_SCALAR_I64_RAW)) ||
          !vrt_push(bk_buf, vrt_make(NYIR_ADD_I64, addr, base_addr, coff, 0,
                                     NYIR_SCALAR_UNKNOWN)))
        return -1;
    }
    int ldst = ctx->f->next_value++;
    if (!vrt_push(bk_buf, vrt_make(NYIR_VEC4_LOAD_F64, ldst, addr, -1, 0,
                                   NYIR_SCALAR_F64)))
      return -1;
    lane_map[val] = ldst;
    return ldst;
  }
  int na = orig->a >= 0
               ? vrt_emit_lane_val(ctx, bk_buf, orig->a, lane, row_ptrs, row_n,
                                   acc_orig, acc_mapped, lane_map, depth + 1)
               : -1;
  if (orig->a >= 0 && na < 0)
    return -1;
  int nb = orig->b >= 0
               ? vrt_emit_lane_val(ctx, bk_buf, orig->b, lane, row_ptrs, row_n,
                                   acc_orig, acc_mapped, lane_map, depth + 1)
               : -1;
  if (orig->b >= 0 && nb < 0)
    return -1;
  int nc = orig->c >= 0
               ? vrt_emit_lane_val(ctx, bk_buf, orig->c, lane, row_ptrs, row_n,
                                   acc_orig, acc_mapped, lane_map, depth + 1)
               : -1;
  if (orig->c >= 0 && nc < 0)
    return -1;
  nyr_inst_t c;
  if (!vrt_clone_inst(orig, &c))
    return -1;
  int ndst = ctx->f->next_value++;
  c.dst = ndst;
  /*
   * Keep the ephemeral lane-dependent operand (e.g., B vector load) in src0
   * for commutative vector multiply/add so linear-scan regalloc coalesces it
   * into dst immediately instead of holding an extra live broadcast register.
   */
  if ((orig->op == NYIR_VEC4_MUL_F64 || orig->op == NYIR_VEC4_ADD_F64) &&
      na >= 0 && nb >= 0 &&
      !vrt_depends_on(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, orig->a,
                      ctx->iv_c, 0) &&
      vrt_depends_on(ctx->f, ctx->defs, ctx->cfg, ctx->in_O, orig->b,
                     ctx->iv_c, 0)) {
    c.a = nb;
    c.b = na;
  } else {
    c.a = na;
    c.b = nb;
  }
  c.c = nc;
  if (!vrt_push(bk_buf, c))
    return -1;
  lane_map[val] = ndst;
  return ndst;
}

static bool vrt_eval_cmp(nyr_cmp_t cmp, int64_t a, int64_t b) {
  switch (cmp) {
  case NYIR_CMP_EQ:
    return a == b;
  case NYIR_CMP_NE:
    return a != b;
  case NYIR_CMP_LT:
    return a < b;
  case NYIR_CMP_LE:
    return a <= b;
  case NYIR_CMP_GT:
    return a > b;
  case NYIR_CMP_GE:
    return a >= b;
  default:
    return false;
  }
}

static bool vrt_trace_enabled(void) {
  static int enabled = -1;
  if (enabled < 0) {
    const char *env = getenv("NYTRIX_TRACE_VEC_REG_TILE");
    enabled = env && *env && strcmp(env, "0") != 0;
  }
  return enabled != 0;
}

#define VRT_REJECT(why)                                                        \
  do {                                                                         \
    if (vrt_trace_enabled())                                                   \
      fprintf(stderr, "vec_reg_tile: reject H_out=L%lld H_in=L%lld: %s\n",     \
              (long long)O->header_label, (long long)I->header_label, (why));  \
    goto cleanup;                                                              \
  } while (0)

static int vrt_try(nyr_func_t *f, const nyr_scev_info_t *info,
                   const nyr_scev_loop_t *I, const nyr_scev_loop_t *O) {
  int result = 0;
  nyr_cfg_t cfg = {0};
  int *defs = NULL;
  bool *in_O = NULL;
  int *p_tile_map = NULL;
  int *bk_map = NULL;
  int *lane_map = NULL;
  int *h_out_phis = NULL;
  int *h_out_inits = NULL;
  int *h_out_nexts = NULL;
  bool *h_out_escapes = NULL;
  int *phi_hk = NULL;
  int *phi_final = NULL;
  int *hout_to_eout_map = NULL;
  vrt_buf_t out = {0};

  if (!nyr_cfg_build(f, &cfg))
    return 0;
  defs = nyr_build_defs(f);
  if (!defs)
    goto cleanup;
  (void)info;

  size_t h_out = O->header_block;
  size_t p_out = O->preheader_block;
  size_t l_out = O->latch_block;
  size_t b_pre = I->preheader_block;
  size_t h_in = I->header_block;
  size_t b_in = I->latch_block;

  if (h_out >= cfg.block_count || p_out >= cfg.block_count ||
      l_out >= cfg.block_count || b_pre >= cfg.block_count ||
      h_in >= cfg.block_count || b_in >= cfg.block_count)
    VRT_REJECT("invalid-blocks");

  if (!I->init_is_const || !I->limit_is_const || I->step != 4 ||
      I->predicate != NYIR_CMP_LT || I->limit <= I->init ||
      (I->limit - I->init) < 8 || ((I->limit - I->init) % 8) != 0)
    VRT_REJECT("inner-bounds");

  size_t tile = ((I->limit - I->init) % 16 == 0) ? 4u : 2u;

  /*
   * Verify outer+inner loop topology, allowing unlabeled 1-inst exit
   * trampoline blocks emitted by nyr_cfg_build after br.if.
   */
  if (vrt_succ_count(&cfg, p_out) != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[p_out]] != h_out)
    VRT_REJECT("preheader-shape");
  if (vrt_pred_count(&cfg, h_out) != 2 || vrt_succ_count(&cfg, h_out) != 2)
    VRT_REJECT("h_out-edges");
  int h_cond = -1;
  size_t h_t_blk = SIZE_MAX, h_out_exit = SIZE_MAX, e_out = SIZE_MAX;
  int64_t lab_hout_f = -1;
  size_t h_brif_pc = SIZE_MAX;
  if (!vrt_split_cond_header(f, &cfg, h_out, &h_cond, &h_t_blk, &h_out_exit,
                             &e_out, &lab_hout_f, &h_brif_pc))
    VRT_REJECT("h_out-branch");
  if (h_t_blk != b_pre || lab_hout_f < 0 || cfg.block_label[e_out] < 0)
    VRT_REJECT("h_out-targets");
  for (size_t i = cfg.block_start[e_out]; i < cfg.block_end[e_out]; ++i)
    if (f->data[i].op == NYIR_PHI)
      VRT_REJECT("e_out-has-phi");

  if (vrt_pred_count(&cfg, b_pre) != 1 ||
      cfg.pred_blocks[cfg.pred_offsets[b_pre]] != h_out ||
      vrt_succ_count(&cfg, b_pre) != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[b_pre]] != h_in)
    VRT_REJECT("b_pre-edges");
  if (vrt_pred_count(&cfg, h_in) != 2 || vrt_succ_count(&cfg, h_in) != 2)
    VRT_REJECT("h_in-edges");
  int hin_cond = -1;
  size_t hin_t_blk = SIZE_MAX, h_in_exit = SIZE_MAX, hin_f_blk = SIZE_MAX;
  int64_t lab_hin_f = -1;
  size_t hin_brif_pc = SIZE_MAX;
  if (!vrt_split_cond_header(f, &cfg, h_in, &hin_cond, &hin_t_blk, &h_in_exit,
                             &hin_f_blk, &lab_hin_f, &hin_brif_pc))
    VRT_REJECT("h_in-branch");
  if (hin_t_blk != b_in || hin_f_blk != l_out)
    VRT_REJECT("h_in-targets");
  if (vrt_pred_count(&cfg, b_in) != 1 ||
      cfg.pred_blocks[cfg.pred_offsets[b_in]] != h_in ||
      vrt_succ_count(&cfg, b_in) != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[b_in]] != h_in)
    VRT_REJECT("b_in-edges");
  size_t expected_lout_pred = h_in_exit != SIZE_MAX ? h_in_exit : h_in;
  if (vrt_pred_count(&cfg, l_out) != 1 ||
      cfg.pred_blocks[cfg.pred_offsets[l_out]] != expected_lout_pred ||
      vrt_succ_count(&cfg, l_out) != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[l_out]] != h_out)
    VRT_REJECT("l_out-edges");

  in_O = calloc(cfg.block_count, sizeof(*in_O));
  if (!in_O)
    goto cleanup;
  in_O[h_out] = true;
  in_O[b_pre] = true;
  in_O[h_in] = true;
  in_O[b_in] = true;
  in_O[l_out] = true;
  if (h_out_exit != SIZE_MAX)
    in_O[h_out_exit] = true;
  if (h_in_exit != SIZE_MAX)
    in_O[h_in_exit] = true;

  /*
   * Require all outer+inner blocks to form one contiguous span ending before
   * E_out so the tiled replacement stays linearly before every exit user.
   */
  size_t min_blk = h_out, max_blk = h_out, expect_blks = 0;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!in_O[b])
      continue;
    if (b < min_blk)
      min_blk = b;
    if (b > max_blk)
      max_blk = b;
    ++expect_blks;
  }
  if (max_blk - min_blk + 1 != expect_blks || min_blk != h_out ||
      e_out <= max_blk)
    VRT_REJECT("blocks-not-contiguous");

  /*
   * Collect H_out PHIs. Check static entry if H_out compares constant inputs.
   */
  int64_t lab_hout = cfg.block_label[h_out];
  int64_t lab_pout = cfg.block_label[p_out];
  int64_t lab_lout = cfg.block_label[l_out];
  if (lab_hout < 0 || lab_pout < 0 || lab_lout < 0)
    VRT_REJECT("missing-loop-labels");

  size_t n_outer_phis = 0;
  for (size_t i = cfg.block_start[h_out]; i < cfg.block_end[h_out]; ++i)
    if (f->data[i].op == NYIR_PHI)
      ++n_outer_phis;
  if (n_outer_phis == 0 || n_outer_phis > 32)
    VRT_REJECT("h_out-phi-count");
  h_out_phis = calloc(n_outer_phis, sizeof(*h_out_phis));
  h_out_inits = calloc(n_outer_phis, sizeof(*h_out_inits));
  h_out_nexts = calloc(n_outer_phis, sizeof(*h_out_nexts));
  h_out_escapes = calloc(n_outer_phis, sizeof(*h_out_escapes));
  phi_hk = calloc(n_outer_phis, sizeof(*phi_hk));
  phi_final = calloc(n_outer_phis, sizeof(*phi_final));
  if (!h_out_phis || !h_out_inits || !h_out_nexts || !h_out_escapes ||
      !phi_hk || !phi_final)
    goto cleanup;

  size_t pi = 0;
  for (size_t i = cfg.block_start[h_out]; i < cfg.block_end[h_out]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_PHI) {
      if (in->phi_incoming_len != 2 || in->dst < 0)
        VRT_REJECT("h_out-phi-shape");
      int iv0 = -1, iv1 = -1;
      for (size_t k = 0; k < 2; ++k) {
        if (in->phi_incoming[k].predecessor_label == lab_pout)
          iv0 = in->phi_incoming[k].value;
        else if (in->phi_incoming[k].predecessor_label == lab_lout)
          iv1 = in->phi_incoming[k].value;
      }
      if (iv0 < 0 || iv1 < 0)
        VRT_REJECT("h_out-phi-preds");
      h_out_phis[pi] = in->dst;
      h_out_inits[pi] = iv0;
      h_out_nexts[pi] = iv1;
      ++pi;
    } else if (i < h_brif_pc && in->op != NYIR_LABEL && in->op != NYIR_NOP) {
      if (in->op != NYIR_CMP_I64 && in->op != NYIR_COPY)
        VRT_REJECT("h_out-noncmp");
    }
  }

  /*
   * Verify H_out executes at least once on entry. Strip COPYs so outer loops
   * fed by mov/const chains (as in dgemm.ny) prove entry bounds cleanly.
   */
  bool statically_entered = false;
  int h_cond_stripped = nyr_strip_copy_chain(f, defs, h_cond, 16);
  if (h_cond_stripped >= 0 && defs[h_cond_stripped] >= 0 &&
      cfg.inst_block[(size_t)defs[h_cond_stripped]] == h_out &&
      f->data[(size_t)defs[h_cond_stripped]].op == NYIR_CMP_I64) {
    const nyr_inst_t *hc = &f->data[(size_t)defs[h_cond_stripped]];
    int lhs = nyr_strip_copy_chain(f, defs, hc->a, 16);
    int rhs = nyr_strip_copy_chain(f, defs, hc->b, 16);
    for (size_t j = 0; j < n_outer_phis; ++j) {
      if (lhs == h_out_phis[j])
        lhs = h_out_inits[j];
      if (rhs == h_out_phis[j])
        rhs = h_out_inits[j];
    }
    lhs = nyr_strip_copy_chain(f, defs, lhs, 16);
    rhs = nyr_strip_copy_chain(f, defs, rhs, 16);
    int64_t lv = 0, rv = 0;
    if (!(hc->flags & ~NYIR_INST_F_NO_OVERFLOW) &&
        nyr_const_i64(f, defs, lhs, &lv) &&
        nyr_const_i64(f, defs, rhs, &rv) && vrt_eval_cmp(hc->cmp, lv, rv))
      statically_entered = true;
  }
  if (!statically_entered && O->trip_expr_known)
    statically_entered = true;
  if (!statically_entered)
    VRT_REJECT("h_out-not-statically-entered");

  /*
   * Check H_in has I->iv and at most one derived pointer PHI (c_ptr_phi),
   * and expected compares/branches.
   */
  size_t hin_phis = 0;
  int c_ptr_phi = -1, c_ptr_init = -1, c_ptr_next = -1;
  int64_t lab_bpre = cfg.block_label[b_pre];
  int64_t lab_bin = cfg.block_label[b_in];
  for (size_t i = cfg.block_start[h_in]; i < cfg.block_end[h_in]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_PHI) {
      ++hin_phis;
      if (in->dst == I->iv)
        continue;
      if (c_ptr_phi >= 0 || I->init != 0 || in->phi_incoming_len != 2 ||
          in->dst < 0 || lab_bpre < 0 || lab_bin < 0)
        VRT_REJECT("h_in-unexpected-phi");
      int pi0 = -1, pi1 = -1;
      for (size_t k = 0; k < 2; ++k) {
        if (in->phi_incoming[k].predecessor_label == lab_bpre)
          pi0 = in->phi_incoming[k].value;
        else if (in->phi_incoming[k].predecessor_label == lab_bin)
          pi1 = in->phi_incoming[k].value;
      }
      if (pi0 < 0 || pi1 < 0 || !vrt_is_O_invariant(f, defs, &cfg, in_O, pi0, 0))
        VRT_REJECT("h_in-unexpected-phi");
      int pi1s = nyr_strip_copy_chain(f, defs, pi1, 8);
      if (pi1s < 0 || defs[pi1s] < 0)
        VRT_REJECT("h_in-unexpected-phi");
      const nyr_inst_t *nd = &f->data[(size_t)defs[pi1s]];
      int64_t pstep = 0;
      if (nd->op != NYIR_ADD_I64)
        VRT_REJECT("h_in-unexpected-phi");
      if (nyr_strip_copy_chain(f, defs, nd->a, 8) == in->dst &&
          nyr_const_i64(f, defs, nd->b, &pstep) && pstep == I->step * 8)
        ;
      else if (nyr_strip_copy_chain(f, defs, nd->b, 8) == in->dst &&
               nyr_const_i64(f, defs, nd->a, &pstep) && pstep == I->step * 8)
        ;
      else
        VRT_REJECT("h_in-unexpected-phi");
      c_ptr_phi = in->dst;
      c_ptr_init = pi0;
      c_ptr_next = pi1s;
    } else if (in->op != NYIR_LABEL && in->op != NYIR_NOP &&
               in->op != NYIR_CMP_I64 && in->op != NYIR_BR_IF &&
               in->op != NYIR_BR) {
      VRT_REJECT("h_in-unexpected-op");
    }
  }
  if (hin_phis < 1 || hin_phis > 2)
    VRT_REJECT("h_in-phi-count");

  /*
   * Check B_pre, B_in, L_out only have allowed ops, no escaping values,
   * and H_out non-PHI values do not escape.
   */
  for (size_t i = cfg.block_start[b_pre]; i < cfg.block_end[b_pre]; ++i)
    if (!vrt_bpre_op_allowed(f->data[i].op))
      VRT_REJECT("b_pre-op");
  size_t bin_non_nop = 0;
  size_t c_store_pc = SIZE_MAX;
  for (size_t i = cfg.block_start[b_in]; i < cfg.block_end[b_in]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (!vrt_bin_op_allowed(in->op))
      VRT_REJECT("b_in-op");
    if (in->op != NYIR_NOP)
      ++bin_non_nop;
    if (in->op == NYIR_VEC4_STORE_F64) {
      if (c_store_pc != SIZE_MAX)
        VRT_REJECT("multiple-vec-stores");
      c_store_pc = i;
    }
  }
  if (c_store_pc == SIZE_MAX || bin_non_nop > 64)
    VRT_REJECT("b_in-store-or-size");
  for (size_t i = cfg.block_start[l_out]; i < cfg.block_end[l_out]; ++i)
    if (!vrt_lout_op_allowed(f->data[i].op))
      VRT_REJECT("l_out-op");

  size_t span_begin = cfg.block_start[min_blk];
  size_t span_end = cfg.block_end[max_blk];
  for (size_t i = 0; i < f->len; ++i) {
    if (i >= span_begin && i < span_end)
      continue;
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    for (int v = 0; v < f->next_value; ++v) {
      if (!vrt_inst_reads_val(in, v) || defs[v] < 0)
        continue;
      size_t def_pc = (size_t)defs[v];
      if (def_pc < span_begin || def_pc >= span_end)
        continue;
      bool is_outer_phi = false;
      for (size_t j = 0; j < n_outer_phis; ++j) {
        if (h_out_phis[j] == v) {
          h_out_escapes[j] = true;
          is_outer_phi = true;
          break;
        }
      }
      if (!is_outer_phi)
        VRT_REJECT("non-phi-value-escapes");
    }
  }

  /*
   * Identify C_st_base, C_load, alias separation, and accumulator chain.
   */
  const nyr_inst_t *c_st = &f->data[c_store_pc];
  int c_st_val = c_st->b >= 0 ? c_st->b : c_st->c;
  if (c_st_val < 0 || c_st->alias_class == 0)
    VRT_REJECT("c_store-no-alias-class");
  int c_st_base = -1;
  if (!vrt_extract_vec_addr(f, defs, &cfg, in_O, c_st->a, I->iv, c_ptr_phi,
                            c_ptr_init, &c_st_base, NULL) ||
      !vrt_is_O_invariant(f, defs, &cfg, in_O, c_st_base, 0))
    VRT_REJECT("c_store-addr-not-O-invariant");

  uint32_t c_alias = c_st->alias_class;
  size_t c_load_pc = SIZE_MAX;
  for (size_t i = cfg.block_start[b_pre]; i < cfg.block_end[b_pre]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LOAD_I64 &&
        (in->alias_class == 0 || in->alias_class == c_alias))
      VRT_REJECT("b_pre-load-may-alias-C");
  }
  for (size_t i = cfg.block_start[b_in]; i < cfg.block_end[b_in]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_VEC4_LOAD_F64)
      continue;
    int ld_base = -1;
    int ld_off = -1;
    if (!vrt_extract_vec_addr(f, defs, &cfg, in_O, in->a, I->iv, c_ptr_phi,
                              c_ptr_init, &ld_base, &ld_off))
      VRT_REJECT("b_in-load-addr");
    if (ld_off < 0 && vrt_same_inv_expr(f, defs, c_st_base, ld_base, 0) &&
        in->alias_class == c_alias) {
      if (c_load_pc != SIZE_MAX)
        VRT_REJECT("multiple-C-loads");
      c_load_pc = i;
    } else if (in->alias_class == 0 || in->alias_class == c_alias) {
      VRT_REJECT("b_in-load-may-alias-C");
    }
  }
  if (c_load_pc == SIZE_MAX)
    VRT_REJECT("no-matching-C-load");

  if (c_ptr_phi >= 0) {
    size_t ptr_next_pc = (size_t)defs[c_ptr_next];
    for (size_t i = cfg.block_start[b_in]; i < cfg.block_end[b_in]; ++i) {
      if (i != c_load_pc && i != c_store_pc && i != ptr_next_pc &&
          vrt_inst_reads_val(&f->data[i], c_ptr_phi))
        VRT_REJECT("c_ptr_phi-extra-uses");
      if (vrt_inst_reads_val(&f->data[i], c_ptr_next))
        VRT_REJECT("c_ptr_next-extra-uses");
    }
  }

  size_t stages[VRT_MAX_STAGES];
  int stage_acc_in[VRT_MAX_STAGES];
  size_t stage_count = 0;
  int cur_acc = f->data[c_load_pc].dst;
  size_t prev_pc = c_load_pc;
  while (cur_acc != c_st_val) {
    if (stage_count >= VRT_MAX_STAGES)
      VRT_REJECT("too-many-stages");
    size_t use_pc = SIZE_MAX;
    size_t use_cnt = 0;
    for (size_t i = cfg.block_start[b_in]; i < cfg.block_end[b_in]; ++i) {
      if (vrt_inst_reads_val(&f->data[i], cur_acc)) {
        use_pc = i;
        ++use_cnt;
      }
    }
    if (use_cnt != 1 || use_pc <= prev_pc || use_pc >= c_store_pc)
      VRT_REJECT("acc-chain-non-linear");
    const nyr_inst_t *uin = &f->data[use_pc];
    if (uin->dst < 0)
      VRT_REJECT("acc-chain-no-dst");
    if (uin->op == NYIR_VEC4_ADD_F64) {
      if (uin->a != cur_acc && uin->b != cur_acc)
        VRT_REJECT("acc-chain-add-mismatch");
    } else if (uin->op == NYIR_VEC4_SUB_F64) {
      if (uin->a != cur_acc)
        VRT_REJECT("acc-chain-sub-order");
    } else if (uin->op == NYIR_VEC4_FMA_F64) {
      if (uin->c != cur_acc)
        VRT_REJECT("acc-chain-fma-order");
    } else {
      VRT_REJECT("acc-chain-op");
    }
    stages[stage_count] = use_pc;
    stage_acc_in[stage_count] = cur_acc;
    ++stage_count;
    cur_acc = uin->dst;
    prev_pc = use_pc;
  }
  if (stage_count == 0)
    VRT_REJECT("empty-stage-chain");

  /*
   * Verify accumulator output only feeds C store, and non-acc B_in ops do not
   * depend back on any accumulator intermediate.
   */
  size_t st_uses = 0;
  for (size_t i = cfg.block_start[b_in]; i < cfg.block_end[b_in]; ++i)
    if (vrt_inst_reads_val(&f->data[i], c_st_val))
      ++st_uses;
  if (st_uses != 1)
    VRT_REJECT("c_st_val-extra-uses");
  int c_load_val = f->data[c_load_pc].dst;
  for (size_t s = 0; s < stage_count; ++s) {
    const nyr_inst_t *sin = &f->data[stages[s]];
    if (sin->op != NYIR_VEC4_FMA_F64) {
      int contrib = sin->a == stage_acc_in[s] ? sin->b : sin->a;
      if (vrt_depends_on(f, defs, &cfg, in_O, contrib, c_load_val, 0))
        VRT_REJECT("contrib-depends-on-acc");
    } else {
      if (vrt_depends_on(f, defs, &cfg, in_O, sin->a, c_load_val, 0) ||
          vrt_depends_on(f, defs, &cfg, in_O, sin->b, c_load_val, 0))
        VRT_REJECT("fma-contrib-depends-on-acc");
    }
  }

  /*
   * Build replacement blocks in `out`:
   *   P_tile -> H_tile -> B_tile_pre -> H_k -> B_k -> L_tile -> H_tile
   *               \-> E_out
   */
  size_t orig_cap = (size_t)f->next_value;
  p_tile_map = malloc(orig_cap * sizeof(*p_tile_map));
  bk_map = malloc(orig_cap * sizeof(*bk_map));
  lane_map = malloc(orig_cap * sizeof(*lane_map));
  if (!p_tile_map || !bk_map || !lane_map)
    goto cleanup;
  for (size_t v = 0; v < orig_cap; ++v)
    p_tile_map[v] = bk_map[v] = -1;

  int64_t lab_base = nyr_fresh_label(f);
  int64_t lab_ptile = lab_base;
  int64_t lab_htile = lab_base + 1;
  int64_t lab_btpre = lab_base + 2;
  int64_t lab_hk = lab_base + 3;
  int64_t lab_bk = lab_base + 4;
  int64_t lab_ltile = lab_base + 5;

  vrt_emit_t emit = {
      .f = f,
      .cfg = &cfg,
      .defs = defs,
      .in_O = in_O,
      .orig_cap = orig_cap,
      .iv_c = I->iv,
      .c_ptr_phi = c_ptr_phi,
      .c_ptr_init = c_ptr_init,
      .p_tile_map = p_tile_map,
      .bk_map = bk_map,
  };

  /*
   * P_tile
   */
  if (!vrt_push(&out, vrt_make(NYIR_LABEL, -1, -1, -1, lab_ptile,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  int c_base_tile =
      vrt_emit_inv_slice(&emit, &out, p_tile_map, b_pre, b_pre, c_st_base, -1, 0);
  if (c_base_tile < 0)
    VRT_REJECT("hoist-c-base");
  int c_limit_val = -1;
  for (size_t i = cfg.block_start[h_in]; i < cfg.block_end[h_in]; ++i)
    if (f->data[i].op == NYIR_CMP_I64 && f->data[i].a == I->iv)
      c_limit_val = f->data[i].b;
  if (c_limit_val < 0) {
    c_limit_val = f->next_value++;
    if (!vrt_push(&out, vrt_make(NYIR_CONST_I64, c_limit_val, -1, -1, I->limit,
                                 NYIR_SCALAR_I64_RAW)))
      goto cleanup;
  } else {
    c_limit_val = vrt_emit_inv_slice(&emit, &out, p_tile_map, b_pre, b_pre,
                                     c_limit_val, -1, 0);
    if (c_limit_val < 0)
      VRT_REJECT("hoist-c-limit");
  }
  int iv_c_init = I->init_value;
  if (iv_c_init < 0 || (defs[iv_c_init] >= 0 &&
                        in_O[cfg.inst_block[(size_t)defs[iv_c_init]]])) {
    iv_c_init = f->next_value++;
    if (!vrt_push(&out, vrt_make(NYIR_CONST_I64, iv_c_init, -1, -1, I->init,
                                 NYIR_SCALAR_I64_RAW)))
      goto cleanup;
  }
  if (!vrt_push(&out, vrt_make(NYIR_BR, -1, -1, -1, lab_htile,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;

  /*
   * H_tile
   */
  if (!vrt_push(&out, vrt_make(NYIR_LABEL, -1, -1, -1, lab_htile,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  int iv_c_tile = f->next_value++;
  size_t iv_c_tile_phi_at = 0;
  if (!vrt_push_phi2(&out, iv_c_tile, lab_ptile, iv_c_init, lab_ltile, -1,
                     NYIR_SCALAR_I64_RAW, &iv_c_tile_phi_at))
    goto cleanup;

  size_t *final_phi_at = calloc(n_outer_phis, sizeof(*final_phi_at));
  if (!final_phi_at)
    goto cleanup;
  for (size_t j = 0; j < n_outer_phis; ++j) {
    phi_hk[j] = f->next_value++;
    if (h_out_escapes[j]) {
      phi_final[j] = f->next_value++;
      if (!vrt_push_phi2(&out, phi_final[j], lab_ptile, h_out_inits[j],
                         lab_ltile, phi_hk[j],
                         f->data[(size_t)defs[h_out_phis[j]]].scalar_class,
                         &final_phi_at[j])) {
        free(final_phi_at);
        goto cleanup;
      }
    }
  }
  free(final_phi_at);

  int cmp_tile = f->next_value++;
  if (!vrt_push(&out, vrt_cmp(cmp_tile, NYIR_CMP_LT, iv_c_tile, c_limit_val)) ||
      !vrt_push(&out, vrt_make(NYIR_BR_IF, -1, cmp_tile, -1, lab_btpre,
                               NYIR_SCALAR_UNKNOWN)) ||
      !vrt_push(&out, vrt_make(NYIR_BR, -1, -1, -1, lab_hout_f,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;

  /*
   * B_tile_pre
   */
  if (!vrt_push(&out, vrt_make(NYIR_LABEL, -1, -1, -1, lab_btpre,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  int c_sh3 = f->next_value++;
  int c_byte_off = f->next_value++;
  int c_ptr0 = f->next_value++;
  if (!vrt_push(&out, vrt_make(NYIR_CONST_I64, c_sh3, -1, -1, 3,
                               NYIR_SCALAR_I64_RAW)) ||
      !vrt_push(&out, vrt_make(NYIR_SHL_I64, c_byte_off, iv_c_tile, c_sh3, 0,
                               NYIR_SCALAR_I64_RAW)) ||
      !vrt_push(&out, vrt_make(NYIR_ADD_I64, c_ptr0, c_base_tile, c_byte_off,
                               0, NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  int acc_init[VRT_MAX_TILE];
  for (size_t t = 0; t < tile; ++t) {
    int addr = c_ptr0;
    if (t > 0) {
      int coff = f->next_value++;
      addr = f->next_value++;
      if (!vrt_push(&out, vrt_make(NYIR_CONST_I64, coff, -1, -1,
                                   (int64_t)(t * 32u), NYIR_SCALAR_I64_RAW)) ||
          !vrt_push(&out, vrt_make(NYIR_ADD_I64, addr, c_ptr0, coff, 0,
                                   NYIR_SCALAR_UNKNOWN)))
        goto cleanup;
    }
    acc_init[t] = f->next_value++;
    if (!vrt_push(&out, vrt_make(NYIR_VEC4_LOAD_F64, acc_init[t], addr, -1, 0,
                                 NYIR_SCALAR_F64)))
      goto cleanup;
  }
  if (!vrt_push(&out,
                vrt_make(NYIR_BR, -1, -1, -1, lab_hk, NYIR_SCALAR_UNKNOWN)))
    goto cleanup;

  /*
   * H_k
   */
  if (!vrt_push(&out,
                vrt_make(NYIR_LABEL, -1, -1, -1, lab_hk, NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  for (size_t v = 0; v < orig_cap; ++v)
    bk_map[v] = p_tile_map[v];
  size_t hk_phi_at[32];
  for (size_t j = 0; j < n_outer_phis; ++j) {
    bk_map[h_out_phis[j]] = phi_hk[j];
    if (!vrt_push_phi2(&out, phi_hk[j], lab_btpre, h_out_inits[j], lab_bk, -1,
                       f->data[(size_t)defs[h_out_phis[j]]].scalar_class,
                       &hk_phi_at[j]))
      goto cleanup;
  }
  int acc_phi[VRT_MAX_TILE];
  size_t acc_phi_at[VRT_MAX_TILE];
  for (size_t t = 0; t < tile; ++t) {
    acc_phi[t] = f->next_value++;
    if (!vrt_push_phi2(&out, acc_phi[t], lab_btpre, acc_init[t], lab_bk, -1,
                       NYIR_SCALAR_F64, &acc_phi_at[t]))
      goto cleanup;
  }
  for (size_t i = cfg.block_start[h_out]; i < h_brif_pc; ++i) {
    const nyr_inst_t *orig = &f->data[i];
    if (orig->op == NYIR_LABEL || orig->op == NYIR_NOP || orig->op == NYIR_PHI)
      continue;
    nyr_inst_t c;
    if (!vrt_clone_inst(orig, &c))
      goto cleanup;
    vrt_remap_inst_uses(&c, bk_map, (int)orig_cap);
    if (orig->dst >= 0 && (size_t)orig->dst < orig_cap) {
      int nd = f->next_value++;
      c.dst = nd;
      bk_map[orig->dst] = nd;
    }
    if (!vrt_push(&out, c))
      goto cleanup;
  }
  int k_cond = (h_cond >= 0 && (size_t)h_cond < orig_cap && bk_map[h_cond] >= 0)
                   ? bk_map[h_cond]
                   : h_cond;
  if (!vrt_push(&out, vrt_make(NYIR_BR_IF, -1, k_cond, -1, lab_bk,
                               NYIR_SCALAR_UNKNOWN)) ||
      !vrt_push(&out, vrt_make(NYIR_BR, -1, -1, -1, lab_ltile,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;

  /*
   * B_k
   */
  if (!vrt_push(&out,
                vrt_make(NYIR_LABEL, -1, -1, -1, lab_bk, NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  emit.c_byte_off = c_byte_off;
  int acc_cur[VRT_MAX_TILE];
  for (size_t t = 0; t < tile; ++t)
    acc_cur[t] = acc_phi[t];

  for (size_t s = 0; s < stage_count; ++s) {
    const nyr_inst_t *sin = &f->data[stages[s]];
    vrt_row_ptr_t row_ptrs[16];
    size_t row_n = 0;
    if (sin->op != NYIR_VEC4_FMA_F64) {
      int contrib = sin->a == stage_acc_in[s] ? sin->b : sin->a;
      if (vrt_prepare_stage_loads(&emit, &out, b_pre, b_in, contrib, c_load_val,
                                  row_ptrs, &row_n, 0) < 0)
        VRT_REJECT("prepare-stage-loads");
    } else {
      if (vrt_prepare_stage_loads(&emit, &out, b_pre, b_in, sin->a, c_load_val,
                                  row_ptrs, &row_n, 0) < 0 ||
          vrt_prepare_stage_loads(&emit, &out, b_pre, b_in, sin->b, c_load_val,
                                  row_ptrs, &row_n, 0) < 0)
        VRT_REJECT("prepare-fma-stage-loads");
    }

    for (size_t t = 0; t < tile; ++t) {
      for (size_t v = 0; v < orig_cap; ++v)
        lane_map[v] = -1;
      int new_acc = f->next_value++;
      nyr_inst_t step;
      if (!vrt_clone_inst(sin, &step))
        goto cleanup;
      step.dst = new_acc;
      if (sin->op != NYIR_VEC4_FMA_F64) {
        int contrib = sin->a == stage_acc_in[s] ? sin->b : sin->a;
        int mc = vrt_emit_lane_val(&emit, &out, contrib, t, row_ptrs, row_n,
                                   stage_acc_in[s], acc_cur[t], lane_map, 0);
        if (mc < 0)
          VRT_REJECT("emit-lane-contrib");
        if (sin->a == stage_acc_in[s]) {
          step.a = acc_cur[t];
          step.b = mc;
        } else {
          step.a = mc;
          step.b = acc_cur[t];
        }
      } else {
        int ma = vrt_emit_lane_val(&emit, &out, sin->a, t, row_ptrs, row_n,
                                   stage_acc_in[s], acc_cur[t], lane_map, 0);
        int mb = vrt_emit_lane_val(&emit, &out, sin->b, t, row_ptrs, row_n,
                                   stage_acc_in[s], acc_cur[t], lane_map, 0);
        if (ma < 0 || mb < 0)
          VRT_REJECT("emit-fma-lane");
        step.a = ma;
        step.b = mb;
        step.c = acc_cur[t];
      }
      if (!vrt_push(&out, step))
        goto cleanup;
      acc_cur[t] = new_acc;
    }
  }
  for (size_t t = 0; t < tile; ++t)
    out.data[acc_phi_at[t]].phi_incoming[1].value = acc_cur[t];

  for (size_t j = 0; j < n_outer_phis; ++j) {
    int nv = vrt_emit_inv_slice(&emit, &out, bk_map, b_pre, l_out,
                                h_out_nexts[j], -1, 0);
    if (nv < 0)
      VRT_REJECT("emit-outer-next");
    out.data[hk_phi_at[j]].phi_incoming[1].value = nv;
  }
  if (!vrt_push(&out,
                vrt_make(NYIR_BR, -1, -1, -1, lab_hk, NYIR_SCALAR_UNKNOWN)))
    goto cleanup;

  /*
   * L_tile
   */
  if (!vrt_push(&out, vrt_make(NYIR_LABEL, -1, -1, -1, lab_ltile,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  for (size_t t = 0; t < tile; ++t) {
    int addr = c_ptr0;
    if (t > 0) {
      int coff = f->next_value++;
      addr = f->next_value++;
      if (!vrt_push(&out, vrt_make(NYIR_CONST_I64, coff, -1, -1,
                                   (int64_t)(t * 32u), NYIR_SCALAR_I64_RAW)) ||
          !vrt_push(&out, vrt_make(NYIR_ADD_I64, addr, c_ptr0, coff, 0,
                                   NYIR_SCALAR_UNKNOWN)))
        goto cleanup;
    }
    nyr_inst_t st =
        vrt_make(NYIR_VEC4_STORE_F64, -1, addr, acc_phi[t], 0, NYIR_SCALAR_F64);
    if (!vrt_push(&out, st))
      goto cleanup;
  }
  int tile_step_v = f->next_value++;
  int iv_c_tile_next = f->next_value++;
  if (!vrt_push(&out, vrt_make(NYIR_CONST_I64, tile_step_v, -1, -1,
                               (int64_t)(tile * 4u), NYIR_SCALAR_I64_RAW)) ||
      !vrt_push(&out, vrt_make(NYIR_ADD_I64, iv_c_tile_next, iv_c_tile,
                               tile_step_v, 0, NYIR_SCALAR_I64_RAW)) ||
      !vrt_push(&out, vrt_make(NYIR_BR, -1, -1, -1, lab_htile,
                               NYIR_SCALAR_UNKNOWN)))
    goto cleanup;
  out.data[iv_c_tile_phi_at].phi_incoming[1].value = iv_c_tile_next;

  /*
   * Splice `out` in place of [span_begin .. span_end) and rewrite P_out branch
   * (if explicit), E_out PHIs referencing lab_hout, and escaping outer PHIs.
   */
  size_t pout_pc = SIZE_MAX;
  const nyr_inst_t *pout_last = vrt_last_non_nop(f, &cfg, p_out, &pout_pc);
  if (pout_last && pout_last->op == NYIR_BR && pout_last->imm == lab_hout)
    f->data[pout_pc].imm = lab_ptile;

  size_t old_span = span_end - span_begin;
  size_t new_span = out.len;
  if (out.len > old_span && !nir_ensure_inst_space(f, out.len - old_span)) {
    result = -1;
    goto cleanup;
  }
  for (size_t i = span_begin; i < span_end; ++i)
    nyr_inst_discard(&f->data[i]);
  if (out.len != old_span) {
    memmove(&f->data[span_begin + out.len], &f->data[span_end],
            (f->len - span_end) * sizeof(*f->data));
    f->len = f->len - old_span + out.len;
  }
  memcpy(&f->data[span_begin], out.data, out.len * sizeof(*f->data));
  free(out.data);
  out.data = NULL;
  out.len = out.cap = 0;

  hout_to_eout_map = malloc(orig_cap * sizeof(*hout_to_eout_map));
  if (!hout_to_eout_map) {
    result = -1;
    goto cleanup;
  }
  for (size_t v = 0; v < orig_cap; ++v)
    hout_to_eout_map[v] = -1;
  for (size_t j = 0; j < n_outer_phis; ++j)
    if (h_out_escapes[j] && h_out_phis[j] >= 0 &&
        (size_t)h_out_phis[j] < orig_cap)
      hout_to_eout_map[h_out_phis[j]] = phi_final[j];

  for (size_t i = 0; i < span_begin; ++i) {
    nyr_inst_t *in = &f->data[i];
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label == lab_hout)
        in->phi_incoming[k].predecessor_label = lab_htile;
    vrt_remap_inst_uses(in, hout_to_eout_map, (int)orig_cap);
  }
  for (size_t i = span_begin + new_span; i < f->len; ++i)
    vrt_remap_inst_uses(&f->data[i], hout_to_eout_map, (int)orig_cap);

  if (vrt_trace_enabled())
    fprintf(stderr,
            "vec_reg_tile: accepted H_out=L%lld H_in=L%lld tile=%zu stages=%zu "
            "c_limit=%lld\n",
            (long long)O->header_label, (long long)I->header_label, tile,
            stage_count, (long long)I->limit);
  result = 1;

cleanup:
  nyr_inst_buf_free(&out);
  free(hout_to_eout_map);
  free(phi_final);
  free(phi_hk);
  free(h_out_escapes);
  free(h_out_nexts);
  free(h_out_inits);
  free(h_out_phis);
  free(lane_map);
  free(bk_map);
  free(p_tile_map);
  free(in_O);
  free(defs);
  nyr_cfg_free(&cfg);
  return result;
}

#undef VRT_REJECT

bool nyr_vec_reg_tile(nyr_func_t *f) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_REG_TILE");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || f->len < 16 || f->next_value <= 0 || !nyr_has_loop(f))
    return true;
  bool has_vec4_store = false;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_VEC4_STORE_F64) {
      has_vec4_store = true;
      break;
    }
  if (!has_vec4_store)
    return true;

  if (!nyr_alias_analysis(f))
    return false;

  int64_t done[VRT_MAX_DONE];
  size_t ndone = 0;
  for (int round = 0; round < 8; ++round) {
    nyr_scev_info_t info = {0};
    if (!nyr_scev_analyze(f, &info))
      return true;
    bool changed = false;
    for (size_t ii = 0; ii < info.count && !changed; ++ii) {
      const nyr_scev_loop_t *I = &info.loops[ii];
      if (!I->init_is_const || !I->limit_is_const || I->step != 4 ||
          I->predicate != NYIR_CMP_LT)
        continue;
      bool seen = false;
      for (size_t d = 0; d < ndone; ++d)
        if (done[d] == I->header_label)
          seen = true;
      if (seen || ndone == VRT_MAX_DONE)
        continue;
      for (size_t oi = 0; oi < info.count && !changed; ++oi) {
        if (oi == ii)
          continue;
        const nyr_scev_loop_t *O = &info.loops[oi];
        if (O->header_block >= I->preheader_block ||
            O->latch_block <= I->latch_block)
          continue;
        nyr_func_t cand = {0};
        if (!nyr_ir_func_clone(f, &cand))
          break;
        int r = vrt_try(&cand, &info, I, O);
        char err[256] = {0};
        if (r == 1 && nyr_ir_verify(&cand, err, sizeof(err))) {
          nyr_func_replace(f, &cand);
          (void)nyr_alias_analysis(f);
          changed = true;
        } else {
          if (r == 1 && vrt_trace_enabled())
            fprintf(stderr, "vec_reg_tile: verify failed: %s\n", err);
          nyr_ir_func_free(&cand);
        }
      }
      if (ndone < VRT_MAX_DONE)
        done[ndone++] = I->header_label;
    }
    nyr_scev_free(&info);
    if (!changed)
      break;
  }
  return true;
}
