/*
 * etc/labs/tests/bench/wasm/c/bench.c
 * Freestanding wasm32-unknown-unknown C reference twin for the Nytrix Wasm duel.
 *
 * Adapted from the Blood wasm benchmark suite methodology and fixture specs
 * (https://github.com/anomalyco/blood, MIT License). Zero host imports.
 */
#include <stddef.h>
#include <stdint.h>

extern unsigned char __heap_base;
static uintptr_t g_heap_top = 0;

static inline uint64_t mix(uint64_t h, uint64_t v) {
  return (h ^ v) * UINT64_C(0x100000001b3);
}

static uint64_t fold_digest(const uint8_t d[32]) {
  uint64_t h = UINT64_C(0xcbf29ce484222325);
  for (uint64_t i = 0; i < 32; i++) {
    h = (h ^ (uint64_t)d[i]) * mix(UINT64_C(0x100000001b3), i);
  }
  return h;
}

static inline uint64_t drive(const uint8_t *data, size_t len, uint32_t seed,
                             uint32_t iters,
                             uint64_t (*one)(const uint8_t *, size_t, uint64_t)) {
  uint64_t h = 0;
  for (uint32_t i = 0; i < iters; i++) {
    uint64_t si = (uint64_t)seed ^ (uint64_t)i;
    __asm__ volatile("" : "+r"(data), "+r"(len) : : "memory");
    uint64_t r = one(data, len, si);
    __asm__ volatile("" : "+r"(r) : : "memory");
    h = h * UINT64_C(0x100000001b3) ^ (r ^ si);
  }
  return h;
}

__attribute__((export_name("c_alloc")))
uint32_t c_alloc(uint32_t len, uint32_t align) {
  if (!g_heap_top)
    g_heap_top = (uintptr_t)&__heap_base;
  if (align < 1)
    align = 1;
  uintptr_t a = (uintptr_t)align;
  uintptr_t p = (g_heap_top + (a - 1u)) & ~(a - 1u);
  uintptr_t next = p + (uintptr_t)len;
  size_t cur_bytes = __builtin_wasm_memory_size(0) * 65536u;
  if (next > cur_bytes) {
    size_t need_pages = (next - cur_bytes + 65535u) / 65536u;
    if (__builtin_wasm_memory_grow(0, need_pages) == (size_t)-1)
      return 0;
  }
  g_heap_top = next;
  return (uint32_t)p;
}

__attribute__((export_name("c_free")))
void c_free(uint32_t ptr, uint32_t len) {
  if (ptr + len == (uint32_t)g_heap_top)
    g_heap_top = (uintptr_t)ptr;
}

/* ── 1 & 2. RFC 4180 CSV span parse and count ───────────────────────────── */
static uint64_t csv_walk(const uint8_t *d, size_t n, int hash_fields) {
  uint64_t rows = 0, fields = 0, hash = UINT64_C(0xcbf29ce484222325), bad = 0;
  size_t i = 0;
  while (i < n) {
    uint64_t row_fields = 0;
    for (;;) {
      uint64_t flen = 0;
      uint64_t q = 0;
      if (i < n && d[i] == '"') {
        q = 1;
        i++;
        size_t start = i;
        int closed = 0;
        while (i < n) {
          if (d[i] == '"') {
            if (i + 1 < n && d[i + 1] == '"') {
              q = 2;
              i += 2;
              continue;
            }
            flen = (uint64_t)(i - start);
            i++;
            closed = 1;
            break;
          }
          i++;
        }
        if (!closed)
          return UINT64_C(0xdeadbeefdeadbeef);
      } else {
        size_t start = i;
        while (i < n && d[i] != ',' && d[i] != '\r' && d[i] != '\n') {
          if (d[i] == '"')
            return UINT64_C(0xdeadbeefdeadbeef);
          i++;
        }
        flen = (uint64_t)(i - start);
      }
      if (hash_fields)
        hash = mix(mix(hash, flen), q);
      fields++;
      row_fields++;
      if (i < n && d[i] == ',') {
        i++;
        continue;
      }
      if (i < n && d[i] == '\r') {
        i++;
        if (i < n && d[i] == '\n')
          i++;
        break;
      }
      if (i < n && d[i] == '\n') {
        i++;
        break;
      }
      break;
    }
    rows++;
    if (hash_fields) {
      hash = mix(hash, row_fields);
      if (row_fields != 5)
        bad++;
    }
  }
  if (hash_fields)
    return mix(mix(mix(hash, rows), fields), bad);
  return mix(rows * UINT64_C(1000003) + fields, rows);
}

static uint64_t one_csv_parse(const uint8_t *d, size_t n, uint64_t seed) {
  (void)seed;
  return csv_walk(d, n, 1);
}

static uint64_t one_csv_count(const uint8_t *d, size_t n, uint64_t seed) {
  (void)seed;
  return csv_walk(d, n, 0);
}

/* ── 3. 16-literal leftmost-longest non-overlapping search ──────────────── */
static const char *const NEEDLES[16] = {
    "GET /api/v1/users", "POST /api/v1/orders", "401 Unauthorized",
    "500 Internal Server Error", "timeout after", "connection reset",
    "cache miss", "TLS handshake", "rate limit", "permission denied",
    "not found", "invalid token", "cold start", "queue depth",
    "heap grow", "checksum mismatch"};
static const uint8_t NEEDLE_LEN[16] = {17, 19, 16, 25, 13, 16, 10, 13,
                                       10, 17, 9,  13, 10, 11, 9,  17};

static uint64_t one_regex_multi(const uint8_t *d, size_t n, uint64_t seed) {
  (void)seed;
  uint64_t h = UINT64_C(0xcbf29ce484222325);
  uint64_t hits = 0;
  size_t i = 0;
  while (i < n) {
    uint8_t c = d[i];
    if (c == 'G' || c == 'P' || c == '4' || c == '5' || c == 't' || c == 'c' ||
        c == 'T' || c == 'r' || c == 'p' || c == 'n' || c == 'i' || c == 'q' ||
        c == 'h') {
      size_t best_len = 0;
      uint64_t best_id = 0;
      for (int k = 0; k < 16; k++) {
        size_t l = NEEDLE_LEN[k];
        if (l <= best_len || i + l > n)
          continue;
        if (d[i] != (uint8_t)NEEDLES[k][0])
          continue;
        int eq = 1;
        for (size_t j = 1; j < l; j++) {
          if (d[i + j] != (uint8_t)NEEDLES[k][j]) {
            eq = 0;
            break;
          }
        }
        if (eq) {
          best_len = l;
          best_id = (uint64_t)k;
        }
      }
      if (best_len > 0) {
        h = mix(mix(h, (uint64_t)i), best_id);
        hits++;
        i += best_len;
        continue;
      }
    }
    i++;
  }
  return mix(h, hits);
}

/* ── 4. NDJSON 64k record parser ────────────────────────────────────────── */
static inline uint64_t parse_u64(const uint8_t *d, size_t n, size_t *pos) {
  uint64_t v = 0;
  size_t i = *pos;
  while (i < n) {
    uint8_t c = d[i];
    if (c < '0' || c > '9')
      break;
    v = v * 10u + (uint64_t)(c - '0');
    i++;
  }
  *pos = i;
  return v;
}

static inline uint64_t hash_json_str(const uint8_t *d, size_t n, size_t *pos) {
  size_t i = *pos;
  if (i >= n || d[i] != '"')
    return 0;
  i++;
  uint64_t h = UINT64_C(0xcbf29ce484222325);
  while (i < n && d[i] != '"') {
    h = (h ^ (uint64_t)d[i]) * UINT64_C(0x100000001b3);
    i++;
  }
  if (i < n)
    i++;
  *pos = i;
  return h;
}

static uint64_t one_json_ndjson(const uint8_t *d, size_t n, uint64_t seed) {
  (void)seed;
  uint64_t h = UINT64_C(0xcbf29ce484222325);
  uint64_t recs = 0;
  size_t i = 0;
  while (i < n) {
    if (d[i] != '{') {
      i++;
      continue;
    }
    i++;
    uint64_t id = 0, ts = 0, lat = 0, lh = 0, mh = 0;
    while (i < n && d[i] != '}') {
      if (d[i] == ',' || d[i] == ' ' || d[i] == '\t') {
        i++;
        continue;
      }
      if (d[i] != '"')
        return UINT64_C(0xdeadbeefdeadbeef);
      size_t ks = ++i;
      while (i < n && d[i] != '"')
        i++;
      size_t kl = i - ks;
      if (i < n)
        i++;
      if (i < n && d[i] == ':')
        i++;
      if (kl == 2 && d[ks] == 'i' && d[ks + 1] == 'd') {
        id = parse_u64(d, n, &i);
      } else if (kl == 2 && d[ks] == 't' && d[ks + 1] == 's') {
        ts = parse_u64(d, n, &i);
      } else if (kl == 3 && d[ks] == 'l' && d[ks + 1] == 'a' && d[ks + 2] == 't') {
        lat = parse_u64(d, n, &i);
      } else if (kl == 5 && d[ks] == 'l' && d[ks + 1] == 'e') {
        lh = hash_json_str(d, n, &i);
      } else if (kl == 3 && d[ks] == 'm' && d[ks + 1] == 's' && d[ks + 2] == 'g') {
        mh = hash_json_str(d, n, &i);
      } else if (i < n && d[i] == '"') {
        (void)hash_json_str(d, n, &i);
      } else {
        while (i < n && d[i] != ',' && d[i] != '}')
          i++;
      }
    }
    if (i < n && d[i] == '}')
      i++;
    if (i < n && d[i] == '\n')
      i++;
    h = mix(mix(mix(mix(mix(h, id), ts), lat), lh), mh);
    recs++;
  }
  return mix(h, recs);
}

/* ── 5. BLAKE3 over 4 MiB (single-chunk-tree reference compressor) ──────── */
static const uint32_t B3_IV[8] = {0x6A09E667u, 0xBB67AE85u, 0x3C6EF372u,
                                  0xA54FF53Au, 0x510E527Fu, 0x9B05688Cu,
                                  0x1F83D9ABu, 0x5BE0CD19u};
static const uint8_t B3_PERM[16] = {2, 6, 3, 10, 7, 0, 4, 13,
                                    1, 11, 12, 5, 9, 14, 15, 8};
static inline uint32_t ror32(uint32_t x, uint32_t n) {
  return (x >> n) | (x << (32u - n));
}
static inline uint32_t load_le32(const uint8_t *p) {
  return ((uint32_t)p[0]) | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}
static inline void store_le32(uint8_t *p, uint32_t v) {
  p[0] = (uint8_t)(v);
  p[1] = (uint8_t)(v >> 8);
  p[2] = (uint8_t)(v >> 16);
  p[3] = (uint8_t)(v >> 24);
}
static inline void b3_g(uint32_t s[16], int a, int b, int c, int d, uint32_t mx,
                        uint32_t my) {
  s[a] = s[a] + s[b] + mx;
  s[d] = ror32(s[d] ^ s[a], 16);
  s[c] = s[c] + s[d];
  s[b] = ror32(s[b] ^ s[c], 12);
  s[a] = s[a] + s[b] + my;
  s[d] = ror32(s[d] ^ s[a], 8);
  s[c] = s[c] + s[d];
  s[b] = ror32(s[b] ^ s[c], 7);
}
static void b3_round(uint32_t s[16], const uint32_t m[16]) {
  b3_g(s, 0, 4, 8, 12, m[0], m[1]);
  b3_g(s, 1, 5, 9, 13, m[2], m[3]);
  b3_g(s, 2, 6, 10, 14, m[4], m[5]);
  b3_g(s, 3, 7, 11, 15, m[6], m[7]);
  b3_g(s, 0, 5, 10, 15, m[8], m[9]);
  b3_g(s, 1, 6, 11, 12, m[10], m[11]);
  b3_g(s, 2, 7, 8, 13, m[12], m[13]);
  b3_g(s, 3, 4, 9, 14, m[14], m[15]);
}
static void b3_compress(const uint32_t cv[8], const uint32_t block[16],
                        uint64_t counter, uint32_t blen, uint32_t flags,
                        uint32_t out[16]) {
  uint32_t s[16];
  for (int i = 0; i < 8; i++)
    s[i] = cv[i];
  s[8] = B3_IV[0];
  s[9] = B3_IV[1];
  s[10] = B3_IV[2];
  s[11] = B3_IV[3];
  s[12] = (uint32_t)counter;
  s[13] = (uint32_t)(counter >> 32);
  s[14] = blen;
  s[15] = flags;
  uint32_t m[16], t[16];
  for (int i = 0; i < 16; i++)
    m[i] = block[i];
  for (int r = 0; r < 7; r++) {
    b3_round(s, m);
    if (r < 6) {
      for (int i = 0; i < 16; i++)
        t[i] = m[B3_PERM[i]];
      for (int i = 0; i < 16; i++)
        m[i] = t[i];
    }
  }
  for (int i = 0; i < 8; i++) {
    out[i] = s[i] ^ s[i + 8];
    out[i + 8] = s[i + 8] ^ cv[i];
  }
}

static uint64_t one_blake3_4mb(const uint8_t *d, size_t n, uint64_t seed) {
  (void)seed;
  uint32_t cv_stack[54][8];
  size_t sp = 0;
  uint64_t chunk_idx = 0;
  size_t off = 0;
  while (off < n || (n == 0 && chunk_idx == 0)) {
    size_t clen = n - off;
    if (clen > 1024)
      clen = 1024;
    uint32_t cv[8];
    for (int i = 0; i < 8; i++)
      cv[i] = B3_IV[i];
    size_t boff = 0;
    while (boff < clen || (clen == 0 && boff == 0)) {
      size_t blen = clen - boff;
      if (blen > 64)
        blen = 64;
      uint8_t blk[64];
      for (size_t k = 0; k < 64; k++)
        blk[k] = k < blen ? d[off + boff + k] : 0;
      uint32_t mw[16];
      for (int i = 0; i < 16; i++)
        mw[i] = load_le32(blk + i * 4);
      uint32_t fl = (boff == 0 ? 1u : 0u) | (boff + blen == clen ? 2u : 0u);
      int is_root = (off + clen == n && chunk_idx == 0 && boff + blen == clen);
      if (is_root)
        fl |= 8u;
      uint32_t out[16];
      b3_compress(cv, mw, chunk_idx, (uint32_t)blen, fl, out);
      for (int i = 0; i < 8; i++)
        cv[i] = out[i];
      boff += blen;
      if (clen == 0)
        break;
    }
    if (off + clen == n && chunk_idx == 0) {
      uint8_t dig[32];
      for (int i = 0; i < 8; i++)
        store_le32(dig + i * 4, cv[i]);
      return fold_digest(dig);
    }
    uint64_t total_chunks = chunk_idx + 1;
    while ((total_chunks & 1u) == 0u && sp > 0) {
      uint32_t parent_mw[16];
      sp--;
      for (int i = 0; i < 8; i++) {
        parent_mw[i] = cv_stack[sp][i];
        parent_mw[i + 8] = cv[i];
      }
      uint32_t fl = 4u | ((off + clen == n && sp == 0) ? 8u : 0u);
      uint32_t out[16];
      b3_compress(B3_IV, parent_mw, 0, 64, fl, out);
      for (int i = 0; i < 8; i++)
        cv[i] = out[i];
      total_chunks >>= 1;
    }
    for (int i = 0; i < 8; i++)
      cv_stack[sp][i] = cv[i];
    sp++;
    chunk_idx++;
    off += clen;
    if (n == 0)
      break;
  }
  uint32_t cv[8];
  sp--;
  for (int i = 0; i < 8; i++)
    cv[i] = cv_stack[sp][i];
  while (sp > 0) {
    uint32_t parent_mw[16];
    sp--;
    for (int i = 0; i < 8; i++) {
      parent_mw[i] = cv_stack[sp][i];
      parent_mw[i + 8] = cv[i];
    }
    uint32_t fl = 4u | (sp == 0 ? 8u : 0u);
    uint32_t out[16];
    b3_compress(B3_IV, parent_mw, 0, 64, fl, out);
    for (int i = 0; i < 8; i++)
      cv[i] = out[i];
  }
  uint8_t dig[32];
  for (int i = 0; i < 8; i++)
    store_le32(dig + i * 4, cv[i]);
  return fold_digest(dig);
}

/* ── 6. SHA-256 over 4 MiB ──────────────────────────────────────────────── */
static const uint32_t S256_K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u,
    0x923f82a4u, 0xab1c5ed5u, 0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
    0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u, 0xe49b69c1u, 0xefbe4786u,
    0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u,
    0x06ca6351u, 0x14292967u, 0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
    0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u, 0xa2bfe8a1u, 0xa81a664bu,
    0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au,
    0x5b9cca4fu, 0x682e6ff3u, 0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
    0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u};

static inline uint32_t load_be32(const uint8_t *p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
         ((uint32_t)p[2] << 8) | ((uint32_t)p[3]);
}
static inline void store_be32(uint8_t *p, uint32_t v) {
  p[0] = (uint8_t)(v >> 24);
  p[1] = (uint8_t)(v >> 16);
  p[2] = (uint8_t)(v >> 8);
  p[3] = (uint8_t)(v);
}

static void sha256_block(uint32_t h[8], const uint8_t blk[64]) {
  uint32_t w[64];
  for (int i = 0; i < 16; i++)
    w[i] = load_be32(blk + i * 4);
  for (int i = 16; i < 64; i++) {
    uint32_t s0 = ror32(w[i - 15], 7) ^ ror32(w[i - 15], 18) ^ (w[i - 15] >> 3);
    uint32_t s1 = ror32(w[i - 2], 17) ^ ror32(w[i - 2], 19) ^ (w[i - 2] >> 10);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
  uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
  for (int i = 0; i < 64; i++) {
    uint32_t S1 = ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25);
    uint32_t ch = (e & f) ^ ((~e) & g);
    uint32_t t1 = hh + S1 + ch + S256_K[i] + w[i];
    uint32_t S0 = ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22);
    uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
    uint32_t t2 = S0 + maj;
    hh = g;
    g = f;
    f = e;
    e = d + t1;
    d = c;
    c = b;
    b = a;
    a = t1 + t2;
  }
  h[0] += a;
  h[1] += b;
  h[2] += c;
  h[3] += d;
  h[4] += e;
  h[5] += f;
  h[6] += g;
  h[7] += hh;
}

static uint64_t one_sha256_4mb(const uint8_t *d, size_t n, uint64_t seed) {
  (void)seed;
  uint32_t h[8] = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
                   0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u};
  size_t off = 0;
  while (off + 64 <= n) {
    sha256_block(h, d + off);
    off += 64;
  }
  uint8_t tail[128];
  size_t rem = n - off;
  for (size_t i = 0; i < 128; i++)
    tail[i] = 0;
  for (size_t i = 0; i < rem; i++)
    tail[i] = d[off + i];
  tail[rem] = 0x80u;
  size_t total_blk = (rem < 56) ? 64 : 128;
  uint64_t bits = (uint64_t)n * 8u;
  for (int i = 0; i < 8; i++)
    tail[total_blk - 1 - i] = (uint8_t)(bits >> (i * 8));
  sha256_block(h, tail);
  if (total_blk == 128)
    sha256_block(h, tail + 64);
  uint8_t dig[32];
  for (int i = 0; i < 8; i++)
    store_be32(dig + i * 4, h[i]);
  return fold_digest(dig);
}

#define EXPORT_BENCH(name, fn)                                                 \
  __attribute__((export_name("c_bench_" #name)))                               \
  uint64_t c_bench_##name(uint32_t ptr, uint32_t len, uint32_t seed,           \
                          uint32_t iters) {                                    \
    return drive((const uint8_t *)(uintptr_t)ptr, (size_t)len, seed, iters,    \
                 fn);                                                          \
  }

EXPORT_BENCH(csv_parse, one_csv_parse)
EXPORT_BENCH(csv_count, one_csv_count)
EXPORT_BENCH(regex_multi, one_regex_multi)
EXPORT_BENCH(json_ndjson, one_json_ndjson)
EXPORT_BENCH(blake3_4mb, one_blake3_4mb)
EXPORT_BENCH(sha256_4mb, one_sha256_4mb)
