;; Keywords: font shaping opentype gsub gpos kerning ligature arabic rtl
;; Native OpenType text shaper with HarfBuzz-compatible glyph records.
;; References:
;; - OpenType specification (cmap, hmtx, GDEF, GSUB, GPOS, kern)
;; - Unicode Standard Annex #9 and ArabicShaping.txt (joining types)
;; - core.os.ui.font.truetype
;; - core.os.ui.font.harfbuzz
;;
;; Covers cmap, hmtx, GDEF, GSUB and GPOS lookups, the legacy kern table,
;; Arabic joining forms and right-to-left output order, with no foreign
;; library. Records are [glyph_id, cluster_byte, x_advance, y_advance,
;; x_offset, y_offset] in pixels, in visual order, as HarfBuzz returns them.
;; NYTRIX_C_LIB=harfbuzz (or `all`) shapes through the system HarfBuzz
;; instead, for A/B comparison; compare() reports the first differing field.
;; Not implemented: full Unicode normalization (common Latin-1 compositions
;; are covered), vertical text, device-table hinting adjustments and emoji
;; ZWJ sequences. supports() fails closed for Syriac, Thaana, N'Ko, Samaritan,
;; Mandaic, Indic scripts, Thai, Lao, Tibetan, Myanmar, Khmer, Mongolian and
;; other script blocks beyond the supported Latin, Greek, Cyrillic, Hebrew,
;; Arabic, kana, Han and precomposed Hangul paths.
module core.os.ui.font.shape(available, oracle_mode, supports, shape, shape_native, load_font, compare, glyph_index)
use core
use core.os (file_read, env)
use core.str as str
use core.os.ui.font.harfbuzz as hb
use core.str (ascii_is_digit)

mut _fonts = dict(16)
mut _cache = dict(256)
mut _cache_count = 0
mut _hb_checked = false
mut _hb_ready = false

fn oracle_mode() str {
   "Returns the NY_SHAPE_ORACLE setting(empty when unset); the native shaper is mandatory unless it names an oracle."
   def v = env("NY_SHAPE_ORACLE")
   is_str(v) ? to_str(v) : ""
}

fn available() bool {
   "The native shaper is always available."
   true
}

;; ---------------------------------------------------------------- bytes ----
fn _u8(str d, int o) int {
   if o < 0 || o >= d.len { return 0 }
   load8(d, o) & 255
}

fn _u16(str d, int o) int { (_u8(d, o) << 8) | _u8(d, o + 1) }

fn _i16(str d, int o) int {
   def v = _u16(d, o)
   v >= 32768 ? v - 65536 : v
}

fn _u32(str d, int o) int { (_u16(d, o) << 16) | _u16(d, o + 2) }

fn _tag(str d, int o) str {
   ;; A substring of the font data; building it from chr() of loaded bytes
   ;; crashed the JIT route (a std-module chr/concat hazard).
   if o < 0 || o + 4 > d.len { return "" }
   str._substr(d, o, o + 4)
}

fn _has(str d, int o, int n) bool { o > 0 && n >= 0 && o + n <= d.len }

;; ----------------------------------------------------------------- font ----
fn _layout_header(str d, str tag, int off, int size) bool {
   ;; Ignore optional layout tables with an unsupported or displaced header.
   ;; Their first offsets must never be interpreted as versions or counts.
   if tag != "GSUB" && tag != "GPOS" && tag != "GDEF" { return true }
   if size < 10 || _u16(d, off) != 1 { return false }
   def minor = _u16(d, off + 2)
   if tag == "GDEF" {
      if minor == 0 { return size >= 12 }
      if minor == 2 { return size >= 14 }
      return minor == 3 && size >= 18
   }
   if minor > 1 { return false }
   def header = minor == 0 ? 10 : 14
   if size < header { return false }
   for field in [4, 6, 8] {
      def start = _u16(d, off + field)
      if start < header || start + 2 > size { return false }
      def stride = field == 8 ? 2 : 6
      if start + 2 + stride * _u16(d, off + start) > size { return false }
   }
   true
}

fn load_font(str path) any {
   "Parses(and caches) the tables the shaper needs; 0 if the file is not an sfnt font."
   def cached = _fonts.get(path, 0)
   if cached { return cached }
   def raw = match file_read(path) {
      ok(content) -> to_str(content)
      err(_) -> ""
   }
   if raw.len < 12 { return 0 }
   mut base = 0
   if _tag(raw, 0) == "ttcf" { base = _u32(raw, 12) }
   def num_tables = _u16(raw, base + 4)
   mut tables = dict(32)
   mut i = 0
   while i < num_tables {
      def rec = base + 12 + i * 16
      def off = _u32(raw, rec + 8)
      def len = _u32(raw, rec + 12)
      def tag = _tag(raw, rec)
      if off > 0 && off + len <= raw.len && _layout_header(raw, tag, off, len) { tables[tag] = off }
      i += 1
   }
   def head = tables.get("head", 0)
   def hhea = tables.get("hhea", 0)
   def maxp = tables.get("maxp", 0)
   if !head || !hhea || !tables.get("hmtx", 0) || !tables.get("cmap", 0) { return 0 }
   def gdef = tables.get("GDEF", 0)
   mut font = {
      "data": raw,
      "upem": max(16, _u16(raw, head + 18)),
      "num_glyphs": maxp ? _u16(raw, maxp + 4) : 65535,
      "num_hmetrics": max(1, _u16(raw, hhea + 34)),
      "hmtx": tables.get("hmtx", 0),
      "cmap": _pick_cmap(raw, tables.get("cmap", 0)),
      "gdef_class": gdef && _u16(raw, gdef + 4) ? gdef + _u16(raw, gdef + 4) : 0,
      "gdef_mark_class": gdef && _u16(raw, gdef + 10) ? gdef + _u16(raw, gdef + 10) : 0,
      "gdef_mark_sets": gdef && _u32(raw, gdef) >= 65538 && _u16(raw, gdef + 12) ? gdef + _u16(raw, gdef + 12) : 0,
      "gsub": tables.get("GSUB", 0),
      "gpos": tables.get("GPOS", 0),
      "kern": tables.get("kern", 0),
      "gids": dict(256)
   }
   _fonts[path] = font
   font
}

fn _pick_cmap(str d, int cmap) int {
   def count = _u16(d, cmap + 2)
   mut best = 0
   mut best_rank = 0
   mut i = 0
   while i < count {
      def rec = cmap + 4 + i * 8
      def platform = _u16(d, rec)
      def encoding = _u16(d, rec + 2)
      def sub = cmap + _u32(d, rec + 4)
      def format = _u16(d, sub)
      mut rank = 0
      if format == 12 && (platform == 3 && encoding == 10 || platform == 0) { rank = 4 }
      elif format == 4 && platform == 3 && encoding == 1 { rank = 3 }
      elif format == 4 && platform == 0 { rank = 2 }
      elif format == 4 && platform == 3 && encoding == 0 { rank = 1 }
      if rank > best_rank && sub < d.len {
         best = sub
         best_rank = rank
      }
      i += 1
   }
   best
}

fn glyph_index(dict font, int cp) int {
   "Maps a code point to a glyph id with the font's best Unicode cmap(0 = .notdef)."
   def dict gids = font.get("gids", dict(0))
   def cached = gids.get(cp, -1)
   if cached >= 0 { return int(cached) }
   def d = to_str(font.get("data", ""))
   def sub = int(font.get("cmap", 0))
   mut gid = 0
   if sub > 0 {
      def format = _u16(d, sub)
      if format == 4 && cp <= 65535 {
         def seg2 = _u16(d, sub + 6)
         def ends = sub + 14
         def starts = ends + seg2 + 2
         def deltas = starts + seg2
         def ranges = deltas + seg2
         mut lo = 0
         mut hi = seg2 / 2
         while lo < hi {
            def mid = (lo + hi) / 2
            if _u16(d, ends + mid * 2) < cp { lo = mid + 1 } else { hi = mid }
         }
         if lo < seg2 / 2 {
            def s = lo * 2
            def start = _u16(d, starts + s)
            if cp >= start {
               def delta = _u16(d, deltas + s)
               def ro = _u16(d, ranges + s)
               if ro == 0 {
                  gid = (cp + delta) & 65535
               } else {
                  def g = _u16(d, ranges + s + ro + (cp - start) * 2)
                  gid = g ? (g + delta) & 65535 : 0
               }
            }
         }
      } elif format == 12 {
         def groups = _u32(d, sub + 12)
         mut lo = 0
         mut hi = groups
         while lo < hi {
            def mid = (lo + hi) / 2
            def g = sub + 16 + mid * 12
            if _u32(d, g + 4) < cp { lo = mid + 1 } else { hi = mid }
         }
         if lo < groups {
            def g = sub + 16 + lo * 12
            if cp >= _u32(d, g) { gid = _u32(d, g + 8) + (cp - _u32(d, g)) }
         }
      }
   }
   if gid >= int(font.get("num_glyphs", 65535)) { gid = 0 }
   gids[cp] = gid
   gid
}

fn _advance(dict font, int gid) int {
   def d = to_str(font.get("data", ""))
   def n = int(font.get("num_hmetrics", 1))
   def hmtx = int(font.get("hmtx", 0))
   _u16(d, hmtx + 4 * (gid < n ? gid : n - 1))
}

fn _glyph_class(dict font, int gid) int {
   def cd = int(font.get("gdef_class", 0))
   cd ? _class_def(to_str(font.get("data", "")), cd, gid) : 0
}

;; ------------------------------------------------- coverage and classes ----
fn _coverage(str d, int off, int gid) int {
   if off <= 0 || off >= d.len { return -1 }
   def format = _u16(d, off)
   if format == 1 {
      def count = _u16(d, off + 2)
      mut lo = 0
      mut hi = count
      while lo < hi {
         def mid = (lo + hi) / 2
         def g = _u16(d, off + 4 + mid * 2)
         if g == gid { return mid }
         if g < gid { lo = mid + 1 } else { hi = mid }
      }
   } elif format == 2 {
      def count = _u16(d, off + 2)
      mut lo = 0
      mut hi = count
      while lo < hi {
         def mid = (lo + hi) / 2
         def r = off + 4 + mid * 6
         if _u16(d, r + 2) < gid { lo = mid + 1 }
         elif _u16(d, r) > gid { hi = mid }
         else { return _u16(d, r + 4) + gid - _u16(d, r) }
      }
   }
   -1
}

fn _class_def(str d, int off, int gid) int {
   if off <= 0 || off >= d.len { return 0 }
   def format = _u16(d, off)
   if format == 1 {
      def start = _u16(d, off + 2)
      def count = _u16(d, off + 4)
      if gid >= start && gid < start + count { return _u16(d, off + 6 + (gid - start) * 2) }
   } elif format == 2 {
      def count = _u16(d, off + 2)
      mut lo = 0
      mut hi = count
      while lo < hi {
         def mid = (lo + hi) / 2
         def r = off + 4 + mid * 6
         if _u16(d, r + 2) < gid { lo = mid + 1 }
         elif _u16(d, r) > gid { hi = mid }
         else { return _u16(d, r + 4) }
      }
   }
   0
}

;; --------------------------------------------------------------- buffer ----
;; A glyph is [gid, cluster, mask, gdef_class, lig_id, lig_comp, codepoint].
def int G_GID = 0
def int G_CLUSTER = 1
def int G_MASK = 2
def int G_CLASS = 3
def int G_LIG_ID = 4
def int G_LIG_COMP = 5
def int MASK_GLOBAL = 1
def int MASK_ISOL = 2
def int MASK_FINA = 4
def int MASK_MEDI = 8
def int MASK_INIT = 16
def int MASK_FRAC = 32
def int MASK_NUMR = 64
def int MASK_DNOM = 128

fn _fraction_masks(list buf) list {
   ;; HarfBuzz enables frac/numr/dnom only around U+2044 FRACTION SLASH: the
   ;; digits before it are numerators, those after it denominators. Applying
   ;; them globally turns every digit into a small raised numerator glyph.
   mut out = buf
   mut i = 0
   while i < out.len {
      if int(out.get(i).get(6)) == 0x2044 {
         mut start = i
         while start > 0 && ascii_is_digit(int(out.get(start - 1).get(6))) { start -= 1 }
         mut end = i + 1
         while end < out.len && ascii_is_digit(int(out.get(end).get(6))) { end += 1 }
         mut j = start
         while j < end {
            def add = j < i ? (MASK_FRAC | MASK_NUMR) : (j == i ? MASK_FRAC : (MASK_FRAC | MASK_DNOM))
            mut g = out.get(j)
            g[G_MASK] = int(g.get(G_MASK)) | add
            out[j] = g
            j += 1
         }
         i = end
         continue
      }
      i += 1
   }
   out
}

fn _mask_or(int a, int b) int { a | b }

fn _utf8_decode(str text) list {
   ;; [code point, byte offset] pairs.
   mut out = []
   mut i = 0
   while i < text.len {
      def b = _u8(text, i)
      mut cp = b
      mut n = 1
      if b >= 240 && i + 3 < text.len {
         cp = ((b & 7) << 18) | ((_u8(text, i + 1) & 63) << 12) | ((_u8(text, i + 2) & 63) << 6) | (_u8(text, i + 3) & 63)
         n = 4
      } elif b >= 224 && i + 2 < text.len {
         cp = ((b & 15) << 12) | ((_u8(text, i + 1) & 63) << 6) | (_u8(text, i + 2) & 63)
         n = 3
      } elif b >= 192 && i + 1 < text.len {
         cp = ((b & 31) << 6) | (_u8(text, i + 1) & 63)
         n = 2
      }
      out = out.append([cp, i])
      i += n
   }
   out
}

fn _compose_latin(int base, int mark) int {
   ;; Common canonical Latin compositions. Unmapped combining marks remain
   ;; separate glyphs and retain their original source cluster.
   if base == 65 {
      if mark == 768 { return 192 } if mark == 769 { return 193 }
      if mark == 770 { return 194 } if mark == 771 { return 195 }
      if mark == 776 { return 196 } if mark == 778 { return 197 }
   }
   if base == 67 && mark == 807 { return 199 }
   if base == 69 {
      if mark == 768 { return 200 } if mark == 769 { return 201 }
      if mark == 770 { return 202 } if mark == 776 { return 203 }
   }
   if base == 73 {
      if mark == 768 { return 204 } if mark == 769 { return 205 }
      if mark == 770 { return 206 } if mark == 776 { return 207 }
   }
   if base == 78 && mark == 771 { return 209 }
   if base == 79 {
      if mark == 768 { return 210 } if mark == 769 { return 211 }
      if mark == 770 { return 212 } if mark == 771 { return 213 }
      if mark == 776 { return 214 }
   }
   if base == 85 {
      if mark == 768 { return 217 } if mark == 769 { return 218 }
      if mark == 770 { return 219 } if mark == 776 { return 220 }
   }
   if base == 89 && mark == 769 { return 221 }
   if base == 97 {
      if mark == 768 { return 224 } if mark == 769 { return 225 }
      if mark == 770 { return 226 } if mark == 771 { return 227 }
      if mark == 776 { return 228 } if mark == 778 { return 229 }
   }
   if base == 99 && mark == 807 { return 231 }
   if base == 101 {
      if mark == 768 { return 232 } if mark == 769 { return 233 }
      if mark == 770 { return 234 } if mark == 776 { return 235 }
   }
   if base == 105 {
      if mark == 768 { return 236 } if mark == 769 { return 237 }
      if mark == 770 { return 238 } if mark == 776 { return 239 }
   }
   if base == 110 && mark == 771 { return 241 }
   if base == 111 {
      if mark == 768 { return 242 } if mark == 769 { return 243 }
      if mark == 770 { return 244 } if mark == 771 { return 245 }
      if mark == 776 { return 246 }
   }
   if base == 117 {
      if mark == 768 { return 249 } if mark == 769 { return 250 }
      if mark == 770 { return 251 } if mark == 776 { return 252 }
   }
   if base == 121 {
      if mark == 769 { return 253 }
      if mark == 776 { return 255 }
   }
   if base == 89 && mark == 776 { return 376 }
   0
}

fn _compose_cps(list cps) list {
   mut out = []
   for item in cps {
      def cp = int(item.get(0))
      def offset = int(item.get(1))
      if _is_combining_cp(cp) && out.len > 0 {
         def previous = out.get(out.len - 1)
         def composed = _compose_latin(int(previous.get(0)), cp)
         if composed > 0 {
            out[out.len - 1] = [composed, int(previous.get(1))]
            continue
         }
      }
      out = out.append([cp, offset])
   }
   out
}

fn _is_rtl_cp(int cp) bool {
   (cp >= 1424 && cp <= 2303) || (cp >= 64285 && cp <= 65023) || (cp >= 65136 && cp <= 65279) ||
   (cp >= 67584 && cp <= 69631) || (cp >= 124928 && cp <= 126719)
}

fn _is_arabic_cp(int cp) bool {
   (cp >= 1536 && cp <= 1791) || (cp >= 1872 && cp <= 1919) || (cp >= 2208 && cp <= 2303) ||
   (cp >= 64336 && cp <= 65023) || (cp >= 65136 && cp <= 65279) ||
   (cp >= 126464 && cp <= 126719)
}

fn _is_combining_cp(int cp) bool {
   (cp >= 0x0300 && cp <= 0x036F) || (cp >= 0x0483 && cp <= 0x0489) ||
   (cp >= 0x0591 && cp <= 0x05BD) || cp == 0x05BF || (cp >= 0x05C1 && cp <= 0x05C2) ||
   (cp >= 0x05C4 && cp <= 0x05C5) || cp == 0x05C7 ||
   (cp >= 0x0610 && cp <= 0x061A) || (cp >= 0x064B && cp <= 0x065F) || cp == 0x0670 ||
   (cp >= 0x06D6 && cp <= 0x06ED) || (cp >= 0x1AB0 && cp <= 0x1AFF) ||
   (cp >= 0x1DC0 && cp <= 0x1DFF) || (cp >= 0x20D0 && cp <= 0x20FF) ||
   (cp >= 0xFE20 && cp <= 0xFE2F)
}

fn _unsupported_complex_cp(int cp) bool {
   ;; These scripts require syllable reordering, shaping state machines, or
   ;; cursive attachment that this engine does not implement yet. Fail closed
   ;; instead of emitting isolated cmap glyphs with incorrect visual order.
   (cp >= 0x0700 && cp <= 0x08FF && !_is_arabic_cp(cp)) ||
   (cp >= 0x0900 && cp <= 0x0DFF) || (cp >= 0x0E00 && cp <= 0x109F) ||
   (cp >= 0x1700 && cp <= 0x18AF) || (cp >= 0x1A00 && cp <= 0x1CFF) ||
   (cp >= 0xA800 && cp <= 0xABFF) || (cp >= 0x10A00 && cp <= 0x10FFF) ||
   (cp >= 0x11000 && cp <= 0x11FFF) || (cp >= 0xA980 && cp <= 0xA9DF) ||
   (cp >= 0xAA60 && cp <= 0xAA7F) || (cp >= 0xD7B0 && cp <= 0xD7FF)
}

fn _script_tag(int cp) str {
   if cp >= 0x0590 && cp <= 0x05FF || (cp >= 0xFB1D && cp <= 0xFB4F) { return "hebr" }
   if (cp >= 0x0030 && cp <= 0x0039) || (cp >= 0x0660 && cp <= 0x0669) ||
   (cp >= 0x06F0 && cp <= 0x06F9) { return "DFLT" }
   if _is_arabic_cp(cp) { return "arab" }
   if (cp >= 0x0041 && cp <= 0x024F) || (cp >= 0x1E00 && cp <= 0x1EFF) ||
   (cp >= 0xA720 && cp <= 0xA7FF) || (cp >= 0xAB30 && cp <= 0xAB6F) { return "latn" }
   if (cp >= 0x0370 && cp <= 0x03FF) || (cp >= 0x1F00 && cp <= 0x1FFF) { return "grek" }
   if (cp >= 0x0400 && cp <= 0x052F) || (cp >= 0x2DE0 && cp <= 0x2DFF) ||
   (cp >= 0xA640 && cp <= 0xA69F) { return "cyrl" }
   if cp >= 0x3040 && cp <= 0x30FF { return "kana" }
   if (cp >= 0x3400 && cp <= 0x9FFF) || (cp >= 0xF900 && cp <= 0xFAFF) { return "hani" }
   if cp >= 0xAC00 && cp <= 0xD7A3 { return "hang" }
   if (cp >= 0x1F000 && cp <= 0x1FAFF) || (cp >= 0x1D000 && cp <= 0x1D7FF) ||
   (cp >= 0x2100 && cp <= 0x2BFF) || (cp >= 0xFF00 && cp <= 0xFFEF) { return "DFLT" }
   if _is_combining_cp(cp) || cp < 0x0041 || (cp >= 0x2000 && cp <= 0x206F) ||
   (cp >= 0x20A0 && cp <= 0x20CF) || (cp >= 0x2100 && cp <= 0x2BFF) ||
   (cp >= 0x3000 && cp <= 0x303F) { return "" }
   "unsupported"
}

fn supports(str text) bool {
   "Returns false for scripts that need shaping/reordering features not implemented by the native engine."
   if text.len == 0 { return true }
   ;; Runs for every label on every frame: plain ASCII needs no decoding.
   mut int at = 0
   while at < text.len && _u8(text, at) < 128 { at += 1 }
   if at == text.len { return true }
   mut has_arabic = false
   mut joined = false
   for item in _utf8_decode(text) {
      def cp = int(item.get(0))
      if _is_arabic_cp(cp) { has_arabic = true }
      if cp == 0x200D { joined = true }
      if _unsupported_complex_cp(cp) || _script_tag(cp) == "unsupported" { return false }
   }
   ;; Emoji ZWJ ligatures are not covered by the Arabic joining implementation.
   has_arabic || !joined
}

;; Arabic joining types: 0 none, 1 right (R), 2 dual (D), 3 join-causing (C),
;; 4 transparent (T).
fn _joining_type(int cp) int {
   if cp == 8205 || cp == 1600 { return 3 }
   if (cp >= 0x0610 && cp <= 0x061A) || (cp >= 1611 && cp <= 1631) || cp == 1648 ||
   (cp >= 0x06D6 && cp <= 0x06ED) || (cp >= 1750 && cp <= 1756) ||
   (cp >= 1759 && cp <= 1764) || cp == 1767 || cp == 1768 || (cp >= 1770 && cp <= 1773) ||
   (cp >= 768 && cp <= 879) { return 4 }
   if cp < 1569 || cp > 1791 { return 0 }
   if cp == 1569 || cp == 1652 { return 0 }
   if (cp >= 1570 && cp <= 1573) || cp == 1575 || cp == 1577 || (cp >= 1583 && cp <= 1586) ||
   cp == 1608 || (cp >= 1649 && cp <= 1651) || (cp >= 1653 && cp <= 1655) ||
   (cp >= 1672 && cp <= 1689) || cp == 1728 || (cp >= 1731 && cp <= 1739) ||
   cp == 1741 || cp == 1743 || cp == 1746 || cp == 1747 || cp == 1749 ||
   cp == 1774 || cp == 1775 { return 1 }
   if cp == 1574 || cp == 1576 || (cp >= 1578 && cp <= 1582) || (cp >= 1587 && cp <= 1599) ||
   (cp >= 1601 && cp <= 1607) || cp == 1609 || cp == 1610 || cp == 1646 || cp == 1647 ||
   (cp >= 1656 && cp <= 1671) || (cp >= 1690 && cp <= 1727) || cp == 1729 || cp == 1730 ||
   cp == 1740 || cp == 1742 || cp == 1744 || cp == 1745 || (cp >= 1786 && cp <= 1788) ||
   cp == 1791 { return 2 }
   0
}

fn _arabic_masks(list cps) list {
   ;; Positional form per code point (MASK_ISOL/FINA/MEDI/INIT or 0).
   mut forms = []
   for cp in cps { forms = forms.append(0) }
   mut prev = -1
   mut i = 0
   while i < cps.len {
      def jt = _joining_type(int(cps.get(i)))
      if jt == 4 {
         i += 1
         continue
      }
      if jt == 0 {
         prev = -1
         i += 1
         continue
      }
      forms[i] = MASK_ISOL
      if prev >= 0 {
         def pjt = _joining_type(int(cps.get(prev)))
         if (pjt == 2 || pjt == 3) && (jt == 1 || jt == 2 || jt == 3) {
            def pf = int(forms.get(prev))
            if pf == MASK_ISOL { forms[prev] = MASK_INIT }
            elif pf == MASK_FINA { forms[prev] = MASK_MEDI }
            forms[i] = MASK_FINA
         }
      }
      prev = i
      i += 1
   }
   ;; Join-causing characters (ZWJ, tatweel) take no form feature.
   mut j = 0
   while j < cps.len {
      if _joining_type(int(cps.get(j))) == 3 { forms[j] = 0 }
      j += 1
   }
   forms
}

;; ------------------------------------------------- script / feature map ----
fn _find_script(str d, int table, list tags) int {
   def sl = table + _u16(d, table + 4)
   def count = _u16(d, sl)
   for want in tags {
      mut i = 0
      while i < count {
         def rec = sl + 2 + i * 6
         if _tag(d, rec) == want { return sl + _u16(d, rec + 4) }
         i += 1
      }
   }
   0
}

fn _lookup_masks(dict font, str table_key, list script_tags, list stages, dict feature_masks) list {
   ;; Returns stages of [lookup_index, mask] pairs: lookups of each stage in
   ;; ascending index order, as HarfBuzz applies them.
   def d = to_str(font.get("data", ""))
   def table = int(font.get(table_key, 0))
   if !table || !_has(d, table, 10) { return [] }
   def script = _find_script(d, table, script_tags)
   if !script { return [] }
   def langsys_off = _u16(d, script)
   if !langsys_off { return [] }
   def langsys = script + langsys_off
   def fl = table + _u16(d, table + 6)
   def feature_count = _u16(d, fl)
   mut indices = []
   def required = _u16(d, langsys + 2)
   if required != 65535 { indices = indices.append(required) }
   def n = _u16(d, langsys + 4)
   mut i = 0
   while i < n {
      indices = indices.append(_u16(d, langsys + 6 + i * 2))
      i += 1
   }
   mut out = []
   for stage in stages {
      mut masks = dict(64)
      mut order = []
      mut x = 0
      while x < indices.len {
         def fi = int(indices.get(x))
         x += 1
         def rec = fl + 2 + fi * 6
         def tag = _tag(d, rec)
         if fi < feature_count && stage.contains(tag) {
            def mask = int(feature_masks.get(tag, MASK_GLOBAL))
            def feat = fl + _u16(d, rec + 4)
            def lc = _u16(d, feat + 2)
            mut k = 0
            while k < lc {
               def li = _u16(d, feat + 4 + k * 2)
               if !masks.contains(li) { order = order.append(li) }
               masks[li] = _mask_or(int(masks.get(li, 0)), mask)
               k += 1
            }
         }
      }
      mut sorted = order.sort()
      mut pairs = []
      for li in sorted { pairs = pairs.append([int(li), int(masks.get(li, 0))]) }
      out = out.append(pairs)
   }
   out
}

;; -------------------------------------------------------------- lookups ----
;; Lookup records and lookup stage lists are pure functions of the font's
;; immutable data, so they are memoized in the font record and live exactly as
;; long as it does (owner: `_fonts`). Bounds: one entry per lookup index used
;; and one per (table, script, feature set) used. Callers only read them.
;; NY_SHAPE_MEMO=0 turns the memo off (A/B and debugging).
mut int _shape_memo_flag = -1

fn _shape_memo_on() bool {
   if _shape_memo_flag < 0 {
      def v = env("NY_SHAPE_MEMO")
      _shape_memo_flag = is_str(v) && to_str(v) == "0" ? 0 : 1
   }
   _shape_memo_flag == 1
}

fn _font_lookup(dict font, int table, int index) any {
   if !_shape_memo_on() { return _lookup(to_str(font.get("data", "")), table, index) }
   mut any memo = font.get("_lookup_memo", 0)
   if !memo {
      memo = dict(64)
      font["_lookup_memo"] = memo
   }
   ;; Boxed: a raw typed-int key is stored by `memo[key] = v` but never found
   ;; again by `memo.contains(key)` (compiler defect; every lookup missed).
   def key = __box_i64(table * 65536 + index)
   if memo.contains(key) { return memo.get(key, 0) }
   def lk = _lookup(to_str(font.get("data", "")), table, index)
   memo[key] = lk
   lk
}

fn _font_lookup_masks(dict font, str memo_key, str table_key, list script_tags, list stages, dict feature_masks) list {
   if !_shape_memo_on() { return _lookup_masks(font, table_key, script_tags, stages, feature_masks) }
   mut any memo = font.get("_stage_memo", 0)
   if !memo {
      memo = dict(16)
      font["_stage_memo"] = memo
   }
   def cached = memo.get(memo_key, 0)
   if is_list(cached) { return cached }
   def list out = _lookup_masks(font, table_key, script_tags, stages, feature_masks)
   memo[memo_key] = out
   out
}

;; A lookup's subtables. Not `lk.get("subs", [])`: the default list was
;; built on every call (per glyph, per lookup), although _lookup always sets it.
fn _lk_subs(dict lk) list {
   def any subs = lk.get("subs", 0)
   if is_list(subs) { return subs }
   []
}

fn _lookup(str d, int table, int index) any {
   def ll = table + _u16(d, table + 8)
   if index >= _u16(d, ll) { return 0 }
   def lk = ll + _u16(d, ll + 2 + index * 2)
   def type = _u16(d, lk)
   def flag = _u16(d, lk + 2)
   def count = _u16(d, lk + 4)
   mut subs = []
   mut i = 0
   while i < count {
      mut st = lk + _u16(d, lk + 6 + i * 2)
      mut stype = type
      if table_is_gsub_ext(type) && _u16(d, st) == 1 {
         stype = _u16(d, st + 2)
         st = st + _u32(d, st + 4)
      }
      subs = subs.append([stype, st])
      i += 1
   }
   def filter_set = (flag & 16) ? _u16(d, lk + 6 + count * 2) : -1
   {"type": type, "flag": flag, "subs": subs, "filter": filter_set}
}

fn table_is_gsub_ext(int type) bool { type == 7 || type == 9 }

fn _skip(dict font, dict lk, list g) bool {
   def flag = int(lk.get("flag", 0))
   def cls = int(g.get(G_CLASS))
   if cls == 1 && (flag & 2) { return true }
   if cls == 2 && (flag & 4) { return true }
   if cls == 3 {
      if flag & 8 { return true }
      def mat = flag >> 8
      def d = to_str(font.get("data", ""))
      if mat && _class_def(d, int(font.get("gdef_mark_class", 0)), int(g.get(G_GID))) != mat { return true }
      def fs = int(lk.get("filter", -1))
      if (flag & 16) && fs >= 0 {
         def sets = int(font.get("gdef_mark_sets", 0))
         if !sets || fs >= _u16(d, sets + 2) { return true }
         def cov = sets + _u32(d, sets + 4 + fs * 4)
         if _coverage(d, cov, int(g.get(G_GID))) < 0 { return true }
      }
   }
   false
}

fn _next(dict font, dict lk, list buf, int i) int {
   mut j = i + 1
   while j < buf.len && _skip(font, lk, buf.get(j)) { j += 1 }
   j
}

fn _prev(dict font, dict lk, list buf, int i) int {
   mut j = i - 1
   while j >= 0 && _skip(font, lk, buf.get(j)) { j -= 1 }
   j
}

;; Match `count` input items after position i; item k (k >= 1) is checked by
;; match_fn(kind, value_at, gid). Returns positions or [] when unmatched.
fn _match_input(dict font, dict lk, list buf, int i, int count, int kind, str d, int base, int stride, any extra) list {
   mut list pos = [].append(i)
   mut j = i
   mut k = 1
   while k < count {
      j = _next(font, lk, buf, j)
      if j >= buf.len { return [] }
      def gid = int(buf.get(j).get(G_GID))
      if !_match_item(kind, d, base + (k - 1) * stride, gid, extra) { return [] }
      pos = pos.append(j)
      k += 1
   }
   pos
}

fn _match_item(int kind, str d, int at, int gid, any extra) bool {
   ;; kind 0: glyph id array; 1: class array (extra = classdef offset);
   ;; 2: coverage offset array (extra = base offset for coverages).
   if kind == 0 { return _u16(d, at) == gid }
   if kind == 1 { return _class_def(d, int(extra), gid) == _u16(d, at) }
   _coverage(d, int(extra) + _u16(d, at), gid) >= 0
}

fn _match_backtrack(dict font, dict lk, list buf, int i, int count, int kind, str d, int base, any extra) bool {
   mut j = i
   mut k = 0
   while k < count {
      j = _prev(font, lk, buf, j)
      if j < 0 { return false }
      if !_match_item(kind, d, base + k * 2, int(buf.get(j).get(G_GID)), extra) { return false }
      k += 1
   }
   true
}

fn _match_lookahead(dict font, dict lk, list buf, int last, int count, int kind, str d, int base, any extra) bool {
   mut j = last
   mut k = 0
   while k < count {
      j = _next(font, lk, buf, j)
      if j >= buf.len { return false }
      if !_match_item(kind, d, base + k * 2, int(buf.get(j).get(G_GID)), extra) { return false }
      k += 1
   }
   true
}

;; ----------------------------------------------------------------- GSUB ----
fn _set_gid(dict font, list g, int gid) {
   g[G_GID] = gid
   g[G_CLASS] = _glyph_class(font, gid)
}

fn _gsub_single(dict font, str d, int st, list g) bool {
   def format = _u16(d, st)
   def idx = _coverage(d, st + _u16(d, st + 2), int(g.get(G_GID)))
   if idx < 0 { return false }
   if format == 1 {
      _set_gid(font, g, (int(g.get(G_GID)) + _i16(d, st + 4)) & 65535)
      return true
   }
   if format == 2 && idx < _u16(d, st + 4) {
      _set_gid(font, g, _u16(d, st + 6 + idx * 2))
      return true
   }
   false
}

mut _lig_counter = 0

;; Applies one GSUB subtable at position i. Returns [applied, new_buf, next_i].
;; The "did not apply" result of the apply functions. Callers read only
;; element 0 of a failed result, so one shared record serves every failure
;; (it was a new three-element list per rule tried, most of the shaper's
;; garbage). Never mutate it.
mut list _no_match_v = [false, 0, 0]

fn _no_match() list {
   _no_match_v
}

fn _gsub_apply(dict font, dict lk, int type, int st, list buf, int i) list {
   def d = to_str(font.get("data", ""))
   def g = buf.get(i)
   def gid = int(g.get(G_GID))
   if type == 1 {
      if _gsub_single(font, d, st, g) { return [true, buf, i + 1] }
      return _no_match()
   }
   if type == 2 || type == 3 {
      def idx = _coverage(d, st + _u16(d, st + 2), gid)
      if idx < 0 || idx >= _u16(d, st + 4) { return _no_match() }
      def seq = st + _u16(d, st + 6 + idx * 2)
      def n = _u16(d, seq)
      if type == 3 {
         if n == 0 { return _no_match() }
         _set_gid(font, g, _u16(d, seq + 2))
         return [true, buf, i + 1]
      }
      if n == 0 { return _no_match() }
      mut out = []
      mut k = 0
      while k < i {
         out = out.append(buf.get(k))
         k += 1
      }
      mut s = 0
      while s < n {
         mut ng = [g.get(G_GID), g.get(G_CLUSTER), g.get(G_MASK), g.get(G_CLASS), g.get(G_LIG_ID), s, g.get(6)]
         _set_gid(font, ng, _u16(d, seq + 2 + s * 2))
         out = out.append(ng)
         s += 1
      }
      k = i + 1
      while k < buf.len {
         out = out.append(buf.get(k))
         k += 1
      }
      return [true, out, i + n]
   }
   if type == 4 {
      def idx = _coverage(d, st + _u16(d, st + 2), gid)
      if idx < 0 || idx >= _u16(d, st + 4) { return _no_match() }
      def set = st + _u16(d, st + 6 + idx * 2)
      def nlig = _u16(d, set)
      mut l = 0
      while l < nlig {
         def lig = set + _u16(d, set + 2 + l * 2)
         def comps = _u16(d, lig + 2)
         def pos = _match_input(font, lk, buf, i, comps, 0, d, lig + 4, 2, 0)
         if pos.len == comps && comps > 0 {
            return [true, _ligate(font, buf, pos, _u16(d, lig)), i + 1]
         }
         l += 1
      }
      return _no_match()
   }
   if type == 5 || type == 6 {
      return _context_apply(font, lk, type == 6, st, buf, i, true)
   }
   if type == 8 {
      ;; Reverse chaining single substitution: applied by _apply_lookup in
      ;; reverse order; here it is a single in-place replacement.
      def idx = _coverage(d, st + _u16(d, st + 2), gid)
      if idx < 0 { return _no_match() }
      def bc = _u16(d, st + 4)
      if !_match_backtrack(font, lk, buf, i, bc, 2, d, st + 6, st) { return _no_match() }
      def la = st + 6 + bc * 2
      def lc = _u16(d, la)
      if !_match_lookahead(font, lk, buf, i, lc, 2, d, la + 2, st) { return _no_match() }
      def sub = la + 2 + lc * 2
      if idx >= _u16(d, sub) { return _no_match() }
      _set_gid(font, g, _u16(d, sub + 2 + idx * 2))
      return [true, buf, i]
   }
   _no_match()
}

fn _ligate(dict font, list buf, list pos, int lig_gid) list {
   _lig_counter += 1
   def lig_id = _lig_counter
   def first = int(pos.get(0))
   def last = int(pos.get(pos.len - 1))
   mut cluster = int(buf.get(first).get(G_CLUSTER))
   mut k = first
   while k <= last {
      cluster = min(cluster, int(buf.get(k).get(G_CLUSTER)))
      k += 1
   }
   mut drop = dict(8)
   mut p = 1
   while p < pos.len {
      drop[int(pos.get(p))] = true
      p += 1
   }
   mut out = []
   mut comp = 0
   k = 0
   while k < buf.len {
      def g = buf.get(k)
      if k == first {
         mut ng = [lig_gid, cluster, g.get(G_MASK), 2, lig_id, 0, g.get(6)]
         ng[G_CLASS] = _glyph_class(font, lig_gid) || 2
         out = out.append(ng)
      } elif drop.get(k, false) {
         comp += 1
      } else {
         if k > first && k < last {
            ;; Skipped marks inside the ligature attach to its components.
            g[G_CLUSTER] = cluster
            g[G_LIG_ID] = lig_id
            g[G_LIG_COMP] = comp + 1
         }
         out = out.append(g)
      }
      k += 1
   }
   out
}

;; Context and chaining context (GSUB 5/6, GPOS 7/8), formats 1-3.
fn _context_apply(dict font, dict lk, bool chain, int st, list buf, int i, bool gsub) list {
   def d = to_str(font.get("data", ""))
   def gid = int(buf.get(i).get(G_GID))
   def format = _u16(d, st)
   if format == 3 {
      mut o = st + 2
      mut back = 0
      mut back_base = 0
      if chain {
         back = _u16(d, o)
         back_base = o + 2
         o = o + 2 + back * 2
      }
      def input = _u16(d, o)
      mut records_n = 0
      mut input_base = o + 2
      if !chain {
         records_n = _u16(d, o + 2)
         input_base = o + 4
      }
      if input == 0 || _coverage(d, st + _u16(d, input_base), gid) < 0 { return _no_match() }
      def pos = _match_input(font, lk, buf, i, input, 2, d, input_base + 2, 2, st)
      if pos.len != input { return _no_match() }
      o = input_base + input * 2
      if chain {
         if !_match_backtrack(font, lk, buf, i, back, 2, d, back_base, st) { return _no_match() }
         def ahead = _u16(d, o)
         if !_match_lookahead(font, lk, buf, int(pos.get(pos.len - 1)), ahead, 2, d, o + 2, st) { return _no_match() }
         o = o + 2 + ahead * 2
         records_n = _u16(d, o)
         o = o + 2
      }
      return _apply_records(font, buf, pos, d, o, records_n, gsub, i)
   }
   def cov_idx = _coverage(d, st + _u16(d, st + 2), gid)
   if cov_idx < 0 { return _no_match() }
   if format == 1 {
      def sets = _u16(d, st + 4)
      if cov_idx >= sets { return _no_match() }
      def set = st + _u16(d, st + 6 + cov_idx * 2)
      return _rule_set(font, lk, chain, buf, i, d, set, 0, 0, 0, 0, gsub)
   }
   if format == 2 {
      mut back_cd = 0
      mut input_cd = 0
      mut ahead_cd = 0
      mut o = st + 4
      if chain {
         back_cd = st + _u16(d, st + 4)
         input_cd = st + _u16(d, st + 6)
         ahead_cd = st + _u16(d, st + 8)
         o = st + 10
      } else {
         input_cd = st + _u16(d, st + 4)
         o = st + 6
      }
      def cls = _class_def(d, input_cd, gid)
      def sets = _u16(d, o)
      if cls >= sets { return _no_match() }
      def set_off = _u16(d, o + 2 + cls * 2)
      if !set_off { return _no_match() }
      return _rule_set(font, lk, chain, buf, i, d, st + set_off, 1, back_cd, input_cd, ahead_cd, gsub)
   }
   _no_match()
}

fn _rule_set(dict font, dict lk, bool chain, list buf, int i, str d, int set, int kind, int back_cd, int input_cd, int ahead_cd, bool gsub) list {
   def rules = _u16(d, set)
   mut r = 0
   while r < rules {
      mut o = set + _u16(d, set + 2 + r * 2)
      mut ok = true
      mut back = 0
      mut back_base = 0
      if chain {
         back = _u16(d, o)
         back_base = o + 2
         o = o + 2 + back * 2
      }
      def input = _u16(d, o)
      mut records_n = 0
      mut input_base = o + 2
      if !chain {
         records_n = _u16(d, o + 2)
         input_base = o + 4
      }
      def pos = input == 0 ? [] : _match_input(font, lk, buf, i, input, kind, d, input_base, 2, input_cd)
      if pos.len != input || input == 0 { ok = false }
      o = input_base + max(0, input - 1) * 2
      if ok && chain {
         if !_match_backtrack(font, lk, buf, i, back, kind, d, back_base, back_cd) { ok = false }
         def ahead = _u16(d, o)
         if ok && !_match_lookahead(font, lk, buf, int(pos.get(pos.len - 1)), ahead, kind, d, o + 2, ahead_cd) { ok = false }
         o = o + 2 + ahead * 2
         records_n = _u16(d, o)
         o = o + 2
      }
      if ok { return _apply_records(font, buf, pos, d, o, records_n, gsub, i) }
      r += 1
   }
   _no_match()
}

fn _apply_records(dict font, list buf, list pos, str d, int o, int n, bool gsub, int i) list {
   mut out = buf
   mut positions = pos
   mut k = 0
   while k < n {
      def seq = _u16(d, o + k * 4)
      def li = _u16(d, o + k * 4 + 2)
      if seq < positions.len {
         def at = int(positions.get(seq))
         def before = out.len
         out = _apply_nested(font, gsub, li, out, at)
         def delta = out.len - before
         if delta != 0 {
            mut shifted = []
            mut q = 0
            while q < positions.len {
               def p = int(positions.get(q))
               shifted = shifted.append(q > seq ? p + delta : p)
               q += 1
            }
            positions = shifted
         }
      }
      k += 1
   }
   def last = positions.len ? int(positions.get(positions.len - 1)) : i
   [true, out, min(out.len, max(i + 1, last + 1))]
}

fn _apply_nested(dict font, bool gsub, int li, list buf, int at) list {
   if at >= buf.len { return buf }
   def table = int(font.get(gsub ? "gsub" : "gpos", 0))
   def lk = _font_lookup(font, table, li)
   if !lk { return buf }
   if _skip(font, lk, buf.get(at)) { return buf }
   for sub in _lk_subs(lk) {
      def res = gsub ? _gsub_apply(font, lk, int(sub.get(0)), int(sub.get(1)), buf, at)
      : _gpos_apply(font, lk, int(sub.get(0)), int(sub.get(1)), buf, at)
      if bool(res.get(0)) { return res.get(1) }
   }
   buf
}

fn _apply_gsub_lookup(dict font, int li, int mask, list buf) list {
   def d = to_str(font.get("data", ""))
   def lk = _font_lookup(font, int(font.get("gsub", 0)), li)
   if !lk { return buf }
   mut out = buf
   if int(lk.get("type")) == 8 || (int(lk.get("type")) == 7 && _lk_subs(lk).len > 0 && int(lk.get("subs").get(0).get(0)) == 8) {
      mut i = out.len - 1
      while i >= 0 {
         def g = out.get(i)
         if (int(g.get(G_MASK)) & mask) && !_skip(font, lk, g) {
            for sub in _lk_subs(lk) {
               def res = _gsub_apply(font, lk, int(sub.get(0)), int(sub.get(1)), out, i)
               if bool(res.get(0)) { break }
            }
         }
         i -= 1
      }
      return out
   }
   mut i = 0
   while i < out.len {
      def g = out.get(i)
      if !(int(g.get(G_MASK)) & mask) || _skip(font, lk, g) {
         i += 1
         continue
      }
      mut applied = false
      for sub in _lk_subs(lk) {
         def res = _gsub_apply(font, lk, int(sub.get(0)), int(sub.get(1)), out, i)
         if bool(res.get(0)) {
            out = res.get(1)
            i = int(res.get(2))
            applied = true
            break
         }
      }
      if !applied { i += 1 }
   }
   out
}

;; ----------------------------------------------------------------- GPOS ----
;; Positions are [x_advance, y_advance, x_offset, y_offset, attach_to] in font
;; units; attach_to is the base index of an attached mark or -1.
fn _value_size(int vf) int {
   mut n = 0
   mut b = vf & 255
   while b {
      n += b & 1
      b = b >> 1
   }
   n * 2
}

fn _apply_value(str d, int at, int vf, list p) {
   mut o = at
   if vf & 1 {
      p[2] = int(p.get(2)) + _em(_i16(d, o))
      o += 2
   }
   if vf & 2 {
      p[3] = int(p.get(3)) + _em(_i16(d, o))
      o += 2
   }
   if vf & 4 {
      p[0] = int(p.get(0)) + _em(_i16(d, o))
      o += 2
   }
   if vf & 8 {
      p[1] = int(p.get(1)) + _em(_i16(d, o))
      o += 2
   }
}

mut _gpos_pos = []
mut _gpos_rtl = false

;; HarfBuzz scales every advance and adjustment to 26.6 on its own:
;; em(v) = (v * mult + 32768) >> 16 with mult = (scale << 16) / upem, and
;; anchors with roundf(v * scale / upem). Positions are kept in those units.
mut int _em_mult = 0
mut int _em_scale = 0
mut int _em_upem = 1000

fn _em(int v) int { (v * _em_mult + 32768) >> 16 }

fn _em_round(int v) int {
   def n = v * _em_scale
   n >= 0 ? (2 * n + _em_upem) / (2 * _em_upem) : -((-2 * n + _em_upem) / (2 * _em_upem))
}

;; Anchor coordinates in 26.6 units (format 1 x/y; device and contour-point
;; refinements are not applied).
fn _anchor(str d, int off) list {
   [_em_round(_i16(d, off + 2)), _em_round(_i16(d, off + 4))]
}

fn _gpos_apply(dict font, dict lk, int type, int st, list buf, int i) list {
   def d = to_str(font.get("data", ""))
   def gid = int(buf.get(i).get(G_GID))
   def format = _u16(d, st)
   if type == 1 {
      def idx = _coverage(d, st + _u16(d, st + 2), gid)
      if idx < 0 { return _no_match() }
      def vf = _u16(d, st + 4)
      if format == 1 { _apply_value(d, st + 6, vf, _gpos_pos.get(i)) }
      elif format == 2 {
         if idx >= _u16(d, st + 6) { return _no_match() }
         _apply_value(d, st + 8 + idx * _value_size(vf), vf, _gpos_pos.get(i))
      } else { return _no_match() }
      return [true, buf, i + 1]
   }
   if type == 2 {
      def idx = _coverage(d, st + _u16(d, st + 2), gid)
      if idx < 0 { return _no_match() }
      def j = _next(font, lk, buf, i)
      if j >= buf.len { return _no_match() }
      def gid2 = int(buf.get(j).get(G_GID))
      def vf1 = _u16(d, st + 4)
      def vf2 = _u16(d, st + 6)
      def s1 = _value_size(vf1)
      def s2 = _value_size(vf2)
      if format == 1 {
         if idx >= _u16(d, st + 8) { return _no_match() }
         def set = st + _u16(d, st + 10 + idx * 2)
         def count = _u16(d, set)
         def rec = 2 + s1 + s2
         mut lo = 0
         mut hi = count
         while lo < hi {
            def mid = (lo + hi) / 2
            def r = set + 2 + mid * rec
            def second = _u16(d, r)
            if second == gid2 {
               _apply_value(d, r + 2, vf1, _gpos_pos.get(i))
               _apply_value(d, r + 2 + s1, vf2, _gpos_pos.get(j))
               return [true, buf, vf2 ? j + 1 : j]
            }
            if second < gid2 { lo = mid + 1 } else { hi = mid }
         }
         return _no_match()
      }
      if format == 2 {
         def c1 = _class_def(d, st + _u16(d, st + 8), gid)
         def c2 = _class_def(d, st + _u16(d, st + 10), gid2)
         def n1 = _u16(d, st + 12)
         def n2 = _u16(d, st + 14)
         if c1 >= n1 || c2 >= n2 { return _no_match() }
         def r = st + 16 + (c1 * n2 + c2) * (s1 + s2)
         _apply_value(d, r, vf1, _gpos_pos.get(i))
         _apply_value(d, r + s1, vf2, _gpos_pos.get(j))
         return [true, buf, vf2 ? j + 1 : j]
      }
      return _no_match()
   }
   if type == 3 {
      ;; Cursive attachment format 1. In RTL runs the current glyph's entry
      ;; anchor attaches to the next glyph's exit anchor; LTR uses exit-to-entry.
      def idx = _coverage(d, st + _u16(d, st + 2), gid)
      if idx < 0 { return _no_match() }
      def j = _next(font, lk, buf, i)
      if j >= buf.len { return _no_match() }
      def idx2 = _coverage(d, st + _u16(d, st + 2), int(buf.get(j).get(G_GID)))
      def count = _u16(d, st + 4)
      if idx >= count || idx2 < 0 || idx2 >= count { return _no_match() }
      def rec1 = st + 6 + idx * 4
      def rec2 = st + 6 + idx2 * 4
      def p1 = _gpos_pos.get(i)
      def p2 = _gpos_pos.get(j)
      if _gpos_rtl {
         def entry_off = _u16(d, rec1)
         def exit_off = _u16(d, rec2 + 2)
         if !entry_off || !exit_off { return _no_match() }
         def entry = _anchor(d, st + entry_off)
         def exit = _anchor(d, st + exit_off)
         p2[2] = int(p2.get(2)) + int(p1.get(2)) + int(p2.get(0)) + int(entry.get(0)) - int(exit.get(0))
         p2[3] = int(p2.get(3)) + int(p1.get(3)) + int(entry.get(1)) - int(exit.get(1))
      } else {
         def exit_off = _u16(d, rec1 + 2)
         def entry_off = _u16(d, rec2)
         if !exit_off || !entry_off { return _no_match() }
         def exit = _anchor(d, st + exit_off)
         def entry = _anchor(d, st + entry_off)
         p2[2] = int(p2.get(2)) + int(p1.get(2)) + int(exit.get(0)) - int(p1.get(0)) - int(entry.get(0))
         p2[3] = int(p2.get(3)) + int(p1.get(3)) + int(exit.get(1)) - int(entry.get(1))
      }
      return [true, buf, j + 1]
   }
   if type == 4 || type == 5 || type == 6 {
      def midx = _coverage(d, st + _u16(d, st + 2), gid)
      if midx < 0 { return _no_match() }
      ;; Find the attachment target: the previous base/ligature (4, 5) or the
      ;; immediately preceding mark (6).
      mut j = i - 1
      if type == 6 {
         while j >= 0 && _skip(font, lk, buf.get(j)) { j -= 1 }
         if j < 0 || int(buf.get(j).get(G_CLASS)) != 3 { return _no_match() }
      } else {
         while j >= 0 && int(buf.get(j).get(G_CLASS)) == 3 { j -= 1 }
         if j < 0 { return _no_match() }
      }
      def bidx = _coverage(d, st + _u16(d, st + 4), int(buf.get(j).get(G_GID)))
      if bidx < 0 { return _no_match() }
      def class_count = _u16(d, st + 6)
      def marks = st + _u16(d, st + 8)
      def bases = st + _u16(d, st + 10)
      if midx >= _u16(d, marks) { return _no_match() }
      def mrec = marks + 2 + midx * 4
      def mclass = _u16(d, mrec)
      if mclass >= class_count { return _no_match() }
      def manchor = _anchor(d, marks + _u16(d, mrec + 2))
      mut banchor_off = 0
      if type == 5 {
         if bidx >= _u16(d, bases) { return _no_match() }
         def attach = bases + _u16(d, bases + 2 + bidx * 2)
         def comps = _u16(d, attach)
         if comps == 0 { return _no_match() }
         def mg = buf.get(i)
         mut comp = comps - 1
         if int(mg.get(G_LIG_ID)) == int(buf.get(j).get(G_LIG_ID)) && int(mg.get(G_LIG_COMP)) > 0 {
            comp = min(comps, int(mg.get(G_LIG_COMP))) - 1
         }
         def ao = _u16(d, attach + 2 + (comp * class_count + mclass) * 2)
         if !ao { return _no_match() }
         banchor_off = attach + ao
      } else {
         if bidx >= _u16(d, bases) { return _no_match() }
         def ao = _u16(d, bases + 2 + (bidx * class_count + mclass) * 2)
         if !ao { return _no_match() }
         banchor_off = bases + ao
      }
      def banchor = _anchor(d, banchor_off)
      def p = _gpos_pos.get(i)
      p[2] = int(banchor.get(0)) - int(manchor.get(0))
      p[3] = int(banchor.get(1)) - int(manchor.get(1))
      p[4] = j
      return [true, buf, i + 1]
   }
   if type == 7 || type == 8 {
      return _context_apply(font, lk, type == 8, st, buf, i, false)
   }
   _no_match()
}

fn _apply_gpos_lookup(dict font, int li, int mask, list buf) {
   def d = to_str(font.get("data", ""))
   def lk = _font_lookup(font, int(font.get("gpos", 0)), li)
   if !lk { return 0 }
   mut i = 0
   while i < buf.len {
      def g = buf.get(i)
      if !(int(g.get(G_MASK)) & mask) || _skip(font, lk, g) {
         i += 1
         continue
      }
      mut applied = false
      for sub in _lk_subs(lk) {
         def res = _gpos_apply(font, lk, int(sub.get(0)), int(sub.get(1)), buf, i)
         if bool(res.get(0)) {
            i = max(i + 1, int(res.get(2)))
            applied = true
            break
         }
      }
      if !applied { i += 1 }
   }
   0
}

fn _apply_kern_table(dict font, list buf) {
   def d = to_str(font.get("data", ""))
   def kern = int(font.get("kern", 0))
   if !kern || _u16(d, kern) != 0 { return 0 }
   def tables = _u16(d, kern + 2)
   mut o = kern + 4
   mut t = 0
   while t < tables {
      def len = _u16(d, o + 2)
      def coverage = _u16(d, o + 4)
      if (coverage >> 8) == 0 && (coverage & 1) && !(coverage & 4) {
         def pairs = _u16(d, o + 6)
         mut i = 0
         while i + 1 < buf.len {
            def l = int(buf.get(i).get(G_GID))
            def r = int(buf.get(i + 1).get(G_GID))
            def key = (l << 16) | r
            mut lo = 0
            mut hi = pairs
            while lo < hi {
               def mid = (lo + hi) / 2
               def rec = o + 14 + mid * 6
               def k = _u32(d, rec)
               if k == key {
                  def p = _gpos_pos.get(i)
                  p[0] = int(p.get(0)) + _em(_i16(d, rec + 4))
                  break
               }
               if k < key { lo = mid + 1 } else { hi = mid }
            }
            i += 1
         }
      }
      o = o + max(6, len)
      t += 1
   }
   0
}

fn _gpos_has_feature(dict font, list script_tags, str tag) bool {
   def stages = _font_lookup_masks(font, "has|" + tag + "|" + to_str(script_tags.get(0, "")), "gpos", script_tags, [[tag]], {tag: MASK_GLOBAL})
   stages.len > 0 && stages.get(0).len > 0
}

;; ---------------------------------------------------------------- shape ----
fn _scale(int v, int scale, int upem) int {
   def n = v * scale
   n >= 0 ? (n + upem / 2) / upem : -((-n + upem / 2) / upem)
}

fn _rtl_visual_order(list glyphs) list {
   "Reverses RTL cluster order, keeping marks before their base in HarfBuzz visual order."
   mut groups = []
   mut i = 0
   while i < glyphs.len {
      def cluster = int(glyphs.get(i).get(G_CLUSTER))
      mut group = []
      while i < glyphs.len && int(glyphs.get(i).get(G_CLUSTER)) == cluster {
         group = group.append(i)
         i += 1
      }
      groups = groups.append(group)
   }
   groups = groups.reverse()
   mut order = []
   for group in groups {
      mut marks = []
      mut bases = []
      for at in group {
         if int(glyphs.get(int(at)).get(G_CLASS)) == 3 { marks = marks.append(int(at)) }
         else { bases = bases.append(int(at)) }
      }
      for at in marks { order = order.append(at) }
      bases = bases.reverse()
      for at in bases { order = order.append(at) }
   }
   order
}

fn _shape_script_run(str path, int size, str text, bool direction_rtl=false, bool use_direction_override=false) list {
   "Shapes one script/direction run with the native OpenType engine."
   if text.len == 0 || size <= 0 { return [] }
   def font = load_font(path)
   if !font { return [] }
   def cps = _compose_cps(_utf8_decode(text))
   mut rtl = false
   mut arabic = false
   mut script_tag = "latn"
   for item in cps {
      def cp = int(item.get(0))
      def tag = _script_tag(cp)
      if tag != "" && tag != "DFLT" {
         script_tag = tag
         rtl = _is_rtl_cp(cp)
         arabic = _is_arabic_cp(cp)
         break
      }
   }
   if use_direction_override { rtl = direction_rtl }
   mut codepoints = []
   for item in cps { codepoints = codepoints.append(int(item.get(0))) }
   def forms = arabic && rtl ? _arabic_masks(codepoints) : []
   mut buf = []
   mut k = 0
   mut last_cluster = -1
   while k < cps.len {
      def item = cps.get(k)
      def cp = int(item.get(0))
      if cp == 0x200C || cp == 0x200D { k += 1 continue }
      ;; A code point the font lacks maps to .notdef (glyph 0), as in
      ;; HarfBuzz; the renderer picks fallback fonts for such runs.
      def gid = glyph_index(font, cp)
      mut cluster = int(item.get(1))
      if _is_combining_cp(cp) && last_cluster >= 0 { cluster = last_cluster }
      elif !_is_combining_cp(cp) { last_cluster = cluster }
      mut mask = MASK_GLOBAL
      if arabic { mask = _mask_or(mask, int(forms.get(k))) }
      mut glyph_class = _glyph_class(font, gid)
      if glyph_class == 0 && _is_combining_cp(cp) { glyph_class = 3 }
      buf = buf.append([gid, cluster, mask, glyph_class, 0, 0, cp])
      k += 1
   }
   def script_tags = [script_tag, "DFLT", "dflt", "latn"]
   def gsub_stages = arabic ?
   [["rvrn"], ["stch"], ["ccmp", "locl"], ["isol"], ["fina"], ["fin2"], ["fin3"], ["medi"], ["med2"], ["init"],
      ["rlig"], ["calt"], ["liga", "clig", "rclt", "mset"]] :
   [["rvrn"], ["ccmp", "locl", "rlig", "calt", "clig", "liga", "rclt", "frac", "numr", "dnom"]]
   if !arabic { buf = _fraction_masks(buf) }
   def feature_masks = {"isol": MASK_ISOL, "fina": MASK_FINA, "fin2": MASK_FINA, "fin3": MASK_FINA,
      "medi": MASK_MEDI, "med2": MASK_MEDI, "init": MASK_INIT,
      "frac": MASK_FRAC, "numr": MASK_NUMR, "dnom": MASK_DNOM}
   for stage in _font_lookup_masks(font, (arabic ? "gsub|a|" : "gsub|") + script_tag, "gsub", script_tags, gsub_stages, feature_masks) {
      for pair in stage { buf = _apply_gsub_lookup(font, int(pair.get(0)), int(pair.get(1)), buf) }
   }
   ;; Positioning in logical order, in HarfBuzz's 26.6 units.
   _em_upem = int(font.get("upem", 1000))
   _em_scale = size * 64
   _em_mult = (_em_scale << 16) / _em_upem
   mut positions = []
   for g in buf { positions = positions.append([_em(_advance(font, int(g.get(G_GID)))), 0, 0, 0, -1]) }
   _gpos_pos = positions
   _gpos_rtl = rtl
   ;; HarfBuzz's default feature set leaves Hebrew mark
   ;; attachment inactive; preserve its cluster order without adding anchors.
   def gpos_stages = script_tag == "hebr" ? [["kern"]] :
   [["abvm", "blwm", "dist", "kern", "mark", "mkmk", "curs"]]
   for stage in _font_lookup_masks(font, "gpos|" + script_tag, "gpos", script_tags, gpos_stages, dict(0)) {
      for pair in stage { _apply_gpos_lookup(font, int(pair.get(0)), int(pair.get(1)), buf) }
   }
   if !_gpos_has_feature(font, script_tags, "kern") { _apply_kern_table(font, buf) }
   ;; Zero mark advances (GDEF, late) and propagate attachment offsets.
   mut i = 0
   while i < buf.len {
      if int(buf.get(i).get(G_CLASS)) == 3 {
         def p = positions.get(i)
         p[0] = 0
         p[1] = 0
      }
      i += 1
   }
   i = 0
   while i < buf.len {
      def p = positions.get(i)
      def j = int(p.get(4))
      if j >= 0 && j < i {
         def bp = positions.get(j)
         p[2] = int(p.get(2)) + int(bp.get(2))
         p[3] = int(p.get(3)) + int(bp.get(3))
         mut q = j
         if !rtl {
            while q < i {
               p[2] = int(p.get(2)) - int(positions.get(q).get(0))
               q += 1
            }
         } else {
            q = j + 1
            while q <= i {
               p[2] = int(p.get(2)) + int(positions.get(q).get(0))
               q += 1
            }
         }
      }
      i += 1
   }
   _gpos_pos = []
   _gpos_rtl = false
   def upem = int(font.get("upem", 1000))
   def scale = size * 64
   mut order = []
   if rtl { order = _rtl_visual_order(buf) }
   else { i = 0 while i < buf.len { order = order.append(i) i += 1 } }
   mut out = []
   for at in order {
      def g = buf.get(int(at))
      def p = positions.get(int(at))
      out = out.append([int(g.get(G_GID)), int(g.get(G_CLUSTER)),
            float(int(p.get(0))) / 64.0, float(int(p.get(1))) / 64.0,
            float(int(p.get(2))) / 64.0, float(int(p.get(3))) / 64.0])
   }
   out
}

fn shape_native(str path, int size, str text) list {
   "Shapes supported UTF-8 script runs with visual ordering and source-byte clusters."
   if text.len == 0 || size <= 0 || !supports(text) { return [] }
   def cps = _utf8_decode(text)
   mut runs = []
   mut run_script = ""
   mut run_start = 0
   mut paragraph_rtl = false
   mut have_strong = false
   for item in cps {
      def cp = int(item.get(0))
      def tag = _script_tag(cp)
      if tag == "" { continue }
      if run_script == "" {
         run_script = tag
         if tag != "DFLT" && !have_strong {
            paragraph_rtl = _is_rtl_cp(cp)
            have_strong = true
         }
      } elif tag != run_script {
         runs = runs.append([run_start, int(item.get(1)), run_script])
         run_start = int(item.get(1))
         run_script = tag
         if tag != "DFLT" && !have_strong {
            paragraph_rtl = _is_rtl_cp(cp)
            have_strong = true
         }
      }
   }
   if run_script == "" { return _shape_script_run(path, size, text, paragraph_rtl, true) }
   runs = runs.append([run_start, text.len, run_script])
   if paragraph_rtl { runs = runs.reverse() }
   mut out = []
   for run in runs {
      def start = int(run.get(0))
      def end = int(run.get(1))
      def piece = str._substr(text, start, end)
      def shaped = _shape_script_run(path, size, piece, paragraph_rtl, true)
      if shaped.len == 0 { return [] }
      for glyph in shaped {
         out = out.append([int(glyph.get(0)), int(glyph.get(1)) + start,
               float(glyph.get(2)), float(glyph.get(3)), float(glyph.get(4)), float(glyph.get(5))])
      }
   }
   out
}

;; ----------------------------------------------------------- C library ----
fn _harfbuzz_requested() bool {
   "True when NYTRIX_C_LIB requests HarfBuzz(or `all`)."
   def raw = __env_get("NYTRIX_C_LIB")
   if is_nil(raw) { return false }
   def v = str.lower(raw)
   v == "1" || v == "all" || v.contains("harfbuzz")
}

fn _harfbuzz_ready() bool {
   if !_hb_checked {
      _hb_ready = hb.available()
      _hb_checked = true
   }
   _hb_ready
}

fn compare(list a, list b) str {
   "Returns \"\" when all six fields of two glyph-record lists agree exactly, else the first difference."
   if a.len != b.len { return "glyph count " + to_str(a.len) + " != " + to_str(b.len) }
   mut i = 0
   while i < a.len {
      def x = a.get(i)
      def y = b.get(i)
      if int(x.get(0)) != int(y.get(0)) { return "glyph " + to_str(i) + " id " + to_str(x.get(0)) + " != " + to_str(y.get(0)) }
      if int(x.get(1)) != int(y.get(1)) { return "glyph " + to_str(i) + " cluster " + to_str(x.get(1)) + " != " + to_str(y.get(1)) }
      mut c = 2
      while c < 6 {
         if float(x.get(c)) != float(y.get(c)) {
            return "glyph " + to_str(i) + " field " + to_str(c) + " " + to_str(x.get(c)) + " != " + to_str(y.get(c))
         }
         c += 1
      }
      i += 1
   }
   ""
}

fn shape(str path, int size, str text) list {
   "Shapes UTF-8 text and returns [glyph_id, cluster_byte, x_advance, y_advance, x_offset, y_offset] records in pixels, in visual order. NYTRIX_C_LIB=harfbuzz shapes through the system HarfBuzz instead."
   if _harfbuzz_requested() && _harfbuzz_ready() {
      def list via_c = hb.shape(path, size, text)
      if via_c.len > 0 || text.len == 0 { return via_c }
   }
   def key = path + "|" + to_str(size) + "|" + text
   def cached = _cache.get(key, 0)
   if cached { return cached }
   def list result = shape_native(path, size, text)
   if _cache_count >= 4096 {
      _cache = dict(256)
      _cache_count = 0
   }
   _cache[key] = result
   _cache_count += 1
   result
}
