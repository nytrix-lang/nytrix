;; Keywords: data compression huffman canonical decode
;; Shared canonical Huffman code assignment, validation, decoding, and lookup
;; tables. Codecs keep their own bit readers; the canonical algorithm lives here.
;;
;; Two views share one implementation:
;;   canonical_ptr  raw arrays for large/hot alphabets (OpenEXR PIZ)
;;   canonical      list table for small alphabets (VP8L, JPEG, DEFLATE)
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
   ;; Leave 16 zeroed guard bytes before each sub-array so values in the
   ;; preceding table (e.g. offsets[max_bits] == 120) can never collide with
   ;; a Nytrix runtime object header tag at (ptr - 8) when boxed in the list.
   def int stride = (words + 2) * 8
   def base = zalloc(16 + 4*stride + n*4 + 16)
   if !base { return 0 }
   def counts = ptr_add(base, 16)
   def first = ptr_add(counts, stride)
   def bases = ptr_add(first, stride)
   def offsets = ptr_add(bases, stride)
   def symbols = ptr_add(offsets, stride)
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
      return [base, counts, first, bases, offsets, symbols, -1, 0, 0, reverse]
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
   ;; Completeness is a property of the length counts (Kraft sum == 1), so the
   ;; forward check above covers reverse tables too. The reverse walk ends at
   ;; 1 for every complete tree, never 0; testing it rejected valid tables.
   [base, counts, first, bases, offsets, symbols, (used == 1 ? only : -1), max_len, used, reverse]
}

;; List view of canonical_ptr, used by codecs with small alphabets.
fn canonical(ptr lengths, int n, int max_bits, bool reverse, bool allow_single, bool require_complete) any {
   def p = canonical_ptr(lengths, n, max_bits, reverse, allow_single, require_complete)
   if !p { return 0 }
   def base = p[0]
   def counts_p = p[1]
   def first_p = p[2]
   def bases_p = p[3]
   def offsets_p = p[4]
   def symbols_p = p[5]
   mut counts = []
   mut first = []
   mut bases = []
   mut offsets = []
   mut k = 0
   while k <= max_bits {
      counts = counts.append(int(load64(counts_p, k*8)))
      first = first.append(int(load64(first_p, k*8)))
      bases = bases.append(int(load64(bases_p, k*8)))
      offsets = offsets.append(int(load64(offsets_p, k*8)))
      k += 1
   }
   def used = int(p[8])
   mut symbols = []
   mut i = 0
   while i < used {
      symbols = symbols.append(int(load32(symbols_p, i*4)))
      i += 1
   }
   free(base)
   [counts, first, bases, offsets, symbols, int(p[6]), int(p[7]), reverse]
}

;; Decodes one symbol. `next_bit(state)` must return [bit, new_state], or
;; [-1, new_state] on a truncated or invalid stream. Returns [symbol, state].
fn decode(any t, any state, fnptr next_bit) any {
   if !t { return [-1, state] }
   ;; Read table fields through non-destructive accessors. Direct list-field
   ;; extraction from an `any` record can transfer ownership of the nested
   ;; arrays in native code; that silently empties a one-owner Huffman table
   ;; after its first symbol and breaks progressive JPEG scans that build a
   ;; fresh table per scan. Huffman tables are immutable and reusable.
   def counts = t.get(0, 0)
   def first = t.get(1, 0)
   def bases = t.get(2, 0)
   def offsets = t.get(3, 0)
   def symbols = t.get(4, 0)
   if !is_list(counts) || !is_list(first) || !is_list(bases) || !is_list(offsets) || !is_list(symbols) || symbols.len == 0 { return [-1, state] }
   def reverse = bool(t.get(7, false))
   mut code = 0
   mut k = 1
   mut s = state
   while k < counts.len {
      def res = next_bit(s)
      def bit = int(res[0])
      if bit < 0 { return [-1, res[1]] }
      s = res[1]
      code = (code << 1) | bit
      def int base = reverse ? int(bases.get(k, 0)) : int(first.get(k, 0))
      def int d = code - base
      if d >= 0 && d < int(counts.get(k, 0)) {
         return [symbols.get(int(offsets.get(k, 0)) + d, -1), s]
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
   def counts = t[1]
   def first = t[2]
   def bases = t[3]
   def offsets = t[4]
   def symbols = t[5]
   def reverse = bool(t[9])
   def out = zalloc((1 << width) * 4)
   if !out { return 0 }
   mut k = 1
   while k <= width {
      def count = int(load64(counts, k*8))
      def base = reverse ? int(load64(bases, k*8)) : int(load64(first, k*8))
      def start = int(load64(offsets, k*8))
      mut j = 0
      while j < count {
         def sym = int(load32(symbols, (start + j)*4))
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

;; Fills all entries matching MSB-first codeword `code` of bit length `cl` into
;; an LSB-first `(1 << width)` i64 lookup table with `(cl << 32) | sym`.
;; Used by LSB-first codecs with non-canonical prefix trees (e.g. Vorbis).
fn fill_fast_lsb_code(ptr table, int width, int code, int cl, int sym) {
   if !table || cl < 1 || cl > width || width > 16 { return }
   def int step = 1 << cl
   def int limit = 1 << width
   def int entry = (cl << 32) | (sym & 0xffffffff)
   mut int idx = _reverse_bits(code, cl)
   while idx < limit {
      store64_i(table, entry, idx * 8)
      idx += step
   }
}
