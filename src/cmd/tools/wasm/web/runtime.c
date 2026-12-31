/*
 * Single-threaded NYR browser ABI. Linked only by the web packager.
 * A miss always uses the existing JS import of the same name.
 */
#include <stddef.h>
#include <stdint.h>

typedef int64_t Word;
typedef uint64_t Bits;
typedef uint32_t Addr;

#define NY_TBUF_MAGIC       0x4e59544255464d47LL /* "NYTBUFMG" */
#define NY_TBUF_TUPLE_MAGIC 0x4e59544255465450LL /* "NYTBUFTP" */
#define TBUF_POOL_MAGIC2    0x5442504cu          /* "TBPL" */
#define STR_POOL_MAGIC2     0x5354504cu          /* "STPL" */
#define DICT_GC_MAGIC       0x44494354u          /* "DICT" */

#define TBUF_FLAG_PINNED  0x40000000u
#define TBUF_FLAG_ESCAPED 0x80000000u
#define TBUF_FLAG_LIVE    0x20000000u
#define TBUF_CLASS_MASK   0x0fu

#define STR_FLAG_PINNED   0x40000000u
#define STR_FLAG_LIVE     0x20000000u
#define STR_CLASS_MASK    0x0fu

typedef struct {
  Addr ptr;
  uint32_t stride; /* zero for managed objects; bit 31 set for tuples */
  uint32_t capacity;
} Entry;

#define INDEX_MASK 16383u
static Entry index_cache[16384];

/*
 * Exact 1-bit-per-8-byte managed object bitmap in Wasm linear memory.
 * Dynamically allocated (16 MiB = covers 0..1 GiB) so .bss stays < 1 MiB.
 */
#define OBJ_BITS_BYTES (16u * 1024u * 1024u)
static uint8_t *obj_bits = 0;
static uint32_t obj_bits_meta[2]; /* [base_ptr, byte_len] */

/*
 * Canvas dimensions mirrored from JS to eliminate ny_web_canvas_{width,height} crossings.
 */
static uint32_t canvas_size[2];

/*
 * 8K initial static boxed-float slots (128 KiB .bss, immortal)
 * + dynamically allocated swept float pool (256K slots = 4 MiB + 64 KiB pin/live bitmaps)
 * + up to 14 fallback 4 MiB slabs, + 16K exact-bit intern cache.
 */
#define FLT_INIT_SLOTS 8192u
#define FLT_DYN_SLOTS (1u << 18) /* 262144 slots = 4 MiB */
#define FLT_MAX_SLABS 16u
static _Alignas(16) uint64_t flt_slab[FLT_INIT_SLOTS * 2];
static uint32_t flt_idx = 0;
static uint32_t flt_cur_cap = FLT_INIT_SLOTS;
static uint64_t *flt_cur_slab = flt_slab;
static uint32_t flt_slab_count = 1;
static uint32_t flt_meta[2];
static uint32_t flt_ranges[2 + FLT_MAX_SLABS * 2];
#define FLT_INTERN_MASK 16383u
static uint32_t flt_intern[16384];
static uint64_t *flt_pool = 0;
static uint32_t *flt_pin_bits = 0;  /* 1 bit per slot = 32 KiB (only fallback overflow) */
static uint32_t *flt_live_bits = 0; /* 1 bit per slot = 32 KiB (cleared each GC) */
static uint32_t flt_pool_lo = 0;
static uint32_t flt_pool_hi = 0;
static uint32_t flt_pool_bump = 0;
static uint32_t flt_pool_free = 0xffffffffu;
static uint32_t flt_pool_allocs_since_sweep = 0;

/*
 * Per-dict whole generation (bumped only on clear/merge/reuse) + per-(dict, key_hash)
 * generation (64K slots) + 2-way set-associative 65536-set (131,072 entries = 4 MiB).
 */
#define DICT_GEN_MASK 8191u
#define DICT_KEY_GEN_MASK 65535u
#define DICT_CACHE_SETS 65536u
#define DICT_CACHE_SET_MASK (DICT_CACHE_SETS - 1u)
static uint32_t dict_gen[8192];
static uint32_t dict_key_gen[65536];
typedef struct {
  uint32_t dict;
  uint32_t key;
  uint32_t dict_g;
  uint32_t key_g;
  uint32_t key_slot;
  uint32_t flags; /* 0 = empty, 1 = found (val), 2 = missing (fallback) */
  Word val;
} DictCacheEnt; /* 32 bytes */
static DictCacheEnt *dict_cache = 0;

/*
 * 2-way set-associative 8192-set (16,384 slots) cache for rt_cstr_to_str static pointers.
 */
#define CSTR_CACHE_SETS 8192u
#define CSTR_CACHE_MASK (CSTR_CACHE_SETS - 1u)
static uint32_t cstr_cache_ptr[CSTR_CACHE_SETS * 2u];
static Word cstr_cache_val[CSTR_CACHE_SETS * 2u];

/*
 * Immortal string slab (pre-warmup & i64_small_str) + swept post-warmup str_pool (2 MiB).
 * Both registered in str_ranges so JS ny.isManagedObject recognizes them in O(1).
 */
#define STR_MAX_SLABS 16u
#define STR_SLAB_BYTES (256u * 1024u)
static uint32_t str_ranges[2 + STR_MAX_SLABS * 2];
static uint32_t str_slab_count = 0;
static Addr str_cur_pos = 0;
static Addr str_cur_end = 0;
#define I64_CACHE_LO (-16)
#define I64_CACHE_HI 1024
static Addr i64_small_str[I64_CACHE_HI - I64_CACHE_LO];

/*
 * Swept dynamic string pool: 4 size classes (64, 256, 1024, 4096 bytes), 32-byte header.
 */
#define STR_POOL_CLASSES 4u
#define STR_POOL_BYTES (2u * 1024u * 1024u)
static Addr str_pool_lo = 0;
static Addr str_pool_cur = 0;
static Addr str_pool_hi = 0;
static Addr str_pool_free[STR_POOL_CLASSES];

/*
 * Wasm-native tbuf allocator with 9 power-of-2 size classes (128B..32KiB) and
 * exact remembered-set generational mark-sweep reclamation (enabled post-warmup).
 */
#define TBUF_CLASSES 9u
#define TBUF_SLAB_BYTES (4u * 1024u * 1024u)
#define TBUF_MAX_SLABS 16u
static Addr tbuf_free[TBUF_CLASSES];
static uint32_t tbuf_slab_lo[TBUF_MAX_SLABS];
static uint32_t tbuf_slab_cur[TBUF_MAX_SLABS];
static uint32_t tbuf_slab_hi[TBUF_MAX_SLABS];
static uint32_t tbuf_slab_count = 0;
/*
 * [0:enabled, 1:alloc_bytes, 2:tbuf_slabs, 3:sweeps, 4:tb_lo, 5:tb_hi,
 *  6:flt_lo, 7:flt_hi, 8:str_lo, 9:str_hi, 10:warmup_heap, 11:gc_epoch]
 */
static uint32_t tbuf_ctl[12];

/*
 * Remembered set of old-gen tbufs that have had young pointers written into them.
 * Scanned for live elements (0..count) at GC time — eliminates sticky pinning!
 */
#define OLD_REMSET_CAP 8192u
#define OLD_REMSET_HASH_MASK 16383u
static Addr old_tbuf_remset[OLD_REMSET_CAP];
static uint32_t old_tbuf_seen[16384];
static uint32_t old_tbuf_remset_len = 0;
static uint32_t gc_mark_dirty = 0;

/*
 * Flat Wasm command buffer for ny_web_3d_draw_mesh_f32.
 */
#define DRAW_BUF_CAP 4096u
#define DRAW_DEDUP_SLOTS 4096u
#define DRAW_DEDUP_MASK (DRAW_DEDUP_SLOTS - 1u)
typedef struct {
  float mat[16];     /* 64 bytes */
  uint32_t data;     /* 64 */
  uint32_t count;    /* 68 */
  uint32_t indices;  /* 72 */
  uint32_t idxCount; /* 76 */
  uint32_t flags;    /* 80 */
  uint32_t color;    /* 84 */
} DrawMeshCmd;       /* 88 bytes */
static DrawMeshCmd *draw_buf = 0;
static uint32_t *draw_dedup_gen = 0;
static uint32_t *draw_dedup_idx = 0;
static uint32_t draw_state[4]; /* [active, count, buf_ptr, frame_gen] */

#define HOST(result, name, args)                                               \
  __attribute__((import_module("env"), import_name(#name)))                    \
  extern result host_##name args
HOST(double, rt_tbuf_index_any_f64, (Word, Word));
HOST(Word, rt_tbuf_index_any_raw, (Word, Word));
HOST(Word, rt_tbuf_set_tagged, (Word, Word, Word));
HOST(Word, rt_tbuf_set_i64_raw, (Word, Word, Word));
HOST(Word, rt_tbuf_append_tagged, (Word, Word, Word));
HOST(Word, rt_tbuf_append_i64_raw, (Word, Word));
HOST(Word, rt_tbuf_get, (Word, Word, Word));
HOST(Word, rt_tbuf_get_any, (Word, Word, Word));
HOST(Word, rt_tbuf_is_raw, (Word));
HOST(Word, rt_tbuf_len_raw, (Word));
HOST(Word, rt_tbuf_new_raw, (Word, Word));
HOST(Word, rt_tbuf_clone_raw, (Word));
HOST(Word, rt_list_new_raw, (Word));
HOST(Word, rt_list_set_len_raw, (Word, Word));
HOST(Word, rt_store_item_fast_raw, (Word, Word, Word));
HOST(Word, rt_value_get_tagged, (Word, Word, Word));
HOST(double, rt_value_get_f64, (Word, Word, Word));
HOST(Word, rt_value_index_read_tagged, (Word, Word, Word));
HOST(Word, rt_value_get_index_raw, (Word, Word, Word));
HOST(Word, rt_value_index_read_raw, (Word, Word, Word));
HOST(Word, rt_value_set_tagged, (Word, Word, Word));
HOST(Word, rt_native_has_tag, (Word, Word));
HOST(Word, rt_value_tag, (Word));
HOST(Word, rt_len, (Word));
HOST(Word, rt_cstr_len, (Word));
HOST(double, rt_any_to_f64, (Word));
HOST(Word, rt_any_to_cstr, (Word));
HOST(Word, rt_any_add, (Word, Word));
HOST(Word, rt_any_sub, (Word, Word));
HOST(Word, rt_any_mul, (Word, Word));
HOST(Word, rt_any_div, (Word, Word));
HOST(Word, rt_any_eq, (Word, Word));
HOST(Word, rt_any_lt, (Word, Word));
HOST(Word, rt_any_le, (Word, Word));
HOST(Word, rt_untag, (Word));
HOST(Word, rt_is_float_obj, (Word));
HOST(Word, rt_flt_is_inf, (Word));
HOST(Word, rt_flt_box_val, (Word));
HOST(Word, rt_flt_atan2, (Word, Word));
HOST(Word, rt_flt_floor, (Word));
HOST(Word, rt_flt_ceil, (Word));
HOST(Word, rt_flt_round, (Word));
HOST(Word, rt_flt_fmod, (Word, Word));
HOST(double, rt_sin_f64, (double));
HOST(double, rt_cos_f64, (double));
HOST(double, rt_load32_f64, (Word, Word));
HOST(Word, rt_store32_f64, (Word, Word, double));
HOST(Word, rt_dict_get_str_raw, (Word, Word, Word));
HOST(Word, rt_dict_get_raw, (Word, Word, Word));
HOST(Word, rt_contains_raw, (Word, Word));
HOST(Word, rt_cstr_to_str, (Word));
HOST(Word, rt_cstr_concat, (Word, Word));
HOST(Word, rt_i64_to_cstr_raw, (Word));
HOST(Word, rt_flt_is_nan, (Word));
HOST(Word, rt_cstr_eq, (Word, Word));
HOST(Word, rt_simd_mat4_mul, (Word, Word, Word));
HOST(Word, rt_copy_mem_raw, (Word, Word, Word));
HOST(Word, rt_free_local_if_ne, (Word, Word));
HOST(Addr, ny_web_alloc_flt_slab, (uint32_t));
HOST(Word, ny_web_canvas_width, (void));
HOST(Word, ny_web_canvas_height, (void));
HOST(Word, ny_web_3d_draw_mesh_f32, (Word, Word, Word, Word, Word, Word, Word));
HOST(void, ny_web_3d_flush_meshes, (uint32_t, uint32_t));

__attribute__((export_name("__ny_web_index")))
Addr web_index(void) { return (Addr)index_cache; }

__attribute__((export_name("__ny_web_canvas_size")))
Addr web_canvas_size(void) { return (Addr)canvas_size; }

__attribute__((export_name("__ny_web_obj_bits")))
Addr web_obj_bits(void) {
  if (!obj_bits) {
    const Addr base = host_ny_web_alloc_flt_slab(OBJ_BITS_BYTES);
    if (base) {
      obj_bits = (uint8_t *)base;
      __builtin_memset(obj_bits, 0, OBJ_BITS_BYTES);
      obj_bits_meta[0] = base;
      obj_bits_meta[1] = OBJ_BITS_BYTES;
    }
  }
  return (Addr)obj_bits_meta;
}

__attribute__((export_name("__ny_web_flt_range")))
Addr web_flt_range(void) {
  flt_meta[0] = (Addr)flt_slab;
  flt_meta[1] = (Addr)(flt_slab + (uint64_t)FLT_INIT_SLOTS * 2);
  flt_ranges[0] = flt_slab_count;
  flt_ranges[1] = 0;
  flt_ranges[2] = flt_meta[0];
  flt_ranges[3] = flt_meta[1];
  return (Addr)flt_meta;
}

__attribute__((export_name("__ny_web_flt_ranges")))
Addr web_flt_ranges(void) {
  flt_ranges[0] = flt_slab_count;
  flt_ranges[1] = 0;
  flt_ranges[2] = (Addr)flt_slab;
  flt_ranges[3] = (Addr)(flt_slab + (uint64_t)FLT_INIT_SLOTS * 2);
  return (Addr)flt_ranges;
}

__attribute__((export_name("__ny_web_str_ranges")))
Addr web_str_ranges(void) { return (Addr)str_ranges; }

__attribute__((export_name("__ny_web_dict_gen")))
Addr web_dict_gen(void) { return (Addr)dict_gen; }

__attribute__((export_name("__ny_web_dict_key_gen")))
Addr web_dict_key_gen(void) { return (Addr)dict_key_gen; }

__attribute__((export_name("__ny_web_dict_cache")))
Addr web_dict_cache(void) {
  if (!dict_cache) {
    const uint32_t bytes = DICT_CACHE_SETS * 2u * (uint32_t)sizeof(DictCacheEnt);
    const Addr base = host_ny_web_alloc_flt_slab(bytes);
    if (base) {
      dict_cache = (DictCacheEnt *)base;
      __builtin_memset(dict_cache, 0, bytes);
    }
  }
  return (Addr)dict_cache;
}

__attribute__((export_name("__ny_web_dict_cache_v2")))
uint32_t web_dict_cache_v2(void) { return 1u; }

__attribute__((export_name("__ny_web_cstr_cache")))
Addr web_cstr_cache(void) { return (Addr)cstr_cache_ptr; }

__attribute__((export_name("__ny_web_cstr_cache_vals")))
Addr web_cstr_cache_vals(void) { return (Addr)cstr_cache_val; }

__attribute__((export_name("__ny_web_draw_state")))
Addr web_draw_state(void) { return (Addr)draw_state; }

__attribute__((export_name("__ny_web_tbuf_ctl")))
Addr web_tbuf_ctl(void) { return (Addr)tbuf_ctl; }

Word ny_web_canvas_width(void) {
  return canvas_size[0] ? (Word)canvas_size[0] : host_ny_web_canvas_width();
}

Word ny_web_canvas_height(void) {
  return canvas_size[1] ? (Word)canvas_size[1] : host_ny_web_canvas_height();
}

static inline Bits limit(void) {
  return (Bits)__builtin_wasm_memory_size(0) << 16;
}

static inline Word load(Addr p) { return *(const Word *)p; }
static inline double number(Addr p) { return *(const double *)p; }

static inline int in_flt_slab(Bits ptr) {
  const Bits b0 = (Bits)(Addr)flt_slab;
  const Bits e0 = b0 + (Bits)FLT_INIT_SLOTS * 16;
  if (ptr >= b0 && ptr < e0 && ((ptr - b0) & 15) == 8)
    return 1;
  if (flt_pool && ptr >= (Bits)flt_pool_lo && ptr < (Bits)flt_pool_hi &&
      ((ptr - (Bits)flt_pool_lo) & 15) == 8)
    return 1;
  const uint32_t n = flt_slab_count;
  for (uint32_t i = 1; i < n; ++i) {
    const Bits bi = (Bits)flt_ranges[2 + i * 2];
    const Bits ei = (Bits)flt_ranges[3 + i * 2];
    if (ptr >= bi && ptr < ei && ((ptr - bi) & 15) == 8)
      return 1;
  }
  return 0;
}

static inline int in_str_pool(Bits ptr) {
  return str_pool_lo && ptr >= (Bits)str_pool_lo + 32 && ptr < (Bits)str_pool_cur && !(ptr & 15);
}

static inline int in_str_slab(Bits ptr) {
  if (in_str_pool(ptr))
    return 1;
  const uint32_t n = str_slab_count;
  for (uint32_t i = 0; i < n; ++i) {
    const Bits bi = (Bits)str_ranges[2 + i * 2];
    const Bits ei = (Bits)str_ranges[3 + i * 2];
    if (ptr >= bi + 16 && ptr < ei && !(ptr & 7))
      return 1;
  }
  return 0;
}

static inline int in_tbuf_pool(Bits ptr) {
  if (!tbuf_slab_count || ptr < (Bits)tbuf_ctl[4] + 48 || ptr >= (Bits)tbuf_ctl[5] || (ptr & 15))
    return 0;
  const uint32_t n = tbuf_slab_count;
  for (uint32_t i = 0; i < n; ++i) {
    if (ptr >= (Bits)tbuf_slab_lo[i] + 48 && ptr < (Bits)tbuf_slab_cur[i])
      return 1;
  }
  return 0;
}

static inline int is_young_val(Word v) {
  if (v <= 8 || (v & 7))
    return 0;
  const Bits u = (Bits)v;
  if (flt_pool && u >= (Bits)flt_pool_lo && u < (Bits)flt_pool_hi)
    return 1;
  if (tbuf_slab_count && u >= (Bits)tbuf_ctl[4] + 48 && u < (Bits)tbuf_ctl[5])
    return 1;
  if (str_pool_lo && u >= (Bits)str_pool_lo + 32 && u < (Bits)str_pool_cur)
    return 1;
  if (tbuf_ctl[10] && u >= (Bits)tbuf_ctl[10] && u + 8 <= limit() &&
      *(const uint32_t *)(Addr)u == DICT_GC_MAGIC)
    return 1;
  return 0;
}

static inline void fallback_pin_young(Word v) {
  if (v <= 8 || (v & 7))
    return;
  const Bits u = (Bits)v;
  if (flt_pool && u >= (Bits)flt_pool_lo && u < (Bits)flt_pool_hi && ((u - (Bits)flt_pool_lo) & 15) == 8) {
    const uint32_t idx = ((uint32_t)u - flt_pool_lo) >> 4;
    flt_pin_bits[idx >> 5] |= 1u << (idx & 31u);
    return;
  }
  if (in_tbuf_pool(u)) {
    uint32_t *hdr = (uint32_t *)((Addr)v - 48);
    if (hdr[1] == TBUF_POOL_MAGIC2)
      hdr[0] |= TBUF_FLAG_PINNED;
    return;
  }
  if (in_str_pool(u)) {
    uint32_t *hdr = (uint32_t *)((Addr)v - 32);
    if (hdr[1] == STR_POOL_MAGIC2)
      hdr[0] |= STR_FLAG_PINNED;
  }
}

__attribute__((export_name("__ny_web_gc_rem_tbuf")))
void web_gc_rem_tbuf(uint32_t p) {
  if (!p || in_tbuf_pool((Bits)p))
    return;
  const uint32_t h = ((p * 0x9e3779b1u) ^ (p >> 16)) & OLD_REMSET_HASH_MASK;
  if (old_tbuf_seen[h] == p)
    return;
  if (old_tbuf_remset_len < OLD_REMSET_CAP) {
    /*
     * Linear dedup check if hash slot collided
     */
    if (old_tbuf_seen[h] != 0) {
      for (uint32_t i = 0; i < old_tbuf_remset_len; ++i) {
        if (old_tbuf_remset[i] == p) {
          old_tbuf_seen[h] = p;
          return;
        }
      }
    }
    old_tbuf_seen[h] = p;
    old_tbuf_remset[old_tbuf_remset_len++] = p;
  }
}

static inline void remember_old_tbuf_write(Addr old_tbuf, Word value) {
  if (!is_young_val(value))
    return;
  if (old_tbuf_remset_len < OLD_REMSET_CAP) {
    web_gc_rem_tbuf(old_tbuf);
  } else {
    fallback_pin_young(value);
  }
}

__attribute__((export_name("__ny_web_pin_flt")))
void web_pin_flt(uint32_t p) {
  fallback_pin_young((Word)p);
}

static inline int in_obj_bits(Bits ptr) {
  if (!obj_bits || ptr < 16 || (ptr & 7))
    return 0;
  const uint32_t bit = (uint32_t)(ptr >> 3);
  const uint32_t byte_i = bit >> 3;
  return byte_i < OBJ_BITS_BYTES && (obj_bits[byte_i] & (1u << (bit & 7u))) != 0;
}

static inline const Entry *lookup(Bits ptr) {
  const Entry *e = &index_cache[(ptr >> 3) & INDEX_MASK];
  return ptr >= 32 && !(ptr & 7) && e->ptr == ptr && ptr + 8 <= limit() ? e : 0;
}

static inline void index_record(Addr ptr, uint32_t stride, uint32_t capacity) {
  if (ptr < 32 || (ptr & 7))
    return;
  Entry *e = &index_cache[(ptr >> 3) & INDEX_MASK];
  e->ptr = ptr;
  e->stride = stride;
  e->capacity = capacity;
}

static inline void index_evict(Addr ptr) {
  Entry *e = &index_cache[(ptr >> 3) & INDEX_MASK];
  if (e->ptr == ptr)
    e->ptr = 0;
}

static inline Word count(const Entry *e) {
  if (!e)
    return -1;
  const uint32_t s = e->stride & 0x7fffffffu;
  if (s != 8 && s != 24)
    return -1;
  const Addr p = e->ptr;
  const Word m = load(p - 32);
  if ((m != NY_TBUF_MAGIC && m != NY_TBUF_TUPLE_MAGIC) ||
      load(p - 16) != (Word)s || load(p - 8) != (Word)e->capacity ||
      p + (Bits)e->capacity * s > limit())
    return -1;
  const Bits n = (Bits)load(p - 24);
  return n <= e->capacity ? (Word)n : -1;
}

static inline Word tbuf_info(Bits ptr, uint32_t *out_stride, uint32_t *out_cap, int *out_tuple) {
  if (ptr < 32 || (ptr & 7) || ptr > limit())
    return -1;
  const Entry *e = lookup(ptr);
  if (e) {
    const Word n = count(e);
    if (n >= 0) {
      if (out_stride) *out_stride = e->stride & 0x7fffffffu;
      if (out_cap) *out_cap = e->capacity;
      if (out_tuple) *out_tuple = (e->stride & 0x80000000u) ? 1 : 0;
      return n;
    }
    return -1;
  }
  const Addr p = (Addr)ptr;
  const Word m = load(p - 32);
  if (m != NY_TBUF_MAGIC && m != NY_TBUF_TUPLE_MAGIC)
    return -1;
  const Word s = load(p - 16);
  if (s != 8 && s != 24)
    return -1;
  const Word cap = load(p - 8);
  if (cap < 0 || cap > 0x10000000LL || p + (Bits)cap * (Bits)s > limit())
    return -1;
  const Word n = load(p - 24);
  if (n < 0 || n > cap)
    return -1;
  if (out_stride) *out_stride = (uint32_t)s;
  if (out_cap) *out_cap = (uint32_t)cap;
  if (out_tuple) *out_tuple = (m == NY_TBUF_TUPLE_MAGIC) ? 1 : 0;
  return n;
}

static inline Word managed_tag(Bits ptr) {
  if (ptr <= 8 || (ptr & 7) || ptr + 8 > limit())
    return 0;
  if (in_flt_slab(ptr))
    return load((Addr)ptr - 8) == 110 ? 110 : 0;
  if (in_str_slab(ptr))
    return load((Addr)ptr - 8) == 120 ? 120 : 0;
  const Entry *e = lookup(ptr);
  if (e) {
    if (!e->stride)
      return load(e->ptr - 8);
    if (count(e) >= 0)
      return (e->stride & 0x80000000u) ? 103 : 100;
    return 0;
  }
  if (in_obj_bits(ptr))
    return load((Addr)ptr - 8);
  if (ptr >= 32) {
    int is_tup = 0;
    if (tbuf_info(ptr, 0, 0, &is_tup) >= 0)
      return is_tup ? 103 : 100;
  }
  return 0;
}

static inline Addr element(Word buf, Word i, uint32_t *stride) {
  uint32_t s = 0, cap = 0;
  const Word n = tbuf_info((Bits)buf, &s, &cap, 0);
  if (n < 0 || i < 0 || i >= n)
    return 0;
  *stride = s;
  return (Addr)buf + (Addr)i * s;
}

/*
 * Boxed float intern cache + swept dynamic float pool (zero growth post-warmup).
 */
Word rt_flt_box_val(Word bits) {
  const Bits b = (Bits)bits;
  const uint32_t h = (uint32_t)((b ^ (b >> 32) ^ (b >> 17)) * 0x9e3779b1u) & FLT_INTERN_MASK;
  const Addr cached = flt_intern[h];
  if (cached && *(const Word *)(cached - 8u) == 110 && *(const Bits *)cached == b)
    return (Word)cached;

  if (tbuf_ctl[0]) {
    if (!flt_pool) {
      const uint32_t slab_bytes = FLT_DYN_SLOTS * 16u;
      const uint32_t bits_bytes = (FLT_DYN_SLOTS >> 3); /* 32 KiB */
      const Addr base = host_ny_web_alloc_flt_slab(slab_bytes + bits_bytes * 2u);
      if (base > 0) {
        flt_pool = (uint64_t *)base;
        flt_pool_lo = base;
        flt_pool_hi = base + slab_bytes;
        flt_pin_bits = (uint32_t *)(base + slab_bytes);
        flt_live_bits = (uint32_t *)(base + slab_bytes + bits_bytes);
        __builtin_memset(flt_pin_bits, 0, bits_bytes * 2u);
        tbuf_ctl[6] = flt_pool_lo;
        tbuf_ctl[7] = flt_pool_hi;
        if (flt_slab_count < FLT_MAX_SLABS) {
          const uint32_t si = flt_slab_count++;
          flt_ranges[2 + si * 2] = flt_pool_lo;
          flt_ranges[3 + si * 2] = flt_pool_hi;
          flt_ranges[0] = flt_slab_count;
        }
      }
    }
    if (flt_pool) {
      uint32_t idx;
      if (flt_pool_free != 0xffffffffu) {
        idx = flt_pool_free;
        flt_pool_free = (uint32_t)flt_pool[idx * 2u + 1u];
      } else if (flt_pool_bump < FLT_DYN_SLOTS) {
        idx = flt_pool_bump++;
      } else {
        goto fallback_slab;
      }
      flt_pool_allocs_since_sweep++;
      tbuf_ctl[1] += 16u;
      flt_pool[idx * 2u] = 110;
      flt_pool[idx * 2u + 1u] = b;
      const Addr p = (Addr)&flt_pool[idx * 2u + 1u];
      flt_intern[h] = p;
      return (Word)p;
    }
  }

fallback_slab:
  if (flt_idx >= flt_cur_cap && flt_slab_count < FLT_MAX_SLABS) {
    const Addr base = host_ny_web_alloc_flt_slab(FLT_DYN_SLOTS * 16u);
    if (base > 0) {
      const uint32_t si = flt_slab_count++;
      flt_ranges[2 + si * 2] = base;
      flt_ranges[3 + si * 2] = base + FLT_DYN_SLOTS * 16u;
      flt_ranges[0] = flt_slab_count;
      flt_cur_slab = (uint64_t *)base;
      flt_cur_cap = FLT_DYN_SLOTS;
      flt_idx = 0;
    }
  }
  if (flt_idx < flt_cur_cap) {
    const uint32_t i = flt_idx++;
    flt_cur_slab[i * 2] = 110;
    flt_cur_slab[i * 2 + 1] = b;
    const Addr p = (Addr)&flt_cur_slab[i * 2 + 1];
    flt_intern[h] = p;
    return (Word)p;
  }
  return host_rt_flt_box_val(bits);
}

static inline int is_fn_value(Bits u) {
  if (u < 0x60000000ULL)
    return 0;
  const Bits low = u & 0x83ffffffffffffffULL;
  return low >= 0x60000000ULL && low < 0x80000000ULL && !(low & 1ULL);
}

double rt_tbuf_index_any_f64(Word buf, Word i) {
  uint32_t stride;
  const Addr base = element(buf, i, &stride);
  if (base) {
    const Word v = load(base);
    const Word tag = stride == 24 ? load(base + 16) : 0;
    if (tag == 1 || tag == 3)
      return (double)v;
    if (tag == 110 || stride == 8) {
      const int candidate = v <= INT32_MAX && (Bits)v < limit() &&
          (stride == 8 ? v >= 4096 && !(v & 1) : v > 8 && !(v & 7));
      if (!candidate)
        return stride == 8 ? (double)v : number(base);
      if (managed_tag((Bits)v) == 110)
        return number((Addr)v);
      if (obj_bits && (Bits)v < (Bits)OBJ_BITS_BYTES * 64ULL)
        return stride == 8 ? (double)v : number(base);
    }
  }
  return host_rt_tbuf_index_any_f64(buf, i);
}

Word rt_tbuf_index_any_raw(Word buf, Word i) {
  uint32_t stride;
  const Addr base = element(buf, i, &stride);
  if (base) {
    const Word v = load(base);
    const Word tag = stride == 24 ? load(base + 16) : 0;
    if (tag == 1 || tag == 3 || (!tag && v > -4096 && v < 4096))
      return !tag && !v && stride == 24 ? 0 : (Word)(((Bits)v << 1) | 1);
    if (stride == 8) {
      if (is_fn_value((Bits)v))
        return v;
      if (v >= 4096 && !(v & 1) && (Bits)v < limit()) {
        if (in_flt_slab((Bits)v) || managed_tag((Bits)v) != 0)
          return v;
        if (obj_bits && (Bits)v < (Bits)OBJ_BITS_BYTES * 64ULL)
          return (Word)(((Bits)v << 1) | 1);
        return host_rt_tbuf_index_any_raw(buf, i);
      }
      return (Word)(((Bits)v << 1) | 1);
    }
    if (tag == 110) {
      if (managed_tag((Bits)v) == 110)
        return v;
      if (v > 8 && !(v & 7) && (Bits)v < limit() && (!obj_bits || (Bits)v >= (Bits)OBJ_BITS_BYTES * 64ULL))
        return host_rt_tbuf_index_any_raw(buf, i);
      return rt_flt_box_val(v);
    }
    if (tag == 120 || tag == 121) {
      const Word mtag = managed_tag((Bits)v);
      if (mtag == 120 || mtag == 121)
        return v;
    } else if (tag) {
      return v;
    } else {
      if (is_fn_value((Bits)v))
        return v;
      if (v >= 4096 && !(v & 1) && (Bits)v < limit()) {
        if (in_flt_slab((Bits)v) || managed_tag((Bits)v) != 0)
          return v;
        if (obj_bits && (Bits)v < (Bits)OBJ_BITS_BYTES * 64ULL)
          return (Word)(((Bits)v << 1) | 1);
        return host_rt_tbuf_index_any_raw(buf, i);
      }
      return (Word)(((Bits)v << 1) | 1);
    }
  }
  return host_rt_tbuf_index_any_raw(buf, i);
}

Word rt_tbuf_get(Word buf, Word i, Word fallback) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)buf, &stride, &cap, 0);
  if (n >= 0) {
    if (i < 0)
      i += n;
    if (i < 0 || i >= n)
      return fallback;
    const Addr base = (Addr)buf + (Addr)i * stride;
    const Word v = load(base);
    if (stride == 8)
      return v;
    const Word tag = load(base + 16);
    if (tag == 110) {
      if (managed_tag((Bits)v) == 110)
        return v;
      if (v > 8 && !(v & 7) && (Bits)v < limit() && (!obj_bits || (Bits)v >= (Bits)OBJ_BITS_BYTES * 64ULL))
        return host_rt_tbuf_get(buf, i, fallback);
      return rt_flt_box_val(v);
    }
    if (tag == 120 || tag == 121) {
      const Word mt = managed_tag((Bits)v);
      if (mt == 120 || mt == 121)
        return v;
      return host_rt_tbuf_get(buf, i, fallback);
    }
    return v;
  }
  return host_rt_tbuf_get(buf, i, fallback);
}

Word rt_native_has_tag(Word v, Word want) {
  if (v <= 8 || (v & 1) || (Bits)v > limit())
    return 2;
  if (want >= 0 && want <= INT32_MAX) {
    if ((want < 100 || want > 150) && (want & 1))
      want >>= 1;
    const Word tag = managed_tag((Bits)v);
    if (tag > 0)
      return tag == want || (tag == 120 && want == 121) ? 8 : 2;
    if (obj_bits && (Bits)v < (Bits)OBJ_BITS_BYTES * 64ULL)
      return 2;
  }
  return host_rt_native_has_tag(v, want);
}

Word rt_value_tag(Word v) {
  if (!v)
    return 0;
  if (v & 1)
    return 1;
  if (v == 2 || v == 8)
    return 3;
  const Word tag = managed_tag((Bits)v);
  if (tag > 0)
    return tag == 121 ? 120 : tag;
  if (obj_bits && v > 8 && (Bits)v < (Bits)OBJ_BITS_BYTES * 64ULL && (Bits)v < limit())
    return 3;
  return host_rt_value_tag(v);
}

Word rt_len(Word v) {
  const Word tn = tbuf_info((Bits)v, 0, 0, 0);
  if (tn >= 0)
    return tn;
  if (in_str_slab((Bits)v)) {
    const Word n = load((Addr)v - 16);
    return (n & 1) ? (n >> 1) : n;
  }
  const Word tag = managed_tag((Bits)v);
  if (tag == 101 || (tag >= 120 && tag <= 122)) {
    const Word n = load((Addr)v - 16);
    return (n & 1) ? (n >> 1) : n;
  }
  if (v == 0 || (v & 1))
    return 0;
  return host_rt_len(v);
}

Word rt_tbuf_len_raw(Word buf) {
  const Word n = tbuf_info((Bits)buf, 0, 0, 0);
  if (n >= 0)
    return n;
  return host_rt_tbuf_len_raw(buf);
}

double rt_any_to_f64(Word v) {
  if (v & 1)
    return (double)(v >> 1);
  if (managed_tag((Bits)v) == 110)
    return number((Addr)v);
  return host_rt_any_to_f64(v);
}

Word rt_len_strict(Word v) { return rt_len(v); }
Word rt_tbuf_index_any(Word b, Word i) { return rt_tbuf_index_any_raw(b, i); }
double rt_tbuf_index_f64(Word b, Word i) { return rt_tbuf_index_any_f64(b, i); }
Word rt_i64_min(Word a, Word b) { return a < b ? a : b; }
Word rt_i64_max(Word a, Word b) { return a > b ? a : b; }

Word rt_copy_mem_raw(Word dest, Word src, Word n) {
  if (n <= 0)
    return dest;
  if (!src || !dest)
    return host_rt_copy_mem_raw(dest, src, n);
  if (src > 0 && dest > 0 && (Bits)src + (Bits)n <= limit() && (Bits)dest + (Bits)n <= limit())
    __builtin_memmove((void *)(Addr)dest, (void *)(Addr)src, (Addr)n);
  return dest;
}

/*
 * Wasm-native tbuf allocator & exact remembered-set generational GC
 */
static inline uint32_t tbuf_size_class(uint32_t total_bytes) {
  uint32_t c = 0;
  uint32_t sz = 128;
  while (sz < total_bytes && c < TBUF_CLASSES) {
    sz <<= 1;
    c++;
  }
  return c;
}

static Addr tbuf_pool_alloc(uint32_t n, uint32_t cap, uint32_t stride) {
  const uint32_t payload_bytes = cap * stride;
  const uint32_t need = 48u + payload_bytes;
  if (need > 32768u)
    return 0;
  const uint32_t cls = tbuf_size_class(need);
  if (cls >= TBUF_CLASSES)
    return 0;
  const uint32_t blk_bytes = 128u << cls;
  Addr blk = tbuf_free[cls];
  if (blk) {
    tbuf_free[cls] = *(uint32_t *)(blk + 8);
  } else {
    uint32_t si = tbuf_slab_count;
    if (si == 0 || tbuf_slab_cur[si - 1] + blk_bytes > tbuf_slab_hi[si - 1]) {
      if (si >= TBUF_MAX_SLABS)
        return 0;
      const Addr base = host_ny_web_alloc_flt_slab(TBUF_SLAB_BYTES);
      if (!base)
        return 0;
      tbuf_slab_lo[si] = base;
      tbuf_slab_cur[si] = base;
      tbuf_slab_hi[si] = base + TBUF_SLAB_BYTES;
      tbuf_slab_count = si + 1;
      tbuf_ctl[2] = tbuf_slab_count;
      if (tbuf_ctl[4] == 0 || base < tbuf_ctl[4]) tbuf_ctl[4] = base;
      if (base + TBUF_SLAB_BYTES > tbuf_ctl[5]) tbuf_ctl[5] = base + TBUF_SLAB_BYTES;
      si = tbuf_slab_count;
    }
    blk = tbuf_slab_cur[si - 1];
    tbuf_slab_cur[si - 1] = blk + blk_bytes;
  }
  tbuf_ctl[1] += blk_bytes;
  uint32_t *hdr = (uint32_t *)blk;
  hdr[0] = cls;
  hdr[1] = TBUF_POOL_MAGIC2;
  hdr[2] = blk_bytes;
  hdr[3] = 0;
  const Addr p = blk + 48u;
  *(Word *)(p - 32) = NY_TBUF_MAGIC;
  *(Word *)(p - 24) = (Word)n;
  *(Word *)(p - 16) = (Word)stride;
  *(Word *)(p - 8) = (Word)cap;
  __builtin_memset((void *)p, 0, payload_bytes);
  index_record(p, stride, cap);
  return p;
}

Word rt_tbuf_new_raw(Word count, Word elemSize) {
  if (tbuf_ctl[0] && (elemSize == 8 || elemSize == 24) && count >= 0 && count <= 1024) {
    const uint32_t n = (uint32_t)count;
    const uint32_t cap = n < 8u ? 8u : n;
    const Addr p = tbuf_pool_alloc(n, cap, (uint32_t)elemSize);
    if (p)
      return (Word)p;
  }
  return host_rt_tbuf_new_raw(count, elemSize);
}

Word rt_list_new_raw(Word capacity) {
  if (tbuf_ctl[0] && capacity >= 0 && capacity <= 2048) {
    const uint32_t cap = capacity < 8 ? 8u : (uint32_t)capacity;
    const Addr p = tbuf_pool_alloc(0, cap, 8u);
    if (p)
      return (Word)p;
  }
  return host_rt_list_new_raw(capacity);
}

Word rt_tbuf_clone_raw(Word buffer) {
  if (tbuf_ctl[0]) {
    uint32_t stride = 0, cap = 0;
    int is_tuple = 0;
    const Word n = tbuf_info((Bits)buffer, &stride, &cap, &is_tuple);
    if (n >= 0 && is_tuple == 0 && (stride == 8 || stride == 24)) {
      const uint32_t new_cap = cap < 8u ? 8u : cap;
      const Addr dst = tbuf_pool_alloc((uint32_t)n, new_cap, stride);
      if (dst) {
        if (n > 0)
          __builtin_memcpy((void *)dst, (const void *)(Addr)buffer, (Addr)n * stride);
        return (Word)dst;
      }
    }
  }
  return host_rt_tbuf_clone_raw(buffer);
}

Word rt_free_local_if_ne(Word value, Word keep) {
  if (!value || value == keep || (value & 15) || !tbuf_slab_count)
    return 0;
  if (in_tbuf_pool((Bits)value)) {
    const Addr p = (Addr)value;
    const Addr blk = p - 48u;
    uint32_t *hdr = (uint32_t *)blk;
    if (hdr[1] == TBUF_POOL_MAGIC2 &&
        !(hdr[0] & (TBUF_FLAG_PINNED | TBUF_FLAG_ESCAPED)) &&
        load(p - 32) == NY_TBUF_MAGIC) {
      const uint32_t cls = hdr[0] & TBUF_CLASS_MASK;
      *(Word *)(p - 32) = 0;
      hdr[1] = 0;
      index_evict(p);
      hdr[2] = tbuf_free[cls];
      tbuf_free[cls] = blk;
      return 1;
    }
  }
  return 0;
}

static inline void gc_try_mark_addr(uint32_t v) {
  if (flt_pool && v >= flt_pool_lo && v < flt_pool_hi && ((v - flt_pool_lo) & 15u) == 8u) {
    const uint32_t idx = (v - flt_pool_lo) >> 4;
    flt_live_bits[idx >> 5] |= 1u << (idx & 31u);
    return;
  }
  if (str_pool_lo && v >= str_pool_lo + 32u && v < str_pool_cur && !(v & 15u)) {
    uint32_t *hdr = (uint32_t *)(v - 32u);
    if (hdr[1] == STR_POOL_MAGIC2)
      hdr[0] |= STR_FLAG_LIVE;
    return;
  }
  if (tbuf_slab_count && !(v & 15u) && v >= tbuf_ctl[4] + 48u && v < tbuf_ctl[5] && in_tbuf_pool((Bits)v)) {
    uint32_t *hdr = (uint32_t *)(v - 48u);
    if (hdr[1] == TBUF_POOL_MAGIC2 && !(hdr[0] & TBUF_FLAG_LIVE)) {
      hdr[0] |= TBUF_FLAG_LIVE;
      gc_mark_dirty = 1;
    }
    return;
  }
  if (tbuf_ctl[10] && v >= tbuf_ctl[10] && !(v & 7u) && (Bits)v + 8 <= limit()) {
    uint32_t *dh = (uint32_t *)v;
    if (dh[0] == DICT_GC_MAGIC && dh[1] != tbuf_ctl[11]) {
      dh[1] = tbuf_ctl[11];
      gc_mark_dirty = 1;
    }
  }
}

static void gc_scan_range(Addr lo, Addr hi) {
  const uint32_t warmup = tbuf_ctl[10];
  const uint32_t lim = (uint32_t)limit();
  lo = (lo + 3u) & ~3u;
  hi &= ~3u;
  for (Addr a = lo; a < hi; a += 4u) {
    const uint32_t v = *(const uint32_t *)a;
    if (v >= warmup && v < lim && !(v & 7u))
      gc_try_mark_addr(v);
  }
}

static void gc_scan_static_roots(Addr heap_base) {
  const uint32_t warmup = tbuf_ctl[10];
  const uint32_t lim = (uint32_t)limit();
  /*
   * With --stack-first -z stack-size=1048576, active C stack is [sp .. 1048576).
   */
  volatile uint32_t sp_anchor = 0;
  const Addr sp = (Addr)&sp_anchor;
  const Addr start = sp < 1048576u ? (sp & ~3u) : 0u;
  const Addr skip_lo[7] = {
    (Addr)index_cache, (Addr)flt_slab, (Addr)flt_intern,
    (Addr)cstr_cache_ptr, (Addr)cstr_cache_val,
    (Addr)old_tbuf_remset, (Addr)old_tbuf_seen
  };
  const Addr skip_hi[7] = {
    (Addr)index_cache + (Addr)sizeof(index_cache),
    (Addr)flt_slab + (Addr)sizeof(flt_slab),
    (Addr)flt_intern + (Addr)sizeof(flt_intern),
    (Addr)cstr_cache_ptr + (Addr)sizeof(cstr_cache_ptr),
    (Addr)cstr_cache_val + (Addr)sizeof(cstr_cache_val),
    (Addr)old_tbuf_remset + (Addr)sizeof(old_tbuf_remset),
    (Addr)old_tbuf_seen + (Addr)sizeof(old_tbuf_seen),
  };
  for (Addr a = start; a < heap_base; a += 4u) {
    int skipped = 0;
    for (int s = 0; s < 7; ++s) {
      if (a >= skip_lo[s] && a < skip_hi[s]) {
        a = skip_hi[s] - 4u;
        skipped = 1;
        break;
      }
    }
    if (skipped)
      continue;
    const uint32_t v = *(const uint32_t *)a;
    if (v >= warmup && v < lim && !(v & 7u))
      gc_try_mark_addr(v);
  }
}

static void gc_scan_tbuf_payload(Addr p, Word count_n, Word stride) {
  if ((stride != 8 && stride != 24) || count_n <= 0 || count_n > 1000000)
    return;
  const Bits bytes = (Bits)count_n * (Bits)stride;
  const Bits lim64 = limit();
  if ((Bits)p + bytes > lim64)
    return;
  const uint32_t warmup = tbuf_ctl[10];
  const uint32_t lim = (uint32_t)lim64;
  const Addr pend = p + (Addr)bytes;
  for (Addr a = p; a < pend; a += 8u) {
    const uint32_t lo = *(const uint32_t *)a;
    const uint32_t hi = *(const uint32_t *)(a + 4u);
    if (hi == 0 && lo >= warmup && lo < lim && !(lo & 7u))
      gc_try_mark_addr(lo);
  }
}

__attribute__((export_name("__ny_web_gc_propagate")))
uint32_t web_gc_propagate(void) {
  uint32_t any = 0;
  for (int iter = 0; iter < 16; ++iter) {
    gc_mark_dirty = 0;
    for (uint32_t si = 0; si < tbuf_slab_count; ++si) {
      Addr cur = tbuf_slab_lo[si];
      const Addr end = tbuf_slab_cur[si];
      while (cur < end) {
        uint32_t *hdr = (uint32_t *)cur;
        const uint32_t cls = hdr[0] & TBUF_CLASS_MASK;
        const uint32_t blk_bytes = 128u << cls;
        if (hdr[1] == TBUF_POOL_MAGIC2 &&
            (hdr[0] & (TBUF_FLAG_LIVE | TBUF_FLAG_PINNED | TBUF_FLAG_ESCAPED))) {
          const Addr p = cur + 48u;
          const Word n = load(p - 24);
          const Word stride = load(p - 16);
          const Word cap = load(p - 8);
          if (n > 0 && n <= cap)
            gc_scan_tbuf_payload(p, n, stride);
        }
        cur += blk_bytes;
      }
    }
    if (!gc_mark_dirty)
      break;
    any = 1;
  }
  return any;
}

__attribute__((export_name("__ny_web_gc_mark_ptr")))
void web_gc_mark_ptr(uint32_t p) {
  if (!(p & 7u) && p >= 4096u)
    gc_try_mark_addr(p);
}

__attribute__((export_name("__ny_web_gc_begin")))
uint32_t web_gc_begin(Addr heap_base, Addr async_lo, Addr async_hi) {
  tbuf_ctl[11]++;
  if (tbuf_ctl[11] == 0) tbuf_ctl[11] = 1;
  if (flt_live_bits)
    __builtin_memset(flt_live_bits, 0, FLT_DYN_SLOTS >> 3);

  gc_scan_static_roots(heap_base);
  if (async_hi > async_lo)
    gc_scan_range(async_lo, async_hi);

  /*
   * Scan ONLY current live elements [0..count) of remembered old-gen tbufs!
   */
  const Bits lim = limit();
  for (uint32_t i = 0; i < old_tbuf_remset_len; ++i) {
    const Addr p = old_tbuf_remset[i];
    if (p < 32 || (Bits)p > lim)
      continue;
    const Word m = load(p - 32);
    if (m != NY_TBUF_MAGIC && m != NY_TBUF_TUPLE_MAGIC)
      continue;
    const Word n = load(p - 24);
    const Word stride = load(p - 16);
    const Word cap = load(p - 8);
    if (n > 0 && n <= cap)
      gc_scan_tbuf_payload(p, n, stride);
  }

  web_gc_propagate();
  return tbuf_ctl[11];
}

__attribute__((export_name("__ny_web_gc_finish")))
uint32_t web_gc_finish(void) {
  uint32_t reclaimed = 0;

  /*
   * Sweep tbuf_pool
   */
  for (uint32_t si = 0; si < tbuf_slab_count; ++si) {
    Addr cur = tbuf_slab_lo[si];
    const Addr end = tbuf_slab_cur[si];
    while (cur < end) {
      uint32_t *hdr = (uint32_t *)cur;
      const uint32_t cls = hdr[0] & TBUF_CLASS_MASK;
      const uint32_t blk_bytes = 128u << cls;
      if (hdr[1] == TBUF_POOL_MAGIC2) {
        if (hdr[0] & (TBUF_FLAG_LIVE | TBUF_FLAG_PINNED | TBUF_FLAG_ESCAPED)) {
          hdr[0] &= ~TBUF_FLAG_LIVE;
        } else {
          const Addr p = cur + 48u;
          *(Word *)(p - 32) = 0;
          hdr[1] = 0;
          index_evict(p);
          hdr[2] = tbuf_free[cls];
          tbuf_free[cls] = cur;
          reclaimed += blk_bytes;
        }
      }
      cur += blk_bytes;
    }
  }

  /*
   * Sweep flt_pool
   */
  if (flt_pool && flt_pool_allocs_since_sweep > 0) {
    const uint32_t words = (flt_pool_bump + 31u) >> 5;
    for (uint32_t w = 0; w < words; ++w) {
      const uint32_t keep = flt_pin_bits[w] | flt_live_bits[w];
      uint32_t dead = ~keep;
      while (dead) {
        const uint32_t bit = (uint32_t)__builtin_ctz(dead);
        dead &= dead - 1u;
        const uint32_t idx = (w << 5) | bit;
        if (idx >= flt_pool_bump)
          break;
        if (flt_pool[idx * 2u] == 110) {
          flt_pool[idx * 2u] = 0;
          flt_pool[idx * 2u + 1u] = flt_pool_free;
          flt_pool_free = idx;
          reclaimed += 16u;
        }
      }
    }
    /*
     * Clear intern cache slots pointing to freed flt_pool entries
     */
    for (uint32_t i = 0; i <= FLT_INTERN_MASK; ++i) {
      const Addr cp = flt_intern[i];
      if (cp >= flt_pool_lo && cp < flt_pool_hi && *(const Word *)(cp - 8u) != 110)
        flt_intern[i] = 0;
    }
    flt_pool_allocs_since_sweep = 0;
  }

  /*
   * Sweep str_pool
   */
  if (str_pool_lo) {
    Addr cur = str_pool_lo;
    while (cur < str_pool_cur) {
      uint32_t *hdr = (uint32_t *)cur;
      const uint32_t cls = hdr[0] & STR_CLASS_MASK;
      const uint32_t blk_bytes = 64u << (cls * 2u); /* 64, 256, 1024, 4096 */
      if (hdr[1] == STR_POOL_MAGIC2) {
        if (hdr[0] & (STR_FLAG_LIVE | STR_FLAG_PINNED)) {
          hdr[0] &= ~STR_FLAG_LIVE;
        } else {
          const Addr p = cur + 32u;
          *(Word *)(p - 8) = 0;
          hdr[1] = 0;
          index_evict(p);
          hdr[2] = str_pool_free[cls];
          str_pool_free[cls] = cur;
          reclaimed += blk_bytes;
        }
      }
      cur += blk_bytes;
    }
  }

  tbuf_ctl[1] = 0;
  tbuf_ctl[3]++;
  return reclaimed;
}

/*
 * Legacy single-call entrypoint kept for compatibility
 */
__attribute__((export_name("__ny_web_gc_sweep")))
uint32_t web_gc_sweep(Addr heap_base, Addr async_lo, Addr async_hi) {
  web_gc_begin(heap_base, async_lo, async_hi);
  return web_gc_finish();
}

/*
 * Wasm-native string slab (immortal) + swept str_pool (post-warmup)
 */
static Addr str_slab_alloc(uint32_t len) {
  const uint32_t need = (16u + len + 1u + 15u) & ~15u;
  if (str_cur_pos + need > str_cur_end) {
    if (str_slab_count >= STR_MAX_SLABS)
      return 0;
    const Addr base = host_ny_web_alloc_flt_slab(STR_SLAB_BYTES);
    if (!base)
      return 0;
    const uint32_t si = str_slab_count++;
    str_ranges[2 + si * 2] = base;
    str_ranges[3 + si * 2] = base + STR_SLAB_BYTES;
    str_ranges[0] = str_slab_count;
    str_cur_pos = base;
    str_cur_end = base + STR_SLAB_BYTES;
  }
  const Addr p = str_cur_pos + 16u;
  str_cur_pos += need;
  *(Word *)(p - 16) = (Word)(((Bits)len << 1) | 1);
  *(Word *)(p - 8) = 120;
  index_record(p, 0, 0);
  return p;
}

static Addr str_pool_alloc(uint32_t len) {
  if (!tbuf_ctl[0])
    return str_slab_alloc(len);
  const uint32_t need = 32u + len + 1u;
  uint32_t cls;
  if (need <= 64u) cls = 0;
  else if (need <= 256u) cls = 1;
  else if (need <= 1024u) cls = 2;
  else if (need <= 4096u) cls = 3;
  else return str_slab_alloc(len);

  if (!str_pool_lo) {
    const Addr base = host_ny_web_alloc_flt_slab(STR_POOL_BYTES);
    if (!base)
      return 0;
    str_pool_lo = base;
    str_pool_cur = base;
    str_pool_hi = base + STR_POOL_BYTES;
    tbuf_ctl[8] = str_pool_lo;
    tbuf_ctl[9] = str_pool_hi;
    if (str_slab_count < STR_MAX_SLABS) {
      const uint32_t si = str_slab_count++;
      str_ranges[2 + si * 2] = str_pool_lo;
      str_ranges[3 + si * 2] = str_pool_hi;
      str_ranges[0] = str_slab_count;
    }
  }
  const uint32_t blk_bytes = 64u << (cls * 2u);
  Addr blk = str_pool_free[cls];
  if (blk) {
    str_pool_free[cls] = *(uint32_t *)(blk + 8);
  } else {
    if (str_pool_cur + blk_bytes > str_pool_hi)
      return 0;
    blk = str_pool_cur;
    str_pool_cur += blk_bytes;
  }
  tbuf_ctl[1] += blk_bytes;
  uint32_t *hdr = (uint32_t *)blk;
  hdr[0] = cls;
  hdr[1] = STR_POOL_MAGIC2;
  hdr[2] = blk_bytes;
  hdr[3] = 0;
  const Addr p = blk + 32u;
  *(Word *)(p - 16) = (Word)(((Bits)len << 1) | 1);
  *(Word *)(p - 8) = 120;
  index_record(p, 0, 0);
  return p;
}

Word rt_i64_to_cstr_raw(Word value) {
  const int cached_range = (value >= I64_CACHE_LO && value < I64_CACHE_HI);
  if (cached_range) {
    const uint32_t idx = (uint32_t)(value - I64_CACHE_LO);
    if (i64_small_str[idx])
      return (Word)i64_small_str[idx];
  }
  char tmp[24];
  uint32_t len = 0;
  int neg = 0;
  uint64_t u;
  if (value < 0) {
    neg = 1;
    u = (uint64_t)(-(value + 1)) + 1ULL;
  } else {
    u = (uint64_t)value;
  }
  do {
    tmp[len++] = (char)('0' + (u % 10ULL));
    u /= 10ULL;
  } while (u);
  if (neg)
    tmp[len++] = '-';
  /*
   * Cached integers must be immortal (str_slab); uncached post-warmup ints use swept str_pool.
   */
  const Addr p = cached_range ? str_slab_alloc(len) : str_pool_alloc(len);
  if (!p)
    return host_rt_i64_to_cstr_raw(value);
  char *out = (char *)p;
  for (uint32_t i = 0; i < len; ++i)
    out[i] = tmp[len - 1u - i];
  out[len] = 0;
  if (cached_range)
    i64_small_str[(uint32_t)(value - I64_CACHE_LO)] = p;
  return (Word)p;
}

static inline Word str_len_fast(Word v) {
  if (v <= 8 || (v & 1))
    return -1;
  const Word tag = managed_tag((Bits)v);
  if (tag == 120 || tag == 121) {
    const Word n = load((Addr)v - 16);
    return (n & 1) ? (n >> 1) : n;
  }
  return -1;
}

Word rt_cstr_concat(Word a, Word b) {
  const Word la = str_len_fast(a);
  const Word lb = str_len_fast(b);
  if (la >= 0 && lb >= 0 && la + lb <= 4060) {
    if (la == 0) return b;
    if (lb == 0) return a;
    const Addr p = str_pool_alloc((uint32_t)(la + lb));
    if (p) {
      __builtin_memcpy((void *)p, (const void *)(Addr)a, (Addr)la);
      __builtin_memcpy((void *)(p + (Addr)la), (const void *)(Addr)b, (Addr)lb);
      *((char *)(p + (Addr)(la + lb))) = 0;
      return (Word)p;
    }
  }
  return host_rt_cstr_concat(a, b);
}

Word rt_any_to_cstr(Word v) {
  if (v & 1)
    return rt_i64_to_cstr_raw(v >> 1);
  const Word mt = managed_tag((Bits)v);
  if (mt == 120 || mt == 121)
    return v;
  return host_rt_any_to_cstr(v);
}

Word rt_any_add(Word a, Word b) {
  if ((a & 1) && (b & 1)) {
    const Word sum = (a >> 1) + (b >> 1);
    return (Word)(((Bits)sum << 1) | 1);
  }
  const Word ta = (a & 1) ? 1 : managed_tag((Bits)a);
  const Word tb = (b & 1) ? 1 : managed_tag((Bits)b);
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    const double r = da + db;
    Word bits;
    __builtin_memcpy(&bits, &r, 8);
    return rt_flt_box_val(bits);
  }
  if ((ta == 120 || ta == 121) && (tb == 120 || tb == 121))
    return rt_cstr_concat(a, b);
  return host_rt_any_add(a, b);
}

Word rt_any_sub(Word a, Word b) {
  if ((a & 1) && (b & 1)) {
    const Word diff = (a >> 1) - (b >> 1);
    return (Word)(((Bits)diff << 1) | 1);
  }
  const Word ta = (a & 1) ? 1 : managed_tag((Bits)a);
  const Word tb = (b & 1) ? 1 : managed_tag((Bits)b);
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    const double r = da - db;
    Word bits;
    __builtin_memcpy(&bits, &r, 8);
    return rt_flt_box_val(bits);
  }
  return host_rt_any_sub(a, b);
}

Word rt_any_mul(Word a, Word b) {
  if ((a & 1) && (b & 1)) {
    const Word prod = (a >> 1) * (b >> 1);
    return (Word)(((Bits)prod << 1) | 1);
  }
  const Word ta = (a & 1) ? 1 : managed_tag((Bits)a);
  const Word tb = (b & 1) ? 1 : managed_tag((Bits)b);
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    const double r = da * db;
    Word bits;
    __builtin_memcpy(&bits, &r, 8);
    return rt_flt_box_val(bits);
  }
  return host_rt_any_mul(a, b);
}

Word rt_any_div(Word a, Word b) {
  if ((a & 1) && (b & 1)) {
    const Word rhs = b >> 1;
    if (rhs == 0)
      return 0;
    const Word q = (a >> 1) / rhs;
    return (Word)(((Bits)q << 1) | 1);
  }
  const Word ta = (a & 1) ? 1 : managed_tag((Bits)a);
  const Word tb = (b & 1) ? 1 : managed_tag((Bits)b);
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    const double r = da / db;
    Word bits;
    __builtin_memcpy(&bits, &r, 8);
    return rt_flt_box_val(bits);
  }
  return host_rt_any_div(a, b);
}

Word rt_cstr_eq(Word a, Word b);

Word rt_any_eq(Word a, Word b) {
  if (a == b) {
    if ((a & 1) || a <= 8)
      return 8;
    if (managed_tag((Bits)a) != 110)
      return 8;
    const double d = number((Addr)a);
    return (d == d) ? 8 : 2;
  }
  if ((a & 1) && (b & 1))
    return 2;
  const Word ta = (a & 1) ? 1 : (a <= 8 ? 0 : managed_tag((Bits)a));
  const Word tb = (b & 1) ? 1 : (b <= 8 ? 0 : managed_tag((Bits)b));
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    return da == db ? 8 : 2;
  }
  if ((ta == 120 || ta == 121) && (tb == 120 || tb == 121))
    return rt_cstr_eq(a, b) ? 8 : 2;
  if (ta > 0 && tb > 0 && ta != tb)
    return 2;
  if ((a == 0 || a == 2 || a == 8) && (b == 0 || b == 2 || b == 8))
    return 2;
  if ((a == 0 || a == 2 || a == 8) && tb > 0)
    return 2;
  if ((b == 0 || b == 2 || b == 8) && ta > 0)
    return 2;
  if ((a & 1) && tb > 0 && tb != 110)
    return 2;
  if ((b & 1) && ta > 0 && ta != 110)
    return 2;
  return host_rt_any_eq(a, b);
}

Word rt_any_lt(Word a, Word b) {
  if ((a & 1) && (b & 1))
    return (a >> 1) < (b >> 1) ? 1 : 0;
  const Word ta = (a & 1) ? 1 : managed_tag((Bits)a);
  const Word tb = (b & 1) ? 1 : managed_tag((Bits)b);
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    return da < db ? 1 : 0;
  }
  return host_rt_any_lt(a, b);
}

Word rt_any_le(Word a, Word b) {
  if ((a & 1) && (b & 1))
    return (a >> 1) <= (b >> 1) ? 1 : 0;
  const Word ta = (a & 1) ? 1 : managed_tag((Bits)a);
  const Word tb = (b & 1) ? 1 : managed_tag((Bits)b);
  if ((ta == 110 || ta == 1) && (tb == 110 || tb == 1)) {
    const double da = (ta == 1) ? (double)(a >> 1) : number((Addr)a);
    const double db = (tb == 1) ? (double)(b >> 1) : number((Addr)b);
    return da <= db ? 1 : 0;
  }
  return host_rt_any_le(a, b);
}

Word rt_untag(Word v) {
  if (v & 1)
    return v >> 1;
  if (v == 8)
    return 1;
  if (v == 2 || v == 0)
    return 0;
  if (managed_tag((Bits)v) == 110) {
    const double d = number((Addr)v);
    if (!__builtin_isfinite(d) || d < -9223372036854775808.0 ||
        d >= 9223372036854775808.0)
      return host_rt_untag(v);
    return (Word)d;
  }
  return host_rt_untag(v);
}

Word rt_flt_is_nan(Word v) {
  if (v <= 8 || (v & 1))
    return 2;
  if (managed_tag((Bits)v) == 110) {
    const double d = number((Addr)v);
    return (d != d) ? 8 : 2;
  }
  return host_rt_flt_is_nan(v);
}

Word rt_flt_floor(Word v) {
  const double d = rt_any_to_f64(v);
  const double r = __builtin_floor(d);
  if (__builtin_isfinite(r) && r >= -4611686018427387904.0 && r < 4611686018427387904.0)
    return (Word)(((Bits)(Word)r << 1) | 1);
  return host_rt_flt_floor(v);
}

Word rt_flt_ceil(Word v) {
  const double d = rt_any_to_f64(v);
  const double r = __builtin_ceil(d);
  if (__builtin_isfinite(r) && r >= -4611686018427387904.0 && r < 4611686018427387904.0)
    return (Word)(((Bits)(Word)r << 1) | 1);
  return host_rt_flt_ceil(v);
}

Word rt_flt_round(Word v) {
  const double d = rt_any_to_f64(v);
  const double r = d >= 0.0 ? __builtin_floor(d + 0.5) : -__builtin_floor(-d + 0.5);
  if (__builtin_isfinite(r) && r >= -4611686018427387904.0 && r < 4611686018427387904.0)
    return (Word)(((Bits)(Word)r << 1) | 1);
  return host_rt_flt_round(v);
}

Word rt_flt_fmod(Word a, Word b) {
  const double da = rt_any_to_f64(a);
  const double db = rt_any_to_f64(b);
  if (db == 0.0 || !__builtin_isfinite(da) || !__builtin_isfinite(db))
    return host_rt_flt_fmod(a, b);
  const double q = __builtin_trunc(da / db);
  const double r = da - q * db;
  Word bits;
  __builtin_memcpy(&bits, &r, 8);
  return rt_flt_box_val(bits);
}

/*
 * 2-Way Set-Associative Per-Dict Private Generation + Key-Hash Dict Cache
 */
static inline int dict_key_ascii_hash(uint32_t kp, uint32_t *out_h, uint32_t *out_len) {
  const Bits lim = limit();
  if (kp < 16u || (Bits)kp >= lim)
    return 0;
  uint32_t len = 0;
  const Word mtag = managed_tag((Bits)kp);
  if (mtag == 120 || mtag == 121) {
    const Word n = load((Addr)kp - 16u);
    const Word raw = (n & 1) ? (n >> 1) : n;
    if (raw < 0 || raw > 128 || (Bits)kp + (Bits)raw > lim)
      return 0;
    len = (uint32_t)raw;
  } else {
    const uint32_t max_scan = (lim - (Bits)kp) < 64ULL ? (uint32_t)(lim - (Bits)kp) : 64u;
    const uint8_t *p = (const uint8_t *)(Addr)kp;
    while (len < max_scan && p[len] != 0) {
      if (p[len] >= 128u)
        return 0;
      ++len;
    }
    if (len >= max_scan)
      return 0;
  }
  const uint8_t *p = (const uint8_t *)(Addr)kp;
  uint32_t h = 2166136261u;
  for (uint32_t i = 0; i < len; ++i) {
    const uint8_t c = p[i];
    if (c >= 128u)
      return 0;
    h = (h ^ (uint32_t)c) * 16777619u;
  }
  *out_h = h;
  *out_len = len;
  return 1;
}

static inline int dict_cache_ent_match(const DictCacheEnt *e, uint32_t dp, uint32_t dg,
                                       uint32_t kp, uint32_t klen) {
  if (e->dict != dp || e->dict_g != dg || e->key_g != dict_key_gen[e->key_slot])
    return 0;
  if (e->key == kp)
    return 1;
  if ((e->flags & 4u) && (e->flags >> 8) == klen && e->key >= 16u) {
    const Bits lim = limit();
    if ((Bits)e->key + (Bits)klen <= lim && (Bits)kp + (Bits)klen <= lim) {
      const uint8_t *a = (const uint8_t *)(Addr)e->key;
      const uint8_t *b = (const uint8_t *)(Addr)kp;
      for (uint32_t i = 0; i < klen; ++i) {
        if (a[i] != b[i])
          return 0;
      }
      return 1;
    }
  }
  return 0;
}

static inline const DictCacheEnt *dict_cache_lookup(uint32_t dp, uint32_t kp) {
  if (!dict_cache || dp < 16u || (Bits)dp + 12ULL > limit())
    return 0;
  if (*(const uint32_t *)dp != DICT_GC_MAGIC)
    return 0;
  uint32_t kh = 0, klen = 0;
  if (!dict_key_ascii_hash(kp, &kh, &klen))
    return 0;
  const uint32_t dg = *(const uint32_t *)(dp + 8u);
  uint32_t h = (dp * 0x9e3779b1u) ^ (kh * 0x85ebca6bu);
  h ^= h >> 16;
  const uint32_t set = h & DICT_CACHE_SET_MASK;
  const DictCacheEnt *e0 = &dict_cache[set * 2u];
  if (dict_cache_ent_match(e0, dp, dg, kp, klen))
    return e0;
  const DictCacheEnt *e1 = e0 + 1;
  if (dict_cache_ent_match(e1, dp, dg, kp, klen))
    return e1;
  return 0;
}

Word rt_dict_get_str_raw(Word dict, Word key, Word fallback) {
  if (dict_cache && dict > 0 && key > 0 && (Bits)dict <= UINT32_MAX && (Bits)key <= UINT32_MAX) {
    const DictCacheEnt *e = dict_cache_lookup((uint32_t)dict, (uint32_t)key);
    if (e) {
      const uint32_t kind = e->flags & 3u;
      if (kind == 1u) return e->val;
      if (kind == 2u) return fallback;
    }
  }
  return host_rt_dict_get_str_raw(dict, key, fallback);
}

Word rt_dict_get_raw(Word dict, Word key, Word fallback) {
  if (dict_cache && dict > 0 && key > 0 && (Bits)dict <= UINT32_MAX && (Bits)key <= UINT32_MAX) {
    const DictCacheEnt *e = dict_cache_lookup((uint32_t)dict, (uint32_t)key);
    if (e) {
      const uint32_t kind = e->flags & 3u;
      if (kind == 1u) return e->val;
      if (kind == 2u) return fallback;
    }
  }
  const Word n = tbuf_info((Bits)dict, 0, 0, 0);
  if (n >= 0 && (key & 1)) {
    Word i = key >> 1;
    if (i < 0) i += n;
    if (i < 0 || i >= n) return fallback;
    return rt_tbuf_index_any_raw(dict, i);
  }
  return host_rt_dict_get_raw(dict, key, fallback);
}

Word rt_contains_raw(Word container, Word item) {
  if (dict_cache && container > 0 && item > 0 && (Bits)container <= UINT32_MAX && (Bits)item <= UINT32_MAX) {
    const DictCacheEnt *e = dict_cache_lookup((uint32_t)container, (uint32_t)item);
    if (e) {
      const uint32_t kind = e->flags & 3u;
      if (kind == 1u) return 8;
      if (kind == 2u) return 2;
    }
  }
  return host_rt_contains_raw(container, item);
}

Word rt_cstr_to_str(Word value) {
  if (!value)
    return 0;
  const Word mtag = managed_tag((Bits)value);
  if (mtag == 120 || mtag == 121)
    return value;
  if (value > 0 && (Bits)value <= UINT32_MAX) {
    const uint32_t p = (uint32_t)value;
    uint32_t h = p * 0x9e3779b1u;
    h ^= h >> 16;
    const uint32_t base = (h & CSTR_CACHE_MASK) * 2u;
    if (cstr_cache_ptr[base] == p && cstr_cache_val[base] != 0)
      return cstr_cache_val[base];
    if (cstr_cache_ptr[base + 1u] == p && cstr_cache_val[base + 1u] != 0)
      return cstr_cache_val[base + 1u];
  }
  return host_rt_cstr_to_str(value);
}

Word rt_cstr_eq(Word a, Word b) {
  if (a == b)
    return 1;
  if (!a || !b)
    return 0;
  const Bits lim = limit();
  if (a > 0 && b > 0 && (Bits)a < lim && (Bits)b < lim) {
    Word la = -1, lb = -1;
    const Word ta = managed_tag((Bits)a);
    if (ta >= 120 && ta <= 122) { const Word n = load((Addr)a - 16); la = (n & 1) ? (n >> 1) : n; }
    const Word tb = managed_tag((Bits)b);
    if (tb >= 120 && tb <= 122) { const Word n = load((Addr)b - 16); lb = (n & 1) ? (n >> 1) : n; }
    if (la >= 0 && lb >= 0) {
      if (la != lb)
        return 0;
      if ((Bits)a + (Bits)la <= lim && (Bits)b + (Bits)lb <= lim) {
        const uint8_t *ua = (const uint8_t *)(Addr)a;
        const uint8_t *ub = (const uint8_t *)(Addr)b;
        for (Addr i = 0; i < (Addr)la; ++i) {
          if (ua[i] != ub[i])
            return 0;
        }
        return 1;
      }
    }
  }
  return host_rt_cstr_eq(a, b);
}

Word rt_is_float_obj(Word v) {
  if (v <= 8 || (v & 1))
    return 2;
  const Word tag = managed_tag((Bits)v);
  if (tag > 0)
    return tag == 110 ? 8 : 2;
  if (obj_bits && (Bits)v < (Bits)OBJ_BITS_BYTES * 64ULL)
    return 2;
  return host_rt_is_float_obj(v);
}

Word rt_flt_is_inf(Word v) {
  if (managed_tag((Bits)v) == 110) {
    const double d = number((Addr)v);
    return __builtin_isfinite(d) ? 2 : 8;
  }
  return host_rt_flt_is_inf(v);
}

double rt_load32_f64(Word base, Word idx) {
  const Word off = (idx & 1) ? (idx >> 1) : idx;
  const Bits p = (Bits)(uint32_t)base + (Bits)off;
  if (p == 0 || p + 4 > limit())
    return host_rt_load32_f64(base, idx);
  float f;
  __builtin_memcpy(&f, (const void *)(Addr)p, 4);
  return (double)f;
}

Word rt_store32_f64(Word base, Word idx, double value) {
  const Word off = (idx & 1) ? (idx >> 1) : idx;
  const Bits p = (Bits)(uint32_t)base + (Bits)off;
  if (p == 0 || p + 4 > limit())
    return host_rt_store32_f64(base, idx, value);
  const float f = (float)value;
  uint32_t bits;
  __builtin_memcpy(&bits, &f, 4);
  __builtin_memcpy((void *)(Addr)p, &bits, 4);
  return (Word)(((Bits)bits << 1) | 1);
}

Word rt_tbuf_is_raw(Word buf) {
  if (tbuf_info((Bits)buf, 0, 0, 0) >= 0)
    return 1;
  return host_rt_tbuf_is_raw(buf);
}

Word rt_tbuf_get_any(Word buf, Word i, Word fallback) {
  const Word n = tbuf_info((Bits)buf, 0, 0, 0);
  if (n >= 0) {
    if (i < 0)
      i += n;
    if (i < 0 || i >= n)
      return fallback;
    return rt_tbuf_index_any_raw(buf, i);
  }
  return host_rt_tbuf_get_any(buf, i, fallback);
}

static inline int tbuf_write_slot(Addr ptr, uint32_t stride, Addr i, Word value, int already_raw) {
  if (!in_tbuf_pool((Bits)ptr))
    remember_old_tbuf_write(ptr, value);
  if (stride == 24) {
    const Addr base = ptr + i * 24u;
    if (!already_raw && (value & 1)) {
      *(Word *)base = value >> 1;
      *(Word *)(base + 8) = 0;
      *(Word *)(base + 16) = 3;
    } else if (already_raw) {
      *(Word *)base = value;
      *(Word *)(base + 8) = 0;
      *(Word *)(base + 16) = 3;
    } else if (value == 0) {
      *(Word *)base = 0;
      *(Word *)(base + 8) = 0;
      *(Word *)(base + 16) = 0;
    } else {
      const Word tag = managed_tag((Bits)value);
      if (tag <= 0)
        return 0;
      *(Word *)base = value;
      *(Word *)(base + 8) = 0;
      *(Word *)(base + 16) = tag;
    }
    return 1;
  } else if (stride == 8) {
    const Addr base = ptr + i * 8u;
    *(Word *)base = (!already_raw && (value & 1)) ? (value >> 1) : value;
    return 1;
  }
  return 0;
}

Word rt_tbuf_set_tagged(Word buf, Word i, Word value) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)buf, &stride, &cap, 0);
  if (n >= 0 && i >= 0 && i < (Word)cap) {
    if (tbuf_write_slot((Addr)buf, stride, (Addr)i, value, 0)) {
      if (i >= n)
        *(Word *)((Addr)buf - 24) = i + 1;
      return buf;
    }
  }
  return host_rt_tbuf_set_tagged(buf, i, value);
}

Word rt_tbuf_set_i64_raw(Word buf, Word i, Word value) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)buf, &stride, &cap, 0);
  if (n >= 0 && i >= 0 && i < (Word)cap) {
    if (tbuf_write_slot((Addr)buf, stride, (Addr)i, value, 1)) {
      if (i >= n)
        *(Word *)((Addr)buf - 24) = i + 1;
      return buf;
    }
  }
  return host_rt_tbuf_set_i64_raw(buf, i, value);
}

Word rt_tbuf_append_tagged(Word buf, Word value, Word unused) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)buf, &stride, &cap, 0);
  if (n >= 0 && n < (Word)cap) {
    if (tbuf_write_slot((Addr)buf, stride, (Addr)n, value, 0)) {
      *(Word *)((Addr)buf - 24) = n + 1;
      return buf;
    }
  }
  return host_rt_tbuf_append_tagged(buf, value, unused);
}

Word rt_tbuf_append_i64_raw(Word buf, Word value) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)buf, &stride, &cap, 0);
  if (n >= 0 && n < (Word)cap) {
    if (tbuf_write_slot((Addr)buf, stride, (Addr)n, value, 1)) {
      *(Word *)((Addr)buf - 24) = n + 1;
      return buf;
    }
  }
  return host_rt_tbuf_append_i64_raw(buf, value);
}

Word rt_list_set_len_raw(Word lst, Word n) {
  uint32_t stride = 0, cap = 0;
  const Word cur = tbuf_info((Bits)lst, &stride, &cap, 0);
  if (cur >= 0 && n >= 0 && n <= (Word)cap) {
    *(Word *)((Addr)lst - 24) = n;
    return n;
  }
  return host_rt_list_set_len_raw(lst, n);
}

Word rt_store_item_fast_raw(Word lst, Word idx, Word val) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)lst, &stride, &cap, 0);
  if (n >= 0) {
    const Word i = (idx & 1) ? (idx >> 1) : idx;
    if (i >= 0 && i < (Word)cap) {
      if (tbuf_write_slot((Addr)lst, stride, (Addr)i, val, 0)) {
        if (i >= n)
          *(Word *)((Addr)lst - 24) = i + 1;
        return val;
      }
    }
  }
  return host_rt_store_item_fast_raw(lst, idx, val);
}

Word rt_value_get_tagged(Word value, Word key, Word fallback) {
  const Word n = tbuf_info((Bits)value, 0, 0, 0);
  if (n >= 0) {
    Word i = (key & 1) ? (key >> 1) : key;
    if (i < -n || i >= n)
      return fallback;
    if (i < 0)
      i += n;
    return rt_tbuf_index_any_raw(value, i);
  }
  if (dict_cache && managed_tag((Bits)value) == 101 && key > 0 && (Bits)key <= UINT32_MAX) {
    const DictCacheEnt *e = dict_cache_lookup((uint32_t)value, (uint32_t)key);
    if (e) {
      const uint32_t kind = e->flags & 3u;
      if (kind == 1u) return e->val;
      if (kind == 2u) return fallback;
    }
  }
  return host_rt_value_get_tagged(value, key, fallback);
}

Word rt_value_index_read_tagged(Word value, Word key, Word fallback) {
  const Word n = tbuf_info((Bits)value, 0, 0, 0);
  if (n >= 0) {
    Word i = (key & 1) ? (key >> 1) : key;
    if (i < -n || i >= n)
      return fallback;
    if (i < 0)
      i += n;
    return rt_tbuf_index_any_raw(value, i);
  }
  if (dict_cache && managed_tag((Bits)value) == 101 && key > 0 && (Bits)key <= UINT32_MAX) {
    const DictCacheEnt *e = dict_cache_lookup((uint32_t)value, (uint32_t)key);
    if (e) {
      const uint32_t kind = e->flags & 3u;
      if (kind == 1u) return e->val;
      if (kind == 2u) return fallback;
    }
  }
  return host_rt_value_index_read_tagged(value, key, fallback);
}

Word rt_value_get_index_raw(Word value, Word idx, Word fallback) {
  const Word n = tbuf_info((Bits)value, 0, 0, 0);
  if (n >= 0) {
    Word i = idx;
    if (i < 0)
      i += n;
    if (i < 0 || i >= n)
      return fallback;
    return rt_tbuf_index_any_raw(value, i);
  }
  return host_rt_value_get_index_raw(value, idx, fallback);
}

Word rt_value_index_read_raw(Word value, Word idx, Word fallback) {
  const Word n = tbuf_info((Bits)value, 0, 0, 0);
  if (n >= 0) {
    Word i = idx;
    if (i < 0)
      i += n;
    if (i < 0 || i >= n)
      return fallback;
    return rt_tbuf_index_any_raw(value, i);
  }
  return host_rt_value_index_read_raw(value, idx, fallback);
}

Word rt_value_set_tagged(Word value, Word key, Word item) {
  uint32_t stride = 0, cap = 0;
  const Word n = tbuf_info((Bits)value, &stride, &cap, 0);
  if (n >= 0) {
    const Word i = (key & 1) ? (key >> 1) : key;
    if (i >= 0 && i < (Word)cap) {
      if (tbuf_write_slot((Addr)value, stride, (Addr)i, item, 0)) {
        if (i >= n)
          *(Word *)((Addr)value - 24) = i + 1;
        return value;
      }
    }
  }
  return host_rt_value_set_tagged(value, key, item);
}

double rt_value_get_f64(Word value, Word key, Word fallback) {
  const Word n = tbuf_info((Bits)value, 0, 0, 0);
  if (n >= 0) {
    Word i = (key & 1) ? (key >> 1) : key;
    if (i < 0)
      i += n;
    if (i < 0 || i >= n)
      return rt_any_to_f64(fallback);
    return rt_tbuf_index_any_f64(value, i);
  }
  return host_rt_value_get_f64(value, key, fallback);
}

Word rt_cstr_len(Word v) {
  const Word tag = managed_tag((Bits)v);
  if (tag >= 120 && tag <= 122) {
    const Word n = load((Addr)v - 16);
    return (n & 1) ? (n >> 1) : n;
  }
  return host_rt_cstr_len(v);
}

/*
 * Wasm-native 4x4 matrix multiply on Ny list tbufs
 */
static inline int tbuf_read_f64_elem(Addr ptr, uint32_t stride, Addr idx, double *out) {
  const Addr base = ptr + idx * stride;
  const Word v = load(base);
  if (stride == 24) {
    const Word tag = load(base + 16);
    if (tag == 110) {
      if (v > 8 && !(v & 7) && (Bits)v < limit() && managed_tag((Bits)v) == 110) {
        *out = number((Addr)v);
        return 1;
      }
      if (v > 8 && !(v & 7) && (Bits)v < limit() && (!obj_bits || (Bits)v >= (Bits)OBJ_BITS_BYTES * 64ULL))
        return 0;
      *out = number(base);
      return 1;
    }
    if (tag == 1 || tag == 3) {
      *out = (double)v;
      return 1;
    }
    if (tag == 0 && v == 0) {
      *out = 0.0;
      return 1;
    }
    return 0;
  }
  if (v >= 4096 && !(v & 1) && (Bits)v < limit()) {
    if (managed_tag((Bits)v) == 110) {
      *out = number((Addr)v);
      return 1;
    }
    if (!obj_bits || (Bits)v >= (Bits)OBJ_BITS_BYTES * 64ULL)
      return 0;
  }
  *out = (double)v;
  return 1;
}

Word rt_simd_mat4_mul(Word a_lst, Word b_lst, Word o_lst) {
  if (!a_lst || !b_lst || !o_lst)
    return o_lst;
  uint32_t as = 0, bs = 0, os = 0, acap = 0, bcap = 0, ocap = 0;
  const Word ac = tbuf_info((Bits)a_lst, &as, &acap, 0);
  const Word bc = tbuf_info((Bits)b_lst, &bs, &bcap, 0);
  const Word oc = tbuf_info((Bits)o_lst, &os, &ocap, 0);
  if (ac < 16 || bc < 16 || oc < 16)
    return host_rt_simd_mat4_mul(a_lst, b_lst, o_lst);
  const Addr ao = ac == 18 ? 2u : 0u;
  const Addr bo = bc == 18 ? 2u : 0u;
  const Addr oo = oc == 18 ? 2u : 0u;
  double A[16], B[16], O[16];
  for (Addr i = 0; i < 16; ++i) {
    if (!tbuf_read_f64_elem((Addr)a_lst, as, i + ao, &A[i]) ||
        !tbuf_read_f64_elem((Addr)b_lst, bs, i + bo, &B[i]))
      return host_rt_simd_mat4_mul(a_lst, b_lst, o_lst);
  }
  for (int c = 0; c < 4; ++c) {
    const double b0 = B[c * 4 + 0], b1 = B[c * 4 + 1], b2 = B[c * 4 + 2], b3 = B[c * 4 + 3];
    for (int r = 0; r < 4; ++r) {
      O[c * 4 + r] = A[0 + r] * b0 + A[4 + r] * b1 + A[8 + r] * b2 + A[12 + r] * b3;
    }
  }
  if (os == 24) {
    for (Addr i = 0; i < 16; ++i) {
      const Addr base = (Addr)o_lst + (i + oo) * 24u;
      *(double *)base = O[i];
      *(Word *)(base + 8) = 0;
      *(Word *)(base + 16) = 110;
    }
  } else {
    const int o_old = !in_tbuf_pool((Bits)o_lst);
    if (o_old)
      web_gc_rem_tbuf((Addr)o_lst);
    for (Addr i = 0; i < 16; ++i) {
      Word bits;
      __builtin_memcpy(&bits, &O[i], 8);
      const Word boxed = rt_flt_box_val(bits);
      *(Word *)((Addr)o_lst + (i + oo) * 8u) = boxed;
    }
  }
  return o_lst;
}

/*
 * Flat Wasm Draw Command Buffer for ny_web_3d_draw_mesh_f32
 */
static inline uint32_t hash_draw_cmd(const float *m, uint32_t data, uint32_t count,
                                     uint32_t indices, uint32_t idxCount,
                                     uint32_t flags, uint32_t color) {
  uint32_t h = 2166136261u;
  h = (h ^ data) * 16777619u;
  h = (h ^ count) * 16777619u;
  h = (h ^ indices) * 16777619u;
  h = (h ^ idxCount) * 16777619u;
  h = (h ^ flags) * 16777619u;
  h = (h ^ color) * 16777619u;
  const uint32_t *mu = (const uint32_t *)m;
  for (int i = 0; i < 16; ++i)
    h = (h ^ mu[i]) * 16777619u;
  return h;
}

Word ny_web_3d_draw_mesh_f32(Word matPtr, Word p, Word count, Word idx, Word n, Word flags, Word color) {
  if (!draw_state[0])
    return 2;
  const Bits lim = limit();
  if (matPtr <= 0 || (Bits)matPtr + 64 > lim || p <= 0 || count < 3) {
    if (draw_state[1] > 0) {
      const uint32_t cnt = draw_state[1];
      draw_state[1] = 0;
      host_ny_web_3d_flush_meshes(draw_state[2], cnt);
    }
    return host_ny_web_3d_draw_mesh_f32(matPtr, p, count, idx, n, flags, color);
  }
  if (!draw_buf) {
    const uint32_t bytes = DRAW_BUF_CAP * (uint32_t)sizeof(DrawMeshCmd) +
                           DRAW_DEDUP_SLOTS * 8u;
    const Addr base = host_ny_web_alloc_flt_slab(bytes);
    if (!base)
      return host_ny_web_3d_draw_mesh_f32(matPtr, p, count, idx, n, flags, color);
    draw_buf = (DrawMeshCmd *)base;
    draw_dedup_gen = (uint32_t *)(base + DRAW_BUF_CAP * (uint32_t)sizeof(DrawMeshCmd));
    draw_dedup_idx = draw_dedup_gen + DRAW_DEDUP_SLOTS;
    __builtin_memset(draw_dedup_gen, 0, DRAW_DEDUP_SLOTS * 4u);
    draw_state[2] = base;
  }
  const uint32_t dp = (uint32_t)p;
  const uint32_t vc = (uint32_t)count;
  const uint32_t ip = (uint32_t)idx;
  const uint32_t ic = (uint32_t)n;
  const uint32_t fl = (uint32_t)flags;
  const uint32_t col = (uint32_t)color;
  float m[16];
  __builtin_memcpy(m, (const void *)(Addr)matPtr, 64);

  const uint32_t fgen = draw_state[3];
  uint32_t slot = 0;
  if (!(fl & 8u)) {
    slot = hash_draw_cmd(m, dp, vc, ip, ic, fl, col) & DRAW_DEDUP_MASK;
    if (draw_dedup_gen[slot] == fgen) {
      const uint32_t prev_i = draw_dedup_idx[slot];
      if (prev_i < draw_state[1]) {
        const DrawMeshCmd *pc = &draw_buf[prev_i];
        if (pc->data == dp && pc->count == vc && pc->indices == ip &&
            pc->idxCount == ic && pc->flags == fl && pc->color == col) {
          const uint32_t *a = (const uint32_t *)pc->mat;
          const uint32_t *b = (const uint32_t *)m;
          int same = 1;
          for (int k = 0; k < 16; ++k) {
            if (a[k] != b[k]) { same = 0; break; }
          }
          if (same)
            return 8;
        }
      }
    }
  }

  if (draw_state[1] >= DRAW_BUF_CAP) {
    const uint32_t cnt = draw_state[1];
    draw_state[1] = 0;
    host_ny_web_3d_flush_meshes(draw_state[2], cnt);
    draw_state[3]++;
  }
  const uint32_t idx_out = draw_state[1]++;
  DrawMeshCmd *c = &draw_buf[idx_out];
  __builtin_memcpy(c->mat, m, 64);
  c->data = dp;
  c->count = vc;
  c->indices = ip;
  c->idxCount = ic;
  c->flags = fl;
  c->color = col;
  if (!(fl & 8u)) {
    draw_dedup_gen[slot] = draw_state[3];
    draw_dedup_idx[slot] = idx_out;
  }
  return 8;
}

/*
 * fdlibm Cody-Waite trig kernels for |x| <= 1e7 (double precision)
 */
static inline double k_sin(double x) {
  const double S1 = -1.66666666666666324348e-01;
  const double S2 =  8.33333333332248946124e-03;
  const double S3 = -1.98412698298579493134e-04;
  const double S4 =  2.75573137070700676789e-06;
  const double S5 = -2.50507602534068634195e-08;
  const double S6 =  1.58969099521155010221e-10;
  const double z = x * x;
  const double w = z * z;
  const double r = S2 + z * (S3 + z * S4) + z * w * (S5 + z * S6);
  return x + x * z * (S1 + z * r);
}

static inline double k_cos(double x) {
  const double C1 =  4.16666666666666019037e-02;
  const double C2 = -1.38888888888741095749e-03;
  const double C3 =  2.48015872894767294178e-05;
  const double C4 = -2.75573143513906633035e-07;
  const double C5 =  2.08757232129817482790e-09;
  const double C6 = -1.13596475577881948265e-11;
  const double z = x * x;
  const double r = z * (C1 + z * (C2 + z * (C3 + z * (C4 + z * (C5 + z * C6)))));
  const double hz = 0.5 * z;
  const double t = 1.0 - hz;
  return t + (((1.0 - t) - hz) + z * r);
}

static inline int reduce_pio2(double x, double *r) {
  const double INVPIO2 = 6.36619772367581382433e-01;
  const double PIO2_1  = 1.57079632673412561417e+00;
  const double PIO2_1T = 6.07710050650619224932e-11;
  const double PIO2_2  = 6.07710050630396597660e-11;
  const double PIO2_2T = 2.02226624879595063154e-21;
  const double dn = __builtin_rint(x * INVPIO2);
  const int q = (int)dn;
  double t = x - dn * PIO2_1;
  double w = dn * PIO2_1T;
  double y = t - w;
  if (q != 0) {
    const double t2 = t;
    t = y;
    w = ((t2 - y) - w) + dn * PIO2_2;
    y = t - w;
    const double err = (t - y) - w;
    y -= dn * PIO2_2T - err;
  }
  *r = y;
  return q;
}

double rt_sin_f64(double x) {
  if (!__builtin_isfinite(x) || x > 1e7 || x < -1e7)
    return host_rt_sin_f64(x);
  if (x >= -0.7853981633974483 && x <= 0.7853981633974483)
    return k_sin(x);
  double r;
  const int q = reduce_pio2(x, &r);
  switch (q & 3) {
  case 0: return k_sin(r);
  case 1: return k_cos(r);
  case 2: return -k_sin(r);
  default: return -k_cos(r);
  }
}

double rt_cos_f64(double x) {
  if (!__builtin_isfinite(x) || x > 1e7 || x < -1e7)
    return host_rt_cos_f64(x);
  if (x >= -0.7853981633974483 && x <= 0.7853981633974483)
    return k_cos(x);
  double r;
  const int q = reduce_pio2(x, &r);
  switch (q & 3) {
  case 0: return k_cos(r);
  case 1: return -k_sin(r);
  case 2: return -k_cos(r);
  default: return k_sin(r);
  }
}

static inline double k_atan_unit(double z) {
  const double a = z < 0.0 ? -z : z;
  double x = a;
  double base = 0.0;
  if (a > 0.41421356237309503) {
    x = (a - 1.0) / (a + 1.0);
    base = 0.78539816339744830962;
  }
  const double x2 = x * x;
  const double p = x * (1.0 + x2 * (-0.33333333333333170 +
    x2 * ( 0.19999999999985000 +
    x2 * (-0.14285714281570000 +
    x2 * ( 0.11111110858000000 +
    x2 * (-0.09090887133436506 +
    x2 * ( 0.07691876205044830 +
    x2 * (-0.06651071055100000 +
    x2 * ( 0.05751520000000000)))))))));
  const double res = base + p;
  return z < 0.0 ? -res : res;
}

Word rt_flt_atan2(Word yw, Word xw) {
  const double y = rt_any_to_f64(yw);
  const double x = rt_any_to_f64(xw);
  if (!__builtin_isfinite(y) || !__builtin_isfinite(x))
    return host_rt_flt_atan2(yw, xw);
  double r;
  const double PI = 3.14159265358979323846;
  const double PIO2 = 1.57079632679489661923;
  if (x == 0.0) {
    if (y > 0.0) r = PIO2;
    else if (y < 0.0) r = -PIO2;
    else r = 0.0;
  } else {
    const double ay = y < 0.0 ? -y : y;
    const double ax = x < 0.0 ? -x : x;
    if (ax >= ay) {
      r = k_atan_unit(y / x);
      if (x < 0.0) r = (y >= 0.0) ? (r + PI) : (r - PI);
    } else {
      const double t = k_atan_unit(x / y);
      r = (y >= 0.0) ? (PIO2 - t) : (-PIO2 - t);
    }
  }
  Word bits;
  __builtin_memcpy(&bits, &r, 8);
  return rt_flt_box_val(bits);
}

Word rt_simd_mat4_mul_ptr(Word out, Word a, Word b) {
  float ma[16], mb[16], mr[16];
  __builtin_memcpy(ma, (const void *)(Addr)a, 64);
  __builtin_memcpy(mb, (const void *)(Addr)b, 64);
  for (int c = 0; c < 4; c++) {
    const float b0 = mb[c * 4 + 0], b1 = mb[c * 4 + 1], b2 = mb[c * 4 + 2], b3 = mb[c * 4 + 3];
    for (int r = 0; r < 4; r++) {
      mr[c * 4 + r] = ma[0 + r] * b0 + ma[4 + r] * b1 + ma[8 + r] * b2 + ma[12 + r] * b3;
    }
  }
  __builtin_memcpy((void *)(Addr)out, mr, 64);
  return out;
}

Word rt_copy_strided32_raw(Word dst, Word ds, Word src, Word ss, Word count, Word words) {
  const Addr width = (Addr)words * 4;
  Addr d = (Addr)dst, s = (Addr)src;
  for (Word i = 0; i < count; i++, d += (Addr)ds, s += (Addr)ss)
    __builtin_memmove((void *)d, (const void *)s, width);
  return 1;
}

Word rt_fill_strided32_raw(Word dst, Word ds, Word count, Word bits) {
  const uint32_t v = (uint32_t)bits;
  Addr d = (Addr)dst;
  for (Word i = 0; i < count; i++, d += (Addr)ds)
    __builtin_memcpy((void *)d, &v, 4);
  return 1;
}

Word rt_copy_uint_strided_raw(Word dst, Word dw, Word src, Word ss, Word sw, Word count) {
  Addr d = (Addr)dst, s = (Addr)src;
  for (Word i = 0; i < count; i++, d += (Addr)dw, s += (Addr)ss) {
    uint32_t v = 0;
    if (sw == 4) __builtin_memcpy(&v, (const void *)s, 4);
    else if (sw == 2) { uint16_t h; __builtin_memcpy(&h, (const void *)s, 2); v = h; }
    else v = *(const uint8_t *)s;
    if (dw == 4) __builtin_memcpy((void *)d, &v, 4);
    else if (dw == 2) { uint16_t h = (uint16_t)v; __builtin_memcpy((void *)d, &h, 2); }
    else *(uint8_t *)d = (uint8_t)v;
  }
  return 1;
}

Word rt_normalize_strided3_f32_raw(Word dst, Word ds, Word count) {
  Addr d = (Addr)dst;
  for (Word i = 0; i < count; i++, d += (Addr)ds) {
    float v[3];
    __builtin_memcpy(v, (const void *)d, 12);
    const float len = __builtin_sqrtf(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (len > 0.00001f) {
      v[0] /= len; v[1] /= len; v[2] /= len;
      __builtin_memcpy((void *)d, v, 12);
    }
  }
  return 1;
}

Word rt_bounds_strided3_f32_raw(Word src, Word ss, Word count, Word out) {
  double lo[3] = { 1e9, 1e9, 1e9 };
  double hi[3] = { -1e9, -1e9, -1e9 };
  Addr p = (Addr)src;
  for (Word i = 0; i < count; i++, p += (Addr)ss) {
    float v[3];
    __builtin_memcpy(v, (const void *)p, 12);
    for (int k = 0; k < 3; k++) {
      if ((double)v[k] < lo[k]) lo[k] = (double)v[k];
      if ((double)v[k] > hi[k]) hi[k] = (double)v[k];
    }
  }
  __builtin_memcpy((void *)(Addr)out, lo, 24);
  __builtin_memcpy((void *)((Addr)out + 24), hi, 24);
  return 1;
}

Word rt_axpy_strided3_f32_raw(Word dst, Word ds, Word src, Word ss, Word count, Word wBits) {
  const uint32_t wb = (uint32_t)wBits;
  float w;
  __builtin_memcpy(&w, &wb, 4);
  Addr d = (Addr)dst, s = (Addr)src;
  for (Word i = 0; i < count; i++, d += (Addr)ds, s += (Addr)ss) {
    float a[3], b[3];
    __builtin_memcpy(a, (const void *)d, 12);
    __builtin_memcpy(b, (const void *)s, 12);
    a[0] += b[0] * w; a[1] += b[1] * w; a[2] += b[2] * w;
    __builtin_memcpy((void *)d, a, 12);
  }
  return 1;
}
