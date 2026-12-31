;; Keywords: font truetype os parse ui
;; TrueType font loading, metrics, kerning, and anti-aliased glyph rasterization.
;;
;; The default route is native: a port of FreeType 2.15's unhinted TrueType
;; path (glyf/loca/hmtx/cmap/kern parsing, FT_MulFix scaling, composite
;; assembly, FT_Outline_Decompose, the `smooth` ftgrays rasterizer including
;; overlap oversampling, and ft_glyphslot_preset_bitmap).  Bitmaps are
;; byte-identical to FreeType loaded with FT_LOAD_RENDER | FT_LOAD_NO_HINTING,
;; and no C library is needed.
;;
;; FreeType (core.os.ui.font.freetype, dlopen'ed, never linked) is used only:
;;   * when NYTRIX_C_LIB names `freetype` (unhinted, for byte comparison)
;;   * or `freetype-hinted` (FreeType's own hinting)
;;   * as a fallback for faces the native loader does not handle yet
;;     (CFF/OTTO outlines, bitmap-only color fonts) when the library exists.
;; References:
;; - core.os.ui.font
;; - core.os.ui.font.freetype
;; - core.os
module core.os.ui.font.truetype(load, load_path, unload, shutdown, available, scale_for_pixel_height, scale_for_em, get_vmetrics, get_hmetrics, get_kern, get_glyph_index, get_glyph_bitmap, get_glyph_bitmap_lcd, get_glyph_box, get_glyph_contours)
use core
use core.str as str
use core.mem
use core.math.checked (checked_mul)
use core.os (file_exists, file_read, mutex_new, mutex_lock, mutex_unlock)
use core.os.ui.font.freetype as ft

;; The outline, the raster grid and the table lookups live in shared buffers.
;; A scene thread cutting sign letters while the interface rasterized its
;; font wrote over them: a letter of that size came out blank or mangled for
;; the rest of the session. One glyph is worked on at a time.
mut any _gate = 0

fn _enter() {
   if !_gate { _gate = mutex_new() }
   _ = mutex_lock(_gate)
}

fn _leave() { _ = mutex_unlock(_gate) }

fn scale_for_pixel_height(dict info, any pixels) float {
   "Returns the font-space scale required to reach `pixels` of height."
   def bool is_color = info.get("is_color", false) == true
   def bool scalable = info.get("is_scalable", true) == true
   def int asc = int(info.get("ascender", 0))
   def int dsc = int(info.get("descender", 0))
   def int metric_span = asc - dsc
   def int upm = int(info.get("units_per_em", 2048))
   def int safe_span = max(1, metric_span)
   mut f64 scale = float(pixels) / float(safe_span)
   if metric_span <= 0 { scale = 1.0 }
   if is_color { scale = float(pixels) }
   scale
}

fn scale_for_em(dict info, any pixels) float {
   "Returns the scale factor that maps the font EM square to `pixels`."
   def px = float(pixels)
   def bool scalable = info.get("is_scalable", true) == true
   def int upm = int(info.get("units_per_em", 2048))
   def int safe_upm = max(1, upm)
   px / float(safe_upm)
}

;; ===========================================================================
;; Route selection
;; ===========================================================================
fn _c_lib_mode() int {
   "0 = native, 1 = FreeType unhinted(byte comparison), 2 = FreeType hinted."
   def raw = __env_get("NYTRIX_C_LIB")
   if is_nil(raw) { return 0 }
   def v = str.lower(raw)
   if v.contains("freetype-hinted") { return 2 }
   if v == "1" || v == "all" || v.contains("freetype") { return 1 }
   0
}

fn _is_native(any info) bool { is_dict(info) && info.get("_native", false) == true }

;; ===========================================================================
;; Big-endian readers and FreeType fixed-point arithmetic
;; ===========================================================================
fn _b16(ptr p, int o) int { (load8(p, o) << 8) | load8(p, o + 1) }

fn _s16(ptr p, int o) int {
   def v = (load8(p, o) << 8) | load8(p, o + 1)
   v >= 32768 ? v - 65536 : v
}

fn _b32(ptr p, int o) int { (_b16(p, o) << 16) | _b16(p, o + 2) }

fn _mulfix(int a, int b) int {
   "FT_MulFix(64-bit inline variant)."
   def ab = a * b
   (ab + 32768 + (ab >> 63)) >> 16
}

fn _divfix(int a, int b) int {
   "FT_DivFix."
   mut s = 1
   mut ua = a
   mut ub = b
   if ua < 0 {
      ua = -ua
      s = -s
   }
   if ub < 0 {
      ub = -ub
      s = -s
   }
   def q = ub > 0 ? ((ua << 16) + (ub >> 1)) / ub : 2147483647
   s < 0 ? -q : q
}

fn _muldiv(int a, int b, int c) int {
   "FT_MulDiv."
   mut s = 1
   mut ua = a
   mut ub = b
   mut uc = c
   if ua < 0 {
      ua = -ua
      s = -s
   }
   if ub < 0 {
      ub = -ub
      s = -s
   }
   if uc < 0 {
      uc = -uc
      s = -s
   }
   def d = uc > 0 ? (ua * ub + (uc >> 1)) / uc : 2147483647
   s < 0 ? -d : d
}

fn _pix_round(int x) int { (x + 32) & -64 }

;; ===========================================================================
;; Face loading (sfnt/ttc directory, head/hhea/maxp/OS2/cmap/kern)
;; ===========================================================================
mut int _tab_off = -1
mut int _tab_len = 0

fn _nt_table(ptr p, int n, int off, int want) int {
   "Finds table `want`; returns its offset(or -1) and sets _tab_len."
   def int nt = _b16(p, off + 4)
   _tab_len = 0
   mut int i = 0
   while i < nt {
      def int r = off + 12 + i * 16
      if _b32(p, r) == want {
         def int o = _b32(p, r + 8)
         def int l = _b32(p, r + 12)
         if o + l <= n {
            _tab_len = l
            return o
         }
         return -1
      }
      i += 1
   }
   -1
}

fn _nt_cmap_supported(ptr p, int o, int n) bool {
   if o < 0 || o + 4 > n { return false }
   def fmt = _b16(p, o)
   fmt == 0 || fmt == 4 || fmt == 6 || fmt == 12
}

fn _nt_pick_cmap(ptr p, int cm, int cml, int n) int {
   "FreeType find_unicode_charmap: last UCS-4 map first, then last Unicode map."
   if cm < 0 || cml < 4 { return -1 }
   def count = _b16(p, cm + 2)
   if cm + 4 + count * 8 > n { return -1 }
   mut i = count - 1
   while i >= 0 {
      def r = cm + 4 + i * 8
      def pid, eid = _b16(p, r), _b16(p, r + 2)
      def so = cm + _b32(p, r + 4)
      if _nt_cmap_supported(p, so, n) && ((pid == 3 && eid == 10) || (pid == 0 && eid == 4)) {
         return so
      }
      i -= 1
   }
   i = count - 1
   while i >= 0 {
      def r = cm + 4 + i * 8
      def pid, eid = _b16(p, r), _b16(p, r + 2)
      def so = cm + _b32(p, r + 4)
      if _nt_cmap_supported(p, so, n) && (pid == 0 || (pid == 3 && (eid == 1 || eid == 10)) || (pid == 2 && eid == 1)) {
         return so
      }
      i -= 1
   }
   -1
}

fn _nt_kern_tables(dict info, ptr p, int ko, int kl) any {
   "tt_face_load_kern: horizontal format-0 subtables, 4 i64 each:
   pairs offset, pair count, override flag, ordered flag."
   info["_kern_n"] = 0
   info["_kern_p"] = 0
   if ko < 0 || kl < 4 { return 0 }
   def ptr out = zalloc(32 * 32)
   if !out { return 0 }
   mut int nk = 0
   def limit = ko + kl
   mut q = ko + 2
   mut num_tables = _b16(p, q)
   q += 2
   if num_tables > 32 { num_tables = 32 }
   mut nn = 0
   while nn < num_tables {
      if q + 6 > limit { break }
      def length = _b16(p, q + 2)
      def coverage = _b16(p, q + 4)
      if length <= 14 { break }
      mut nxt = q + length
      if nxt > limit { nxt = limit }
      def body = q + 6
      if (coverage >> 8) == 0 && (coverage & 3) == 1 && body + 8 <= nxt {
         mut num_pairs = _b16(p, body)
         def pairs = body + 8
         if (nxt - pairs) < 6 * num_pairs { num_pairs = (nxt - pairs) / 6 }
         mut ordered = true
         mut k = 1
         while k < num_pairs {
            if _b32(p, pairs + k * 6) < _b32(p, pairs + (k - 1) * 6) {
               ordered = false
               break
            }
            k += 1
         }
         store64_i(out, pairs, nk * 32)
         store64_i(out, num_pairs, nk * 32 + 8)
         store64_i(out, (coverage & 8) != 0 ? 1 : 0, nk * 32 + 16)
         store64_i(out, ordered ? 1 : 0, nk * 32 + 24)
         nk += 1
      }
      q = nxt
      nn += 1
   }
   info["_kern_n"] = nk
   info["_kern_p"] = out
   0
}

fn _nt_load(any data, int index) any {
   if !is_str(data) || data.len < 12 { return 0 }
   def ptr p = __any_to_cstr(data)
   def n = data.len
   mut off = 0
   if _b32(p, 0) == 0x74746366 {
      def nf = _b32(p, 8)
      if index < 0 || index >= nf || 16 + index * 4 > n { return 0 }
      off = _b32(p, 12 + index * 4)
   } elif index != 0 {
      return 0
   }
   if off + 12 > n { return 0 }
   def ver = _b32(p, off)
   if ver != 0x00010000 && ver != 0x74727565 { return 0 }
   if off + 12 + _b16(p, off + 4) * 16 > n { return 0 }
   def int ho = _nt_table(p, n, off, 0x68656164)
   def int head_len = _tab_len
   def int hh = _nt_table(p, n, off, 0x68686561)
   def int hhea_len = _tab_len
   def int mo = _nt_table(p, n, off, 0x6d617870)
   def int maxp_len = _tab_len
   def int hmo = _nt_table(p, n, off, 0x686d7478)
   def int hml = _tab_len
   def int lo = _nt_table(p, n, off, 0x6c6f6361)
   def int ll = _tab_len
   def int gfo = _nt_table(p, n, off, 0x676c7966)
   def int gfl = _tab_len
   def int cmo = _nt_table(p, n, off, 0x636d6170)
   def int cml = _tab_len
   def int ko = _nt_table(p, n, off, 0x6b65726e)
   def int kl = _tab_len
   def int oo = _nt_table(p, n, off, 0x4f532f32)
   def int ool = _tab_len
   if ho < 0 || head_len < 54 || hh < 0 || hhea_len < 36 || mo < 0 || maxp_len < 6 { return 0 }
   if hmo < 0 || lo < 0 || gfo < 0 { return 0 }
   mut bool color = false
   if _nt_table(p, n, off, 0x43424454) >= 0 { color = true }
   if _nt_table(p, n, off, 0x73626978) >= 0 { color = true }
   if _nt_table(p, n, off, 0x434f4c52) >= 0 { color = true }
   if _nt_table(p, n, off, 0x53564720) >= 0 { color = true }
   def upem = _b16(p, ho + 18)
   if upem < 16 || upem > 16384 { return 0 }
   mut asc = _s16(p, hh + 4)
   mut dsc = _s16(p, hh + 6)
   mut height = asc - dsc + _s16(p, hh + 8)
   def bool has_os2 = oo >= 0 && ool >= 78
   if has_os2 && (_b16(p, oo + 62) & 128) != 0 {
      asc = _s16(p, oo + 68)
      dsc = _s16(p, oo + 70)
      height = asc - dsc + _s16(p, oo + 72)
   } elif asc == 0 && dsc == 0 && has_os2 {
      if _s16(p, oo + 68) != 0 || _s16(p, oo + 70) != 0 {
         asc = _s16(p, oo + 68)
         dsc = _s16(p, oo + 70)
         height = asc - dsc + _s16(p, oo + 72)
      } else {
         asc = _b16(p, oo + 74)
         dsc = -_b16(p, oo + 76)
         height = asc - dsc
      }
   }
   def int cm_off = _nt_pick_cmap(p, cmo, cml, n)
   mut info = dict(32)
   info["_native"] = true
   info["face"] = 1
   info["data"] = data
   info["_p"] = p
   info["_n"] = n
   info["units_per_em"] = upem
   info["ascender"] = asc
   info["descender"] = dsc
   info["height"] = height
   info["num_glyphs"] = _b16(p, mo + 4)
   info["is_scalable"] = true
   info["is_color"] = color
   info["_locfmt"] = _s16(p, ho + 50)
   info["_loca"] = lo
   info["_loca_len"] = ll
   info["_glyf"] = gfo
   info["_glyf_len"] = gfl
   info["_hmtx"] = hmo
   info["_hmtx_len"] = hml
   info["_nhm"] = _b16(p, hh + 34)
   info["_cm_off"] = cm_off
   info["_cm_fmt"] = cm_off >= 0 ? _b16(p, cm_off) : 0
   _nt_kern_tables(info, p, ko, kl)
   info["_px"] = 0
   info["_xs"] = 0
   info["_ys"] = 0
   info
}

fn _nt_set_size(dict info, int px) any {
   "FT_Set_Pixel_Sizes(face, 0, px): nominal request, integer ppem."
   if int(info.get("_px", 0)) == px { return 0 }
   def upem = int(info.get("units_per_em", 2048))
   def sc = _divfix(px * 64, upem)
   info["_px"] = px
   info["_xs"] = sc
   info["_ys"] = sc
   0
}

fn _nt_char_index(dict info, int cp) int {
   def o = int(info.get("_cm_off", -1))
   if o < 0 || cp < 0 { return 0 }
   def ptr p = __ffi_untag_ptr(info.get("_p", 0))
   def fmt = int(info.get("_cm_fmt", 0))
   mut gi = 0
   if fmt == 4 {
      if cp > 65535 { return 0 }
      def seg_x2 = _b16(p, o + 6)
      def ends = o + 14
      def starts = ends + seg_x2 + 2
      def deltas = starts + seg_x2
      def ranges = deltas + seg_x2
      mut lo = 0
      mut hi = seg_x2 / 2
      while lo < hi {
         def mid = (lo + hi) >> 1
         def end_c = _b16(p, ends + mid * 2)
         def start_c = _b16(p, starts + mid * 2)
         if cp < start_c {
            hi = mid
         } elif cp > end_c {
            lo = mid + 1
         } else {
            def delta = _b16(p, deltas + mid * 2)
            def ro = _b16(p, ranges + mid * 2)
            if ro == 0 {
               gi = (cp + delta) & 65535
            } elif ro != 65535 {
               def ga = ranges + mid * 2 + ro + (cp - start_c) * 2
               if ga + 2 <= int(info.get("_n", 0)) {
                  gi = _b16(p, ga)
                  if gi != 0 { gi = (gi + delta) & 65535 }
               }
            }
            break
         }
      }
   } elif fmt == 12 {
      def ng = _b32(p, o + 12)
      mut lo = 0
      mut hi = ng
      while lo < hi {
         def mid = (lo + hi) >> 1
         def g = o + 16 + mid * 12
         def sc = _b32(p, g)
         def ec = _b32(p, g + 4)
         if cp < sc {
            hi = mid
         } elif cp > ec {
            lo = mid + 1
         } else {
            gi = _b32(p, g + 8) + (cp - sc)
            break
         }
      }
   } elif fmt == 0 {
      if cp < 256 { gi = load8(p, o + 6 + cp) }
   } elif fmt == 6 {
      def first = _b16(p, o + 6)
      def count = _b16(p, o + 8)
      def k = cp - first
      if k >= 0 && k < count { gi = _b16(p, o + 10 + k * 2) }
   }
   if gi >= int(info.get("num_glyphs", 0)) { return 0 }
   gi
}

;; ===========================================================================
;; Glyph loading (ttgload.c, unhinted)
;; ===========================================================================
;; Outline points live in raw i64 buffers (x, y in 26.6) plus a tag byte
;; buffer; contour end indices stay in a list.
mut ptr _ox = 0
mut ptr _oy = 0
mut ptr _otag = 0
mut int _on = 0
mut int _ocap = 0
mut ptr _oc = 0
mut int _onc = 0
mut int _occap = 0
mut _overlap = false
mut int _pp1x = 0
mut int _pp2x = 0
mut ptr _gl_stack = 0
mut int _gl_depth = 0

fn _pt_reserve(int extra) bool {
   if _on + extra <= _ocap { return true }
   mut cap = _ocap * 2
   if cap < 256 { cap = 256 }
   while cap < _on + extra { cap = cap * 2 }
   def ptr nx = malloc(cap * 8)
   def ptr ny = malloc(cap * 8)
   def ptr nt = malloc(cap)
   if !nx || !ny || !nt {
      free(nx, ny, nt)
      return false
   }
   if _on > 0 {
      memcpy(nx, _ox, _on * 8)
      memcpy(ny, _oy, _on * 8)
      memcpy(nt, _otag, _on)
   }
   if _ocap > 0 { free(_ox, _oy, _otag) }
   _ox = nx
   _oy = ny
   _otag = nt
   _ocap = cap
   true
}

fn _cont_reserve(int extra) bool {
   if _onc + extra <= _occap { return true }
   mut int cap = _occap * 2
   if cap < 64 { cap = 64 }
   while cap < _onc + extra { cap = cap * 2 }
   def ptr nc = malloc(cap * 8)
   if !nc { return false }
   if _onc > 0 { memcpy(nc, _oc, _onc * 8) }
   if _occap > 0 { free(_oc) }
   _oc = nc
   _occap = cap
   true
}

fn _px_at(int i) int { load64_i(_ox, i * 8) }

fn _py_at(int i) int { load64_i(_oy, i * 8) }

fn _px_set(int i, int v) any { store64_i(_ox, v, i * 8) }

fn _py_set(int i, int v) any { store64_i(_oy, v, i * 8) }

fn _ptag_at(int i) int { load8(_otag, i) }
mut int _hm_adv = 0
mut int _hm_lsb = 0
mut int _loc_off = 0
mut int _loc_len = 0

fn _nt_hmetrics(dict info, ptr p, int gi) any {
   "tt_face_get_metrics: sets _hm_adv/_hm_lsb in font units."
   def hm = int(info.get("_hmtx", 0))
   def hl = int(info.get("_hmtx_len", 0))
   def nhm = int(info.get("_nhm", 0))
   _hm_adv = 0
   _hm_lsb = 0
   if nhm == 0 { return 0 }
   if gi < nhm {
      if 4 * gi + 4 > hl { return 0 }
      _hm_adv = _b16(p, hm + 4 * gi)
      _hm_lsb = _s16(p, hm + 4 * gi + 2)
      return 0
   }
   if 4 * nhm <= hl { _hm_adv = _b16(p, hm + 4 * (nhm - 1)) }
   def int lo = 4 * nhm + 2 * (gi - nhm)
   if lo + 2 <= hl { _hm_lsb = _s16(p, hm + lo) }
   0
}

fn _nt_set_loc(int o, int l) any {
   _loc_off = o
   _loc_len = l
   0
}

fn _nt_location(dict info, ptr p, int gi) any {
   "tt_face_get_location: sets _loc_off(in glyf) and _loc_len."
   def lo = int(info.get("_loca", 0))
   def ll = int(info.get("_loca_len", 0))
   def gl = int(info.get("_glyf_len", 0))
   mut int p1 = 0
   mut int p2 = 0
   if int(info.get("_locfmt", 0)) == 0 {
      if gi * 2 + 4 > ll { return _nt_set_loc(0, 0) }
      p1 = _b16(p, lo + gi * 2) * 2
      p2 = _b16(p, lo + gi * 2 + 2) * 2
   } else {
      if gi * 4 + 8 > ll { return _nt_set_loc(0, 0) }
      p1 = _b32(p, lo + gi * 4)
      p2 = _b32(p, lo + gi * 4 + 4)
   }
   if p1 > gl { return _nt_set_loc(0, 0) }
   if p2 > gl { p2 = gl }
   if p2 >= p1 { return _nt_set_loc(p1, p2 - p1) }
   _nt_set_loc(p1, gl - p1)
}

fn _nt_load_glyph(dict info, ptr p, int gi, int depth, int xs, int ys) bool {
   "load_truetype_glyph: appends scaled points; leaves phantom pp1/pp2 x."
   if depth > 100 || gi < 0 || gi >= int(info.get("num_glyphs", 0)) { return false }
   mut si = 0
   while si < _gl_depth {
      if load64_i(_gl_stack, si * 8) == gi { return false }
      si += 1
   }
   _nt_location(info, p, gi)
   def int len = _loc_len
   def int go = int(info.get("_glyf", 0)) + _loc_off
   mut int nc = 0
   mut int xmin = 0
   if len > 0 {
      if len < 10 { return false }
      nc = _s16(p, go)
      xmin = _s16(p, go + 2)
   }
   if len == 0 || nc == 0 { xmin = 0 }
   _nt_hmetrics(info, p, gi)
   def int pp1u = xmin - _hm_lsb
   _pp1x = _mulfix(pp1u, xs)
   _pp2x = _mulfix(pp1u + _hm_adv, xs)
   if len == 0 || nc == 0 { return true }
   def int limit = go + len
   if nc > 0 {
      mut int q = go + 10
      if nc >= 4095 || q + 2 * nc + 2 > limit { return false }
      def int base = _on
      def int cbase = _onc
      if !_cont_reserve(nc) { return false }
      mut int np = 0
      mut int c = 0
      while c < nc {
         def int e = _b16(p, q)
         q += 2
         if e < np { return false }
         np = e + 1
         store64_i(_oc, base + e, (cbase + c) * 8)
         c += 1
      }
      def int n_ins = _b16(p, q)
      q += 2
      if q + n_ins > limit { return false }
      q += n_ins
      if !_pt_reserve(np) { return false }
      ;; Flags go straight into the tag buffer; coordinates into x/y.
      mut int k = 0
      while k < np {
         if q + 1 > limit { return false }
         def int f = load8(p, q)
         q += 1
         store8(_otag, f, base + k)
         k += 1
         if (f & 8) != 0 {
            if q + 1 > limit { return false }
            mut int cnt = load8(p, q)
            q += 1
            if k + cnt > np { return false }
            while cnt > 0 {
               store8(_otag, f, base + k)
               k += 1
               cnt -= 1
            }
         }
      }
      if np > 0 && (load8(_otag, base) & 64) != 0 { _overlap = true }
      mut int x = 0
      k = 0
      while k < np {
         def int f = load8(_otag, base + k)
         if (f & 2) != 0 {
            if q + 1 > limit { return false }
            def int d = load8(p, q)
            q += 1
            if (f & 16) != 0 { x += d } else { x -= d }
         } elif (f & 16) == 0 {
            if q + 2 > limit { return false }
            x += _s16(p, q)
            q += 2
         }
         _px_set(base + k, x)
         k += 1
      }
      mut int y = 0
      k = 0
      while k < np {
         def int f = load8(_otag, base + k)
         if (f & 4) != 0 {
            if q + 1 > limit { return false }
            def int d = load8(p, q)
            q += 1
            if (f & 32) != 0 { y += d } else { y -= d }
         } elif (f & 32) == 0 {
            if q + 2 > limit { return false }
            y += _s16(p, q)
            q += 2
         }
         _px_set(base + k, _mulfix(_px_at(base + k), xs))
         _py_set(base + k, _mulfix(y, ys))
         store8(_otag, f & 1, base + k)
         k += 1
      }
      _on = base + np
      _onc = cbase + nc
      return true
   }
   ;; Composite glyph: component records go into a raw buffer, 8 i64 each:
   ;; flags, glyph, arg1, arg2, xx, xy, yx, yy.
   mut int ncomp = 0
   mut int q = go + 10
   mut bool more = true
   def ptr comps = malloc(64 * 64)
   if !comps { return false }
   while more {
      if ncomp >= 64 || q + 4 > limit {
         free(comps)
         return false
      }
      def int fl = _b16(p, q)
      def int idx = _b16(p, q + 2)
      q += 4
      if idx >= int(info.get("num_glyphs", 0)) {
         free(comps)
         return false
      }
      mut int cnt = 2
      if (fl & 1) != 0 { cnt += 2 }
      if (fl & 8) != 0 {
         cnt += 2
      } elif (fl & 64) != 0 {
         cnt += 4
      } elif (fl & 128) != 0 {
         cnt += 8
      }
      if q + cnt > limit {
         free(comps)
         return false
      }
      mut int a1 = 0
      mut int a2 = 0
      if (fl & 1) != 0 {
         if (fl & 2) != 0 {
            a1 = _s16(p, q)
            a2 = _s16(p, q + 2)
         } else {
            a1 = _b16(p, q)
            a2 = _b16(p, q + 2)
         }
         q += 4
      } else {
         a1 = load8(p, q)
         a2 = load8(p, q + 1)
         if (fl & 2) != 0 {
            if a1 >= 128 { a1 -= 256 }
            if a2 >= 128 { a2 -= 256 }
         }
         q += 2
      }
      mut int xx = 65536
      mut int yy = 65536
      mut int xy = 0
      mut int yx = 0
      if (fl & 8) != 0 {
         xx = _s16(p, q) * 4
         yy = xx
         q += 2
      } elif (fl & 64) != 0 {
         xx = _s16(p, q) * 4
         yy = _s16(p, q + 2) * 4
         q += 4
      } elif (fl & 128) != 0 {
         xx = _s16(p, q) * 4
         yx = _s16(p, q + 2) * 4
         xy = _s16(p, q + 4) * 4
         yy = _s16(p, q + 6) * 4
         q += 8
      }
      def int cb = ncomp * 64
      store64_i(comps, fl, cb)
      store64_i(comps, idx, cb + 8)
      store64_i(comps, a1, cb + 16)
      store64_i(comps, a2, cb + 24)
      store64_i(comps, xx, cb + 32)
      store64_i(comps, xy, cb + 40)
      store64_i(comps, yx, cb + 48)
      store64_i(comps, yy, cb + 56)
      ncomp += 1
      more = (fl & 32) != 0
   }
   if depth == 0 && ncomp > 0 && (load64_i(comps, 0) & 1024) != 0 { _overlap = true }
   def int start_point = _on
   if _gl_depth >= 128 {
      free(comps)
      return false
   }
   store64_i(_gl_stack, gi, _gl_depth * 8)
   _gl_depth += 1
   mut bool ok = true
   mut int ci = 0
   while ok && ci < ncomp {
      def int cb = ci * 64
      def int fl = load64_i(comps, cb)
      def int save1 = _pp1x
      def int save2 = _pp2x
      def int nbase = _on
      if !_nt_load_glyph(info, p, load64_i(comps, cb + 8), depth + 1, xs, ys) {
         ok = false
      } else {
         if (fl & 512) == 0 {
            _pp1x = save1
            _pp2x = save2
         }
         def int nend = _on
         if nend > nbase {
            def int xx = load64_i(comps, cb + 32)
            def int xy = load64_i(comps, cb + 40)
            def int yx = load64_i(comps, cb + 48)
            def int yy = load64_i(comps, cb + 56)
            def bool have_scale = (fl & (8 | 64 | 128)) != 0
            if have_scale {
               mut int i = nbase
               while i < nend {
                  def int vx = _px_at(i)
                  def int vy = _py_at(i)
                  _px_set(i, _mulfix(vx, xx) + _mulfix(vy, xy))
                  _py_set(i, _mulfix(vx, yx) + _mulfix(vy, yy))
                  i += 1
               }
            }
            mut int dx = 0
            mut int dy = 0
            if (fl & 2) == 0 {
               def int kk = load64_i(comps, cb + 16) + start_point
               def int ll = load64_i(comps, cb + 24) + nbase
               if kk >= nbase || ll >= nend {
                  ok = false
               } else {
                  dx = _px_at(kk) - _px_at(ll)
                  dy = _py_at(kk) - _py_at(ll)
               }
            } else {
               dx = load64_i(comps, cb + 16)
               dy = load64_i(comps, cb + 24)
               if dx != 0 || dy != 0 {
                  if have_scale && (fl & 2048) != 0 {
                     def int mx = int(sqrt(float(xx) * float(xx) + float(xy) * float(xy)) + 0.5)
                     def int my = int(sqrt(float(yy) * float(yy) + float(yx) * float(yx)) + 0.5)
                     dx = _mulfix(dx, mx)
                     dy = _mulfix(dy, my)
                  }
                  dx = _mulfix(dx, xs)
                  dy = _mulfix(dy, ys)
               }
            }
            if ok && (dx != 0 || dy != 0) {
               mut int i = nbase
               while i < nend {
                  _px_set(i, _px_at(i) + dx)
                  _py_set(i, _py_at(i) + dy)
                  i += 1
               }
            }
         }
      }
      ci += 1
   }
   _gl_depth -= 1
   free(comps)
   ok
}

fn _nt_outline(dict info, int gi) bool {
   "Loads glyph `gi` at the face's current size into the outline buffers."
   def ptr p = __ffi_untag_ptr(info.get("_p", 0))
   _on = 0
   _onc = 0
   _gl_depth = 0
   if !_gl_stack { _gl_stack = malloc(128 * 8) }
   _overlap = false
   _pp1x = 0
   _pp2x = 0
   def xs = int(info.get("_xs", 0))
   def ys = int(info.get("_ys", 0))
   if !_nt_load_glyph(info, p, gi, 0, xs, ys) { return false }
   if _pp1x != 0 {
      mut i = 0
      while i < _on {
         _px_set(i, _px_at(i) - _pp1x)
         i += 1
      }
   }
   true
}

;; ===========================================================================
;; Anti-aliased rasterizer (smooth/ftgrays.c, 64-bit path, PIXEL_BITS 8).
;; Cells live in a dense grid: column 0 is the clamp column min_ex - 1.
;; ===========================================================================
mut ptr _r_cover = 0
mut ptr _r_area = 0
mut int _r_gw = 0
mut int _r_min_ex = 0
mut int _r_max_ex = 0
mut int _r_min_ey = 0
mut int _r_max_ey = 0
mut int _r_cell = -1
mut int _r_x = 0
mut int _r_y = 0

fn _r_set_cell(int ex, int ey) any {
   if ey < _r_min_ey || ey >= _r_max_ey || ex >= _r_max_ex {
      _r_cell = -1
   } else {
      mut cx = ex
      if cx < _r_min_ex - 1 { cx = _r_min_ex - 1 }
      _r_cell = (ey - _r_min_ey) * _r_gw + (cx - _r_min_ex + 1)
   }
   0
}

fn _r_integrate(int a, int b) any {
   if _r_cell >= 0 {
      def o = _r_cell * 8
      store64_i(_r_cover, load64_i(_r_cover, o) + a, o)
      store64_i(_r_area, load64_i(_r_area, o) + a * b, o)
   }
   0
}

fn _r_line(int to_x, int to_y) any {
   mut ey1 = _r_y >> 8
   def ey2 = to_y >> 8
   if (ey1 >= _r_max_ey && ey2 >= _r_max_ey) || (ey1 < _r_min_ey && ey2 < _r_min_ey) {
      _r_x = to_x
      _r_y = to_y
      return 0
   }
   mut ex1 = _r_x >> 8
   def ex2 = to_x >> 8
   mut fx1 = _r_x & 255
   mut fy1 = _r_y & 255
   def dx = to_x - _r_x
   def dy = to_y - _r_y
   mut fx2 = 0
   mut fy2 = 0
   if ex1 == ex2 && ey1 == ey2 {
      fx2 = 0
   } elif dy == 0 {
      _r_set_cell(ex2, ey2)
      _r_x = to_x
      _r_y = to_y
      return 0
   } elif dx == 0 {
      if dy > 0 {
         mut go = true
         while go {
            _r_integrate(256 - fy1, fx1 * 2)
            fy1 = 0
            ey1 += 1
            _r_set_cell(ex1, ey1)
            go = ey1 != ey2
         }
      } else {
         mut go = true
         while go {
            _r_integrate(0 - fy1, fx1 * 2)
            fy1 = 256
            ey1 -= 1
            _r_set_cell(ex1, ey1)
            go = ey1 != ey2
         }
      }
   } else {
      mut prod = dx * fy1 - dy * fx1
      def dx_r = ex1 != ex2 ? 4294967295 / dx : 0
      def dy_r = ey1 != ey2 ? 4294967295 / dy : 0
      mut go = true
      while go {
         if prod - dx * 256 > 0 && prod <= 0 {
            fx2 = 0
            fy2 = ((0 - prod) * (0 - dx_r)) >> 32
            prod -= dy * 256
            _r_integrate(fy2 - fy1, fx1 + fx2)
            fx1 = 256
            fy1 = fy2
            ex1 -= 1
         } elif prod - dx * 256 + dy * 256 > 0 && prod - dx * 256 <= 0 {
            prod -= dx * 256
            fx2 = ((0 - prod) * dy_r) >> 32
            fy2 = 256
            _r_integrate(fy2 - fy1, fx1 + fx2)
            fx1 = fx2
            fy1 = 0
            ey1 += 1
         } elif prod + dy * 256 >= 0 && prod - dx * 256 + dy * 256 <= 0 {
            prod += dy * 256
            fx2 = 256
            fy2 = (prod * dx_r) >> 32
            _r_integrate(fy2 - fy1, fx1 + fx2)
            fx1 = 0
            fy1 = fy2
            ex1 += 1
         } else {
            fx2 = (prod * (0 - dy_r)) >> 32
            fy2 = 0
            prod += dx * 256
            _r_integrate(fy2 - fy1, fx1 + fx2)
            fx1 = fx2
            fy1 = 256
            ey1 -= 1
         }
         _r_set_cell(ex1, ey1)
         go = ex1 != ex2 || ey1 != ey2
      }
   }
   fx2 = to_x & 255
   fy2 = to_y & 255
   _r_integrate(fy2 - fy1, fx1 + fx2)
   _r_x = to_x
   _r_y = to_y
   0
}

fn _r_conic(int cx, int cy, int tx, int ty) any {
   def p0x = _r_x
   def p0y = _r_y
   def p1x = cx * 4
   def p1y = cy * 4
   def p2x = tx * 4
   def p2y = ty * 4
   if ((p0y >> 8) >= _r_max_ey && (p1y >> 8) >= _r_max_ey && (p2y >> 8) >= _r_max_ey) || ((p0y >> 8) < _r_min_ey && (p1y >> 8) < _r_min_ey && (p2y >> 8) < _r_min_ey) {
      _r_x = p2x
      _r_y = p2y
      return 0
   }
   def bx = p1x - p0x
   def by = p1y - p0y
   def ax = p2x - p1x - bx
   def ay = p2y - p1y - by
   mut dxa = ax < 0 ? -ax : ax
   def dya = ay < 0 ? -ay : ay
   if dxa < dya { dxa = dya }
   if dxa <= 64 {
      _r_line(p2x, p2y)
      return 0
   }
   mut shift = 16
   mut go = true
   while go {
      dxa = dxa >> 2
      shift -= 1
      go = dxa > 64
   }
   mut count = 65536 >> shift
   mut rx = ax << (shift + shift)
   mut ry = ay << (shift + shift)
   mut qx = (bx << (shift + 17)) + rx
   mut qy = (by << (shift + 17)) + ry
   rx = rx * 2
   ry = ry * 2
   mut px = p0x << 32
   mut py = p0y << 32
   while count > 0 {
      px += qx
      py += qy
      qx += rx
      qy += ry
      _r_line(px >> 32, py >> 32)
      count -= 1
   }
   0
}

fn _r_decompose(int ox, int oy, int xmul, int ymul) bool {
   "FT_Outline_Decompose for TrueType(on/conic) outlines.  Points are the
   26.6 outline translated by(-ox, -oy) and scaled by(xmul, ymul)."
   mut int last = -1
   mut int ci = 0
   while ci < _onc {
      def int first = last + 1
      last = load64_i(_oc, ci * 8)
      ci += 1
      if last < first { return false }
      mut limit = last
      mut sx = (_px_at(first) - ox) * xmul
      mut sy = (_py_at(first) - oy) * ymul
      def lx = (_px_at(last) - ox) * xmul
      def ly = (_py_at(last) - oy) * ymul
      mut pt = first
      if _ptag_at(first) == 0 {
         if _ptag_at(last) == 1 {
            sx = lx
            sy = ly
            limit -= 1
         } else {
            sx = (sx + lx) / 2
            sy = (sy + ly) / 2
         }
         pt -= 1
      }
      def mx0 = sx * 4
      def my0 = sy * 4
      _r_set_cell(mx0 >> 8, my0 >> 8)
      _r_x = mx0
      _r_y = my0
      mut closed = false
      while !closed && pt < limit {
         pt += 1
         if _ptag_at(pt) == 1 {
            _r_line((_px_at(pt) - ox) * xmul * 4, (_py_at(pt) - oy) * ymul * 4)
         } else {
            mut cx = (_px_at(pt) - ox) * xmul
            mut cy = (_py_at(pt) - oy) * ymul
            mut conic = true
            while conic {
               if pt < limit {
                  pt += 1
                  def vx = (_px_at(pt) - ox) * xmul
                  def vy = (_py_at(pt) - oy) * ymul
                  if _ptag_at(pt) == 1 {
                     _r_conic(cx, cy, vx, vy)
                     conic = false
                  } else {
                     _r_conic(cx, cy, (cx + vx) / 2, (cy + vy) / 2)
                     cx = vx
                     cy = vy
                  }
               } else {
                  _r_conic(cx, cy, sx, sy)
                  conic = false
                  closed = true
               }
            }
         }
      }
      if !closed { _r_line(sx * 4, sy * 4) }
   }
   true
}

fn _r_coverage(int area) int {
   mut c = area >> 9
   if c < 0 { c = -c - 1 }
   if c > 255 { c = 255 }
   c
}

fn _nt_raster(int w, int h, int left, int bottom, bool overlap, int xmul, int lcd_pitch=0) any {
   "Rasterizes the loaded outline into a w x h coverage buffer(row 0 = top).
   `xmul` 3 renders FreeType's unfiltered LCD coverage(w is then 3 * pixels)."
   def scale = overlap ? 4 : 1
   def gw = w * scale + 1
   def gh = h * scale
   def cells = gw * gh
   _r_cover = zalloc(cells * 8)
   _r_area = zalloc(cells * 8)
   ;; The LCD filter writes 2 bytes left and right of each subpixel through
   ;; a 4-byte padded pitch, exactly as ft_smooth_lcd_spans; keep 2 guard
   ;; bytes in front so those edge writes land where FreeType's do.
   def int out_size = lcd_pitch > 0 ? h * lcd_pitch + 8 : w * h + 1
   def ptr out = zalloc(out_size)
   if !_r_cover || !_r_area || !out {
      free(_r_cover, _r_area, out)
      _r_cover = 0
      _r_area = 0
      return 0
   }
   _r_gw = gw
   _r_min_ex = 0
   _r_min_ey = 0
   _r_max_ex = w * scale
   _r_max_ey = gh
   _r_cell = -1
   _r_decompose(left * 64, bottom * 64, scale * xmul, scale)
   mut y = 0
   while y < gh {
      mut cover = 0
      def rb = y * gw
      def orow = overlap ? (h - 1 - y / 4) * w : (h - 1 - y) * w
      mut c = 0
      while c < gw {
         def o = (rb + c) * 8
         cover += load64_i(_r_cover, o) * 512
         if c > 0 {
            def cov = _r_coverage(cover - load64_i(_r_area, o))
            if lcd_pitch > 0 {
               if cov > 0 {
                  def int di = 2 + (h - 1 - y) * lcd_pitch + (c - 1) - 2
                  store8(out, (load8(out, di) + ((cov * 8 + 85) >> 8)) & 255, di)
                  store8(out, (load8(out, di + 1) + ((cov * 77 + 85) >> 8)) & 255, di + 1)
                  store8(out, (load8(out, di + 2) + ((cov * 86 + 85) >> 8)) & 255, di + 2)
                  store8(out, (load8(out, di + 3) + ((cov * 77 + 85) >> 8)) & 255, di + 3)
                  store8(out, (load8(out, di + 4) + ((cov * 8 + 85) >> 8)) & 255, di + 4)
               }
            } elif overlap {
               if cov > 0 {
                  def di = orow + (c - 1) / 4
                  mut sum = load8(out, di) + (cov + 8) / 16
                  if sum > 255 { sum = 255 }
                  store8(out, sum, di)
               }
            } elif cov != 0 {
               store8(out, cov, orow + c - 1)
            }
         }
         c += 1
      }
      y += 1
   }
   free(_r_cover, _r_area)
   _r_cover = 0
   _r_area = 0
   out
}

mut int _cb_x0 = 0
mut int _cb_y0 = 0
mut int _cb_x1 = 0
mut int _cb_y1 = 0
mut int _pb_l = 0
mut int _pb_b = 0
mut int _pb_r = 0
mut int _pb_t = 0

fn _nt_cbox() any {
   "FT_Outline_Get_CBox over the loaded outline into _cb_*."
   _cb_x0 = 0
   _cb_y0 = 0
   _cb_x1 = 0
   _cb_y1 = 0
   if _on == 0 { return 0 }
   _cb_x0 = _px_at(0)
   _cb_x1 = _cb_x0
   _cb_y0 = _py_at(0)
   _cb_y1 = _cb_y0
   mut int i = 1
   while i < _on {
      def int x = _px_at(i)
      def int y = _py_at(i)
      if x < _cb_x0 { _cb_x0 = x }
      if x > _cb_x1 { _cb_x1 = x }
      if y < _cb_y0 { _cb_y0 = y }
      if y > _cb_y1 { _cb_y1 = y }
      i += 1
   }
   0
}

fn _nt_pbox() any {
   "ft_glyphslot_preset_bitmap, FT_RENDER_MODE_NORMAL, into _pb_*."
   _nt_cbox()
   _pb_l = (_cb_x0 >> 6) + ((_cb_x0 & 63) >> 6)
   _pb_b = (_cb_y0 >> 6) + ((_cb_y0 & 63) >> 6)
   _pb_r = (_cb_x1 >> 6) + (((_cb_x1 & 63) + 63) >> 6)
   _pb_t = (_cb_y1 >> 6) + (((_cb_y1 & 63) + 63) >> 6)
   0
}

fn _nt_bitmap_px(dict info, any scale_y) int {
   mut px = 0
   if info.get("is_color", false) == true || info.get("is_scalable", true) != true {
      px = __flt_to_int(scale_y + 0.5)
   } else {
      def span = max(1, int(info.get("ascender", 0)) - int(info.get("descender", 0)))
      px = __flt_to_int(scale_y * span + 0.5)
   }
   if px < 1 { px = 1 }
   if px > 1024 { px = 1024 }
   px
}

fn _nt_empty_bitmap(int left, int top) dict {
   mut res = dict(16)
   res["data"] = 0
   res["width"] = 0
   res["height"] = 0
   res["xoff"] = left
   res["yoff"] = top
   res
}

fn _nt_glyph_bitmap(dict info, any scale_y, int gi) any {
   def px = _nt_bitmap_px(info, scale_y)
   _nt_set_size(info, px)
   if !_nt_outline(info, gi) { return 0 }
   _nt_pbox()
   def int left = _pb_l
   def int bottom = _pb_b
   def int top = _pb_t
   def int w = _pb_r - _pb_l
   def int h = _pb_t - _pb_b
   if w >= 65536 || h >= 65536 || w > 16 * px || h > 16 * px { return 0 }
   if w <= 0 || h <= 0 { return _nt_empty_bitmap(left, top) }
   if _overlap && w * 4 > 32767 { return 0 }
   def ptr cov = _nt_raster(w, h, left, bottom, _overlap, 1)
   if !cov { return 0 }
   def pixels_result = checked_mul(h, w)
   if !is_ok(pixels_result) {
      free(cov)
      return 0
   }
   def int bsize = int(unwrap(pixels_result)) * 4
   def ptr bmp = malloc(bsize)
   if !bmp {
      free(cov)
      return 0
   }
   mut i = 0
   def total = w * h
   while i < total {
      def a = load8(cov, i)
      store32(bmp, a | (a << 8) | (a << 16) | (a << 24), i * 4)
      i += 1
   }
   free(cov)
   mut res = dict(16)
   res["data"] = bmp
   res["width"] = w
   res["height"] = h
   res["xoff"] = left
   res["yoff"] = top
   res["bpp"] = 4
   res["is_color"] = false
   res["is_lcd"] = false
   res
}

fn _nt_glyph_bitmap_lcd(dict info, any scale_y, int gi) any {
   "FT_RENDER_MODE_LCD as FreeType >= 2.10.3 renders it by default: +-43/64
   px padding, x scaled by 3, FT_LCD_FILTER_DEFAULT five-tap weights."
   if info.get("is_color", false) == true { return 0 }
   def px = _nt_bitmap_px(info, scale_y)
   _nt_set_size(info, px)
   if !_nt_outline(info, gi) { return 0 }
   _nt_cbox()
   def int left = (_cb_x0 >> 6) + (((_cb_x0 & 63) - 43) >> 6)
   def int right = (_cb_x1 >> 6) + (((_cb_x1 & 63) + 43 + 63) >> 6)
   def int bottom = (_cb_y0 >> 6) + ((_cb_y0 & 63) >> 6)
   def int top = (_cb_y1 >> 6) + (((_cb_y1 & 63) + 63) >> 6)
   def int w = right - left
   def int h = top - bottom
   if w >= 65536 || h >= 65536 || w > 16 * px || h > 16 * px { return 0 }
   if w <= 0 || h <= 0 {
      mut empty = _nt_empty_bitmap(left, top)
      empty["bpp"] = 4
      empty["is_color"] = false
      empty["is_lcd"] = true
      return empty
   }
   def int pitch = ((w * 3) + 3) & -4
   def ptr cov = _nt_raster(w * 3, h, left, bottom, false, 3, pitch)
   if !cov { return 0 }
   def ptr bmp = malloc(w * h * 4)
   if !bmp {
      free(cov)
      return 0
   }
   mut int i = 0
   def int total = w * h
   while i < total {
      def int row = i / w
      def int col = i - row * w
      def int src = 2 + row * pitch + col * 3
      def int red = load8(cov, src)
      def int green = load8(cov, src + 1)
      def int blue = load8(cov, src + 2)
      def int alpha = (red + green + blue + 1) / 3
      store32(bmp, red | (green << 8) | (blue << 16) | (alpha << 24), i * 4)
      i += 1
   }
   free(cov)
   mut res = dict(16)
   res["data"] = bmp
   res["width"] = w
   res["height"] = h
   res["xoff"] = left
   res["yoff"] = top
   res["bpp"] = 4
   res["is_color"] = false
   res["is_lcd"] = true
   res
}

;; ===========================================================================
;; Public API
;; ===========================================================================
fn available() bool {
   "Returns whether TrueType loading is available(always, natively)."
   true
}

fn _nt_dir_complete(any data) bool {
   "True when every sfnt table record lies inside `data` (rejects truncated fonts before any fallback loader)."
   if !is_str(data) || data.len < 12 { return false }
   def ptr p = __any_to_cstr(data)
   def int n = data.len
   mut int off = 0
   if _b32(p, 0) == 0x74746366 {
      if n < 16 { return false }
      off = _b32(p, 12)
      if off < 0 || off + 12 > n { return false }
   }
   def int nt = _b16(p, off + 4)
   if off + 12 + nt * 16 > n { return false }
   mut int i = 0
   while i < nt {
      def int r = off + 12 + i * 16
      def int o = _b32(p, r + 8)
      def int l = _b32(p, r + 12)
      if o < 0 || l < 0 || o + l > n { return false }
      i += 1
   }
   true
}

fn load(any data, int index=0) any {
   "Loads a font face from in-memory font bytes."
   _enter()
   def out = _load_face(data, index)
   _leave()
   out
}

fn _load_face(any data, int index) any {
   def mode = _c_lib_mode()
   if mode > 0 {
      ft.set_hinting(mode == 2)
      return ft.load(data, index)
   }
   def native = _nt_load(data, index)
   if native { return native }
   ;; CFF/OTTO outlines and bitmap-only faces: use FreeType when installed.
   ;; Truncated files never reach the foreign loader.
   if !_nt_dir_complete(data) { return 0 }
   ft.set_hinting(true)
   ft.load(data, index)
}

fn load_path(str path, int index=0) any {
   "Loads a font face from a file path directly."
   if !is_str(path) || !file_exists(path) { return 0 }
   if _c_lib_mode() > 0 {
      ft.set_hinting(_c_lib_mode() == 2)
      return ft.load_path(path, index)
   }
   def bytes = file_read(path)
   if !is_ok(bytes) { return 0 }
   load(unwrap(bytes), index)
}

fn unload(any info) any {
   "Releases a loaded font face."
   if !is_dict(info) { return 0 }
   if _is_native(info) {
      info["face"] = 0
      info["data"] = 0
      info["_p"] = 0
      return 0
   }
   ft.unload(info)
}

fn shutdown() any {
   "Releases the shared FreeType instance if it was ever loaded."
   ft.shutdown()
}

fn get_vmetrics(dict info) list {
   "Returns vertical font metrics as unscaled `[ascender, descender, height]`."
   if _is_native(info) {
      return [float(int(info.get("ascender", 0))), float(int(info.get("descender", 0))), float(int(info.get("height", 0)))]
   }
   ft.get_vmetrics(info)
}

fn get_glyph_index(any info, int cp) int {
   "Returns the glyph index for codepoint `cp`."
   _enter()
   def out = _glyph_index(info, cp)
   _leave()
   out
}

fn _glyph_index(any info, int cp) int {
   if _is_native(info) { return _nt_char_index(info, cp) }
   ft.get_glyph_index(info, cp)
}

fn get_hmetrics(dict info, int gi, int px_hint=0) list {
   "Returns `[advance, left_bearing]` in pixels for glyph `gi` at `px_hint`.
   The advance is grid-fitted(rounded phantom points), as FreeType reports
   it for hinted loads, so monospace cells keep integral widths."
   _enter()
   def out = _hmetrics(info, gi, px_hint)
   _leave()
   out
}

fn _hmetrics(dict info, int gi, int px_hint) list {
   if !_is_native(info) { return ft.get_hmetrics(info, gi, px_hint) }
   mut px = int(px_hint)
   if px <= 0 { px = int(info.get("_px", 0)) }
   if px <= 0 { return [0, 0] }
   _nt_set_size(info, px)
   if !_nt_outline(info, gi) { return [0, 0] }
   def adv = _pix_round(_pp2x) - _pix_round(_pp1x)
   _nt_cbox()
   [float(adv) / 64.0, float(_cb_x0) / 64.0]
}

fn _ct_conic(list pts, f64 x0, f64 y0, f64 cx, f64 cy, f64 x1, f64 y1, int steps) list {
   mut list out = pts
   mut int k = 1
   while k <= steps {
      def f64 t = float(k) / float(steps)
      def f64 u = 1.0 - t
      out = out.append(u * u * x0 + 2.0 * u * t * cx + t * t * x1).append(u * u * y0 + 2.0 * u * t * cy + t * t * y1)
      k += 1
   }
   out
}

fn get_glyph_contours(dict info, int px, int gi, int steps=6) list {
   "Returns glyph `gi` at `px` pixels per em as closed contours, each a flat
   `[x0, y0, x1, y1, ...]` list in pixels(y up), quadratic arcs flattened
   into `steps` segments. Native faces only ; [] otherwise."
   _enter()
   def out = _contours(info, px, gi, steps)
   _leave()
   out
}

fn _contours(dict info, int px, int gi, int steps) list {
   if !_is_native(info) || px <= 0 { return [] }
   _nt_set_size(info, px)
   if !_nt_outline(info, gi) { return [] }
   mut list all = []
   mut int last = -1
   mut int ci = 0
   while ci < _onc {
      def int first = last + 1
      last = load64_i(_oc, ci * 8)
      ci += 1
      if last < first { continue }
      mut int limit = last
      mut f64 sx = float(_px_at(first)) / 64.0
      mut f64 sy = float(_py_at(first)) / 64.0
      def f64 lx = float(_px_at(last)) / 64.0
      def f64 ly = float(_py_at(last)) / 64.0
      mut int pt = first
      if _ptag_at(first) == 0 {
         if _ptag_at(last) == 1 {
            sx = lx
            sy = ly
            limit -= 1
         } else {
            sx = (sx + lx) * 0.5
            sy = (sy + ly) * 0.5
         }
         pt -= 1
      }
      mut list c = [sx, sy]
      mut f64 x = sx
      mut f64 y = sy
      mut bool closed = false
      while !closed && pt < limit {
         pt += 1
         if _ptag_at(pt) == 1 {
            x = float(_px_at(pt)) / 64.0
            y = float(_py_at(pt)) / 64.0
            c = c.append(x).append(y)
         } else {
            mut f64 cx = float(_px_at(pt)) / 64.0
            mut f64 cy = float(_py_at(pt)) / 64.0
            mut bool conic = true
            while conic {
               if pt < limit {
                  pt += 1
                  def f64 vx = float(_px_at(pt)) / 64.0
                  def f64 vy = float(_py_at(pt)) / 64.0
                  if _ptag_at(pt) == 1 {
                     c = _ct_conic(c, x, y, cx, cy, vx, vy, steps)
                     x = vx
                     y = vy
                     conic = false
                  } else {
                     def f64 mx = (cx + vx) * 0.5
                     def f64 my = (cy + vy) * 0.5
                     c = _ct_conic(c, x, y, cx, cy, mx, my, steps)
                     x = mx
                     y = my
                     cx = vx
                     cy = vy
                  }
               } else {
                  c = _ct_conic(c, x, y, cx, cy, sx, sy, steps)
                  conic = false
                  closed = true
               }
            }
         }
      }
      ;; Drop the closing duplicate of the first point.
      if c.len >= 4 {
         def int n = c.len
         def f64 dx = float(c[n - 2]) - float(c[0])
         def f64 dy = float(c[n - 1]) - float(c[1])
         if dx * dx + dy * dy < 0.000001 {
            mut list cut = []
            mut int i = 0
            while i < n - 2 {
               cut = cut.append(c[i])
               i += 1
            }
            c = cut
         }
      }
      if c.len >= 6 { all = all.append(c) }
   }
   all
}

fn get_glyph_box(dict info, int gi) any {
   "Returns the glyph's pixel box `[left, bottom, right, top]` at the current size."
   _enter()
   def out = _glyph_box(info, gi)
   _leave()
   out
}

fn _glyph_box(dict info, int gi) any {
   if !_is_native(info) { return ft.get_glyph_box(info, gi) }
   def px = int(info.get("_px", 0))
   if px <= 0 { return 0 }
   if !_nt_outline(info, gi) { return 0 }
   _nt_pbox()
   if _pb_r <= _pb_l || _pb_t <= _pb_b { return 0 }
   [float(_pb_l), float(_pb_b), float(_pb_r), float(_pb_t)]
}

fn get_kern(any info, int g1, int g2, int px=0) float {
   "Returns horizontal kerning between glyphs `g1` and `g2` at pixel size `px`."
   if !is_dict(info) { return 0.0 }
   if !_is_native(info) { return ft.get_kern(info, g1, g2, px) }
   if px > 0 { _nt_set_size(info, px) }
   def ppem = int(info.get("_px", 0))
   if ppem <= 0 { return 0.0 }
   def ptr p = __ffi_untag_ptr(info.get("_p", 0))
   def key0 = (g1 << 16) | g2
   mut result = 0
   def ptr kt = __ffi_untag_ptr(info.get("_kern_p", 0))
   def int nk = int(info.get("_kern_n", 0))
   mut int ti = 0
   while ti < nk {
      def int pairs = load64_i(kt, ti * 32)
      def int np = load64_i(kt, ti * 32 + 8)
      def bool over = load64_i(kt, ti * 32 + 16) != 0
      def bool ordered = load64_i(kt, ti * 32 + 24) != 0
      ti += 1
      mut int value = 0
      mut bool found = false
      if ordered {
         mut int lo = 0
         mut int hi = np
         while lo < hi && !found {
            def int mid = (lo + hi) >> 1
            def int k = _b32(p, pairs + mid * 6)
            if k == key0 {
               value = _s16(p, pairs + mid * 6 + 4)
               found = true
            } elif k < key0 {
               lo = mid + 1
            } else {
               hi = mid
            }
         }
      } else {
         mut int k = 0
         while k < np && !found {
            if _b32(p, pairs + k * 6) == key0 {
               value = _s16(p, pairs + k * 6 + 4)
               found = true
            }
            k += 1
         }
      }
      if found {
         if over { result = value } else { result += value }
      }
   }
   mut kx = _mulfix(result, int(info.get("_xs", 0)))
   if ppem < 25 { kx = _muldiv(kx, ppem, 25) }
   float(_pix_round(kx)) / 64.0
}

fn get_glyph_bitmap(dict info, any scale_x, any scale_y, int gi) any {
   "Rasterizes a grayscale glyph into RGBA bitmap metadata."
   _enter()
   def out = _bitmap(info, scale_x, scale_y, gi)
   _leave()
   out
}

fn _bitmap(dict info, any scale_x, any scale_y, int gi) any {
   if _is_native(info) { return _nt_glyph_bitmap(info, scale_y, gi) }
   ft.get_glyph_bitmap(info, scale_x, scale_y, gi)
}

fn get_glyph_bitmap_lcd(dict info, any scale_x, any scale_y, int gi) any {
   "Rasterizes an RGB LCD glyph and returns one RGB coverage triplet per output pixel."
   _enter()
   def out = _bitmap_lcd(info, scale_x, scale_y, gi)
   _leave()
   out
}

fn _bitmap_lcd(dict info, any scale_x, any scale_y, int gi) any {
   if _is_native(info) { return _nt_glyph_bitmap_lcd(info, scale_y, gi) }
   ft.get_glyph_bitmap_lcd(info, scale_x, scale_y, gi)
}
