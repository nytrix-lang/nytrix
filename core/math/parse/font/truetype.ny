;; Keywords: font truetype os parse ui
;; Native TrueType sfnt reader and quadratic-outline rasterizer.
;; The default path is pure Ny. FreeType is an opt-in comparison oracle only:
;; set NY_FONT_ORACLE=1 to report differences or =strict to panic on one.
;; CFF/CFF2, variable outlines, color glyph tables, and non-glyf formats are rejected.
;; TrueType bytecode hinting is not executed; the oracle disables hinting so
;; outline metrics and raster coverage are compared at the same unhinted size.
;; References:
;; - core.os.ui.font
;; - core.os.ui.font.freetype
module core.os.ui.font.truetype(load, load_path, unload, shutdown, available, scale_for_pixel_height, scale_for_em, get_vmetrics, get_hmetrics, get_kern, get_glyph_index, get_glyph_bitmap, get_glyph_bitmap_lcd, get_glyph_box)
use core
use core.tbuf
use core.mem
use core.math.checked (checked_mul)
use core.os (file_read, env)
use core.os.ui.font.freetype as oracle

mut _oracle_used = false

;; --------------------------------------------------------------- byte I/O ----

fn _u8(str d, int off) int {
   if off < 0 || off >= d.len { return 0 }
   load8(d, off) & 255
}

fn _u16(str d, int off) int {
   (_u8(d, off) << 8) | _u8(d, off + 1)
}

fn _i16(str d, int off) int {
   def v = _u16(d, off)
   v >= 32768 ? v - 65536 : v
}

fn _u32(str d, int off) int {
   (_u16(d, off) << 16) | _u16(d, off + 2)
}

fn _i32(str d, int off) int {
   def v = _u32(d, off)
   v >= 2147483648 ? v - 4294967296 : v
}

fn _tag(str d, int off) str {
   ;; Build the four-character tag from a byte buffer. Non-printable bytes (a
   ;; version word such as 00 01 00 00) become '?': NUL terminates a C string, and
   ;; concatenating per-character strings here crashed rt_cstr_concat.
   def buf = bytes(4)
   mut i = 0
   while i < 4 {
      def b = _u8(d, off + i)
      store8(buf, (b >= 32 && b < 127) ? b : 63, i)
      i += 1
   }
   to_str(buf)
}

fn _has(str d, int off, int size) bool {
   off >= 0 && size >= 0 && off <= d.len && size <= d.len - off
}

fn _within(str d, int begin, int end, int off, int size) bool {
   begin >= 0 && end >= begin && off >= begin && size >= 0 &&
   off <= end && size <= end - off && _has(d, off, size)
}

fn _table(dict tables, str tag) any {
   tables.get(tag, 0)
}

;; --------------------------------------------------------------- cmap ----

fn _valid_cmap4(str d, int off, int length) bool {
   if length < 16 || !_has(d, off, length) { return false }
   def seg_count_x2 = _u16(d, off + 6)
   if seg_count_x2 == 0 || (seg_count_x2 & 1) != 0 { return false }
   def seg_count = seg_count_x2 / 2
   if seg_count > 8192 || length < 16 + seg_count * 8 { return false }
   def ends = off + 14
   def starts = ends + seg_count * 2 + 2
   def ranges = starts + seg_count * 4
   mut previous_end = -1
   mut i = 0
   while i < seg_count {
      def end_code = _u16(d, ends + i * 2)
      def start_code = _u16(d, starts + i * 2)
      if start_code > end_code || start_code <= previous_end { return false }
      previous_end = end_code
      def range_off = _u16(d, ranges + i * 2)
      if range_off != 0 {
         if (range_off & 1) != 0 { return false }
         def first = ranges + i * 2 + range_off
         def last = first + (end_code - start_code) * 2
         if first < off || last < first || last + 2 > off + length { return false }
      }
      i += 1
   }
   true
}

fn _valid_cmap12(str d, int off, int length, int glyph_count) bool {
   if length < 16 || !_has(d, off, length) { return false }
   def groups = _u32(d, off + 12)
   if groups <= 0 || groups > 1000000 || groups * 12 > length - 16 { return false }
   mut previous_end = -1
   mut i = 0
   while i < groups {
      def rec = off + 16 + i * 12
      def first = _u32(d, rec)
      def last = _u32(d, rec + 4)
      def first_glyph = _u32(d, rec + 8)
      if first > last || last > 1114111 || first <= previous_end { return false }
      if first_glyph + (last - first) >= glyph_count { return false }
      previous_end = last
      i += 1
   }
   true
}

fn _pick_cmap(str d, int off, int length, int glyph_count) any {
   if length < 4 || !_has(d, off, length) || _u16(d, off) != 0 { return 0 }
   def count = _u16(d, off + 2)
   if count == 0 || count > 1024 || 4 + count * 8 > length { return 0 }
   mut any best = 0
   mut best_rank = 0
   mut i = 0
   while i < count {
      def rec = off + 4 + i * 8
      def platform = _u16(d, rec)
      def encoding = _u16(d, rec + 2)
      def relative = _u32(d, rec + 4)
      if relative >= 4 && relative <= length - 2 {
         def sub = off + relative
         def format = _u16(d, sub)
         mut rank = 0
         mut sub_len = 0
         mut valid = false
         if format == 4 && relative <= length - 4 {
            sub_len = _u16(d, sub + 2)
            valid = sub_len >= 16 && sub_len <= length - relative && _valid_cmap4(d, sub, sub_len)
            if platform == 3 && encoding == 1 { rank = 4 }
            elif platform == 0 { rank = 3 }
            elif platform == 3 && encoding == 0 { rank = 2 }
         } elif format == 12 && relative <= length - 8 {
            sub_len = _u32(d, sub + 4)
            valid = sub_len >= 16 && sub_len <= length - relative && _valid_cmap12(d, sub, sub_len, glyph_count)
            if platform == 3 && encoding == 10 { rank = 6 }
            elif platform == 0 { rank = 5 }
         }
         if valid && rank > best_rank {
            best_rank = rank
            if format == 4 {
               best = {"off": sub, "len": sub_len, "format": 4, "segments": _u16(d, sub + 6) / 2}
            } else {
               best = {"off": sub, "len": sub_len, "format": 12, "groups": _u32(d, sub + 12)}
            }
         }
      }
      i += 1
   }
   best
}

;; -------------------------------------------------------------- sfnt load ----

fn _parse_font(str data, int index) any {
   if data.len < 12 || index < 0 { return 0 }
   mut base = 0
   if _tag(data, 0) == "ttcf" {
      if !_has(data, 0, 12) { return 0 }
      def collection_version = _u32(data, 4)
      if collection_version != 65536 && collection_version != 131072 { return 0 }
      def faces = _u32(data, 8)
      if faces <= 0 || faces > 4096 || index >= faces || !_has(data, 12, faces * 4) { return 0 }
      base = _u32(data, 12 + index * 4)
   } elif index != 0 {
      return 0
   }
   if !_has(data, base, 12) { return 0 }
   if _u32(data, base) != 65536 && _tag(data, base) != "true" { return 0 }
   def table_count = _u16(data, base + 4)
   if table_count <= 0 || table_count > 4096 || !_has(data, base + 12, table_count * 16) { return 0 }
   mut tables = dict(32)
   mut ti = 0
   while ti < table_count {
      def rec = base + 12 + ti * 16
      def tag = _tag(data, rec)
      def off = _u32(data, rec + 8)
      def len = _u32(data, rec + 12)
      if tag == "CFF " || tag == "CFF2" { return 0 }
      if tables.contains(tag) { return 0 }
      ;; Some fonts carry optional private tables with stale lengths. Never read
      ;; those ranges; required tables are checked below and cause rejection.
      if _has(data, off, len) { tables[tag] = {"off": off, "len": len} }
      ti += 1
   }
   if tables.contains("fvar") || tables.contains("gvar") || tables.contains("avar") ||
      tables.contains("HVAR") || tables.contains("VVAR") || tables.contains("MVAR") { return 0 }
   if tables.contains("COLR") || tables.contains("CPAL") || tables.contains("CBDT") ||
      tables.contains("CBLC") || tables.contains("sbix") || tables.contains("SVG ") { return 0 }
   def head = _table(tables, "head")
   def maxp = _table(tables, "maxp")
   def hhea = _table(tables, "hhea")
   def hmtx = _table(tables, "hmtx")
   def cmap_table = _table(tables, "cmap")
   def loca = _table(tables, "loca")
   def glyf = _table(tables, "glyf")
   if !is_dict(head) || !is_dict(maxp) || !is_dict(hhea) || !is_dict(hmtx) ||
      !is_dict(cmap_table) || !is_dict(loca) || !is_dict(glyf) { return 0 }
   if int(head.get("len")) < 54 || int(maxp.get("len")) < 6 ||
      int(hhea.get("len")) < 36 || int(cmap_table.get("len")) < 4 { return 0 }
   def head_off = int(head.get("off"))
   def maxp_off = int(maxp.get("off"))
   def hhea_off = int(hhea.get("off"))
   if _u32(data, head_off + 12) != 1594834165 { return 0 }
   def upem = _u16(data, head_off + 18)
   def loca_format = _i16(data, head_off + 50)
   def glyph_count = _u16(data, maxp_off + 4)
   def metric_count = _u16(data, hhea_off + 34)
   def maxp_version = _u32(data, maxp_off)
   if upem < 16 || upem > 16384 || glyph_count <= 0 || metric_count <= 0 ||
      metric_count > glyph_count || (loca_format != 0 && loca_format != 1) ||
      (maxp_version != 20480 && maxp_version != 65536) ||
      (maxp_version == 65536 && int(maxp.get("len")) < 32) { return 0 }
   def loca_need = (glyph_count + 1) * (loca_format == 0 ? 2 : 4)
   if int(loca.get("len")) < loca_need { return 0 }
   def hmtx_need = metric_count * 4 + (glyph_count - metric_count) * 2
   if int(hmtx.get("len")) < hmtx_need { return 0 }
   def cmap = _pick_cmap(data, int(cmap_table.get("off")), int(cmap_table.get("len")), glyph_count)
   if !is_dict(cmap) { return 0 }
   def loca_off = int(loca.get("off"))
   def glyf_len = int(glyf.get("len"))
   mut previous_loca = 0
   mut li = 0
   while li <= glyph_count {
      mut current_loca = 0
      if loca_format == 0 { current_loca = _u16(data, loca_off + li * 2) * 2 }
      else { current_loca = _u32(data, loca_off + li * 4) }
      if current_loca < previous_loca || current_loca > glyf_len || (current_loca & 1) != 0 { return 0 }
      previous_loca = current_loca
      li += 1
   }
   mut asc = _i16(data, hhea_off + 4)
   mut desc = _i16(data, hhea_off + 6)
   mut line_gap = _i16(data, hhea_off + 8)
   mut typo_asc = asc
   mut typo_desc = desc
   mut typo_gap = line_gap
   mut win_asc = 0
   mut win_desc = 0
   mut x_height = 0
   mut cap_height = 0
   def os2 = _table(tables, "OS/2")
   if is_dict(os2) {
      def os2_off = int(os2.get("off"))
      def os2_len = int(os2.get("len"))
      if os2_len >= 78 {
         def os2_version = _u16(data, os2_off)
         typo_asc = _i16(data, os2_off + 68)
         typo_desc = _i16(data, os2_off + 70)
         typo_gap = _i16(data, os2_off + 72)
         win_asc = _u16(data, os2_off + 74)
         win_desc = _u16(data, os2_off + 76)
         if os2_version >= 2 && os2_len >= 90 {
            x_height = _i16(data, os2_off + 86)
            cap_height = _i16(data, os2_off + 88)
         }
         if os2_version >= 4 && (_u16(data, os2_off + 62) & 128) != 0 && typo_asc > typo_desc {
            asc = typo_asc
            desc = typo_desc
            line_gap = typo_gap
         }
      }
   }
   if asc <= desc { return 0 }
   mut height = asc - desc + line_gap
   if height <= 0 { height = asc - desc }
   def ps_ptr = malloc(8)
   if !ps_ptr { return 0 }
   store32(ps_ptr, 0, 0)
   {
      "face": 1,
      "data": data,
      "tables": tables,
      "cmap": cmap,
      "units_per_em": upem,
      "num_glyphs": glyph_count,
      "num_hmetrics": metric_count,
      "ascender": asc,
      "descender": desc,
      "height": height,
      "hhea_ascender": _i16(data, hhea_off + 4),
      "hhea_descender": _i16(data, hhea_off + 6),
      "hhea_line_gap": _i16(data, hhea_off + 8),
      "typo_ascender": typo_asc,
      "typo_descender": typo_desc,
      "typo_line_gap": typo_gap,
      "win_ascent": win_asc,
      "win_descent": win_desc,
      "x_height": x_height,
      "cap_height": cap_height,
      "loca_format": loca_format,
      "ps_ptr": ps_ptr,
      "is_scalable": true,
      "is_color": false,
      "glyph_cache": dict(256),
      "cmap_cache": dict(256),
      "bitmap_cache": dict(256),
      "oracle": 0,
      "oracle_mode": ""
   }
}

fn _oracle_mode() str {
   def value = env("NY_FONT_ORACLE")
   is_str(value) ? to_str(value) : ""
}

fn available() bool {
   "The native TrueType reader is available without a foreign runtime."
   true
}

fn load(any data, int index=0) any {
   "Loads a TrueType sfnt face from memory. Only glyf/loca TrueType outlines are accepted."
   if !is_str(data) { return 0 }
   def info = _parse_font(to_str(data), index)
   if !is_dict(info) { return 0 }
   def mode = _oracle_mode()
   if mode == "1" || mode == "strict" {
      _oracle_used = true
      info["oracle_mode"] = mode
      def oi = oracle.load(data, index)
      if is_dict(oi) { info["oracle"] = oi }
      elif mode == "strict" { panic("truetype oracle unavailable: FreeType could not open this font") }
      else { eprint("truetype oracle unavailable: FreeType could not open this font") }
   }
   info
}

fn load_path(str path, int index=0) any {
   "Reads and loads a TrueType sfnt face from a file path."
   if !is_str(path) || path.len == 0 { return 0 }
   def data = match file_read(path) {
      ok(content) -> to_str(content)
      err(_) -> ""
   }
   if data.len == 0 { return 0 }
   load(data, index)
}

fn _oracle_mismatch(dict info, str detail) any {
   def mode = to_str(info.get("oracle_mode", ""))
   if mode == "strict" { panic("truetype oracle mismatch: " + detail) }
   if mode == "1" { eprint("truetype oracle mismatch: " + detail) }
   0
}

fn unload(any info) any {
   "Releases the face's size state and optional oracle face."
   if !is_dict(info) { return 0 }
   def oi = info.get("oracle", 0)
   if is_dict(oi) { oracle.unload(oi) }
   def ps_ptr = info.get("ps_ptr", 0)
   if ps_ptr { free(ps_ptr) }
   info["face"] = 0
   info["ps_ptr"] = 0
   info["data"] = ""
   info["glyph_cache"] = dict(0)
   info["cmap_cache"] = dict(0)
   info["bitmap_cache"] = dict(0)
   info["oracle"] = 0
   0
}

fn shutdown() any {
   "Releases the optional FreeType oracle after all oracle faces have been unloaded."
   if _oracle_used { oracle.shutdown() }
   _oracle_used = false
   0
}

fn _set_size(dict info, int px) bool {
   if !info.get("face", 0) || px < 1 || px > 1024 { return false }
   def ps_ptr = info.get("ps_ptr", 0)
   if !ps_ptr { return false }
   if load32(ps_ptr, 0) != px { store32(ps_ptr, px, 0) }
   true
}

fn _px_val(dict info) int {
   def ps_ptr = info.get("ps_ptr", 0)
   ps_ptr ? load32(ps_ptr, 0) : 0
}

fn scale_for_pixel_height(dict info, any pixels) float {
   "Returns the font-space scale required to reach pixels of ascender-to-descender height."
   def span = int(info.get("ascender", 0)) - int(info.get("descender", 0))
   span > 0 ? float(pixels) / float(span) : 1.0
}

fn scale_for_em(dict info, any pixels) float {
   "Returns the scale factor that maps the font EM square to pixels."
   def upem = max(1, int(info.get("units_per_em", 2048)))
   float(pixels) / float(upem)
}

fn get_vmetrics(dict info) list {
   "Returns unscaled [ascender, descender, line height] metrics."
   if !info.get("face", 0) { return [0.0, 0.0, 0.0] }
   def native = [float(info.get("ascender", 0)), float(info.get("descender", 0)), float(info.get("height", 0))]
   def oi = info.get("oracle", 0)
   if is_dict(oi) {
      def other = oracle.get_vmetrics(oi)
      if is_list(other) && other.len >= 3 {
         mut i = 0
         while i < 3 {
            if abs(float(native.get(i)) - float(other.get(i))) > 1.0 {
               _oracle_mismatch(info, "vertical metrics field " + to_str(i))
               break
            }
            i += 1
         }
      }
   }
   native
}

;; --------------------------------------------------------------- cmap lookup ----

fn get_glyph_index(any info_in, int cp) int {
   "Maps a Unicode code point to a glyph id, returning zero for missing glyphs."
   if !is_dict(info_in) || !info_in.get("face", 0) || cp < 0 || cp > 1114111 { return 0 }
   mut info = info_in
   def cache = info.get("cmap_cache", dict(0))
   def cache_key = to_str(cp)
   if cache.contains(cache_key) { return int(cache.get(cache_key, 0)) }
   def data = to_str(info.get("data", ""))
   def cmap = info.get("cmap", 0)
   mut gid = 0
   if is_dict(cmap) {
      def off = int(cmap.get("off", 0))
      def format = int(cmap.get("format", 0))
      if format == 4 && cp <= 65535 {
         def count = int(cmap.get("segments", 0))
         def ends = off + 14
         def starts = ends + count * 2 + 2
         def deltas = starts + count * 2
         def ranges = deltas + count * 2
         mut lo = 0
         mut hi = count
         while lo < hi {
            def mid = (lo + hi) / 2
            if _u16(data, ends + mid * 2) < cp { lo = mid + 1 }
            else { hi = mid }
         }
         if lo < count {
            def start_code = _u16(data, starts + lo * 2)
            def end_code = _u16(data, ends + lo * 2)
            if cp >= start_code && cp <= end_code {
               def delta = _i16(data, deltas + lo * 2)
               def range_off = _u16(data, ranges + lo * 2)
               if range_off == 0 {
                  gid = (cp + delta) & 65535
               } else {
                  def glyph_at = ranges + lo * 2 + range_off + (cp - start_code) * 2
                  if _within(data, off, off + int(cmap.get("len", 0)), glyph_at, 2) {
                     def raw_gid = _u16(data, glyph_at)
                     if raw_gid != 0 { gid = (raw_gid + delta) & 65535 }
                  }
               }
            }
         }
      } elif format == 12 {
         def groups = int(cmap.get("groups", 0))
         mut lo = 0
         mut hi = groups
         while lo < hi {
            def mid = (lo + hi) / 2
            def rec = off + 16 + mid * 12
            if _u32(data, rec + 4) < cp { lo = mid + 1 }
            else { hi = mid }
         }
         if lo < groups {
            def rec = off + 16 + lo * 12
            def first = _u32(data, rec)
            def last = _u32(data, rec + 4)
            if cp >= first && cp <= last { gid = _u32(data, rec + 8) + cp - first }
         }
      }
   }
   if gid >= int(info.get("num_glyphs", 0)) { gid = 0 }
   cache[cache_key] = gid
   def oi = info.get("oracle", 0)
   if is_dict(oi) {
      def other = oracle.get_glyph_index(oi, cp)
      if int(other) != gid {
         _oracle_mismatch(info, "cmap U+" + to_str(cp) + " native " + to_str(gid) + " oracle " + to_str(other))
      }
   }
   gid
}

;; --------------------------------------------------------------- metrics ----

fn _metric_glyph(dict info, int gi, int depth=0) int {
   if depth > 16 { return gi }
   def start = _loca_value(info, gi)
   def finish = _loca_value(info, gi + 1)
   def glyf = _table(info.get("tables", dict(0)), "glyf")
   if start < 0 || finish <= start || !is_dict(glyf) { return gi }
   def data = to_str(info.get("data", ""))
   def glyph_at = int(glyf.get("off")) + start
   if !_has(data, glyph_at, 2) || _i16(data, glyph_at) >= 0 { return gi }
   def outline = _glyph_outline(info, gi, 0)
   if is_dict(outline) {
      def metrics_gid = int(outline.get("metrics_glyph", gi))
      if metrics_gid != gi { return _metric_glyph(info, metrics_gid, depth + 1) }
      return gi
   }
   gi
}

fn _hmetrics_design(dict info, int gi) list {
   def data = to_str(info.get("data", ""))
   def tables = info.get("tables", dict(0))
   def hmtx = _table(tables, "hmtx")
   def count = int(info.get("num_hmetrics", 0))
   def glyph_count = int(info.get("num_glyphs", 0))
   if !is_dict(hmtx) || gi < 0 || gi >= glyph_count || count <= 0 { return [0, 0] }
   def off = int(hmtx.get("off"))
   mut advance = 0
   mut bearing = 0
   if gi < count {
      advance = _u16(data, off + gi * 4)
      bearing = _i16(data, off + gi * 4 + 2)
   } else {
      advance = _u16(data, off + (count - 1) * 4)
      bearing = _i16(data, off + count * 4 + (gi - count) * 2)
   }
   [advance, bearing]
}

fn get_hmetrics(dict info, int gi, int px_hint=0) list {
   "Returns pixel-scaled [horizontal advance, left side bearing] for a glyph."
   if !info.get("face", 0) { return [0.0, 0.0] }
   mut px = px_hint
   if px <= 0 { px = _px_val(info) }
   if px <= 0 || px > 1024 || gi < 0 || gi >= int(info.get("num_glyphs", 0)) { return [0.0, 0.0] }
   if px_hint > 0 && !_set_size(info, px) { return [0.0, 0.0] }
   def metric_gid = _metric_glyph(info, gi, 0)
   def hm = _hmetrics_design(info, metric_gid)
   def scale = float(px) / float(info.get("units_per_em", 2048))
   def native = [float(hm.get(0, 0)) * scale, float(hm.get(1, 0)) * scale]
   def oi = info.get("oracle", 0)
   if is_dict(oi) {
      def other = oracle.get_hmetrics(oi, gi, px)
      if is_list(other) && other.len >= 2 {
         if abs(float(native.get(0)) - float(other.get(0))) > 0.25 {
            _oracle_mismatch(info, "horizontal metrics glyph " + to_str(gi) +
               " advance native " + to_str(native.get(0)) +
               " oracle " + to_str(other.get(0)))
         }
      }
   }
   native
}

fn _kern_design(dict info, int g1, int g2) int {
   def data = to_str(info.get("data", ""))
   def kern = _table(info.get("tables", dict(0)), "kern")
   if !is_dict(kern) || int(kern.get("len", 0)) < 4 { return 0 }
   def off = int(kern.get("off"))
   def end = off + int(kern.get("len"))
   if _u16(data, off) != 0 { return 0 }
   def count = _u16(data, off + 2)
   mut pos = off + 4
   mut total = 0
   mut si = 0
   while si < count {
      if pos + 6 > end { return 0 }
      def sub_len = _u16(data, pos + 2)
      if sub_len < 6 || pos + sub_len > end { return 0 }
      def coverage = _u16(data, pos + 4)
      def format = coverage >> 8
      def horizontal = (coverage & 1) != 0
      if format == 0 && horizontal {
         if sub_len < 14 { return 0 }
         def pairs = _u16(data, pos + 6)
         if pairs * 6 > sub_len - 14 { return 0 }
         mut previous_key = -1
         mut pair_index = 0
         while pair_index < pairs {
            def pair_key = _u32(data, pos + 14 + pair_index * 6)
            if pair_key <= previous_key { return 0 }
            previous_key = pair_key
            pair_index += 1
         }
         def key = (g1 << 16) | g2
         mut lo = 0
         mut hi = pairs
         while lo < hi {
            def mid = (lo + hi) / 2
            def pair_at = pos + 14 + mid * 6
            def pair_key = _u32(data, pair_at)
            if pair_key < key { lo = mid + 1 }
            else { hi = mid }
         }
         if lo < pairs {
            def pair_at = pos + 14 + lo * 6
            if _u32(data, pair_at) == key {
               def value = _i16(data, pair_at + 4)
               if (coverage & 8) != 0 { total = value }
               else { total += value }
            }
         }
      }
      pos += sub_len
      si += 1
   }
   total
}

fn get_kern(any info_in, int g1, int g2, int px=0) float {
   "Returns horizontal legacy kern-table adjustment in pixels."
   if !is_dict(info_in) || !info_in.get("face", 0) || g1 < 0 || g1 > 65535 || g2 < 0 || g2 > 65535 { return 0.0 }
   mut info = info_in
   mut size = px
   if size > 0 {
      if size > 1024 || !_set_size(info, size) { return 0.0 }
   }
   else { size = _px_val(info) }
   if size <= 0 { return 0.0 }
   def value = float(_kern_design(info, g1, g2)) * float(size) / float(info.get("units_per_em", 2048))
   def oi = info.get("oracle", 0)
   if is_dict(oi) {
      def other = oracle.get_kern(oi, g1, g2, size)
      if abs(value - float(other)) > 0.25 {
         _oracle_mismatch(info, "kerning pair " + to_str(g1) + "/" + to_str(g2))
      }
   }
   value
}

;; ---------------------------------------------------------- glyph outlines ----

fn _loca_value(dict info, int gi) int {
   def data = to_str(info.get("data", ""))
   def loca = _table(info.get("tables", dict(0)), "loca")
   if !is_dict(loca) || gi < 0 || gi > int(info.get("num_glyphs", 0)) { return -1 }
   def off = int(loca.get("off"))
   if int(info.get("loca_format", 0)) == 0 { _u16(data, off + gi * 2) * 2 }
   else { _u32(data, off + gi * 4) }
}

fn _empty_outline() dict {
   {"points": [], "ends": [], "bbox": [0, 0, 0, 0], "metrics_glyph": 0}
}

fn _glyph_outline(dict info, int gi, int depth) any {
   if gi < 0 || gi >= int(info.get("num_glyphs", 0)) || depth > 16 { return 0 }
   def cache = info.get("glyph_cache", dict(0))
   def cache_key = to_str(gi)
   if depth == 0 && cache.contains(cache_key) { return cache.get(cache_key, 0) }
   def data = to_str(info.get("data", ""))
   def glyf = _table(info.get("tables", dict(0)), "glyf")
   if !is_dict(glyf) { return 0 }
   def start = _loca_value(info, gi)
   def finish = _loca_value(info, gi + 1)
   def glyf_off = int(glyf.get("off"))
   def glyf_end = glyf_off + int(glyf.get("len"))
   if start < 0 || finish < start || finish > int(glyf.get("len")) { return 0 }
   if start == finish {
      def empty = _empty_outline()
      empty["metrics_glyph"] = gi
      if depth == 0 { cache[cache_key] = empty }
      return empty
   }
   def glyph_off = glyf_off + start
   def glyph_end = glyf_off + finish
   if !_within(data, glyf_off, glyf_end, glyph_off, 10) { return 0 }
   def contour_count = _i16(data, glyph_off)
   def bbox = [
      _i16(data, glyph_off + 2), _i16(data, glyph_off + 4),
      _i16(data, glyph_off + 6), _i16(data, glyph_off + 8)
   ]
   if int(bbox.get(0)) > int(bbox.get(2)) || int(bbox.get(1)) > int(bbox.get(3)) { return 0 }
   mut any result = 0
   if contour_count >= 0 {
      if contour_count > 4096 { return 0 }
      mut pos = glyph_off + 10
      mut ends = []
      mut previous_end = -1
      mut ci = 0
      while ci < contour_count {
         if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
         def endpoint = _u16(data, pos)
         if endpoint <= previous_end { return 0 }
         ends = ends.append(endpoint)
         previous_end = endpoint
         pos += 2
         ci += 1
      }
      mut points = []
      if contour_count > 0 {
         def point_count = previous_end + 1
         if point_count <= 0 || point_count > 65535 || !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
         def instruction_len = _u16(data, pos)
         pos += 2
         if !_within(data, glyph_off, glyph_end, pos, instruction_len) { return 0 }
         pos += instruction_len
         mut flags = []
         while flags.len < point_count {
            if !_within(data, glyph_off, glyph_end, pos, 1) { return 0 }
            def flag = _u8(data, pos)
            pos += 1
            flags = flags.append(flag)
            if (flag & 8) != 0 {
               if !_within(data, glyph_off, glyph_end, pos, 1) { return 0 }
               def repeat_count = _u8(data, pos)
               pos += 1
               if repeat_count > point_count - flags.len { return 0 }
               mut ri = 0
               while ri < repeat_count {
                  flags = flags.append(flag)
                  ri += 1
               }
            }
         }
         mut xs = []
         mut x = 0
         mut pi = 0
         while pi < point_count {
            def flag = int(flags.get(pi))
            mut delta = 0
            if (flag & 2) != 0 {
               if !_within(data, glyph_off, glyph_end, pos, 1) { return 0 }
               def value = _u8(data, pos)
               pos += 1
               delta = (flag & 16) != 0 ? value : -value
            } elif (flag & 16) == 0 {
               if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
               delta = _i16(data, pos)
               pos += 2
            }
            x += delta
            xs = xs.append(x)
            pi += 1
         }
         mut y = 0
         pi = 0
         while pi < point_count {
            def flag = int(flags.get(pi))
            mut delta = 0
            if (flag & 4) != 0 {
               if !_within(data, glyph_off, glyph_end, pos, 1) { return 0 }
               def value = _u8(data, pos)
               pos += 1
               delta = (flag & 32) != 0 ? value : -value
            } elif (flag & 32) == 0 {
               if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
               delta = _i16(data, pos)
               pos += 2
            }
            y += delta
            points = points.append([float(xs.get(pi)), float(y), (int(flags.get(pi)) & 1) != 0])
            pi += 1
         }
      } else {
         if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
         def instruction_len = _u16(data, pos)
         pos += 2
         if !_within(data, glyph_off, glyph_end, pos, instruction_len) { return 0 }
      }
      result = {"points": points, "ends": ends, "bbox": bbox, "metrics_glyph": gi}
   } else {
      mut pos = glyph_off + 10
      mut points = []
      mut ends = []
      mut more = true
      mut component_count = 0
      mut instructions = false
      mut metrics_glyph = gi
      while more {
         if component_count >= 256 || !_within(data, glyph_off, glyph_end, pos, 4) { return 0 }
         def flags = _u16(data, pos)
         def child_gid = _u16(data, pos + 2)
         pos += 4
         if child_gid >= int(info.get("num_glyphs", 0)) { return 0 }
         def words = (flags & 1) != 0
         def xy_args = (flags & 2) != 0
         mut arg1 = 0
         mut arg2 = 0
         if words {
            if !_within(data, glyph_off, glyph_end, pos, 4) { return 0 }
            if xy_args {
               arg1 = _i16(data, pos)
               arg2 = _i16(data, pos + 2)
            } else {
               arg1 = _u16(data, pos)
               arg2 = _u16(data, pos + 2)
            }
            pos += 4
         } else {
            if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
            arg1 = _u8(data, pos)
            arg2 = _u8(data, pos + 1)
            if xy_args {
               if arg1 >= 128 { arg1 -= 256 }
               if arg2 >= 128 { arg2 -= 256 }
            }
            pos += 2
         }
         def transform_flags = flags & (8 | 64 | 128)
         if transform_flags != 0 && transform_flags != 8 && transform_flags != 64 && transform_flags != 128 { return 0 }
         if (flags & 2048) != 0 && (flags & 4096) != 0 { return 0 }
         mut a = 1.0
         mut b = 0.0
         mut c = 0.0
         mut d = 1.0
         if transform_flags == 8 {
            if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
            a = float(_i16(data, pos)) / 16384.0
            d = a
            pos += 2
         } elif transform_flags == 64 {
            if !_within(data, glyph_off, glyph_end, pos, 4) { return 0 }
            a = float(_i16(data, pos)) / 16384.0
            d = float(_i16(data, pos + 2)) / 16384.0
            pos += 4
         } elif transform_flags == 128 {
            if !_within(data, glyph_off, glyph_end, pos, 8) { return 0 }
            a = float(_i16(data, pos)) / 16384.0
            b = float(_i16(data, pos + 2)) / 16384.0
            c = float(_i16(data, pos + 4)) / 16384.0
            d = float(_i16(data, pos + 6)) / 16384.0
            pos += 8
         }
         def child = _glyph_outline(info, child_gid, depth + 1)
         if !is_dict(child) { return 0 }
         def child_points = child.get("points", [])
         def child_ends = child.get("ends", [])
         if points.len + child_points.len > 65535 { return 0 }
         mut dx = 0.0
         mut dy = 0.0
         if xy_args {
            dx = float(arg1)
            dy = float(arg2)
            if (flags & 2048) != 0 {
               def tx = a * dx + c * dy
               def ty = b * dx + d * dy
               dx = tx
               dy = ty
            }
            if (flags & 4) != 0 {
               dx = floor(dx + 0.5)
               dy = floor(dy + 0.5)
            }
         } else {
            if arg1 < 0 || arg1 >= points.len || arg2 < 0 || arg2 >= child_points.len { return 0 }
            def parent_point = points.get(arg1)
            def child_point = child_points.get(arg2)
            def child_x = a * float(child_point.get(0)) + c * float(child_point.get(1))
            def child_y = b * float(child_point.get(0)) + d * float(child_point.get(1))
            dx = float(parent_point.get(0)) - child_x
            dy = float(parent_point.get(1)) - child_y
         }
         def point_base = points.len
         mut pi = 0
         while pi < child_points.len {
            def p = child_points.get(pi)
            def x = a * float(p.get(0)) + c * float(p.get(1)) + dx
            def y = b * float(p.get(0)) + d * float(p.get(1)) + dy
            points = points.append([x, y, p.get(2, false)])
            pi += 1
         }
         mut ei = 0
         while ei < child_ends.len {
            ends = ends.append(point_base + int(child_ends.get(ei)))
            ei += 1
         }
         if (flags & 512) != 0 { metrics_glyph = child_gid }
         if (flags & 256) != 0 { instructions = true }
         more = (flags & 32) != 0
         component_count += 1
      }
      if component_count == 0 { return 0 }
      if instructions {
         if !_within(data, glyph_off, glyph_end, pos, 2) { return 0 }
         def instruction_len = _u16(data, pos)
         pos += 2
         if !_within(data, glyph_off, glyph_end, pos, instruction_len) { return 0 }
      }
      result = {"points": points, "ends": ends, "bbox": bbox, "metrics_glyph": metrics_glyph}
   }
   if !is_dict(result) { return 0 }
   if depth == 0 { cache[cache_key] = result }
   result
}

;; ---------------------------------------------------------- curve flattening ----

fn _round_26_6(float value) float {
   mut fixed = 0.0
   if value >= 0.0 { fixed = floor(value * 64.0 + 0.5) }
   else { fixed = ceil(value * 64.0 - 0.5) }
   fixed / 64.0
}

fn _scaled_26_6(float value, float scale) float {
   _round_26_6(value * scale)
}

fn _flatten_contour(list contour, float scale) list {
   def count = contour.len
   if count <= 0 { return [] }
   def first = contour.get(0)
   def last = contour.get(count - 1)
   mut start_x = 0.0
   mut start_y = 0.0
   mut index = 0
   mut consumed = 0
   if first.get(2, false) == true {
      start_x = _scaled_26_6(float(first.get(0)), scale)
      start_y = _scaled_26_6(float(first.get(1)), scale)
      index = 1
      consumed = 1
   } elif last.get(2, false) == true {
      start_x = _scaled_26_6(float(last.get(0)), scale)
      start_y = _scaled_26_6(float(last.get(1)), scale)
   } else {
      start_x = _round_26_6((float(last.get(0)) + float(first.get(0))) * 0.5 * scale)
      start_y = _round_26_6((float(last.get(1)) + float(first.get(1))) * 0.5 * scale)
   }
   mut out = [[start_x, start_y]]
   mut current_x = start_x
   mut current_y = start_y
   while consumed < count {
      def p = contour.get(index % count)
      if p.get(2, false) == true {
         current_x = _scaled_26_6(float(p.get(0)), scale)
         current_y = _scaled_26_6(float(p.get(1)), scale)
         out = out.append([current_x, current_y])
         index += 1
         consumed += 1
      } else {
         def q = contour.get((index + 1) % count)
         def control_x = _scaled_26_6(float(p.get(0)), scale)
         def control_y = _scaled_26_6(float(p.get(1)), scale)
         mut end_x = 0.0
         mut end_y = 0.0
         mut advance = 1
         if q.get(2, false) == true {
            end_x = _scaled_26_6(float(q.get(0)), scale)
            end_y = _scaled_26_6(float(q.get(1)), scale)
            advance = 2
         } else {
            end_x = _round_26_6((float(p.get(0)) + float(q.get(0))) * 0.5 * scale)
            end_y = _round_26_6((float(p.get(1)) + float(q.get(1))) * 0.5 * scale)
         }
         def curvature_x = current_x - 2.0 * control_x + end_x
         def curvature_y = current_y - 2.0 * control_y + end_y
         mut steps = int(sqrt((curvature_x * curvature_x + curvature_y * curvature_y) * 2.0) + 0.999)
         if steps < 1 { steps = 1 }
         if steps > 64 { steps = 64 }
         mut si = 1
         while si <= steps {
            def t = float(si) / float(steps)
            def mt = 1.0 - t
            def x = mt * mt * current_x + 2.0 * mt * t * control_x + t * t * end_x
            def y = mt * mt * current_y + 2.0 * mt * t * control_y + t * t * end_y
            out = out.append([x, y])
            si += 1
         }
         current_x = end_x
         current_y = end_y
         index += advance
         consumed += advance
      }
   }
   out = out.append([start_x, start_y])
   out
}

fn _flatten_outline(dict info, int gi, float scale) any {
   def outline = _glyph_outline(info, gi, 0)
   if !is_dict(outline) { return 0 }
   def points = outline.get("points", [])
   def ends = outline.get("ends", [])
   mut polys = []
   mut min_x = 0.0
   mut min_y = 0.0
   mut max_x = 0.0
   mut max_y = 0.0
   mut has_point = false
   mut first = 0
   mut ei = 0
   while ei < ends.len {
      def last = int(ends.get(ei))
      if last < first || last >= points.len { return 0 }
      mut contour = []
      mut pi = first
      while pi <= last {
         contour = contour.append(points.get(pi))
         pi += 1
      }
      def poly = _flatten_contour(contour, scale)
      if poly.len >= 2 {
         for p in poly {
            def x = float(p.get(0))
            def y = float(p.get(1))
            if !has_point {
               min_x, min_y, max_x, max_y = x, y, x, y
               has_point = true
            } else {
               if x < min_x { min_x = x }
               if y < min_y { min_y = y }
               if x > max_x { max_x = x }
               if y > max_y { max_y = y }
            }
         }
         polys = polys.append(poly)
      }
      first = last + 1
      ei += 1
   }
   if first != points.len && points.len > 0 { return 0 }
   def bounds = has_point ? [min_x, min_y, max_x, max_y] : []
   {"polys": polys, "bounds": bounds}
}

fn get_glyph_box(dict info, int gi) any {
   "Returns pixel-space [left, bottom, right, top] bounds for the current face size."
   if !info.get("face", 0) { return 0 }
   def px = _px_val(info)
   if px <= 0 { return 0 }
   def scale = float(px) / float(info.get("units_per_em", 2048))
   def flattened = _flatten_outline(info, gi, scale)
   if !is_dict(flattened) { return 0 }
   def bounds = flattened.get("bounds", [])
   if bounds.len < 4 { return 0 }
   def native = [
      float(floor(float(bounds.get(0)))),
      float(floor(float(bounds.get(1)))),
      float(ceil(float(bounds.get(2)))),
      float(ceil(float(bounds.get(3))))
   ]
   def oi = info.get("oracle", 0)
   if is_dict(oi) {
      def other = oracle.get_glyph_box(oi, gi, px)
      if is_list(other) && other.len >= 4 {
         mut i = 0
         while i < 4 {
            if abs(float(native.get(i)) - float(other.get(i))) > 1.0 {
               _oracle_mismatch(info, "glyph box " + to_str(gi))
               break
            }
            i += 1
         }
      }
   }
   native
}

;; --------------------------------------------------------------- rasterizer ----

fn _empty_bitmap(int xoff, int yoff, bool lcd) dict {
   {
      "data": 0, "width": 0, "height": 0, "xoff": xoff, "yoff": yoff,
      "bpp": 4, "is_color": false, "is_lcd": lcd
   }
}

@inline
fn _rf(int p, int i) f64 { load64_f64(p, i * 8) }

@inline
fn _wf(int p, int i, f64 v) { store64_f64(p, v, i * 8) }

;; Analytic non-zero winding area accumulation for one directed segment in
;; cell coordinates (x scaled by x_factor, y in [0, height]).
;; Each scanline stores area deltas in buf[row * stride + 0..cell_width], so a
;; single left-to-right prefix sum yields exact trapezoidal pixel coverage.
fn _raster_edge(int buf, int stride, int cell_width, int height, f64 ax0, f64 ay0, f64 ax1, f64 ay1) {
   if ay0 == ay1 { return }
   mut f64 x0 = ax0
   mut f64 y0 = ay0
   mut f64 x1 = ax1
   mut f64 y1 = ay1
   mut f64 dir = 1.0
   if y1 < y0 {
      def f64 tx = x0 x0 = x1 x1 = tx
      def f64 ty = y0 y0 = y1 y1 = ty
      dir = -1.0
   }
   def f64 fh = float(height)
   if y1 <= 0.0 || y0 >= fh { return }
   def f64 dx_dy = (x1 - x0) / (y1 - y0)
   if y0 < 0.0 {
      x0 = x0 + (0.0 - y0) * dx_dy
      y0 = 0.0
   }
   if y1 > fh {
      x1 = x1 + (fh - y1) * dx_dy
      y1 = fh
   }
   mut int row = int(floor(y0))
   while y0 < y1 && row < height {
      def f64 row_bot = float(row + 1)
      def f64 y_next = row_bot < y1 ? row_bot : y1
      def f64 x_next = y_next == y1 ? x1 : x0 + (y_next - y0) * dx_dy
      def f64 dy = y_next - y0
      def f64 sdy = dir * dy
      def int rbase = row * stride
      def f64 xl = x0 < x_next ? x0 : x_next
      def f64 xr = x0 < x_next ? x_next : x0
      def int cx0 = int(floor(xl))
      def int cx1 = int(floor(xr))
      if cx0 == cx1 {
         if cx0 < 0 {
            _wf(buf, rbase, _rf(buf, rbase) + sdy)
         } elif cx0 < cell_width {
            def f64 mid = 0.5 * (xl + xr) - float(cx0)
            def f64 d_area = sdy * (1.0 - mid)
            def int idx = rbase + cx0
            _wf(buf, idx, _rf(buf, idx) + d_area)
            _wf(buf, idx + 1, _rf(buf, idx + 1) + (sdy - d_area))
         }
      } else {
         def f64 dy_dx = dy / (xr - xl)
         mut int cx = cx0
         while cx <= cx1 {
            def f64 sx0 = cx == cx0 ? xl : float(cx)
            def f64 sx1 = cx == cx1 ? xr : float(cx + 1)
            def f64 seg_sdy = dir * (sx1 - sx0) * dy_dx
            if cx < 0 {
               _wf(buf, rbase, _rf(buf, rbase) + seg_sdy)
            } elif cx < cell_width {
               def f64 mid = 0.5 * (sx0 + sx1) - float(cx)
               def f64 d_area = seg_sdy * (1.0 - mid)
               def int idx = rbase + cx
               _wf(buf, idx, _rf(buf, idx) + d_area)
               _wf(buf, idx + 1, _rf(buf, idx + 1) + (seg_sdy - d_area))
            }
            cx += 1
         }
      }
      x0 = x_next
      y0 = y_next
      row += 1
   }
}

fn _cov_byte(f64 acc) int {
   mut f64 cov = acc < 0.0 ? -acc : acc
   if cov > 1.0 { cov = 1.0 }
   def int v = int(cov * 255.0 + 0.5)
   v > 255 ? 255 : (v < 0 ? 0 : v)
}

fn _rasterize(dict info, int gi, int px, bool lcd) any {
   if !_set_size(info, px) || gi < 0 || gi >= int(info.get("num_glyphs", 0)) { return 0 }
   def int cache_key = (gi << 12) | (px << 1) | (lcd ? 1 : 0)
   def bcache = info.get("bitmap_cache", 0)
   if is_dict(bcache) {
      def cached = bcache.get(cache_key, 0)
      if is_list(cached) {
         def int cw = int(cached.get(0))
         def int ch = int(cached.get(1))
         def int cx = int(cached.get(2))
         def int cy = int(cached.get(3))
         def res = _empty_bitmap(cx, cy, lcd)
         if cw > 0 && ch > 0 {
            def int bsz = cw * ch * 4
            def copy = malloc(bsz)
            if !copy { return 0 }
            memcpy(copy, cached.get(4), bsz)
            res["data"] = copy
            res["width"] = cw
            res["height"] = ch
         }
         return res
      }
   }
   def scale = float(px) / float(info.get("units_per_em", 2048))
   def flattened = _flatten_outline(info, gi, scale)
   if !is_dict(flattened) { return 0 }
   def bounds = flattened.get("bounds", [])
   if bounds.len < 4 { return _empty_bitmap(0, 0, lcd) }
   mut xoff = int(floor(float(bounds.get(0))))
   def yoff = int(ceil(float(bounds.get(3))))
   mut xend = int(ceil(float(bounds.get(2))))
   def ybottom = int(floor(float(bounds.get(1))))
   if lcd {
      xoff = int(floor(float(bounds.get(0)) - 0.5))
      xend = int(floor(float(bounds.get(2)) - 0.5)) + 2
   }
   def width = xend - xoff
   def height = yoff - ybottom
   if width <= 0 || height <= 0 {
      def empty = _empty_bitmap(xoff, yoff, lcd)
      if is_dict(bcache) { info["bitmap_cache"] = bcache.set(cache_key, [0, 0, xoff, yoff, 0]) }
      return empty
   }
   if width > 4096 || height > 4096 { return 0 }
   def x_factor = lcd ? 3 : 1
   def cell_width_result = checked_mul(width, x_factor)
   if !is_ok(cell_width_result) { return 0 }
   def cell_width = int(unwrap(cell_width_result))
   def int stride = cell_width + 2
   def buf_count_result = checked_mul(stride, height)
   if !is_ok(buf_count_result) { return 0 }
   def int buf_count = int(unwrap(buf_count_result))
   if buf_count <= 0 || buf_count > 16777216 { return 0 }
   def area_buf = f64buf_new(buf_count)
   if !area_buf { return 0 }
   def int ab = int(area_buf)
   mut int zi = 0
   while zi < buf_count { _wf(ab, zi, 0.0) zi += 1 }
   def f64 fxoff = float(xoff)
   def f64 fyoff = float(yoff)
   def f64 fxf = float(x_factor)
   def polys = flattened.get("polys", [])
   for poly in polys {
      def int plen = poly.len
      mut int pi = 0
      while pi < plen {
         def p0 = poly.get(pi)
         def p1 = poly.get((pi + 1) % plen)
         def f64 x0 = (float(p0.get(0)) - fxoff) * fxf
         def f64 y0 = fyoff - float(p0.get(1))
         def f64 x1 = (float(p1.get(0)) - fxoff) * fxf
         def f64 y1 = fyoff - float(p1.get(1))
         if y0 != y1 { _raster_edge(ab, stride, cell_width, height, x0, y0, x1, y1) }
         pi += 1
      }
   }
   def pixels_result = checked_mul(width, height)
   if !is_ok(pixels_result) { return 0 }
   def byte_result = checked_mul(int(unwrap(pixels_result)), 4)
   if !is_ok(byte_result) { return 0 }
   def bitmap_size = int(unwrap(byte_result))
   mut bitmap_cleanup = 0
   defer { if bitmap_cleanup { free(bitmap_cleanup) } }
   def bitmap = malloc(bitmap_size)
   if !bitmap { return 0 }
   bitmap_cleanup = bitmap
   mut int y = 0
   while y < height {
      def int rbase = y * stride
      mut f64 acc = 0.0
      mut int x = 0
      if lcd {
         while x < width {
            def int c0 = rbase + x * 3
            acc = acc + _rf(ab, c0)
            def int red = _cov_byte(acc)
            acc = acc + _rf(ab, c0 + 1)
            def int green = _cov_byte(acc)
            acc = acc + _rf(ab, c0 + 2)
            def int blue = _cov_byte(acc)
            def int alpha = (red + green + blue + 1) / 3
            store32(bitmap, red | (green << 8) | (blue << 16) | (alpha << 24), (y * width + x) * 4)
            x += 1
         }
      } else {
         while x < width {
            acc = acc + _rf(ab, rbase + x)
            def int v = _cov_byte(acc)
            store32(bitmap, v | (v << 8) | (v << 16) | (v << 24), (y * width + x) * 4)
            x += 1
         }
      }
      y += 1
   }
   if is_dict(bcache) && bitmap_size <= 65536 {
      def cached_bytes = bytes(bitmap_size)
      if cached_bytes {
         memcpy(cached_bytes, bitmap, bitmap_size)
         info["bitmap_cache"] = bcache.set(cache_key, [width, height, xoff, yoff, cached_bytes])
      }
   }
   def result = _empty_bitmap(xoff, yoff, lcd)
   result["data"] = bitmap
   result["width"] = width
   result["height"] = height
   bitmap_cleanup = 0
   result
}

fn _coverage_abs_diff(int a, int b) int {
   mut int difference = a - b
   if difference < 0 { difference = 0 - difference }
   difference
}

fn _oracle_compare_lcd(dict native, dict other) str {
   def native_width = int(native.get("width", 0))
   def native_height = int(native.get("height", 0))
   def native_left = int(native.get("xoff", 0))
   def native_top = int(native.get("yoff", 0))
   def other_width = int(other.get("width", 0))
   def other_height = int(other.get("height", 0))
   def other_left = int(other.get("xoff", 0))
   def other_top = int(other.get("yoff", 0))
   def native_right = native_left + native_width
   def other_right = other_left + other_width
   if native_height != other_height || native_top != other_top ||
      abs(native_left - other_left) > 1 || abs(native_right - other_right) > 1 {
      return "LCD bitmap bounds native " + to_str(native_width) + "x" + to_str(native_height) +
         "@" + to_str(native_left) + "," + to_str(native_top) +
         " oracle " + to_str(other_width) + "x" + to_str(other_height) +
         "@" + to_str(other_left) + "," + to_str(other_top)
   }
   if native_width <= 0 || native_height <= 0 || other_width <= 0 || other_height <= 0 {
      if native_width != other_width || native_height != other_height { return "LCD empty bitmap dimensions differ" }
      return ""
   }
   def native_data = native.get("data", 0)
   def other_data = other.get("data", 0)
   if !native_data || !other_data { return "LCD empty bitmap storage" }
   def overlap_left = max(native_left, other_left)
   def overlap_right = min(native_right, other_right)
   if overlap_right <= overlap_left { return "LCD bitmap bounds have no overlapping columns" }
   mut int max_diff = 0
   mut str max_at = ""
   mut str max_channel = "R"
   mut y = 0
   while y < native_height {
      mut x = overlap_left
      while x < overlap_right {
         def native_at = (y * native_width + x - native_left) * 4
         def other_at = (y * other_width + x - other_left) * 4
         def red = _coverage_abs_diff(load8(native_data, native_at) & 255, load8(other_data, other_at) & 255)
         def green = _coverage_abs_diff(load8(native_data, native_at + 1) & 255, load8(other_data, other_at + 1) & 255)
         def blue = _coverage_abs_diff(load8(native_data, native_at + 2) & 255, load8(other_data, other_at + 2) & 255)
         if red > max_diff { max_diff = red max_at = to_str(x) + "," + to_str(y) max_channel = "R" }
         if green > max_diff { max_diff = green max_at = to_str(x) + "," + to_str(y) max_channel = "G" }
         if blue > max_diff { max_diff = blue max_at = to_str(x) + "," + to_str(y) max_channel = "B" }
         x += 1
      }
      ;; Any one-pixel LCD filter pad outside the shared bitmap area must be
      ;; transparent enough to be indistinguishable from the missing sample.
      x = native_left
      while x < native_right {
         if x < overlap_left || x >= overlap_right {
            def at = (y * native_width + x - native_left) * 4
            def red = load8(native_data, at) & 255
            def green = load8(native_data, at + 1) & 255
            def blue = load8(native_data, at + 2) & 255
            if red > max_diff { max_diff = red max_at = to_str(x) + "," + to_str(y) max_channel = "R" }
            if green > max_diff { max_diff = green max_at = to_str(x) + "," + to_str(y) max_channel = "G" }
            if blue > max_diff { max_diff = blue max_at = to_str(x) + "," + to_str(y) max_channel = "B" }
         }
         x += 1
      }
      x = other_left
      while x < other_right {
         if x < overlap_left || x >= overlap_right {
            def at = (y * other_width + x - other_left) * 4
            def red = load8(other_data, at) & 255
            def green = load8(other_data, at + 1) & 255
            def blue = load8(other_data, at + 2) & 255
            if red > max_diff { max_diff = red max_at = to_str(x) + "," + to_str(y) max_channel = "R" }
            if green > max_diff { max_diff = green max_at = to_str(x) + "," + to_str(y) max_channel = "G" }
            if blue > max_diff { max_diff = blue max_at = to_str(x) + "," + to_str(y) max_channel = "B" }
         }
         x += 1
      }
      y += 1
   }
   if max_diff > 112 {
      return "LCD coverage difference " + to_str(max_diff) + "/255 at " + max_at +
         " channel " + max_channel + " exceeds tolerance 112/255"
   }
   ""
}

fn _oracle_compare_bitmap(dict info, any native, any other, bool lcd) any {
   if !is_dict(other) {
      _oracle_mismatch(info, "oracle rasterization failed")
      return 0
   }
   def other_data = other.get("data", 0)
   mut mismatch = ""
   if !is_dict(native) {
      mismatch = "native rasterization failed"
   } elif lcd {
      mismatch = _oracle_compare_lcd(native, other)
   } elif int(native.get("width", 0)) != int(other.get("width", 0)) ||
      int(native.get("height", 0)) != int(other.get("height", 0)) ||
      int(native.get("xoff", 0)) != int(other.get("xoff", 0)) ||
      int(native.get("yoff", 0)) != int(other.get("yoff", 0)) {
      mismatch = "bitmap bounds native " + to_str(native.get("width", 0)) + "x" + to_str(native.get("height", 0)) +
         "@" + to_str(native.get("xoff", 0)) + "," + to_str(native.get("yoff", 0)) +
         " oracle " + to_str(other.get("width", 0)) + "x" + to_str(other.get("height", 0)) +
         "@" + to_str(other.get("xoff", 0)) + "," + to_str(other.get("yoff", 0))
   } else {
      def native_data = native.get("data", 0)
      def width = int(native.get("width", 0))
      def height = int(native.get("height", 0))
      if native_data && other_data && width > 0 && height > 0 {
         mut int max_diff = 0
         mut int max_index = -1
         mut i = 0
         while i < width * height {
            def at = i * 4
            def int da = _coverage_abs_diff(load8(native_data, at + 3) & 255, load8(other_data, at + 3) & 255)
            if da > max_diff {
               max_diff = da
               max_index = i
            }
            i += 1
         }
         def tolerance = 64
         if max_diff > tolerance {
            mismatch = "coverage sample difference " + to_str(max_diff) + "/255 at pixel " + to_str(max_index) +
               " exceeds tolerance " + to_str(tolerance) + "/255"
         }
      } elif (native_data != 0) != (other_data != 0) {
         mismatch = "empty bitmap storage"
      }
   }
   if mismatch.len > 0 { _oracle_mismatch(info, mismatch) }
   if other_data { free(other_data) }
   0
}

fn _get_glyph_bitmap(dict info, any scale_x, any scale_y, int gi, bool lcd) any {
   "Rasterizes a TrueType glyph to caller-owned RGBA storage with grayscale or independent RGB coverage."
   if !info.get("face", 0) { return 0 }
   mut px = int(float(scale_y) * float(int(info.get("ascender", 0)) - int(info.get("descender", 0))) + 0.5)
   if px < 1 { px = 1 }
   if px > 1024 { px = 1024 }
   def native = _rasterize(info, gi, px, lcd)
   def oi = info.get("oracle", 0)
   if is_dict(oi) {
      mut any other = 0
      if lcd { other = oracle.get_glyph_bitmap_lcd(oi, scale_x, scale_y, gi) }
      else { other = oracle.get_glyph_bitmap(oi, scale_x, scale_y, gi) }
      _oracle_compare_bitmap(info, native, other, lcd)
   }
   native
}

fn get_glyph_bitmap(dict info, any scale_x, any scale_y, int gi) any {
   "Rasterizes a glyph to 8-bit grayscale coverage stored in caller-owned RGBA pixels."
   _get_glyph_bitmap(info, scale_x, scale_y, gi, false)
}

fn get_glyph_bitmap_lcd(dict info, any scale_x, any scale_y, int gi) any {
   "Rasterizes three independent horizontal coverage samples per pixel; alpha is their average."
   _get_glyph_bitmap(info, scale_x, scale_y, gi, true)
}
