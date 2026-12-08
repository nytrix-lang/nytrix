;; Keywords: data compression huffman canonical prefix-code decode
;; Shared canonical Huffman code assignment, validation, decoding and tables.
;; References:
;; - RFC 1951 section 3.2.2 (canonical Huffman codes)
;; - OpenEXR PIZ reverse-canonical codes (openexr ImfHuf.cpp)
;; - core.math.parse.data.zlib
;; - core.math.parse.data.piz
;; - core.math.parse.data.vp8
;;
;; Codecs keep their own bit readers. Two views share one implementation:
;;   canonical_ptr  raw arrays for large or hot alphabets (PIZ, VP8L)
;;   canonical      list table for small alphabets (DEFLATE fast tables)
module core.math.parse.data.huffman(canonical, canonical_ptr, decode, build_fast, build_fast_lsb, fill_fast_lsb_code)
use core

;; Builds a canonical code table from per-symbol lengths, using raw arrays.
;;
;; Returns [base, counts, first, bases, offsets, symbols, single, max_len,
;; used, reverse], or 0 on invalid input/allocation failure. `base` owns every
;; pointer in the record and must be freed by the caller.
;;   counts[k]  number of codes of length k
;;   first[k]   first normal canonical code of length k
;;   bases[k]   first reverse-canonical code of length k (OpenEXR PIZ)
;;   offsets[k] index of the first symbol of length k in symbols
;;   symbols    symbol ids ordered by (length, symbol)
;;   single     the only used symbol, or -1
;;   max_len    longest code length present
;;   used       number of symbols with a nonzero length
;;   reverse    the reverse-canonical flag
;;
;; allow_single permits an empty tree or a lone code (DEFLATE distance trees).
;; require_complete enforces a full code space, except for the allow_single
;; case. Returns 0 for an invalid or over-subscribed table.
fn canonical_ptr(ptr lengths, int n, int max_bits, bool reverse, bool allow_single, bool require_complete) any {
   if n < 1 || max_bits < 1 || max_bits > 62 { return 0 }
   def int words = max_bits + 1
   ;; Layout: [single, max_len] header, then counts, first, bases, offsets
   ;; (one i64 per length) and the i32 symbol table. Hot decoders can read a
   ;; table straight from `base` with these fixed offsets.
   def base = zalloc(16 + 4*words*8 + n*4)
   if !base { return 0 }
   store64(base, -1, 0)
   def counts = base + 16
   def first = counts + words*8
   def bases = counts + 2*words*8
   def offsets = counts + 3*words*8
   def symbols = counts + 4*words*8
   if !lengths { free(base) return 0 }
   mut used = 0
   mut only = -1
   mut max_len = 0
   mut i = 0
   while i < n {
      def k = load8(lengths, i)
      if k > max_bits { free(base) return 0 }
      if k > 0 {
         store64(counts, load64(counts, k*8) + 1, k*8)
         used += 1
         only = i
         if k > max_len { max_len = k }
      }
      i += 1
   }
   if used == 0 {
      if !allow_single { free(base) return 0 }
      return [base, counts, first, bases, offsets, symbols, -1, 0, 0, reverse, max_bits]
   }
   mut pos = 0
   mut k = 1
   while k <= max_bits {
      store64(offsets, pos, k*8)
      pos += load64(counts, k*8)
      k += 1
   }
   ;; Place symbols in (length, symbol) order with one pass over the input.
   ;; This keeps large alphabets (OpenEXR PIZ) linear instead of O(n * bits).
   k = 1
   while k <= max_bits {
      store64(first, load64(offsets, k*8), k*8)
      k += 1
   }
   i = 0
   while i < n {
      def len = load8(lengths, i)
      if len > 0 {
         def int at = load64(first, len*8)
         store32(symbols, i, at*4)
         store64(first, at + 1, len*8)
      }
      i += 1
   }
   mut code = 0
   k = 1
   while k <= max_bits {
      code = (code + load64(counts, (k-1)*8)) << 1
      if code + load64(counts, k*8) > (1 << k) { free(base) return 0 }
      store64(first, code, k*8)
      k += 1
   }
   if require_complete && !(allow_single && used == 1) &&
   code + load64(counts, max_bits*8) != (1 << max_bits) {
      free(base)
      return 0
   }
   code = 0
   k = max_bits
   while k >= 1 {
      def count = load64(counts, k*8)
      if code + count > (1 << k) { free(base) return 0 }
      store64(bases, code, k*8)
      code = (code + count) >> 1
      k -= 1
   }
   store64(base, used == 1 ? only : -1, 0)
   store64(base, max_len, 8)
   [base, counts, first, bases, offsets, symbols, (used == 1 ? only : -1), max_len, used, reverse, max_bits]
}

;; List view of canonical_ptr, used by codecs with small alphabets.
fn canonical(ptr lengths, int n, int max_bits, bool reverse, bool allow_single, bool require_complete) any {
   def p = canonical_ptr(lengths, n, max_bits, reverse, allow_single, require_complete)
   if !p { return 0 }
   def ptr base = p[0]
   def int words = max_bits + 1
   def int counts_off = 16
   def int first_off = 16 + words*8
   def int bases_off = 16 + 2*words*8
   def int offsets_off = 16 + 3*words*8
   def int symbols_off = 16 + 4*words*8
   mut counts = []
   mut first = []
   mut bases = []
   mut offsets = []
   mut k = 0
   while k <= max_bits {
      counts = counts.append(int(load64(base, counts_off + k*8)))
      first = first.append(int(load64(base, first_off + k*8)))
      bases = bases.append(int(load64(base, bases_off + k*8)))
      offsets = offsets.append(int(load64(base, offsets_off + k*8)))
      k += 1
   }
   def used = int(p[8])
   mut symbols = []
   mut i = 0
   while i < used {
      symbols = symbols.append(int(load32(base, symbols_off + i*4)))
      i += 1
   }
   free(base)
   [counts, first, bases, offsets, symbols, int(p[6]), int(p[7]), reverse]
}

;; Decodes one symbol. `next_bit(state)` must return [bit, new_state], or
;; [-1, new_state] on a truncated or invalid stream. Returns [symbol, state].
fn decode(any t, any state, fnptr next_bit) any {
   if !t { return [-1, state] }
   def list<int> counts = t[0]
   def list<int> first = t[1]
   def list<int> bases = t[2]
   def list<int> offsets = t[3]
   def list<int> symbols = t[4]
   if symbols.len == 0 { return [-1, state] }
   def reverse = bool(t[7])
   mut code = 0
   mut k = 1
   mut s = state
   while k < counts.len {
      def res = next_bit(s)
      def bit = int(res[0])
      if bit < 0 { return [-1, res[1]] }
      s = res[1]
      code = (code << 1) | bit
      def int base = reverse ? bases[k] : first[k]
      def int d = code - base
      if d >= 0 && d < counts[k] {
         return [symbols[offsets[k] + d], s]
      }
      k += 1
   }
   [-1, s]
}

;; Builds an MSB-first prefix table from a canonical_ptr record:
;; entry = (symbol << 6) | code_length. Used by PIZ and any decoder that peeks
;; `width` bits at a time. Returns a pointer owned by the caller, or 0 on
;; allocation failure or a duplicate code.
fn build_fast(any t, int width) any {
   if !t || width < 1 || width > 16 { return 0 }
   def ptr tbl = t[0]
   def int max_bits = t.len > 10 ? int(t[10]) : width
   def int words = max_bits + 1
   def int counts_off = 16
   def int first_off = 16 + words*8
   def int bases_off = 16 + 2*words*8
   def int offsets_off = 16 + 3*words*8
   def int symbols_off = 16 + 4*words*8
   def reverse = bool(t[9])
   def out = zalloc((1 << width) * 4)
   if !out { return 0 }
   mut k = 1
   while k <= width && k <= max_bits {
      def count = int(load64(tbl, counts_off + k*8))
      def base = reverse ? int(load64(tbl, bases_off + k*8)) : int(load64(tbl, first_off + k*8))
      def start = int(load64(tbl, offsets_off + k*8))
      mut j = 0
      while j < count {
         def sym = int(load32(tbl, symbols_off + (start + j)*4))
         mut idx = (base + j) << (width - k)
         def stop = idx + (1 << (width - k))
         while idx < stop {
            if load32(out, idx*4) != 0 {
               free(out)
               return 0
            }
            store32(out, (sym << 6) | k, idx*4)
            idx += 1
         }
         j += 1
      }
      k += 1
   }
   out
}

fn _reverse_bits(int code, int n) int {
   mut v = 0
   mut i = 0
   while i < n {
      v = (v << 1) | ((code >> i) & 1)
      i += 1
   }
   v
}

;; Fills a DEFLATE-style LSB-first prefix table from a list table:
;; entry = (symbol << 4) | length. The table must hold (1 << width) 16-bit
;; entries. Returns false only for invalid arguments; invalid table entries
;; remain zero.
fn build_fast_lsb(any t, any table, int width) bool {
   if !t || !table || width < 1 || width > 16 { return false }
   memset(table, 0, (1 << width) * 2)
   def list<int> counts = t[0]
   def list<int> first = t[1]
   def list<int> offsets = t[3]
   def list<int> symbols = t[4]
   mut k = 1
   while k <= width && k < counts.len {
      def int count = counts[k]
      mut j = 0
      while j < count {
         def int sym = symbols[offsets[k] + j]
         mut idx = _reverse_bits(first[k] + j, k)
         while idx < (1 << width) {
            store16(table, (sym << 4) | k, idx * 2)
            idx += 1 << k
         }
         j += 1
      }
      k += 1
   }
   true
}

fn fill_fast_lsb_code(any table, int width, int code, int cl, int sym) bool {
   if !table || width < 1 || width > 16 || cl < 1 || cl > width { return false }
   def int ent = (cl << 32) | (sym & 0xffffffff)
   def int step = 1 << cl
   def int limit = 1 << width
   mut int idx = _reverse_bits(code, cl)
   while idx < limit {
      store64_i(table, ent, idx * 8)
      idx += step
   }
   true
}

fn _selftest_expected_valid(ptr lens, int n, int max_bits, bool allow_single, bool require_complete) bool {
   mut used = 0
   mut kraft = 0
   mut i = 0
   while i < n {
      def k = load8(lens, i)
      if k > 0 {
         used += 1
         kraft += 1 << (max_bits - k)
      }
      i += 1
   }
   if used == 0 { return allow_single }
   if kraft > (1 << max_bits) { return false }
   if require_complete && !(allow_single && used == 1) && kraft != (1 << max_bits) { return false }
   true
}

#main {
   ;; A complete code-length tree with three 2-bit, one 3-bit and two 4-bit
   ;; symbols. Exercise the canonical ordering and LSB-first decode table.
   def lens_storage = zalloc(24)
   def lens = ptr_add(lens_storage, 5)
   assert(lens_storage, "length buffer allocated")
   store8(lens, 2, 1)
   store8(lens, 4, 3)
   store8(lens, 2, 4)
   store8(lens, 4, 16)
   store8(lens, 3, 17)
   store8(lens, 2, 18)
   def tree = canonical(lens, 19, 15, false, false, true)
   assert(is_list(tree), "canonical tree built")
   def list<int> symbols = tree[4]
   assert(symbols == [1, 4, 18, 17, 3, 16], "canonical symbols ordered by length")
   def table = malloc(32)
   assert(table && build_fast_lsb(tree, table, 4), "LSB fast table built")
   assert(load16(table, 0) == 18, "zero prefix maps to symbol 1")
   assert(load16(table, 2) == 290, "one prefix maps to symbol 18")
   assert(load16(table, 4) == 66, "two prefix maps to symbol 4")
   assert(load16(table, 6) == 275, "three prefix maps to symbol 17")
   free(table, lens_storage)

   def integration_lens = zalloc(3)
   assert(integration_lens, "integration length buffer allocated")
   store8(integration_lens, 1, 0)
   store8(integration_lens, 2, 1)
   store8(integration_lens, 2, 2)
   def integration_tree = canonical(integration_lens, 3, 2, false, false, true)
   assert(is_list(integration_tree), "three-symbol canonical tree built")
   def integration_table = malloc(8)
   assert(integration_table && build_fast_lsb(integration_tree, integration_table, 2),
      "three-symbol LSB fast table built")
   assert(load16(integration_table, 0) == 1, "LSB prefix maps to symbol 0")
   assert(load16(integration_table, 2) == 18, "LSB prefix maps to symbol 1")
   assert(load16(integration_table, 4) == 1, "third LSB prefix maps to symbol 0")
   assert(load16(integration_table, 6) == 34, "fourth LSB prefix maps to symbol 2")
   free(integration_table, integration_lens)

   ;; A reverse-canonical tree must be accepted when its Kraft sum is full.
   def exhaustive_lens = zalloc(8)
   assert(exhaustive_lens, "length buffer")
   store8(exhaustive_lens, 1, 0)
   store8(exhaustive_lens, 2, 1)
   store8(exhaustive_lens, 2, 2)
   for rev in [false, true] {
      def complete = canonical_ptr(exhaustive_lens, 3, 2, rev, true, true)
      assert(is_list(complete), "complete [1,2,2] table is valid, reverse=" + to_str(rev))
      free(complete[0])
   }

   mut checked = 0
   mut max_bits = 1
   while max_bits <= 4 {
      mut n = 1
      while n <= 5 {
         mut total = 1
         mut j = 0
         while j < n { total *= max_bits + 1  j += 1 }
         mut v = 0
         while v < total {
            mut x = v
            mut s = 0
            while s < n {
               store8(exhaustive_lens, x % (max_bits + 1), s)
               x = x / (max_bits + 1)
               s += 1
            }
            for allow_single in [false, true] {
               for require_complete in [false, true] {
                  def want = _selftest_expected_valid(exhaustive_lens, n, max_bits, allow_single, require_complete)
                  for rev in [false, true] {
                     def candidate = canonical_ptr(exhaustive_lens, n, max_bits, rev, allow_single, require_complete)
                     def got = is_list(candidate)
                     if got != want {
                        mut desc = []
                        mut d = 0
                        while d < n {
                           desc = desc.append(load8(exhaustive_lens, d))
                           d += 1
                        }
                        assert(false, "lengths " + to_str(desc) + " max_bits=" + to_str(max_bits) +
                           " rev=" + to_str(rev) + " single=" + to_str(allow_single) +
                           " complete=" + to_str(require_complete) + " want=" + to_str(want))
                     }
                     if got { free(candidate[0]) }
                     checked += 1
                  }
               }
            }
            v += 1
         }
         n += 1
      }
      max_bits += 1
   }
   assert(checked > 10000, "exhaustive sweep ran")
   store8(exhaustive_lens, 1, 0)
   store8(exhaustive_lens, 0, 1)
   store8(exhaustive_lens, 0, 2)
   def partial = canonical_ptr(exhaustive_lens, 3, 2, true, false, false)
   assert(is_list(partial), "incomplete reverse table allowed without require_complete")
   free(partial[0], exhaustive_lens)
   print("✓ core.math.parse.data.huffman self-test passed")
}
