;; etc/labs/tests/bench/wasm/ny/bench.ny
;; Freestanding wasm32-unknown-unknown Nytrix twin for the Wasm duel benchmark.
;;
;; Methodology, fixture specification, FNV-1a fold, and anti-cheat contract
;; adapted from Blood (https://github.com/anomalyco/blood, MIT License).
;; Zero host imports; compiled with:
;;   ny --wasm --wasm-freestanding -no-std --wasm-export=ny_alloc,ny_free,ny_bench_* ...

extern "c" {
    fn rt_wasm_heap_base() i64
    fn rt_wasm_memory_size() i64
    fn rt_wasm_memory_grow(i64 pages) i64
    fn rt_wasm_black_box(i64 x) i64
    fn rt_wasm_load8(i64 addr, i64 off) i64
    fn rt_wasm_load32_le(i64 addr, i64 off) i64
    fn rt_wasm_store32_le(i64 addr, i64 off, i64 val) i64
    fn rt_wasm_store64_le(i64 addr, i64 off, i64 val) i64
}

mut int g_heap_top = 0
mut int g_scratch = 0
mut int g_needles_ready = 0

;; Scratch layout (all offsets in bytes from g_scratch, total 8192 B):
;;   0..1728     BLAKE3 cv_stack[54][8] (54 * 32 = 1728 B)
;;   1728..1792  BLAKE3 s[16] (64 B)
;;   1792..1856  BLAKE3 m[16] (64 B)
;;   1856..1920  BLAKE3 t[16] (64 B)
;;   1920..1952  BLAKE3 cv[8] (32 B)
;;   1952..2016  BLAKE3 mw[16] (64 B)
;;   2016..2080  BLAKE3 out[16] (64 B)
;;   2080..2144  BLAKE3 blk[64] / SHA-256 tail[128] (2080..2208)
;;   2208..2240  digest[32] (32 B)
;;   2240..2496  SHA-256 w[64] (256 B)
;;   2496..2528  SHA-256 h[8] (32 B)
;;   2528..2784  SHA-256 K[64] (256 B)
;;   2784..2816  BLAKE3 IV[8] (32 B)
;;   2816..2832  BLAKE3 PERM[16] (16 B)
;;   2832..2848  NEEDLE_LEN[16] (16 B)
;;   2848..2912  NEEDLE_OFF[16] (u32 each = 64 B)
;;   3072..3584  NEEDLES raw bytes (<= 256 B)

fn ensure_heap() {
    if g_heap_top == 0 {
        def int base = (rt_wasm_heap_base() + 15) & ~15
        g_scratch = base
        g_heap_top = base + 8192
        def int cur = rt_wasm_memory_size() * 65536
        if g_heap_top > cur {
            def int need = (g_heap_top - cur + 65535) / 65536
            _= rt_wasm_memory_grow(need)
        }
    }
    return 0
}

fn ny_alloc(u32 len, u32 align) u32 {
    _= ensure_heap()
    mut int a = align
    if a < 1 { a = 1 }
    def int p = (g_heap_top + (a - 1)) & ~(a - 1)
    def int nxt = p + len
    def int cur = rt_wasm_memory_size() * 65536
    if nxt > cur {
        def int need = (nxt - cur + 65535) / 65536
        if rt_wasm_memory_grow(need) < 0 {
            return 0
        }
    }
    g_heap_top = nxt
    return p
}

fn ny_free(u32 ptr, u32 len) {
    if ptr + len == g_heap_top {
        g_heap_top = ptr
    }
    return 0
}

fn mix64(int h, int v) int {
    return (h ^ v) * 0x100000001b3
}

fn ld_u8(int p, int i) int {
    return rt_wasm_load8(p, i)
}

fn st_u8(int p, int i, int v) {
    store8(p, v & 255, i)
    return 0
}

fn ld_le32(int p, int i) int {
    return rt_wasm_load32_le(p, i)
}

fn st_le32(int p, int i, int v) {
    _= rt_wasm_store32_le(p, i, v)
    return 0
}

fn st_le64_pair(int p, int i, int lo, int hi) {
    _= rt_wasm_store64_le(p, i, ((hi & 0xffffffff) << 32) | (lo & 0xffffffff))
    return 0
}

fn ld_be32(int p, int i) int {
    def int v = rt_wasm_load32_le(p, i)
    return ((v & 255) << 24) | ((v & 0xff00) << 8) | ((v >> 8) & 0xff00) | ((v >> 24) & 255)
}

fn st_be32(int p, int i, int v) {
    st_u8(p, i, (v >> 24) & 255)
    st_u8(p, i + 1, (v >> 16) & 255)
    st_u8(p, i + 2, (v >> 8) & 255)
    st_u8(p, i + 3, v & 255)
    return 0
}

fn ror32(int x, int n) int {
    def int u = x & 0xffffffff
    return ((u >> n) | (u << (32 - n))) & 0xffffffff
}

fn fnv_offset() int {
    return (0xcbf29ce4 << 32) | 0x84222325
}

fn bad_sentinel() int {
    return (0xdeadbeef << 32) | 0xdeadbeef
}

fn fold_digest(int dig_ptr) int {
    mut int h = fnv_offset()
    mut int i = 0
    while i < 32 {
        def int b = ld_u8(dig_ptr, i)
        h = (h ^ b) * mix64(0x100000001b3, i)
        i = i + 1
    }
    return h
}

;; ── 1 & 2. RFC 4180 CSV span parse and count ─────────────────────────────

fn csv_walk(int d, int n, int hash_fields) int {
    mut int rows = 0
    mut int fields = 0
    mut int hash = fnv_offset()
    mut int bad = 0
    mut int i = 0
    while i < n {
        mut int row_fields = 0
        mut int row_done = 0
        while row_done == 0 {
            mut int flen = 0
            mut int q = 0
            if i < n && ld_u8(d, i) == 34 {
                q = 1
                i = i + 1
                def int start = i
                mut int closed = 0
                while i < n {
                    if ld_u8(d, i) == 34 {
                        if i + 1 < n && ld_u8(d, i + 1) == 34 {
                            q = 2
                            i = i + 2
                            continue
                        }
                        flen = i - start
                        i = i + 1
                        closed = 1
                        break
                    }
                    i = i + 1
                }
                if closed == 0 {
                    return bad_sentinel()
                }
            } else {
                def int start = i
                while i < n {
                    def int c = ld_u8(d, i)
                    if c == 44 || c == 13 || c == 10 {
                        break
                    }
                    if c == 34 {
                        return bad_sentinel()
                    }
                    i = i + 1
                }
                flen = i - start
            }
            if hash_fields != 0 {
                hash = mix64(mix64(hash, flen), q)
            }
            fields = fields + 1
            row_fields = row_fields + 1
            if i < n && ld_u8(d, i) == 44 {
                i = i + 1
                continue
            }
            if i < n && ld_u8(d, i) == 13 {
                i = i + 1
                if i < n && ld_u8(d, i) == 10 {
                    i = i + 1
                }
                row_done = 1
            } elif i < n && ld_u8(d, i) == 10 {
                i = i + 1
                row_done = 1
            } else {
                row_done = 1
            }
        }
        rows = rows + 1
        if hash_fields != 0 {
            hash = mix64(hash, row_fields)
            if row_fields != 5 {
                bad = bad + 1
            }
        }
    }
    if hash_fields != 0 {
        return mix64(mix64(mix64(hash, rows), fields), bad)
    }
    return mix64(rows * 1000003 + fields, rows)
}

fn ny_bench_csv_parse(u32 ptr, u32 len, u32 seed, u32 iters) u64 {
    mut int h = 0
    mut int i = 0
    while i < iters {
        def int si = seed ^ i
        def int p = rt_wasm_black_box(ptr)
        def int l = rt_wasm_black_box(len)
        def int r = rt_wasm_black_box(csv_walk(p, l, 1))
        h = (h * 0x100000001b3) ^ (r ^ si)
        i = i + 1
    }
    return h
}

fn ny_bench_csv_count(u32 ptr, u32 len, u32 seed, u32 iters) u64 {
    mut int h = 0
    mut int i = 0
    while i < iters {
        def int si = seed ^ i
        def int p = rt_wasm_black_box(ptr)
        def int l = rt_wasm_black_box(len)
        def int r = rt_wasm_black_box(csv_walk(p, l, 0))
        h = (h * 0x100000001b3) ^ (r ^ si)
        i = i + 1
    }
    return h
}

;; ── 3. 16-literal leftmost-longest non-overlapping search ────────────────

fn init_needles() {
    _= ensure_heap()
    if g_needles_ready != 0 { return 0 }
    def int lens = g_scratch + 2832
    def int offs = g_scratch + 2848
    def int buf = g_scratch + 3072
    ;; Write raw ASCII bytes packed 8 B at a time via rt_wasm_store64_le and
    ;; build a 256-entry u32 first-byte bitmask table at g_scratch + 3584.
    def int fmask = g_scratch + 3584
    mut int z = 0
    while z < 1024 {
        _= rt_wasm_store64_le(fmask, z, 0)
        z = z + 8
    }
    mut int p = 0
    ;; 0: "GET /api/v1/users" (17)
    st_le32(offs, 0, p) st_u8(lens, 0, 17)
    st_le64_pair(buf, p, 0x20544547, 0x6970612f)
    st_le64_pair(buf, p + 8, 0x2f31762f, 0x72657375)
    st_u8(buf, p + 16, 115)
    st_le32(fmask, 71 * 4, ld_le32(fmask, 71 * 4) | 1)
    p = p + 17
    ;; 1: "POST /api/v1/orders" (19)
    st_le32(offs, 4, p) st_u8(lens, 1, 19)
    st_le64_pair(buf, p + 0, 0x54534f50, 0x70612f20)
    st_le64_pair(buf, p + 8, 0x31762f69, 0x64726f2f)
    st_u8(buf, p + 16, 101) st_u8(buf, p + 17, 114) st_u8(buf, p + 18, 115)
    st_le32(fmask, 80 * 4, ld_le32(fmask, 80 * 4) | 2)
    p = p + 19
    ;; 2: "401 Unauthorized" (16)
    st_le32(offs, 8, p) st_u8(lens, 2, 16)
    st_le64_pair(buf, p, 0x20313034, 0x75616e55)
    st_le64_pair(buf, p + 8, 0x726f6874, 0x64657a69)
    st_le32(fmask, 52 * 4, ld_le32(fmask, 52 * 4) | 4)
    p = p + 16
    ;; 3: "500 Internal Server Error" (25)
    st_le32(offs, 12, p) st_u8(lens, 3, 25)
    st_le64_pair(buf, p, 0x20303035, 0x65746e49)
    st_le64_pair(buf, p + 8, 0x6c616e72, 0x72655320)
    st_le64_pair(buf, p + 16, 0x20726576, 0x6f727245)
    st_u8(buf, p + 24, 114)
    st_le32(fmask, 53 * 4, ld_le32(fmask, 53 * 4) | 8)
    p = p + 25
    ;; 4: "timeout after" (13)
    st_le32(offs, 16, p) st_u8(lens, 4, 13)
    st_le64_pair(buf, p, 0x656d6974, 0x2074756f)
    st_le32(buf, p + 8, 0x65746661)
    st_u8(buf, p + 12, 114)
    st_le32(fmask, 116 * 4, ld_le32(fmask, 116 * 4) | 16)
    p = p + 13
    ;; 5: "connection reset" (16)
    st_le32(offs, 20, p) st_u8(lens, 5, 16)
    st_le64_pair(buf, p, 0x6e6e6f63, 0x69746365)
    st_le64_pair(buf, p + 8, 0x72206e6f, 0x74657365)
    st_le32(fmask, 99 * 4, ld_le32(fmask, 99 * 4) | 32)
    p = p + 16
    ;; 6: "cache miss" (10)
    st_le32(offs, 24, p) st_u8(lens, 6, 10)
    st_le64_pair(buf, p, 0x68636163, 0x696d2065)
    st_u8(buf, p + 8, 115) st_u8(buf, p + 9, 115)
    st_le32(fmask, 99 * 4, ld_le32(fmask, 99 * 4) | 64)
    p = p + 10
    ;; 7: "TLS handshake" (13)
    st_le32(offs, 28, p) st_u8(lens, 7, 13)
    st_le64_pair(buf, p, 0x20534c54, 0x646e6168)
    st_le32(buf, p + 8, 0x6b616873)
    st_u8(buf, p + 12, 101)
    st_le32(fmask, 84 * 4, ld_le32(fmask, 84 * 4) | 128)
    p = p + 13
    ;; 8: "rate limit" (10)
    st_le32(offs, 32, p) st_u8(lens, 8, 10)
    st_le64_pair(buf, p, 0x65746172, 0x6d696c20)
    st_u8(buf, p + 8, 105) st_u8(buf, p + 9, 116)
    st_le32(fmask, 114 * 4, ld_le32(fmask, 114 * 4) | 256)
    p = p + 10
    ;; 9: "permission denied" (17)
    st_le32(offs, 36, p) st_u8(lens, 9, 17)
    st_le64_pair(buf, p, 0x6d726570, 0x69737369)
    st_le64_pair(buf, p + 8, 0x64206e6f, 0x65696e65)
    st_u8(buf, p + 16, 100)
    st_le32(fmask, 112 * 4, ld_le32(fmask, 112 * 4) | 512)
    p = p + 17
    ;; 10: "not found" (9)
    st_le32(offs, 40, p) st_u8(lens, 10, 9)
    st_le64_pair(buf, p, 0x20746f6e, 0x6e756f66)
    st_u8(buf, p + 8, 100)
    st_le32(fmask, 110 * 4, ld_le32(fmask, 110 * 4) | 1024)
    p = p + 9
    ;; 11: "invalid token" (13)
    st_le32(offs, 44, p) st_u8(lens, 11, 13)
    st_le64_pair(buf, p, 0x61766e69, 0x2064696c)
    st_le32(buf, p + 8, 0x656b6f74)
    st_u8(buf, p + 12, 110)
    st_le32(fmask, 105 * 4, ld_le32(fmask, 105 * 4) | 2048)
    p = p + 13
    ;; 12: "cold start" (10)
    st_le32(offs, 48, p) st_u8(lens, 12, 10)
    st_le64_pair(buf, p, 0x646c6f63, 0x61747320)
    st_u8(buf, p + 8, 114) st_u8(buf, p + 9, 116)
    st_le32(fmask, 99 * 4, ld_le32(fmask, 99 * 4) | 4096)
    p = p + 10
    ;; 13: "queue depth" (11)
    st_le32(offs, 52, p) st_u8(lens, 13, 11)
    st_le64_pair(buf, p, 0x75657571, 0x65642065)
    st_u8(buf, p + 8, 112) st_u8(buf, p + 9, 116) st_u8(buf, p + 10, 104)
    st_le32(fmask, 113 * 4, ld_le32(fmask, 113 * 4) | 8192)
    p = p + 11
    ;; 14: "heap grow" (9)
    st_le32(offs, 56, p) st_u8(lens, 14, 9)
    st_le64_pair(buf, p, 0x70616568, 0x6f726720)
    st_u8(buf, p + 8, 119)
    st_le32(fmask, 104 * 4, ld_le32(fmask, 104 * 4) | 16384)
    p = p + 9
    ;; 15: "checksum mismatch" (17)
    st_le32(offs, 60, p) st_u8(lens, 15, 17)
    st_le64_pair(buf, p, 0x63656863, 0x6d75736b)
    st_le64_pair(buf, p + 8, 0x73696d20, 0x6374616d)
    st_u8(buf, p + 16, 104)
    st_le32(fmask, 99 * 4, ld_le32(fmask, 99 * 4) | 32768)
    g_needles_ready = 1
    return 0
}

fn one_regex_multi(int d, int n) int {
    _= init_needles()
    def int lens = g_scratch + 2832
    def int offs = g_scratch + 2848
    def int buf = g_scratch + 3072
    def int fmask = g_scratch + 3584
    mut int h = fnv_offset()
    mut int hits = 0
    mut int i = 0
    while i < n {
        def int c = ld_u8(d, i)
        mut int mask = rt_wasm_load32_le(fmask, c * 4)
        if mask != 0 {
            mut int best_len = 0
            mut int best_id = 0
            mut int k = 0
            while mask != 0 {
                if (mask & 1) != 0 {
                    def int l = ld_u8(lens, k)
                    if l > best_len && i + l <= n {
                        def int np = buf + ld_le32(offs, k * 4)
                        mut int eq = 1
                        mut int j = 1
                        while j < l {
                            if ld_u8(d, i + j) != ld_u8(np, j) {
                                eq = 0
                                break
                            }
                            j = j + 1
                        }
                        if eq != 0 {
                            best_len = l
                            best_id = k
                        }
                    }
                }
                mask = mask >> 1
                k = k + 1
            }
            if best_len > 0 {
                h = mix64(mix64(h, i), best_id)
                hits = hits + 1
                i = i + best_len
                continue
            }
        }
        i = i + 1
    }
    return mix64(h, hits)
}

fn ny_bench_regex_multi(u32 ptr, u32 len, u32 seed, u32 iters) u64 {
    mut int h = 0
    mut int i = 0
    while i < iters {
        def int si = seed ^ i
        def int p = rt_wasm_black_box(ptr)
        def int l = rt_wasm_black_box(len)
        def int r = rt_wasm_black_box(one_regex_multi(p, l))
        h = (h * 0x100000001b3) ^ (r ^ si)
        i = i + 1
    }
    return h
}

;; ── 4. NDJSON 64k record parser ──────────────────────────────────────────

fn one_json_ndjson(int d, int n) int {
    mut int h = fnv_offset()
    mut int recs = 0
    mut int i = 0
    while i < n {
        if ld_u8(d, i) != 123 {
            i = i + 1
            continue
        }
        i = i + 1
        mut int id = 0
        mut int ts = 0
        mut int lat = 0
        mut int lh = 0
        mut int mh = 0
        while i < n && ld_u8(d, i) != 125 {
            def int c = ld_u8(d, i)
            if c == 44 || c == 32 || c == 9 {
                i = i + 1
                continue
            }
            if c != 34 {
                return bad_sentinel()
            }
            i = i + 1
            def int ks = i
            while i < n && ld_u8(d, i) != 34 {
                i = i + 1
            }
            def int kl = i - ks
            if i < n { i = i + 1 }
            if i < n && ld_u8(d, i) == 58 { i = i + 1 }
            if kl == 2 && ld_u8(d, ks) == 105 && ld_u8(d, ks + 1) == 100 {
                mut int v = 0
                while i < n {
                    def int dc = ld_u8(d, i)
                    if dc < 48 || dc > 57 { break }
                    v = v * 10 + (dc - 48)
                    i = i + 1
                }
                id = v
            } elif kl == 2 && ld_u8(d, ks) == 116 && ld_u8(d, ks + 1) == 115 {
                mut int v = 0
                while i < n {
                    def int dc = ld_u8(d, i)
                    if dc < 48 || dc > 57 { break }
                    v = v * 10 + (dc - 48)
                    i = i + 1
                }
                ts = v
            } elif kl == 3 && ld_u8(d, ks) == 108 && ld_u8(d, ks + 1) == 97 && ld_u8(d, ks + 2) == 116 {
                mut int v = 0
                while i < n {
                    def int dc = ld_u8(d, i)
                    if dc < 48 || dc > 57 { break }
                    v = v * 10 + (dc - 48)
                    i = i + 1
                }
                lat = v
            } elif kl == 5 && ld_u8(d, ks) == 108 && ld_u8(d, ks + 1) == 101 {
                if i < n && ld_u8(d, i) == 34 {
                    i = i + 1
                    mut int sh = fnv_offset()
                    while i < n && ld_u8(d, i) != 34 {
                        sh = (sh ^ ld_u8(d, i)) * 0x100000001b3
                        i = i + 1
                    }
                    if i < n { i = i + 1 }
                    lh = sh
                }
            } elif kl == 3 && ld_u8(d, ks) == 109 && ld_u8(d, ks + 1) == 115 && ld_u8(d, ks + 2) == 103 {
                if i < n && ld_u8(d, i) == 34 {
                    i = i + 1
                    mut int sh = fnv_offset()
                    while i < n && ld_u8(d, i) != 34 {
                        sh = (sh ^ ld_u8(d, i)) * 0x100000001b3
                        i = i + 1
                    }
                    if i < n { i = i + 1 }
                    mh = sh
                }
            } elif i < n && ld_u8(d, i) == 34 {
                i = i + 1
                while i < n && ld_u8(d, i) != 34 {
                    i = i + 1
                }
                if i < n { i = i + 1 }
            } else {
                while i < n && ld_u8(d, i) != 44 && ld_u8(d, i) != 125 {
                    i = i + 1
                }
            }
        }
        if i < n && ld_u8(d, i) == 125 { i = i + 1 }
        if i < n && ld_u8(d, i) == 10 { i = i + 1 }
        h = mix64(mix64(mix64(mix64(mix64(h, id), ts), lat), lh), mh)
        recs = recs + 1
    }
    return mix64(h, recs)
}

fn ny_bench_json_ndjson(u32 ptr, u32 len, u32 seed, u32 iters) u64 {
    mut int h = 0
    mut int i = 0
    while i < iters {
        def int si = seed ^ i
        def int p = rt_wasm_black_box(ptr)
        def int l = rt_wasm_black_box(len)
        def int r = rt_wasm_black_box(one_json_ndjson(p, l))
        h = (h * 0x100000001b3) ^ (r ^ si)
        i = i + 1
    }
    return h
}

;; ── 5. BLAKE3 over 4 MiB ─────────────────────────────────────────────────

fn init_crypto_tables() {
    _= ensure_heap()
    def int iv = g_scratch + 2784
    st_le64_pair(iv, 0, 0x6A09E667, 0xBB67AE85)
    st_le64_pair(iv, 8, 0x3C6EF372, 0xA54FF53A)
    st_le64_pair(iv, 16, 0x510E527F, 0x9B05688C)
    st_le64_pair(iv, 24, 0x1F83D9AB, 0x5BE0CD19)

    def int perm = g_scratch + 2816
    st_le64_pair(perm, 0, 0x0a030602, 0x0d040007)
    st_le64_pair(perm, 8, 0x050c0b01, 0x080f0e09)

    def int sk = g_scratch + 2528
    st_le64_pair(sk, 0, 0x428a2f98, 0x71374491) st_le64_pair(sk, 8, 0xb5c0fbcf, 0xe9b5dba5)
    st_le64_pair(sk, 16, 0x3956c25b, 0x59f111f1) st_le64_pair(sk, 24, 0x923f82a4, 0xab1c5ed5)
    st_le64_pair(sk, 32, 0xd807aa98, 0x12835b01) st_le64_pair(sk, 40, 0x243185be, 0x550c7dc3)
    st_le64_pair(sk, 48, 0x72be5d74, 0x80deb1fe) st_le64_pair(sk, 56, 0x9bdc06a7, 0xc19bf174)
    st_le64_pair(sk, 64, 0xe49b69c1, 0xefbe4786) st_le64_pair(sk, 72, 0x0fc19dc6, 0x240ca1cc)
    st_le64_pair(sk, 80, 0x2de92c6f, 0x4a7484aa) st_le64_pair(sk, 88, 0x5cb0a9dc, 0x76f988da)
    st_le64_pair(sk, 96, 0x983e5152, 0xa831c66d) st_le64_pair(sk, 104, 0xb00327c8, 0xbf597fc7)
    st_le64_pair(sk, 112, 0xc6e00bf3, 0xd5a79147) st_le64_pair(sk, 120, 0x06ca6351, 0x14292967)
    st_le64_pair(sk, 128, 0x27b70a85, 0x2e1b2138) st_le64_pair(sk, 136, 0x4d2c6dfc, 0x53380d13)
    st_le64_pair(sk, 144, 0x650a7354, 0x766a0abb) st_le64_pair(sk, 152, 0x81c2c92e, 0x92722c85)
    st_le64_pair(sk, 160, 0xa2bfe8a1, 0xa81a664b) st_le64_pair(sk, 168, 0xc24b8b70, 0xc76c51a3)
    st_le64_pair(sk, 176, 0xd192e819, 0xd6990624) st_le64_pair(sk, 184, 0xf40e3585, 0x106aa070)
    st_le64_pair(sk, 192, 0x19a4c116, 0x1e376c08) st_le64_pair(sk, 200, 0x2748774c, 0x34b0bcb5)
    st_le64_pair(sk, 208, 0x391c0cb3, 0x4ed8aa4a) st_le64_pair(sk, 216, 0x5b9cca4f, 0x682e6ff3)
    st_le64_pair(sk, 224, 0x748f82ee, 0x78a5636f) st_le64_pair(sk, 232, 0x84c87814, 0x8cc70208)
    st_le64_pair(sk, 240, 0x90befffa, 0xa4506ceb) st_le64_pair(sk, 248, 0xbef9a3f7, 0xc67178f2)
    return 0
}

fn b3_g(int s, int a, int b, int c, int d, int mx, int my) {
    def int ao = a * 4
    def int bo = b * 4
    def int co = c * 4
    def int do = d * 4
    mut int sa = ld_le32(s, ao)
    mut int sb = ld_le32(s, bo)
    mut int sc = ld_le32(s, co)
    mut int sd = ld_le32(s, do)
    sa = (sa + sb + mx) & 0xffffffff
    sd = ror32(sd ^ sa, 16)
    sc = (sc + sd) & 0xffffffff
    sb = ror32(sb ^ sc, 12)
    sa = (sa + sb + my) & 0xffffffff
    sd = ror32(sd ^ sa, 8)
    sc = (sc + sd) & 0xffffffff
    sb = ror32(sb ^ sc, 7)
    st_le32(s, ao, sa)
    st_le32(s, bo, sb)
    st_le32(s, co, sc)
    st_le32(s, do, sd)
    return 0
}

fn b3_compress(int cv, int block, int counter, int blen, int flags, int out) {
    def int iv = g_scratch + 2784
    mut int s0 = ld_le32(cv, 0)
    mut int s1 = ld_le32(cv, 4)
    mut int s2 = ld_le32(cv, 8)
    mut int s3 = ld_le32(cv, 12)
    mut int s4 = ld_le32(cv, 16)
    mut int s5 = ld_le32(cv, 20)
    mut int s6 = ld_le32(cv, 24)
    mut int s7 = ld_le32(cv, 28)
    mut int s8 = ld_le32(iv, 0)
    mut int s9 = ld_le32(iv, 4)
    mut int s10 = ld_le32(iv, 8)
    mut int s11 = ld_le32(iv, 12)
    mut int s12 = counter & 0xffffffff
    mut int s13 = (counter >> 32) & 0xffffffff
    mut int s14 = blen & 0xffffffff
    mut int s15 = flags & 0xffffffff

    mut int m0 = ld_le32(block, 0)
    mut int m1 = ld_le32(block, 4)
    mut int m2 = ld_le32(block, 8)
    mut int m3 = ld_le32(block, 12)
    mut int m4 = ld_le32(block, 16)
    mut int m5 = ld_le32(block, 20)
    mut int m6 = ld_le32(block, 24)
    mut int m7 = ld_le32(block, 28)
    mut int m8 = ld_le32(block, 32)
    mut int m9 = ld_le32(block, 36)
    mut int m10 = ld_le32(block, 40)
    mut int m11 = ld_le32(block, 44)
    mut int m12 = ld_le32(block, 48)
    mut int m13 = ld_le32(block, 52)
    mut int m14 = ld_le32(block, 56)
    mut int m15 = ld_le32(block, 60)

    mut int r = 0
    while r < 7 {
        s0 = (s0 + s4 + m0) & 0xffffffff s12 = ror32(s12 ^ s0, 16) s8 = (s8 + s12) & 0xffffffff s4 = ror32(s4 ^ s8, 12)
        s0 = (s0 + s4 + m1) & 0xffffffff s12 = ror32(s12 ^ s0, 8)  s8 = (s8 + s12) & 0xffffffff s4 = ror32(s4 ^ s8, 7)

        s1 = (s1 + s5 + m2) & 0xffffffff s13 = ror32(s13 ^ s1, 16) s9 = (s9 + s13) & 0xffffffff s5 = ror32(s5 ^ s9, 12)
        s1 = (s1 + s5 + m3) & 0xffffffff s13 = ror32(s13 ^ s1, 8)  s9 = (s9 + s13) & 0xffffffff s5 = ror32(s5 ^ s9, 7)

        s2 = (s2 + s6 + m4) & 0xffffffff s14 = ror32(s14 ^ s2, 16) s10 = (s10 + s14) & 0xffffffff s6 = ror32(s6 ^ s10, 12)
        s2 = (s2 + s6 + m5) & 0xffffffff s14 = ror32(s14 ^ s2, 8)  s10 = (s10 + s14) & 0xffffffff s6 = ror32(s6 ^ s10, 7)

        s3 = (s3 + s7 + m6) & 0xffffffff s15 = ror32(s15 ^ s3, 16) s11 = (s11 + s15) & 0xffffffff s7 = ror32(s7 ^ s11, 12)
        s3 = (s3 + s7 + m7) & 0xffffffff s15 = ror32(s15 ^ s3, 8)  s11 = (s11 + s15) & 0xffffffff s7 = ror32(s7 ^ s11, 7)

        s0 = (s0 + s5 + m8) & 0xffffffff s15 = ror32(s15 ^ s0, 16) s10 = (s10 + s15) & 0xffffffff s5 = ror32(s5 ^ s10, 12)
        s0 = (s0 + s5 + m9) & 0xffffffff s15 = ror32(s15 ^ s0, 8)  s10 = (s10 + s15) & 0xffffffff s5 = ror32(s5 ^ s10, 7)

        s1 = (s1 + s6 + m10) & 0xffffffff s12 = ror32(s12 ^ s1, 16) s11 = (s11 + s12) & 0xffffffff s6 = ror32(s6 ^ s11, 12)
        s1 = (s1 + s6 + m11) & 0xffffffff s12 = ror32(s12 ^ s1, 8)  s11 = (s11 + s12) & 0xffffffff s6 = ror32(s6 ^ s11, 7)

        s2 = (s2 + s7 + m12) & 0xffffffff s13 = ror32(s13 ^ s2, 16) s8 = (s8 + s13) & 0xffffffff s7 = ror32(s7 ^ s8, 12)
        s2 = (s2 + s7 + m13) & 0xffffffff s13 = ror32(s13 ^ s2, 8)  s8 = (s8 + s13) & 0xffffffff s7 = ror32(s7 ^ s8, 7)

        s3 = (s3 + s4 + m14) & 0xffffffff s14 = ror32(s14 ^ s3, 16) s9 = (s9 + s14) & 0xffffffff s4 = ror32(s4 ^ s9, 12)
        s3 = (s3 + s4 + m15) & 0xffffffff s14 = ror32(s14 ^ s3, 8)  s9 = (s9 + s14) & 0xffffffff s4 = ror32(s4 ^ s9, 7)

        if r < 6 {
            def int t0 = m2  def int t1 = m6  def int t2 = m3  def int t3 = m10
            def int t4 = m7  def int t5 = m0  def int t6 = m4  def int t7 = m13
            def int t8 = m1  def int t9 = m11 def int t10 = m12 def int t11 = m5
            def int t12 = m9 def int t13 = m14 def int t14 = m15 def int t15 = m8
            m0 = t0 m1 = t1 m2 = t2 m3 = t3 m4 = t4 m5 = t5 m6 = t6 m7 = t7
            m8 = t8 m9 = t9 m10 = t10 m11 = t11 m12 = t12 m13 = t13 m14 = t14 m15 = t15
        }
        r = r + 1
    }
    st_le32(out, 0, s0 ^ s8)
    st_le32(out, 4, s1 ^ s9)
    st_le32(out, 8, s2 ^ s10)
    st_le32(out, 12, s3 ^ s11)
    st_le32(out, 16, s4 ^ s12)
    st_le32(out, 20, s5 ^ s13)
    st_le32(out, 24, s6 ^ s14)
    st_le32(out, 28, s7 ^ s15)
    return 0
}

fn one_blake3_4mb(int d, int n) int {
    _= init_crypto_tables()
    def int cv_stack = g_scratch
    def int cv = g_scratch + 1920
    def int mw = g_scratch + 1952
    def int out = g_scratch + 2016
    def int blk = g_scratch + 2080
    def int dig = g_scratch + 2208
    def int iv = g_scratch + 2784

    mut int sp = 0
    mut int chunk_idx = 0
    mut int off = 0
    while off < n || (n == 0 && chunk_idx == 0) {
        mut int clen = n - off
        if clen > 1024 { clen = 1024 }
        mut int i = 0
        while i < 8 {
            st_le32(cv, i * 4, ld_le32(iv, i * 4))
            i = i + 1
        }
        mut int boff = 0
        while boff < clen || (clen == 0 && boff == 0) {
            mut int blen = clen - boff
            if blen > 64 { blen = 64 }
            if blen == 64 {
                b3_compress(cv, d + off + boff, chunk_idx, 64, (if boff == 0 { 1 } else { 0 }) | (if boff + blen == clen { 2 } else { 0 }) | (if off + clen == n && chunk_idx == 0 && boff + blen == clen { 8 } else { 0 }), out)
            } else {
                mut int k = 0
                while k < 64 {
                    if k < blen {
                        st_u8(blk, k, ld_u8(d, off + boff + k))
                    } else {
                        st_u8(blk, k, 0)
                    }
                    k = k + 1
                }
                b3_compress(cv, blk, chunk_idx, blen, (if boff == 0 { 1 } else { 0 }) | (if boff + blen == clen { 2 } else { 0 }) | (if off + clen == n && chunk_idx == 0 && boff + blen == clen { 8 } else { 0 }), out)
            }
            i = 0
            while i < 8 {
                st_le32(cv, i * 4, ld_le32(out, i * 4))
                i = i + 1
            }
            boff = boff + blen
            if clen == 0 { break }
        }
        if off + clen == n && chunk_idx == 0 {
            i = 0
            while i < 32 {
                st_u8(dig, i, ld_u8(cv, i))
                i = i + 1
            }
            return fold_digest(dig)
        }
        mut int total_chunks = chunk_idx + 1
        while (total_chunks & 1) == 0 && sp > 0 {
            sp = sp - 1
            i = 0
            while i < 8 {
                st_le32(mw, i * 4, ld_le32(cv_stack + sp * 32, i * 4))
                st_le32(mw, (i + 8) * 4, ld_le32(cv, i * 4))
                i = i + 1
            }
            def int fl = 4 | (if off + clen == n && sp == 0 { 8 } else { 0 })
            b3_compress(iv, mw, 0, 64, fl, out)
            i = 0
            while i < 8 {
                st_le32(cv, i * 4, ld_le32(out, i * 4))
                i = i + 1
            }
            total_chunks = total_chunks >> 1
        }
        i = 0
        while i < 8 {
            st_le32(cv_stack + sp * 32, i * 4, ld_le32(cv, i * 4))
            i = i + 1
        }
        sp = sp + 1
        chunk_idx = chunk_idx + 1
        off = off + clen
        if n == 0 { break }
    }
    sp = sp - 1
    mut int i = 0
    while i < 8 {
        st_le32(cv, i * 4, ld_le32(cv_stack + sp * 32, i * 4))
        i = i + 1
    }
    while sp > 0 {
        sp = sp - 1
        i = 0
        while i < 8 {
            st_le32(mw, i * 4, ld_le32(cv_stack + sp * 32, i * 4))
            st_le32(mw, (i + 8) * 4, ld_le32(cv, i * 4))
            i = i + 1
        }
        def int fl = 4 | (if sp == 0 { 8 } else { 0 })
        b3_compress(iv, mw, 0, 64, fl, out)
        i = 0
        while i < 8 {
            st_le32(cv, i * 4, ld_le32(out, i * 4))
            i = i + 1
        }
    }
    i = 0
    while i < 32 {
        st_u8(dig, i, ld_u8(cv, i))
        i = i + 1
    }
    return fold_digest(dig)
}

fn ny_bench_blake3_4mb(u32 ptr, u32 len, u32 seed, u32 iters) u64 {
    mut int h = 0
    mut int i = 0
    while i < iters {
        def int si = seed ^ i
        def int p = rt_wasm_black_box(ptr)
        def int l = rt_wasm_black_box(len)
        def int r = rt_wasm_black_box(one_blake3_4mb(p, l))
        h = (h * 0x100000001b3) ^ (r ^ si)
        i = i + 1
    }
    return h
}

;; ── 6. SHA-256 over 4 MiB ────────────────────────────────────────────────

fn sha256_block(int hp, int blk) {
    def int w = g_scratch + 2240
    def int sk = g_scratch + 2528
    st_le32(w, 0, ld_be32(blk, 0))   st_le32(w, 4, ld_be32(blk, 4))
    st_le32(w, 8, ld_be32(blk, 8))   st_le32(w, 12, ld_be32(blk, 12))
    st_le32(w, 16, ld_be32(blk, 16)) st_le32(w, 20, ld_be32(blk, 20))
    st_le32(w, 24, ld_be32(blk, 24)) st_le32(w, 28, ld_be32(blk, 28))
    st_le32(w, 32, ld_be32(blk, 32)) st_le32(w, 36, ld_be32(blk, 36))
    st_le32(w, 40, ld_be32(blk, 40)) st_le32(w, 44, ld_be32(blk, 44))
    st_le32(w, 48, ld_be32(blk, 48)) st_le32(w, 52, ld_be32(blk, 52))
    st_le32(w, 56, ld_be32(blk, 56)) st_le32(w, 60, ld_be32(blk, 60))
    mut int a = ld_le32(hp, 0)
    mut int b = ld_le32(hp, 4)
    mut int c = ld_le32(hp, 8)
    mut int d = ld_le32(hp, 12)
    mut int e = ld_le32(hp, 16)
    mut int f = ld_le32(hp, 20)
    mut int g = ld_le32(hp, 24)
    mut int hh = ld_le32(hp, 28)
    mut int i = 0
    while i < 16 {
        def int wi0 = ld_le32(w, i * 4)
        def int s1_0 = ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25)
        def int t1_0 = (hh + s1_0 + (g ^ (e & (f ^ g))) + ld_le32(sk, i * 4) + wi0) & 0xffffffff
        def int s0_0 = ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22)
        def int t2_0 = (s0_0 + ((a & b) | (c & (a ^ b)))) & 0xffffffff
        hh = (d + t1_0) & 0xffffffff
        d = (t1_0 + t2_0) & 0xffffffff

        def int wi1 = ld_le32(w, (i + 1) * 4)
        def int s1_1 = ror32(hh, 6) ^ ror32(hh, 11) ^ ror32(hh, 25)
        def int t1_1 = (g + s1_1 + (f ^ (hh & (e ^ f))) + ld_le32(sk, (i + 1) * 4) + wi1) & 0xffffffff
        def int s0_1 = ror32(d, 2) ^ ror32(d, 13) ^ ror32(d, 22)
        def int t2_1 = (s0_1 + ((d & a) | (b & (d ^ a)))) & 0xffffffff
        g = (c + t1_1) & 0xffffffff
        c = (t1_1 + t2_1) & 0xffffffff

        def int wi2 = ld_le32(w, (i + 2) * 4)
        def int s1_2 = ror32(g, 6) ^ ror32(g, 11) ^ ror32(g, 25)
        def int t1_2 = (f + s1_2 + (e ^ (g & (hh ^ e))) + ld_le32(sk, (i + 2) * 4) + wi2) & 0xffffffff
        def int s0_2 = ror32(c, 2) ^ ror32(c, 13) ^ ror32(c, 22)
        def int t2_2 = (s0_2 + ((c & d) | (a & (c ^ d)))) & 0xffffffff
        f = (b + t1_2) & 0xffffffff
        b = (t1_2 + t2_2) & 0xffffffff

        def int wi3 = ld_le32(w, (i + 3) * 4)
        def int s1_3 = ror32(f, 6) ^ ror32(f, 11) ^ ror32(f, 25)
        def int t1_3 = (e + s1_3 + (hh ^ (f & (g ^ hh))) + ld_le32(sk, (i + 3) * 4) + wi3) & 0xffffffff
        def int s0_3 = ror32(b, 2) ^ ror32(b, 13) ^ ror32(b, 22)
        def int t2_3 = (s0_3 + ((b & c) | (d & (b ^ c)))) & 0xffffffff
        e = (a + t1_3) & 0xffffffff
        a = (t1_3 + t2_3) & 0xffffffff
        i = i + 4
    }
    while i < 64 {
        def int slot0 = (i & 15) * 4
        def int w1_0 = ld_le32(w, ((i + 1) & 15) * 4)
        def int w14_0 = ld_le32(w, ((i + 14) & 15) * 4)
        def int wi0 = (ld_le32(w, slot0) + (ror32(w1_0, 7) ^ ror32(w1_0, 18) ^ ((w1_0 & 0xffffffff) >> 3)) + ld_le32(w, ((i + 9) & 15) * 4) + (ror32(w14_0, 17) ^ ror32(w14_0, 19) ^ ((w14_0 & 0xffffffff) >> 10))) & 0xffffffff
        st_le32(w, slot0, wi0)
        def int s1_0 = ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25)
        def int t1_0 = (hh + s1_0 + (g ^ (e & (f ^ g))) + ld_le32(sk, i * 4) + wi0) & 0xffffffff
        def int s0_0 = ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22)
        def int t2_0 = (s0_0 + ((a & b) | (c & (a ^ b)))) & 0xffffffff
        hh = (d + t1_0) & 0xffffffff
        d = (t1_0 + t2_0) & 0xffffffff

        def int slot1 = ((i + 1) & 15) * 4
        def int w1_1 = ld_le32(w, ((i + 2) & 15) * 4)
        def int w14_1 = ld_le32(w, ((i + 15) & 15) * 4)
        def int wi1 = (ld_le32(w, slot1) + (ror32(w1_1, 7) ^ ror32(w1_1, 18) ^ ((w1_1 & 0xffffffff) >> 3)) + ld_le32(w, ((i + 10) & 15) * 4) + (ror32(w14_1, 17) ^ ror32(w14_1, 19) ^ ((w14_1 & 0xffffffff) >> 10))) & 0xffffffff
        st_le32(w, slot1, wi1)
        def int s1_1 = ror32(hh, 6) ^ ror32(hh, 11) ^ ror32(hh, 25)
        def int t1_1 = (g + s1_1 + (f ^ (hh & (e ^ f))) + ld_le32(sk, (i + 1) * 4) + wi1) & 0xffffffff
        def int s0_1 = ror32(d, 2) ^ ror32(d, 13) ^ ror32(d, 22)
        def int t2_1 = (s0_1 + ((d & a) | (b & (d ^ a)))) & 0xffffffff
        g = (c + t1_1) & 0xffffffff
        c = (t1_1 + t2_1) & 0xffffffff

        def int slot2 = ((i + 2) & 15) * 4
        def int w1_2 = ld_le32(w, ((i + 3) & 15) * 4)
        def int w14_2 = ld_le32(w, (i & 15) * 4)
        def int wi2 = (ld_le32(w, slot2) + (ror32(w1_2, 7) ^ ror32(w1_2, 18) ^ ((w1_2 & 0xffffffff) >> 3)) + ld_le32(w, ((i + 11) & 15) * 4) + (ror32(w14_2, 17) ^ ror32(w14_2, 19) ^ ((w14_2 & 0xffffffff) >> 10))) & 0xffffffff
        st_le32(w, slot2, wi2)
        def int s1_2 = ror32(g, 6) ^ ror32(g, 11) ^ ror32(g, 25)
        def int t1_2 = (f + s1_2 + (e ^ (g & (hh ^ e))) + ld_le32(sk, (i + 2) * 4) + wi2) & 0xffffffff
        def int s0_2 = ror32(c, 2) ^ ror32(c, 13) ^ ror32(c, 22)
        def int t2_2 = (s0_2 + ((c & d) | (a & (c ^ d)))) & 0xffffffff
        f = (b + t1_2) & 0xffffffff
        b = (t1_2 + t2_2) & 0xffffffff

        def int slot3 = ((i + 3) & 15) * 4
        def int w1_3 = ld_le32(w, ((i + 4) & 15) * 4)
        def int w14_3 = ld_le32(w, ((i + 1) & 15) * 4)
        def int wi3 = (ld_le32(w, slot3) + (ror32(w1_3, 7) ^ ror32(w1_3, 18) ^ ((w1_3 & 0xffffffff) >> 3)) + ld_le32(w, ((i + 12) & 15) * 4) + (ror32(w14_3, 17) ^ ror32(w14_3, 19) ^ ((w14_3 & 0xffffffff) >> 10))) & 0xffffffff
        st_le32(w, slot3, wi3)
        def int s1_3 = ror32(f, 6) ^ ror32(f, 11) ^ ror32(f, 25)
        def int t1_3 = (e + s1_3 + (hh ^ (f & (g ^ hh))) + ld_le32(sk, (i + 3) * 4) + wi3) & 0xffffffff
        def int s0_3 = ror32(b, 2) ^ ror32(b, 13) ^ ror32(b, 22)
        def int t2_3 = (s0_3 + ((b & c) | (d & (b ^ c)))) & 0xffffffff
        e = (a + t1_3) & 0xffffffff
        a = (t1_3 + t2_3) & 0xffffffff
        i = i + 4
    }
    st_le32(hp, 0, (ld_le32(hp, 0) + a) & 0xffffffff)
    st_le32(hp, 4, (ld_le32(hp, 4) + b) & 0xffffffff)
    st_le32(hp, 8, (ld_le32(hp, 8) + c) & 0xffffffff)
    st_le32(hp, 12, (ld_le32(hp, 12) + d) & 0xffffffff)
    st_le32(hp, 16, (ld_le32(hp, 16) + e) & 0xffffffff)
    st_le32(hp, 20, (ld_le32(hp, 20) + f) & 0xffffffff)
    st_le32(hp, 24, (ld_le32(hp, 24) + g) & 0xffffffff)
    st_le32(hp, 28, (ld_le32(hp, 28) + hh) & 0xffffffff)
    return 0
}

fn one_sha256_4mb(int d, int n) int {
    _= init_crypto_tables()
    def int hp = g_scratch + 2496
    def int tail = g_scratch + 2080
    def int dig = g_scratch + 2208
    st_le32(hp, 0, 0x6a09e667) st_le32(hp, 4, 0xbb67ae85)
    st_le32(hp, 8, 0x3c6ef372) st_le32(hp, 12, 0xa54ff53a)
    st_le32(hp, 16, 0x510e527f) st_le32(hp, 20, 0x9b05688c)
    st_le32(hp, 24, 0x1f83d9ab) st_le32(hp, 28, 0x5be0cd19)
    mut int off = 0
    while off + 64 <= n {
        sha256_block(hp, d + off)
        off = off + 64
    }
    def int rem = n - off
    mut int i = 0
    while i < 128 {
        st_u8(tail, i, 0)
        i = i + 1
    }
    i = 0
    while i < rem {
        st_u8(tail, i, ld_u8(d, off + i))
        i = i + 1
    }
    st_u8(tail, rem, 0x80)
    def int total_blk = if rem < 56 { 64 } else { 128 }
    def int bits = n * 8
    i = 0
    while i < 8 {
        st_u8(tail, total_blk - 1 - i, (bits >> (i * 8)) & 255)
        i = i + 1
    }
    sha256_block(hp, tail)
    if total_blk == 128 {
        sha256_block(hp, tail + 64)
    }
    i = 0
    while i < 8 {
        st_be32(dig, i * 4, ld_le32(hp, i * 4))
        i = i + 1
    }
    return fold_digest(dig)
}

fn ny_bench_sha256_4mb(u32 ptr, u32 len, u32 seed, u32 iters) u64 {
    mut int h = 0
    mut int i = 0
    while i < iters {
        def int si = seed ^ i
        def int p = rt_wasm_black_box(ptr)
        def int l = rt_wasm_black_box(len)
        def int r = rt_wasm_black_box(one_sha256_4mb(p, l))
        h = (h * 0x100000001b3) ^ (r ^ si)
        i = i + 1
    }
    return h
}
