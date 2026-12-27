;; Keywords: image jpeg jpg parse
;; JPEG Image Loader and Encoder for Nytrix
;; Reference:
;; - https://jpeg.org/jpeg/index.html
;; - https://en.wikipedia.org/wiki/JPEG
;; - https://www.w3.org/Graphics/JPEG/itu-t81.pdf
;; - https://www.youtube.com/playlist?list=PLzH6n4zXuckoAod3z31QEST1ZaizBuNHh
;; References:
;; - core.math.parse.img
;; - core.math.parse
module core.math.parse.img.jpeg(encode, decode, decode_bounded)
use core
use core.dict
use core.math
use core.os (file_read)
use core.os.atomic as atom
use core.math.bin as pbin
use core.str as str
use core.common as common

def _QY = [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
def _QC = [17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99]
def _DCL = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
def _DCC = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0]
def _VDC = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
def _ACL = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125]
def _VAL = [1, 2, 3, 0, 4, 17, 5, 18, 33, 49, 65, 6, 19, 81, 97, 7, 34, 113, 20, 50, 129, 145, 161, 8, 35, 66, 177, 193, 21, 82, 209, 240, 36, 51, 98, 114, 130, 9, 10, 22, 23, 24, 25, 26, 37, 38, 39, 40, 41, 42, 52, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 131, 132, 133, 134, 135, 136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250]
def _ACC = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119]
def _VAC = [0, 1, 2, 3, 17, 4, 5, 33, 49, 6, 18, 65, 81, 7, 97, 113, 19, 34, 50, 129, 8, 20, 66, 145, 161, 177, 193, 9, 35, 51, 82, 240, 21, 98, 114, 209, 10, 22, 36, 52, 225, 37, 241, 23, 24, 25, 26, 38, 39, 40, 41, 42, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 130, 131, 132, 133, 134, 135, 136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 226, 227, 228, 229, 230, 231, 232, 233, 234, 242, 243, 244, 245, 246, 247, 248, 249, 250]
def _ZZ = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63]
use core.os.ffi as ffi

;; ---------------------------------------------------------------------------
;; Native decoder.
;;
;; The decoder reproduces libjpeg-turbo's default decompression bit for bit:
;; ISLOW integer IDCT (jidctint.c) with the post-IDCT range-limit table,
;; "fancy" triangle upsampling (jdsample.c) with edge-row replication
;; (jdmainct.c), and the fixed-point YCbCr->RGB tables (jdcolor.c).  Baseline
;; and progressive Huffman scans, restart intervals, grayscale, JFIF/Adobe/RGB
;; component guesses (jdapimin.c) and arithmetic-coded sequential and
;; progressive frames (jdarith.c) are supported, as are Adobe CMYK/YCCK frames
;; (converted to RGBA through the inverted-CMYK product).
;;
;; libjpeg-turbo is never required.  Set NYTRIX_C_LIB=turbojpeg (or `all`)
;; to decode through the system library instead, for A/B comparisons.
;; ---------------------------------------------------------------------------
;; Huffman table layout (i32 cells): [0,512) 9-bit lookahead (len << 8 | sym,
;; 0 = miss), [512,530) maxcode + 1 per length, [530,548) valoffset + 65536,
;; [548,804) huffval.
def _JD_HT_CELLS = 804
def _JD_LOOK = 9
mut ptr _jd_data = 0
mut int _jd_len = 0
mut int _jd_pos = 0
mut int _jd_bits = 0
mut int _jd_cnt = 0
mut bool _jd_marker = false
mut ptr _jd_nat = 0
mut _jd_turbo_lib = 0
mut _jd_turbo_checked = false
mut _jd_fn_init = 0
mut _jd_fn_header = 0
mut _jd_fn_decompress = 0
mut _jd_fn_destroy = 0

fn _raw_ptr(any p) any {
   if !p { return 0 }
   if is_int(p) { return to_int(p) }
   p
}

fn _jd_c_lib(str name) bool {
   "True when NYTRIX_C_LIB requests the C library `name` (or `all`)."
   def raw = __env_get("NYTRIX_C_LIB")
   if is_nil(raw) { return false }
   def v = str.lower(raw)
   v == "1" || v == "all" || v.contains(name)
}

fn _jd_load_turbo() bool {
   if _jd_turbo_checked { return !!_jd_turbo_lib }
   _jd_turbo_checked = true
   mut lib = 0
   if comptime { __os_name() == "linux" } {
      lib = ffi.dlopen_checked("libturbojpeg.so.0", "tjInitDecompress", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libturbojpeg.so", "tjInitDecompress", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   } elif comptime { __os_name() == "macos" } {
      lib = ffi.dlopen_checked("libturbojpeg.dylib", "tjInitDecompress", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libturbojpeg.0.dylib", "tjInitDecompress", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   } else {
      lib = ffi.dlopen_checked("turbojpeg.dll", "tjInitDecompress", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libturbojpeg.dll", "tjInitDecompress", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   }
   if !lib { return false }
   _jd_fn_init = ffi.dlsym(lib, "tjInitDecompress")
   _jd_fn_header = ffi.dlsym(lib, "tjDecompressHeader3")
   _jd_fn_decompress = ffi.dlsym(lib, "tjDecompress2")
   _jd_fn_destroy = ffi.dlsym(lib, "tjDestroy")
   if !_jd_fn_init || !_jd_fn_header || !_jd_fn_decompress || !_jd_fn_destroy { return false }
   _jd_turbo_lib = lib
   true
}

fn _jpeg_decode_turbo(any data, int max_pixels) any {
   "Decodes through the system libjpeg-turbo(NYTRIX_C_LIB route only)."
   if !_jd_load_turbo() { return 0 }
   def handle = ffi.any0(_jd_fn_init)
   if !handle { return 0 }
   def hdr = zalloc(16)
   if !hdr {
      ffi.any1(_jd_fn_destroy, handle)
      return 0
   }
   def hdr_res = ffi.any7(_jd_fn_header, handle, _raw_ptr(data), data.len, hdr, hdr + 4, hdr + 8, hdr + 12)
   def w, h = load32(hdr, 0), load32(hdr, 4)
   free(hdr)
   if (int(hdr_res) & 4294967295) != 0 || w <= 0 || h <= 0 || w > 32768 || h > 32768 || w * h > max_pixels {
      ffi.any1(_jd_fn_destroy, handle)
      return 0
   }
   def pix_len = w * h * 4
   def pix_raw = malloc(pix_len + 32)
   if !pix_raw {
      ffi.any1(_jd_fn_destroy, handle)
      return 0
   }
   def dec_res = ffi.any9(_jd_fn_decompress, handle, _raw_ptr(data), data.len, pix_raw, w, 0, h, 7, 0)
   ffi.any1(_jd_fn_destroy, handle)
   if (int(dec_res) & 4294967295) != 0 {
      free(pix_raw)
      return 0
   }
   _jd_result(init_str(pix_raw, pix_len), w, h)
}

fn _jd_result(any pix, int w, int h) dict {
   mut rd = dict(8)
   rd["data"] = pix
   rd["width"] = w
   rd["height"] = h
   rd["channels"] = 4
   rd
}

fn _jd_u16(int off) int { (load8(_jd_data, off) << 8) | load8(_jd_data, off + 1) }

;; ---- entropy bit reader (jdhuff.c semantics: stuffed 0xFF00, zero fill
;; after a marker or the end of the data) ----
fn _jd_fill() {
   while _jd_cnt <= 48 {
      mut int b = 0
      if !_jd_marker && _jd_pos < _jd_len {
         b = load8(_jd_data, _jd_pos)
         if b == 255 {
            def int nb = _jd_pos + 1 < _jd_len ? load8(_jd_data, _jd_pos + 1) : 217
            if nb == 0 {
               _jd_pos += 2
            } else {
               _jd_marker = true
               b = 0
            }
         } else {
            _jd_pos += 1
         }
      }
      _jd_bits = (_jd_bits << 8) | b
      _jd_cnt += 8
   }
}

fn _jd_skip(int n) {
   _jd_cnt -= n
   _jd_bits = _jd_bits & ((1 << _jd_cnt) - 1)
}

fn _jd_get(int n) int {
   if n == 0 { return 0 }
   if _jd_cnt < n { _jd_fill() }
   def v = (_jd_bits >> (_jd_cnt - n)) & ((1 << n) - 1)
   _jd_cnt -= n
   _jd_bits = _jd_bits & ((1 << _jd_cnt) - 1)
   v
}

fn _jd_extend(int v, int s) int {
   if s == 0 { return 0 }
   if v < (1 << (s - 1)) { return v - (1 << s) + 1 }
   v
}

fn _jd_reset_bits() {
   _jd_bits = 0
   _jd_cnt = 0
}

fn _jd_huff(ptr t) int {
   if _jd_cnt < 16 { _jd_fill() }
   def look = (_jd_bits >> (_jd_cnt - 9)) & 511
   def int e = load32(t, look * 4)
   if e != 0 {
      _jd_cnt -= (e >> 8)
      _jd_bits = _jd_bits & ((1 << _jd_cnt) - 1)
      return e & 255
   }
   mut l = 10
   mut code = (_jd_bits >> (_jd_cnt - 10)) & 1023
   while l <= 16 && code >= load32(t, (512 + l) * 4) {
      l += 1
      if l <= 16 { code = (_jd_bits >> (_jd_cnt - l)) & ((1 << l) - 1) }
   }
   if l > 16 {
      ;; Corrupt data: libjpeg warns and returns symbol 0.
      return 0
   }
   _jd_skip(l)
   load32(t, (548 + ((code + load32(t, (530 + l) * 4) - 65536) & 255)) * 4)
}

fn _jd_build_huff(int counts_off, int vals_off, int total) any {
   "Builds the derived decoding table(jpeg_make_d_derived_tbl) straight from
   the DHT segment: 16 code-length counts, then `total` symbol bytes."
   def ptr t = zalloc(_JD_HT_CELLS * 4)
   if !t { return 0 }
   mut int code = 0
   mut int p = 0
   mut int l = 1
   while l <= 16 {
      def int n = load8(_jd_data, counts_off + l - 1)
      if n > 0 {
         store32(t, p - code + 65536, (530 + l) * 4)
         mut int i = 0
         while i < n {
            if l <= _JD_LOOK {
               def int sym = load8(_jd_data, vals_off + p + i)
               def int shift = _JD_LOOK - l
               mut int fill = (code + i) << shift
               def int end = fill + (1 << shift)
               while fill < end {
                  store32(t, (l << 8) | sym, fill * 4)
                  fill += 1
               }
            }
            i += 1
         }
         code += n
         p += n
         store32(t, code, (512 + l) * 4)
      } else {
         store32(t, 0, (512 + l) * 4)
      }
      code = code << 1
      l += 1
   }
   store32(t, 0, (512 + 17) * 4)
   mut int i = 0
   while i < total && i < 256 {
      store32(t, load8(_jd_data, vals_off + i), (548 + i) * 4)
      i += 1
   }
   t
}

;; ---- coefficient storage: i16 per coefficient, natural order ----
fn _jd_coef(ptr buf, int idx) int {
   def int v = load16(buf, idx * 2)
   v >= 32768 ? v - 65536 : v
}

fn _jd_set_coef(ptr buf, int idx, int v) any { store16(buf, v & 65535, idx * 2) }

;; ---- IDCT (jidctint.c, CONST_BITS 13, PASS1_BITS 2) ----
fn _jd_clamp_idct(int v) int {
   def t = v & 1023
   if t < 128 { return t + 128 }
   if t < 512 { return 255 }
   if t < 896 { return 0 }
   t - 896
}

fn _jd_idct_block(ptr coef, int cbase, ptr qt, ptr ws, ptr out, int obase, int stride) any {
   mut c = 0
   while c < 8 {
      def c1 = _jd_coef(coef, cbase + 8 + c)
      def c2 = _jd_coef(coef, cbase + 16 + c)
      def c3 = _jd_coef(coef, cbase + 24 + c)
      def c4 = _jd_coef(coef, cbase + 32 + c)
      def c5 = _jd_coef(coef, cbase + 40 + c)
      def c6 = _jd_coef(coef, cbase + 48 + c)
      def c7 = _jd_coef(coef, cbase + 56 + c)
      if c1 == 0 && c2 == 0 && c3 == 0 && c4 == 0 && c5 == 0 && c6 == 0 && c7 == 0 {
         def dc = (_jd_coef(coef, cbase + c) * load32(qt, c * 4)) << 2
         mut r = 0
         while r < 8 {
            store64_i(ws, dc, (r * 8 + c) * 8)
            r += 1
         }
      } else {
         mut z2 = c2 * load32(qt, (16 + c) * 4)
         mut z3 = c6 * load32(qt, (48 + c) * 4)
         mut z1 = (z2 + z3) * 4433
         mut tmp2 = z1 + z3 * -15137
         mut tmp3 = z1 + z2 * 6270
         z2 = _jd_coef(coef, cbase + c) * load32(qt, c * 4)
         z3 = c4 * load32(qt, (32 + c) * 4)
         mut tmp0 = (z2 + z3) << 13
         mut tmp1 = (z2 - z3) << 13
         def tmp10 = tmp0 + tmp3
         def tmp13 = tmp0 - tmp3
         def tmp11 = tmp1 + tmp2
         def tmp12 = tmp1 - tmp2
         tmp0 = c7 * load32(qt, (56 + c) * 4)
         tmp1 = c5 * load32(qt, (40 + c) * 4)
         tmp2 = c3 * load32(qt, (24 + c) * 4)
         tmp3 = c1 * load32(qt, (8 + c) * 4)
         z1 = tmp0 + tmp3
         z2 = tmp1 + tmp2
         z3 = tmp0 + tmp2
         mut z4 = tmp1 + tmp3
         def z5 = (z3 + z4) * 9633
         tmp0 = tmp0 * 2446
         tmp1 = tmp1 * 16819
         tmp2 = tmp2 * 25172
         tmp3 = tmp3 * 12299
         z1 = z1 * -7373
         z2 = z2 * -20995
         z3 = z3 * -16069 + z5
         z4 = z4 * -3196 + z5
         tmp0 += z1 + z3
         tmp1 += z2 + z4
         tmp2 += z2 + z3
         tmp3 += z1 + z4
         store64_i(ws, (tmp10 + tmp3 + 1024) >> 11, c * 8)
         store64_i(ws, (tmp10 - tmp3 + 1024) >> 11, (56 + c) * 8)
         store64_i(ws, (tmp11 + tmp2 + 1024) >> 11, (8 + c) * 8)
         store64_i(ws, (tmp11 - tmp2 + 1024) >> 11, (48 + c) * 8)
         store64_i(ws, (tmp12 + tmp1 + 1024) >> 11, (16 + c) * 8)
         store64_i(ws, (tmp12 - tmp1 + 1024) >> 11, (40 + c) * 8)
         store64_i(ws, (tmp13 + tmp0 + 1024) >> 11, (24 + c) * 8)
         store64_i(ws, (tmp13 - tmp0 + 1024) >> 11, (32 + c) * 8)
      }
      c += 1
   }
   mut r = 0
   while r < 8 {
      def rb = r * 64
      def w0 = load64_i(ws, rb)
      def w1 = load64_i(ws, rb + 8)
      def w2 = load64_i(ws, rb + 16)
      def w3 = load64_i(ws, rb + 24)
      def w4 = load64_i(ws, rb + 32)
      def w5 = load64_i(ws, rb + 40)
      def w6 = load64_i(ws, rb + 48)
      def w7 = load64_i(ws, rb + 56)
      def o = obase + r * stride
      if w1 == 0 && w2 == 0 && w3 == 0 && w4 == 0 && w5 == 0 && w6 == 0 && w7 == 0 {
         def dv = _jd_clamp_idct((w0 + 16) >> 5)
         def d4 = dv | (dv << 8) | (dv << 16) | (dv << 24)
         store32(out, d4, o)
         store32(out, d4, o + 4)
      } else {
         mut z1 = (w2 + w6) * 4433
         def tmp2 = z1 + w6 * -15137
         def tmp3 = z1 + w2 * 6270
         def tmp0 = (w0 + w4) << 13
         def tmp1 = (w0 - w4) << 13
         def tmp10 = tmp0 + tmp3
         def tmp13 = tmp0 - tmp3
         def tmp11 = tmp1 + tmp2
         def tmp12 = tmp1 - tmp2
         mut o0 = w7
         mut o1 = w5
         mut o2 = w3
         mut o3 = w1
         z1 = o0 + o3
         mut z2 = o1 + o2
         mut z3 = o0 + o2
         mut z4 = o1 + o3
         def z5 = (z3 + z4) * 9633
         o0 = o0 * 2446
         o1 = o1 * 16819
         o2 = o2 * 25172
         o3 = o3 * 12299
         z1 = z1 * -7373
         z2 = z2 * -20995
         z3 = z3 * -16069 + z5
         z4 = z4 * -3196 + z5
         o0 += z1 + z3
         o1 += z2 + z4
         o2 += z2 + z3
         o3 += z1 + z4
         def half = 131072
         store8(out, _jd_clamp_idct((tmp10 + o3 + half) >> 18), o)
         store8(out, _jd_clamp_idct((tmp11 + o2 + half) >> 18), o + 1)
         store8(out, _jd_clamp_idct((tmp12 + o1 + half) >> 18), o + 2)
         store8(out, _jd_clamp_idct((tmp13 + o0 + half) >> 18), o + 3)
         store8(out, _jd_clamp_idct((tmp13 - o0 + half) >> 18), o + 4)
         store8(out, _jd_clamp_idct((tmp12 - o1 + half) >> 18), o + 5)
         store8(out, _jd_clamp_idct((tmp11 - o2 + half) >> 18), o + 6)
         store8(out, _jd_clamp_idct((tmp10 - o3 + half) >> 18), o + 7)
      }
      r += 1
   }
   0
}

;; ---- frame model ----
;; Components live in a raw i64 table (16 fields each, up to 4 components)
;; and Huffman/quantization tables in raw pointer slots: numeric data kept in
;; Ny lists went through the native backend's raw/tagged element guess.
;; Fields: id, h, v, tq, coef_buf, bw (padded blocks per row), bh (padded
;; block rows), dc_pred, td, ta, wib, hib, plane, dsw, dsh.
mut ptr _jd_comp = 0
mut int _jd_nc = 0
mut ptr _jd_qt = 0
mut ptr _jd_dc = 0
mut ptr _jd_ac = 0
mut ptr _jd_scan = 0
mut int _jd_ns = 0

fn _cg(int c, int f) int { load64_i(_jd_comp, (c * 16 + f) * 8) }

fn _cs(int c, int f, int v) any { store64_i(_jd_comp, v, (c * 16 + f) * 8) }

fn _tab(ptr t, int i) int { load64_i(t, i * 8) }
def _C_ID = 0
def _C_H = 1
def _C_V = 2
def _C_TQ = 3
def _C_COEF = 4
def _C_BW = 5
def _C_BH = 6
def _C_DC = 7
def _C_TD = 8
def _C_TA = 9
def _C_WIB = 10
def _C_HIB = 11
def _C_PLANE = 12
def _C_DSW = 13
def _C_DSH = 14

fn _jd_ceil_div(int a, int b) int { (a + b - 1) / b }

fn _jd_free_frame() any {
   mut int c = 0
   while c < _jd_nc {
      if _cg(c, _C_COEF) { free(_cg(c, _C_COEF)) }
      if _cg(c, _C_PLANE) { free(_cg(c, _C_PLANE)) }
      _cs(c, _C_COEF, 0)
      _cs(c, _C_PLANE, 0)
      c += 1
   }
   mut int i = 0
   while i < 4 {
      if _tab(_jd_qt, i) { free(_tab(_jd_qt, i)) }
      if _tab(_jd_dc, i) { free(_tab(_jd_dc, i)) }
      if _tab(_jd_ac, i) { free(_tab(_jd_ac, i)) }
      store64_i(_jd_qt, 0, i * 8)
      store64_i(_jd_dc, 0, i * 8)
      store64_i(_jd_ac, 0, i * 8)
      i += 1
   }
   _jd_nc = 0
   0
}

mut bool _jd_run_bad = false
mut int _jd_rst_n = 0

fn _jd_restart() bool {
   "Consumes the RSTn marker that ends a restart interval; a missing or out-of-sequence marker fails the scan."
   _jd_reset_bits()
   _jd_marker = false
   while _jd_pos + 1 < _jd_len && load8(_jd_data, _jd_pos) == 255 {
      def int m = load8(_jd_data, _jd_pos + 1)
      if m == 255 {
         _jd_pos += 1
      } elif m >= 208 && m <= 215 {
         if m != 208 + _jd_rst_n { _jd_run_bad = true }
         _jd_rst_n = (_jd_rst_n + 1) & 7
         _jd_pos += 2
         return true
      } else {
         _jd_run_bad = true
         return true
      }
   }
   _jd_run_bad = true
   true
}

fn _jd_decode_block_baseline(int c, int bi, ptr dct, ptr act) any {
   def ptr coef = _cg(c, _C_COEF)
   def base = bi * 64
   def s = _jd_huff(dct)
   def pred = _cg(c, _C_DC) + _jd_extend(_jd_get(s), s)
   _cs(c, _C_DC, pred)
   _jd_set_coef(coef, base, pred)
   mut k = 1
   while k < 64 {
      def rs = _jd_huff(act)
      def r = rs >> 4
      def sz = rs & 15
      if sz != 0 {
         k += r
         if k > 63 {
            _jd_run_bad = true
            break
         }
         def v = _jd_extend(_jd_get(sz), sz)
         _jd_set_coef(coef, base + load8(_jd_nat, k), v)
         k += 1
      } else {
         if r != 15 { break }
         k += 16
      }
   }
   0
}

fn _jd_decode_dc_prog(int c, int bi, ptr dct, int ah, int al) any {
   def ptr coef = _cg(c, _C_COEF)
   def base = bi * 64
   if ah == 0 {
      def s = _jd_huff(dct)
      def pred = _cg(c, _C_DC) + _jd_extend(_jd_get(s), s)
      _cs(c, _C_DC, pred)
      _jd_set_coef(coef, base, pred << al)
   } else {
      if _jd_get(1) {
         _jd_set_coef(coef, base, _jd_coef(coef, base) | (1 << al))
      }
   }
   0
}

mut int _jd_eobrun = 0

fn _jd_decode_ac_first(int c, int bi, ptr act, int ss, int se, int al) any {
   if _jd_eobrun > 0 {
      _jd_eobrun -= 1
      return 0
   }
   def ptr coef = _cg(c, _C_COEF)
   def base = bi * 64
   mut k = ss
   while k <= se {
      def rs = _jd_huff(act)
      def r = rs >> 4
      def s = rs & 15
      if s != 0 {
         k += r
         def v = _jd_extend(_jd_get(s), s)
         _jd_set_coef(coef, base + load8(_jd_nat, k), v << al)
      } else {
         if r == 15 {
            k += 15
         } else {
            _jd_eobrun = 1 << r
            if r != 0 { _jd_eobrun += _jd_get(r) }
            _jd_eobrun -= 1
            break
         }
      }
      k += 1
   }
   0
}

fn _jd_refine_coef(ptr coef, int idx, int p1, int m1) any {
   def cur = _jd_coef(coef, idx)
   if _jd_get(1) {
      if (cur & p1) == 0 {
         if cur >= 0 { _jd_set_coef(coef, idx, cur + p1) } else { _jd_set_coef(coef, idx, cur + m1) }
      }
   }
   0
}

fn _jd_decode_ac_refine(int c, int bi, ptr act, int ss, int se, int al) any {
   def ptr coef = _cg(c, _C_COEF)
   def base = bi * 64
   def p1 = 1 << al
   def m1 = -1 << al
   mut k = ss
   if _jd_eobrun == 0 {
      while k <= se {
         def rs = _jd_huff(act)
         mut r = rs >> 4
         mut s = rs & 15
         mut stop = false
         if s != 0 {
            if _jd_get(1) { s = p1 } else { s = m1 }
         } else {
            if r != 15 {
               _jd_eobrun = 1 << r
               if r != 0 { _jd_eobrun += _jd_get(r) }
               stop = true
            }
         }
         if stop { break }
         mut go = true
         while go && k <= se {
            def idx = base + load8(_jd_nat, k)
            if _jd_coef(coef, idx) != 0 {
               _jd_refine_coef(coef, idx, p1, m1)
               k += 1
            } else {
               r -= 1
               if r < 0 { go = false } else { k += 1 }
            }
         }
         if s != 0 { _jd_set_coef(coef, base + load8(_jd_nat, k), s) }
         k += 1
      }
   }
   if _jd_eobrun > 0 {
      while k <= se {
         def idx = base + load8(_jd_nat, k)
         if _jd_coef(coef, idx) != 0 { _jd_refine_coef(coef, idx, p1, m1) }
         k += 1
      }
      _jd_eobrun -= 1
   }
   0
}

fn _jd_decode_scan(int ss, int se, int ah, int al, bool progressive, int restart, int mcux, int mcuy, ptr stop) bool {
   _jd_run_bad = false
   _jd_rst_n = 0
   _jd_reset_bits()
   _jd_marker = false
   _jd_eobrun = 0
   mut int c0 = 0
   while c0 < _jd_nc {
      _cs(c0, _C_DC, 0)
      c0 += 1
   }
   mut int mcu_count = 0
   if _jd_ns == 1 {
      def int c = _tab(_jd_scan, 0)
      def int wib = _cg(c, _C_WIB)
      def int hib = _cg(c, _C_HIB)
      def int bw = _cg(c, _C_BW)
      def ptr dct = _tab(_jd_dc, _cg(c, _C_TD))
      def ptr act = _tab(_jd_ac, _cg(c, _C_TA))
      if (!progressive || ss == 0) && ah == 0 && !dct { return false }
      if (!progressive || ss != 0) && !act { return false }
      mut int by = 0
      while by < hib {
         if stop && atom.atomic_load(stop) != 0 { return false }
         mut int bx = 0
         while bx < wib {
            if restart > 0 && mcu_count > 0 && mcu_count % restart == 0 {
               _jd_restart()
               _jd_eobrun = 0
               _cs(c, _C_DC, 0)
            }
            def int bi = by * bw + bx
            if !progressive {
               _jd_decode_block_baseline(c, bi, dct, act)
            } elif ss == 0 {
               _jd_decode_dc_prog(c, bi, dct, ah, al)
            } elif ah == 0 {
               _jd_decode_ac_first(c, bi, act, ss, se, al)
            } else {
               _jd_decode_ac_refine(c, bi, act, ss, se, al)
            }
            mcu_count += 1
            bx += 1
         }
         by += 1
      }
      return !_jd_run_bad
   }
   mut int k0 = 0
   while k0 < _jd_ns {
      def int c = _tab(_jd_scan, k0)
      if !(progressive && ah != 0) && !_tab(_jd_dc, _cg(c, _C_TD)) { return false }
      if !progressive && !_tab(_jd_ac, _cg(c, _C_TA)) { return false }
      k0 += 1
   }
   mut int my = 0
   while my < mcuy {
      if stop && atom.atomic_load(stop) != 0 { return false }
      mut int mx = 0
      while mx < mcux {
         if restart > 0 && mcu_count > 0 && mcu_count % restart == 0 {
            _jd_restart()
            mut int c1 = 0
            while c1 < _jd_nc {
               _cs(c1, _C_DC, 0)
               c1 += 1
            }
         }
         mut int k = 0
         while k < _jd_ns {
            def int c = _tab(_jd_scan, k)
            def int h = _cg(c, _C_H)
            def int v = _cg(c, _C_V)
            def int bw = _cg(c, _C_BW)
            def ptr dct = _tab(_jd_dc, _cg(c, _C_TD))
            def ptr act = _tab(_jd_ac, _cg(c, _C_TA))
            mut int yy = 0
            while yy < v {
               mut int xx = 0
               while xx < h {
                  def int bi = (my * v + yy) * bw + (mx * h + xx)
                  if progressive {
                     _jd_decode_dc_prog(c, bi, dct, ah, al)
                  } else {
                     _jd_decode_block_baseline(c, bi, dct, act)
                  }
                  xx += 1
               }
               yy += 1
            }
            k += 1
         }
         mcu_count += 1
         mx += 1
      }
      my += 1
   }
   !_jd_run_bad
}

;; ---- arithmetic entropy decoding (ITU T.81 Annex D/F, libjpeg jdarith.c) ----
;; QM-coder state: C and A registers, bit counter (-16 forces two initial
;; bytes, -1 marks a decoding error), and the stop-at-marker flag.
mut int _ja_c = 0
mut int _ja_a = 0
mut int _ja_ct = -16
mut bool _ja_at_marker = false

;; jpeg_aritab: Qe << 16 | Next_Index_MPS << 8 | Switch_MPS << 7 | Next_Index_LPS.
mut ptr _ja_tab = 0

;; Statistics: 16 DC tables x 64 bins, 16 AC tables x 256 bins, the fixed
;; bin, then per-component DC context; conditioning L/U/K per table.
mut ptr _ja_dc = 0
mut ptr _ja_ac = 0
mut ptr _ja_fixed = 0
mut ptr _ja_ctx = 0
mut ptr _ja_cond = 0

fn _ja_init() bool {
   if !_ja_tab {
      def values = [1511850369, 629539342, 286524176, 134939666, 64488724, 31065623, 15009561, 7276572, 3541278, 1706529, 854819, 396297, 199946, 68876, 1518276495, 1059393572, 754061606, 545002023, 398005032, 293737514, 216995115, 161551917, 120526638, 89921584, 67508529, 50534963, 37755700, 28384310, 21241144, 16064057, 12001083, 9052220, 6824254, 5120575, 3875616, 2885921, 1524704677, 1212950080, 973940545, 787556419, 639576388, 523446853, 430451526, 353905736, 293023049, 242495050, 201011019, 167260237, 140587342, 117846607, 97334064, 81671218, 68105522, 56833587, 47462196, 39598133, 33044790, 27540023, 23083832, 19217465, 16137530, 13319739, 11222845, 9379901, 1527923137, 1292124752, 1093419857, 936920146, 803751251, 691816020, 595150678, 517949527, 447301975, 391006792, 337922888, 295455818, 258690378, 223432267, 196497229, 171978829, 1479692752, 1293701720, 1133400921, 1004360794, 888034651, 783177308, 697980765, 622217046, 1433426392, 1286167135, 1155095392, 1042439265, 941907299, 850681443, 773281373, 1453875423, 1330012517, 1206215270, 1104110439, 1010656360, 928931171, 1378969193, 1276077930, 1178167403, 1096704871, 1445423849, 1357343596, 1267033965, 1435987310, 1347382127, 1511026670, 1428319600, 1508601840, 1511879025]
      def ptr t = zalloc(114 * 8)
      if !t { return false }
      mut i = 0
      while i < 114 {
         store64(t, int(values[i]), i * 8)
         i += 1
      }
      _ja_tab = t
   }
   if !_ja_dc {
      _ja_dc = zalloc(16 * 64)
      _ja_ac = zalloc(16 * 256)
      _ja_fixed = zalloc(8)
      _ja_ctx = zalloc(64 * 8)
      _ja_cond = zalloc(48)
      if !_ja_dc || !_ja_ac || !_ja_fixed || !_ja_ctx || !_ja_cond { return false }
   }
   ;; DAC defaults: L = 0, U = 1, K = 5 for every table.
   mut i = 0
   while i < 16 {
      store8(_ja_cond, 0, i)
      store8(_ja_cond, 1, 16 + i)
      store8(_ja_cond, 5, 32 + i)
      i += 1
   }
   store8(_ja_fixed, 113, 0)
   true
}

fn _ja_byte() int {
   "Next entropy byte with 0xFF00 unstuffing; zero data once a marker is reached."
   if _ja_at_marker || _jd_pos >= _jd_len { return 0 }
   mut int data = load8(_jd_data, _jd_pos)
   if data != 255 {
      _jd_pos += 1
      return data
   }
   mut int p = _jd_pos + 1
   while p < _jd_len && load8(_jd_data, p) == 255 { p += 1 }
   if p < _jd_len && load8(_jd_data, p) == 0 {
      _jd_pos = p + 1
      return 255
   }
   ;; A marker: decoding continues on zero data, and the parser resumes at it.
   _jd_pos = p - 1
   _ja_at_marker = true
   0
}

fn _ja_decode(ptr st, int at) int {
   while _ja_a < 0x8000 {
      _ja_ct -= 1
      if _ja_ct < 0 {
         _ja_c = (_ja_c << 8) | _ja_byte()
         _ja_ct += 8
         if _ja_ct < 0 {
            _ja_ct += 1
            if _ja_ct == 0 { _ja_a = 0x8000 }
         }
      }
      _ja_a = _ja_a << 1
   }
   mut int sv = load8(st, at)
   def int entry = load64(_ja_tab, (sv & 0x7f) * 8)
   def int nl = entry & 255
   def int nm = (entry >> 8) & 255
   def int qe = entry >> 16
   mut int temp = _ja_a - qe
   _ja_a = temp
   temp = temp << _ja_ct
   if _ja_c >= temp {
      _ja_c -= temp
      if _ja_a < qe {
         _ja_a = qe
         store8(st, (sv & 0x80) ^ nm, at)
      } else {
         _ja_a = qe
         store8(st, (sv & 0x80) ^ nl, at)
         sv = sv ^ 0x80
      }
   } elif _ja_a < 0x8000 {
      if _ja_a < qe {
         store8(st, (sv & 0x80) ^ nl, at)
         sv = sv ^ 0x80
      } else {
         store8(st, (sv & 0x80) ^ nm, at)
      }
   }
   sv >> 7
}

fn _ja_reset_scan_state(int ss, int ah, bool progressive) {
   mut int k = 0
   while k < _jd_ns {
      def int c = _tab(_jd_scan, k)
      if !progressive || (ss == 0 && ah == 0) {
         memset(_ja_dc + _cg(c, _C_TD) * 64, 0, 64)
         _cs(c, _C_DC, 0)
         store64(_ja_ctx, 0, c * 8)
      }
      if !progressive || ss != 0 {
         memset(_ja_ac + _cg(c, _C_TA) * 256, 0, 256)
      }
      k += 1
   }
   _ja_c = 0
   _ja_a = 0
   _ja_ct = -16
}

fn _ja_restart(int ss, int ah, bool progressive) {
   "libjpeg process_restart: find and consume the RSTn marker, reset statistics."
   while _jd_pos + 1 < _jd_len {
      if load8(_jd_data, _jd_pos) == 255 {
         def int m = load8(_jd_data, _jd_pos + 1)
         if m >= 208 && m <= 215 {
            _jd_pos += 2
            break
         }
         if m != 0 && m != 255 { break }
      }
      _jd_pos += 1
   }
   _ja_at_marker = false
   _ja_reset_scan_state(ss, ah, progressive)
}

;; Decodes a DC difference (Figures F.19-F.24); returns the new predictor or
;; -1 << 20 after a magnitude overflow.
fn _ja_dc_diff(int c, int tbl) int {
   def ptr st = _ja_dc
   def int s0 = tbl * 64 + load64(_ja_ctx, c * 8)
   if _ja_decode(st, s0) == 0 {
      store64(_ja_ctx, 0, c * 8)
      return _cg(c, _C_DC)
   }
   def int sign = _ja_decode(st, s0 + 1)
   mut int at = s0 + 2 + sign
   mut int m = _ja_decode(st, at)
   if m != 0 {
      at = tbl * 64 + 20
      while _ja_decode(st, at) {
         m = m << 1
         if m == 0x8000 {
            _ja_ct = -1
            return -1 << 20
         }
         at += 1
      }
   }
   def int lo = (1 << load8(_ja_cond, tbl)) >> 1
   def int hi = (1 << load8(_ja_cond, 16 + tbl)) >> 1
   if m < lo {
      store64(_ja_ctx, 0, c * 8)
   } elif m > hi {
      store64(_ja_ctx, 12 + sign * 4, c * 8)
   } else {
      store64(_ja_ctx, 4 + sign * 4, c * 8)
   }
   mut int v = m
   at += 14
   m = m >> 1
   while m != 0 {
      if _ja_decode(st, at) { v = v | m }
      m = m >> 1
   }
   v += 1
   if sign { v = -v }
   def int dc = (_cg(c, _C_DC) + v) & 0xffff
   _cs(c, _C_DC, dc)
   dc
}

;; Decodes one AC magnitude after its sign (Figures F.21-F.24).
fn _ja_ac_value(int tbl, int at0, int k) int {
   def ptr st = _ja_ac
   mut int at = at0
   mut int m = _ja_decode(st, at)
   if m != 0 {
      if _ja_decode(st, at) {
         m = m << 1
         at = tbl * 256 + (k <= load8(_ja_cond, 32 + tbl) ? 189 : 217)
         while _ja_decode(st, at) {
            m = m << 1
            if m == 0x8000 {
               _ja_ct = -1
               return 0
            }
            at += 1
         }
      }
   }
   mut int v = m
   at += 14
   m = m >> 1
   while m != 0 {
      if _ja_decode(st, at) { v = v | m }
      m = m >> 1
   }
   v + 1
}

fn _ja_block_sequential(int c, int bi, int lim_se) {
   def ptr coef = _cg(c, _C_COEF)
   def int base = bi * 64
   def int dc = _ja_dc_diff(c, _cg(c, _C_TD))
   if _ja_ct == -1 { return }
   _jd_set_coef(coef, base, dc)
   if lim_se == 0 { return }
   def int tbl = _cg(c, _C_TA)
   mut int k = 0
   while k < lim_se {
      mut int at = tbl * 256 + 3 * k
      if _ja_decode(_ja_ac, at) { return }
      mut bool found = false
      while !found {
         k += 1
         if _ja_decode(_ja_ac, at + 1) {
            found = true
         } else {
            at += 3
            if k >= lim_se {
               _ja_ct = -1
               return
            }
         }
      }
      def int sign = _ja_decode(_ja_fixed, 0)
      mut int v = _ja_ac_value(tbl, at + 2, k)
      if _ja_ct == -1 { return }
      if sign { v = -v }
      _jd_set_coef(coef, base + load8(_jd_nat, k), v)
   }
}

fn _ja_block_dc_first(int c, int bi, int al) {
   def int dc = _ja_dc_diff(c, _cg(c, _C_TD))
   if _ja_ct == -1 { return }
   _jd_set_coef(_cg(c, _C_COEF), bi * 64, dc << al)
}

fn _ja_block_dc_refine(int c, int bi, int al) {
   def ptr coef = _cg(c, _C_COEF)
   if _ja_decode(_ja_fixed, 0) {
      _jd_set_coef(coef, bi * 64, _jd_coef(coef, bi * 64) | (1 << al))
   }
}

fn _ja_block_ac_first(int c, int bi, int ss, int se, int al) {
   def ptr coef = _cg(c, _C_COEF)
   def int base = bi * 64
   def int tbl = _cg(c, _C_TA)
   mut int k = ss
   while k <= se {
      mut int at = tbl * 256 + 3 * (k - 1)
      if _ja_decode(_ja_ac, at) { return }
      while _ja_decode(_ja_ac, at + 1) == 0 {
         at += 3
         k += 1
         if k > se {
            _ja_ct = -1
            return
         }
      }
      def int sign = _ja_decode(_ja_fixed, 0)
      mut int v = _ja_ac_value(tbl, at + 2, k)
      if _ja_ct == -1 { return }
      if sign { v = -v }
      _jd_set_coef(coef, base + load8(_jd_nat, k), v << al)
      k += 1
   }
}

fn _ja_block_ac_refine(int c, int bi, int ss, int se, int al) {
   def ptr coef = _cg(c, _C_COEF)
   def int base = bi * 64
   def int tbl = _cg(c, _C_TA)
   def int p1 = 1 << al
   def int m1 = -1 << al
   mut int kex = se
   while kex > 0 && _jd_coef(coef, base + load8(_jd_nat, kex)) == 0 { kex -= 1 }
   mut int k = ss
   while k <= se {
      mut int at = tbl * 256 + 3 * (k - 1)
      if k > kex && _ja_decode(_ja_ac, at) { return }
      mut bool done = false
      while !done {
         def int idx = base + load8(_jd_nat, k)
         def int cur = _jd_coef(coef, idx)
         if cur != 0 {
            if _ja_decode(_ja_ac, at + 2) {
               _jd_set_coef(coef, idx, cur < 0 ? cur + m1 : cur + p1)
            }
            done = true
         } elif _ja_decode(_ja_ac, at + 1) {
            _jd_set_coef(coef, idx, _ja_decode(_ja_fixed, 0) ? m1 : p1)
            done = true
         } else {
            at += 3
            k += 1
            if k > se {
               _ja_ct = -1
               return
            }
         }
      }
      k += 1
   }
}

fn _ja_block(int c, int bi, int ss, int se, int ah, int al, bool progressive) {
   if _ja_ct == -1 { return }
   if !progressive {
      _ja_block_sequential(c, bi, se)
   } elif ss == 0 {
      if ah == 0 { _ja_block_dc_first(c, bi, al) } else { _ja_block_dc_refine(c, bi, al) }
   } elif ah == 0 {
      _ja_block_ac_first(c, bi, ss, se, al)
   } else {
      _ja_block_ac_refine(c, bi, ss, se, al)
   }
}

fn _ja_decode_scan(int ss, int se, int ah, int al, bool progressive, int restart, int mcux, int mcuy, ptr stop) bool {
   _ja_at_marker = false
   _ja_reset_scan_state(ss, ah, progressive)
   mut int mcu_count = 0
   if _jd_ns == 1 {
      def int c = _tab(_jd_scan, 0)
      def int wib = _cg(c, _C_WIB)
      def int hib = _cg(c, _C_HIB)
      def int bw = _cg(c, _C_BW)
      mut int by = 0
      while by < hib {
         if stop && atom.atomic_load(stop) != 0 { return false }
         mut int bx = 0
         while bx < wib {
            if restart > 0 && mcu_count > 0 && mcu_count % restart == 0 { _ja_restart(ss, ah, progressive) }
            _ja_block(c, by * bw + bx, ss, se, ah, al, progressive)
            mcu_count += 1
            bx += 1
         }
         by += 1
      }
      return true
   }
   mut int my = 0
   while my < mcuy {
      if stop && atom.atomic_load(stop) != 0 { return false }
      mut int mx = 0
      while mx < mcux {
         if restart > 0 && mcu_count > 0 && mcu_count % restart == 0 { _ja_restart(ss, ah, progressive) }
         mut int k = 0
         while k < _jd_ns {
            def int c = _tab(_jd_scan, k)
            def int h = _cg(c, _C_H)
            def int v = _cg(c, _C_V)
            def int bw = _cg(c, _C_BW)
            mut int yy = 0
            while yy < v {
               mut int xx = 0
               while xx < h {
                  _ja_block(c, (my * v + yy) * bw + (mx * h + xx), ss, se, ah, al, progressive)
                  xx += 1
               }
               yy += 1
            }
            k += 1
         }
         mcu_count += 1
         mx += 1
      }
      my += 1
   }
   true
}

fn _jd_skip_to_marker() any {
   "Moves past any entropy bytes left after a scan to the next real marker."
   _jd_reset_bits()
   _jd_marker = false
   while _jd_pos + 1 < _jd_len {
      if load8(_jd_data, _jd_pos) == 255 {
         def int m = load8(_jd_data, _jd_pos + 1)
         if m != 0 && m != 255 && !(m >= 208 && m <= 215) { return 0 }
      }
      _jd_pos += 1
   }
   0
}

;; ---- upsampling and color conversion ----
fn _jd_up_row(int c, int y, int maxh, int maxv, int out_w, ptr row) any {
   "Produces upsampled output row `y` of component `c` into `row` (jdsample.c)."
   def int h = _cg(c, _C_H)
   def int v = _cg(c, _C_V)
   def ptr plane = _cg(c, _C_PLANE)
   def int stride = _cg(c, _C_BW) * 8
   def int dsw = _cg(c, _C_DSW)
   def int dsh = _cg(c, _C_DSH)
   if h == maxh && v == maxv {
      memcpy(row, ptr_add(plane, y * stride), out_w)
      return 0
   }
   if h * 2 == maxh && v == maxv {
      def ib = y * stride
      if dsw > 2 {
         mut int inv = load8(plane, ib + 0)
         store8(row, inv, 0)
         store8(row, (inv * 3 + load8(plane, ib + 1) + 2) >> 2, 1)
         mut x = 1
         mut o = 2
         while x < dsw - 1 {
            inv = load8(plane, ib + x) * 3
            store8(row, (inv + load8(plane, ib + x - 1) + 1) >> 2, o)
            store8(row, (inv + load8(plane, ib + x + 1) + 2) >> 2, o + 1)
            o += 2
            x += 1
         }
         inv = load8(plane, ib + dsw - 1)
         store8(row, (inv * 3 + load8(plane, ib + dsw - 2) + 1) >> 2, o)
         store8(row, inv, o + 1)
      } else {
         mut x = 0
         while x < dsw {
            def int s = load8(plane, ib + x)
            store8(row, s, x * 2)
            store8(row, s, x * 2 + 1)
            x += 1
         }
      }
      return 0
   }
   if h == maxh && v * 2 == maxv {
      def r = y >> 1
      def bias = (y & 1) == 0 ? 1 : 2
      mut nr = (y & 1) == 0 ? r - 1 : r + 1
      if nr < 0 { nr = 0 }
      if nr > dsh - 1 { nr = dsh - 1 }
      def b0 = r * stride
      def b1 = nr * stride
      mut x = 0
      while x < dsw {
         store8(row, (load8(plane, b0 + x) * 3 + load8(plane, b1 + x) + bias) >> 2, x)
         x += 1
      }
      return 0
   }
   if h * 2 == maxh && v * 2 == maxv {
      def r = y >> 1
      if dsw > 2 {
         mut nr = (y & 1) == 0 ? r - 1 : r + 1
         if nr < 0 { nr = 0 }
         if nr > dsh - 1 { nr = dsh - 1 }
         def b0 = r * stride
         def b1 = nr * stride
         mut int thiscs = load8(plane, b0 + 0) * 3 + load8(plane, b1 + 0)
         mut int nextcs = load8(plane, b0 + 1) * 3 + load8(plane, b1 + 1)
         store8(row, (thiscs * 4 + 8) >> 4, 0)
         store8(row, (thiscs * 3 + nextcs + 7) >> 4, 1)
         mut lastcs = thiscs
         thiscs = nextcs
         mut x = 2
         mut o = 2
         while x < dsw {
            nextcs = load8(plane, b0 + x) * 3 + load8(plane, b1 + x)
            store8(row, (thiscs * 3 + lastcs + 8) >> 4, o)
            store8(row, (thiscs * 3 + nextcs + 7) >> 4, o + 1)
            lastcs = thiscs
            thiscs = nextcs
            o += 2
            x += 1
         }
         store8(row, (thiscs * 3 + lastcs + 8) >> 4, o)
         store8(row, (thiscs * 4 + 7) >> 4, o + 1)
      } else {
         def ib = r * stride
         mut x = 0
         while x < dsw {
            def int s = load8(plane, ib + x)
            store8(row, s, x * 2)
            store8(row, s, x * 2 + 1)
            x += 1
         }
      }
      return 0
   }
   ;; Generic integral factors (int_upsample): replicate.
   def hx = maxh / h
   def vx = maxv / v
   def ib = (y / vx) * stride
   mut x = 0
   mut o = 0
   while x < dsw {
      def int s = load8(plane, ib + x)
      mut k = 0
      while k < hx {
         store8(row, s, o)
         o += 1
         k += 1
      }
      x += 1
   }
   0
}

fn _jd_clamp255(int v) int {
   if v < 0 { return 0 }
   if v > 255 { return 255 }
   v
}

fn _jd_decode_native(any data, int max_pixels, ptr stop) any {
   _jd_data = __any_to_cstr(data)
   _jd_len = data.len
   if !_jd_nat {
      _jd_nat = malloc(80)
      ;; jpeg_natural_order: zigzag scan to natural order, plus 16 extra
      ;; entries of 63 so corrupt run lengths stay inside the block.
      mut int k = 0
      mut int d = 0
      while d < 15 {
         def int lo = d > 7 ? d - 7 : 0
         def int hi = d < 7 ? d : 7
         if (d & 1) == 0 {
            mut int r = hi
            while r >= lo {
               store8(_jd_nat, r * 8 + (d - r), k)
               k += 1
               r -= 1
            }
         } else {
            mut int r = lo
            while r <= hi {
               store8(_jd_nat, r * 8 + (d - r), k)
               k += 1
               r += 1
            }
         }
         d += 1
      }
      while k < 80 {
         store8(_jd_nat, 63, k)
         k += 1
      }
      _jd_comp = zalloc(4 * 16 * 8)
      _jd_qt = zalloc(32)
      _jd_dc = zalloc(32)
      _jd_ac = zalloc(32)
      _jd_scan = zalloc(32)
   }
   _jd_nc = 0
   mut width = 0
   mut height = 0
   mut progressive = false
   mut arith = false
   mut restart = 0
   mut saw_jfif = false
   mut saw_adobe = false
   mut adobe_transform = -1
   mut maxh = 1
   mut maxv = 1
   mut mcux = 0
   mut mcuy = 0
   mut frame_ok = false
   ;; One bit per frame component that some scan covered. A file cut off
   ;; before its last sequential scan otherwise decoded with that component
   ;; left at zero instead of failing.
   mut int scanned_mask = 0
   mut ok = true
   _jd_pos = 2
   while ok && _jd_pos + 4 <= _jd_len {
      if load8(_jd_data, _jd_pos) != 255 {
         _jd_pos += 1
         continue
      }
      def int m = load8(_jd_data, _jd_pos + 1)
      if m == 255 {
         _jd_pos += 1
         continue
      }
      _jd_pos += 2
      if m == 217 { break }
      if m == 1 || m == 216 || (m >= 208 && m <= 215) { continue }
      def seg = _jd_u16(_jd_pos)
      if seg < 2 || _jd_pos + seg > _jd_len {
         ok = false
         break
      }
      def body = _jd_pos + 2
      def seg_end = _jd_pos + seg
      if m == 192 || m == 193 || m == 194 || m == 201 || m == 202 {
         if frame_ok || seg < 8 {
            ok = false
            break
         }
         progressive = m == 194 || m == 202
         arith = m == 201 || m == 202
         if arith && !_ja_init() {
            ok = false
            break
         }
         if load8(_jd_data, body) != 8 {
            ok = false
            break
         }
         height = _jd_u16(body + 1)
         width = _jd_u16(body + 3)
         def int nf = load8(_jd_data, body + 5)
         if width <= 0 || height <= 0 || width > 32768 || height > 32768 || width * height > max_pixels || (nf != 1 && nf != 3 && nf != 4) || seg < 8 + nf * 3 {
            ok = false
            break
         }
         mut i = 0
         while i < nf {
            def o = body + 6 + i * 3
            def int hv = load8(_jd_data, o + 1)
            def h, v = hv >> 4, hv & 15
            if h < 1 || h > 4 || v < 1 || v > 4 { ok = false }
            mut int f0 = 0
            while f0 < 16 {
               _cs(i, f0, 0)
               f0 += 1
            }
            _cs(i, _C_ID, load8(_jd_data, o))
            _cs(i, _C_H, h)
            _cs(i, _C_V, v)
            _cs(i, _C_TQ, load8(_jd_data, o + 2) & 3)
            _jd_nc = i + 1
            if h > maxh { maxh = h }
            if v > maxv { maxv = v }
            i += 1
         }
         if !ok { break }
         mcux = _jd_ceil_div(width, maxh * 8)
         mcuy = _jd_ceil_div(height, maxv * 8)
         mut int c = 0
         while c < _jd_nc {
            def int h = _cg(c, _C_H)
            def int v = _cg(c, _C_V)
            if maxh % h != 0 || maxv % v != 0 { ok = false }
            def bw, bh = mcux * h, mcuy * v
            def dsw = _jd_ceil_div(width * h, maxh)
            def dsh = _jd_ceil_div(height * v, maxv)
            _cs(c, _C_BW, bw)
            _cs(c, _C_BH, bh)
            _cs(c, _C_WIB, _jd_ceil_div(dsw, 8))
            _cs(c, _C_HIB, _jd_ceil_div(dsh, 8))
            _cs(c, _C_DSW, dsw)
            _cs(c, _C_DSH, dsh)
            def coef = zalloc(bw * bh * 64 * 2)
            if !coef { ok = false }
            _cs(c, _C_COEF, coef)
            c += 1
         }
         frame_ok = ok
      } elif m >= 195 && m <= 207 && m != 196 && m != 200 && m != 204 && m != 201 && m != 202 {
         ;; Lossless and hierarchical frames are not supported.
         ok = false
         break
      } elif m == 204 {
         ;; DAC: arithmetic conditioning (DC L/U bounds, AC K) per table.
         if !_ja_init() {
            ok = false
            break
         }
         mut p = body
         while ok && p + 2 <= seg_end {
            def int index = load8(_jd_data, p)
            def int val = load8(_jd_data, p + 1)
            if index >= 32 {
               ok = false
            } elif index >= 16 {
               if val < 1 || val > 63 { ok = false } else { store8(_ja_cond, val, 32 + index - 16) }
            } else {
               def int lo = val & 15
               def int hi = val >> 4
               if lo > hi { ok = false } else {
                  store8(_ja_cond, lo, index)
                  store8(_ja_cond, hi, 16 + index)
               }
            }
            p += 2
         }
         if !ok { break }
      } elif m == 196 {
         mut p = body
         while ok && p < seg_end {
            def int tc = load8(_jd_data, p) >> 4
            def int th = load8(_jd_data, p) & 15
            if th > 3 || tc > 1 || p + 17 > seg_end {
               ok = false
               break
            }
            mut int total = 0
            mut int i = 0
            while i < 16 {
               total += load8(_jd_data, p + 1 + i)
               i += 1
            }
            if total > 256 || p + 17 + total > seg_end {
               ok = false
               break
            }
            def t = _jd_build_huff(p + 1, p + 17, total)
            if !t {
               ok = false
               break
            }
            if tc == 0 {
               if _tab(_jd_dc, th) { free(_tab(_jd_dc, th)) }
               store64_i(_jd_dc, t, th * 8)
            } else {
               if _tab(_jd_ac, th) { free(_tab(_jd_ac, th)) }
               store64_i(_jd_ac, t, th * 8)
            }
            p += 17 + total
         }
      } elif m == 219 {
         mut p = body
         while ok && p < seg_end {
            def int pq = load8(_jd_data, p) >> 4
            def int tq = load8(_jd_data, p) & 15
            def need = pq == 0 ? 65 : 129
            if tq > 3 || pq > 1 || p + need > seg_end {
               ok = false
               break
            }
            def ptr t = zalloc(64 * 4)
            if !t {
               ok = false
               break
            }
            mut k = 0
            while k < 64 {
               def qv = pq == 0 ? load8(_jd_data, p + 1 + k) : _jd_u16(p + 1 + k * 2)
               store32(t, qv, load8(_jd_nat, k) * 4)
               k += 1
            }
            if _tab(_jd_qt, tq) { free(_tab(_jd_qt, tq)) }
            store64_i(_jd_qt, t, tq * 8)
            p += need
         }
      } elif m == 221 {
         restart = _jd_u16(body)
      } elif m == 224 {
         if seg >= 7 && load8(_jd_data, body) == 74 && load8(_jd_data, body + 1) == 70 && load8(_jd_data, body + 2) == 73 && load8(_jd_data, body + 3) == 70 && load8(_jd_data, body + 4) == 0 {
            saw_jfif = true
         }
      } elif m == 238 {
         if seg >= 14 && load8(_jd_data, body) == 65 && load8(_jd_data, body + 1) == 100 && load8(_jd_data, body + 2) == 111 && load8(_jd_data, body + 3) == 98 && load8(_jd_data, body + 4) == 101 {
            saw_adobe = true
            adobe_transform = load8(_jd_data, body + 11)
         }
      } elif m == 218 {
         if !frame_ok {
            ok = false
            break
         }
         def int ns = load8(_jd_data, body)
         if ns < 1 || ns > 4 || seg < 6 + ns * 2 {
            ok = false
            break
         }
         _jd_ns = 0
         mut i = 0
         while i < ns {
            def int cid = load8(_jd_data, body + 1 + i * 2)
            def int tt = load8(_jd_data, body + 2 + i * 2)
            mut found = false
            mut int c = 0
            while c < _jd_nc {
               if !found && _cg(c, _C_ID) == cid {
                  _cs(c, _C_TD, arith ? (tt >> 4) & 15 : (tt >> 4) & 3)
                  _cs(c, _C_TA, arith ? tt & 15 : tt & 3)
                  store64_i(_jd_scan, c, _jd_ns * 8)
                  _jd_ns += 1
                  scanned_mask = scanned_mask | (1 << c)
                  found = true
               }
               c += 1
            }
            if !found { ok = false }
            i += 1
         }
         if !ok { break }
         def so = body + 1 + ns * 2
         def int ss = load8(_jd_data, so)
         def int se = load8(_jd_data, so + 1)
         def int ah = load8(_jd_data, so + 2) >> 4
         def int al = load8(_jd_data, so + 2) & 15
         if progressive {
            if ss > se || se > 63 || (ss == 0 && se != 0) || (ss != 0 && ns != 1) || al > 13 {
               ok = false
               break
            }
         }
         _jd_pos = seg_end
         def bool scanned = arith ? _ja_decode_scan(ss, se, ah, al, progressive, restart, mcux, mcuy, stop)
         : _jd_decode_scan(ss, se, ah, al, progressive, restart, mcux, mcuy, stop)
         if !scanned {
            ok = false
            break
         }
         _jd_skip_to_marker()
         continue
      }
      _jd_pos = seg_end
   }
   if frame_ok && scanned_mask != (1 << _jd_nc) - 1 { ok = false }
   if !ok || !frame_ok {
      _jd_free_frame()
      _jd_data = 0
      return 0
   }
   ;; Inverse DCT every block into per-component sample planes.
   def ptr ws = malloc(64 * 8)
   mut int ic = 0
   while ic < _jd_nc {
      def int c = ic
      ic += 1
      def ptr qt = _tab(_jd_qt, _cg(c, _C_TQ))
      if !qt { ok = false }
      if ok {
         def int bw = _cg(c, _C_BW)
         def int bh = _cg(c, _C_BH)
         def stride = bw * 8
         def ptr plane = malloc(stride * bh * 8 + 16)
         _cs(c, _C_PLANE, plane)
         if !plane { ok = false }
         if ok {
            def ptr coef = _cg(c, _C_COEF)
            def int hib = _cg(c, _C_HIB)
            def int wib = _cg(c, _C_WIB)
            mut by = 0
            while by < hib {
               if stop && atom.atomic_load(stop) != 0 { ok = false break }
               mut bx = 0
               while bx < wib {
                  _jd_idct_block(coef, (by * bw + bx) * 64, qt, ws, plane, by * 8 * stride + bx * 8, stride)
                  bx += 1
               }
               by += 1
            }
         }
      }
   }
   free(ws)
   if !ok {
      _jd_free_frame()
      _jd_data = 0
      return 0
   }
   mut rgb_space = false
   if _jd_nc == 3 {
      if saw_jfif {
         rgb_space = false
      } elif saw_adobe {
         rgb_space = adobe_transform == 0
      } else {
         rgb_space = _cg(0, _C_ID) == 82 && _cg(1, _C_ID) == 71 && _cg(2, _C_ID) == 66
      }
   }
   def pix_len = width * height * 4
   def ptr pix = malloc(pix_len + 32)
   def row_w = mcux * maxh * 8 + 16
   def ptr r0 = malloc(row_w)
   def ptr r1 = malloc(row_w)
   def ptr r2 = malloc(row_w)
   def ptr r3 = malloc(row_w)
   if !pix || !r0 || !r1 || !r2 || !r3 {
      free(pix, r0, r1, r2, r3)
      _jd_free_frame()
      _jd_data = 0
      return 0
   }
   def int nc = _jd_nc
   mut y = 0
   while y < height {
      if stop && atom.atomic_load(stop) != 0 { break }
      _jd_up_row(0, y, maxh, maxv, width, r0)
      def ob = y * width * 4
      if nc == 1 {
         mut x = 0
         while x < width {
            def int g = load8(r0, x)
            store32(pix, g | (g << 8) | (g << 16) | 4278190080, ob + x * 4)
            x += 1
         }
      } else {
         _jd_up_row(1, y, maxh, maxv, width, r1)
         _jd_up_row(2, y, maxh, maxv, width, r2)
         mut x = 0
         if nc == 4 {
            _jd_up_row(3, y, maxh, maxv, width, r3)
            ;; Adobe CMYK/YCCK samples are stored inverted (jdcolor.c
            ;; ycck_cmyk_convert + the usual inverted-CMYK -> RGB product).
            def bool ycck = saw_adobe && adobe_transform == 2
            while x < width {
               mut int cc = load8(r0, x)
               mut int mm = load8(r1, x)
               mut int yl = load8(r2, x)
               def int kk = load8(r3, x)
               if ycck {
                  def int yv = cc
                  def int cb = mm - 128
                  def int cr = yl - 128
                  cc = 255 - _jd_clamp255(yv + ((91881 * cr + 32768) >> 16))
                  mm = 255 - _jd_clamp255(yv + ((-22554 * cb + 32768 - 46802 * cr) >> 16))
                  yl = 255 - _jd_clamp255(yv + ((116130 * cb + 32768) >> 16))
               }
               def int rr = (cc * kk + 127) / 255
               def int gg = (mm * kk + 127) / 255
               def int bb = (yl * kk + 127) / 255
               store32(pix, rr | (gg << 8) | (bb << 16) | 4278190080, ob + x * 4)
               x += 1
            }
         } elif rgb_space {
            while x < width {
               store32(pix, load8(r0, x) | (load8(r1, x) << 8) | (load8(r2, x) << 16) | 4278190080, ob + x * 4)
               x += 1
            }
         } else {
            while x < width {
               def int yy = load8(r0, x)
               def int cb = load8(r1, x) - 128
               def int cr = load8(r2, x) - 128
               def rr = _jd_clamp255(yy + ((91881 * cr + 32768) >> 16))
               def gg = _jd_clamp255(yy + ((-22554 * cb + 32768 - 46802 * cr) >> 16))
               def bb = _jd_clamp255(yy + ((116130 * cb + 32768) >> 16))
               store32(pix, rr | (gg << 8) | (bb << 16) | 4278190080, ob + x * 4)
               x += 1
            }
         }
      }
      y += 1
   }
   free(r0, r1, r2, r3)
   _jd_free_frame()
   _jd_data = 0
   if y != height { free(pix) return 0 }
   _jd_result(init_str(pix, pix_len), width, height)
}

fn decode(any data) any {
   "Decodes a baseline or progressive JPEG byte string into an RGBA image dictionary."
   decode_bounded(data, 32768 * 32768)
}

fn decode_bounded(any data, int max_pixels, ptr stop=0) any {
   "Reject oversized frames before allocating coefficient or RGBA buffers."
   if max_pixels < 1 || (stop && atom.atomic_load(stop) != 0) { return 0 }
   if !is_str(data) || data.len < 4 { return 0 }
   if load8(data, 0) != 255 || load8(data, 1) != 216 { return 0 }
   if _jd_c_lib("turbojpeg") { return _jpeg_decode_turbo(data, max_pixels) }
   _jd_decode_native(data, max_pixels, stop)
}

fn _m_hm(list b, list val_list) list {
   mut cm, sm = pbin.zero_list(256), pbin.zero_list(256)
   mut cCount, kCount = 0, 0
   mut lIdx = 1
   while lIdx <= 16 {
      def ctVal = b.get((lIdx - 1))
      mut j = 0
      while j < ctVal {
         def sSym = val_list.get(kCount)
         cm[sSym] = cCount
         sm[sSym] = lIdx
         cCount += 1
         kCount += 1
         j += 1
      }
      cCount = cCount << 1
      lIdx += 1
   }
   return [cm, sm]
}

fn _mgb(any v) int {
   mut xV = (v < 0) ? -v : v
   mut nC = 0
   while xV > 0 {
      xV = xV >> 1
      nC += 1
   }
   return nC
}

fn _apb(int v, int n) int {
   if n == 0 { return 0 }
   if v < 0 { return v + (1 << n) - 1 }
   return v
}

fn _ebn() list {
   mut eb = list(3)
   eb = eb.append(0)
   eb = eb.append(0)
   eb = eb.append(list(1024))
   return eb
}

fn _eeb(list eb, int b) any {
   def bV = b & 255
   mut bL = eb.get(2)
   bL = bL.append(bV)
   if bV == 255 { bL = bL.append(0) }
   eb[2] = bL
   0
}

fn _epb(list eb, int b, int n) any {
   if n == 0 { return 0 }
   mut acc = eb.get(0)
   mut num = eb.get(1)
   mut iC = n
   while iC > 0 {
      iC -= 1
      acc = (acc << 1) | ((b >> iC) & 1)
      num += 1
      if num == 8 {
         _eeb(eb, acc)
         acc = 0
         num = 0
      }
   }
   eb[0] = acc
   eb[1] = num
   0
}

fn _ebf(list eb) any {
   if eb.get(1) > 0 {
      def acc = eb.get(0)
      def num = eb.get(1)
      def pushV = (acc << (8 - num)) | ((1 << (8 - num)) - 1)
      _eeb(eb, pushV)
      eb[0] = 0
      eb[1] = 0
   }
   0
}

fn _fdct(list blk, list qn) list {
   mut nat = pbin.zero_list(64)
   mut vL = 0
   while vL < 8 {
      mut uL = 0
      while uL < 8 {
         mut sA = 0.0
         mut yC = 0
         while yC < 8 {
            mut xC = 0
            while xC < 8 {
               def int sample_index = yC * 8 + xC
               def pV = float(blk.get(sample_index))
               def a1 = ((2.0 * xC + 1.0) * uL * 3.141592653589793) / 16.0
               def a2 = ((2.0 * yC + 1.0) * vL * 3.141592653589793) / 16.0
               def term = pV * cos(a1) * cos(a2)
               sA = sA + term
               xC += 1
            }
            yC += 1
         }
         def cu, cv = (uL == 0) ? 0.707106 : 1.0, (vL == 0) ? 0.707106 : 1.0
         def int quant_index = vL * 8 + uL
         def qv = float(qn.get(quant_index))
         def qv_safe = (qv == 0.0) ? 1.0 : qv
         def resF = (0.25 * cu * cv * sA) / qv_safe
         def ri = resF >= 0.0 ? (resF + 0.5) : (resF - 0.5)
         nat[vL * 8 + uL] = ri
         uL += 1
      }
      vL += 1
   }
   mut zz = pbin.zero_list(64)
   mut kI = 0
   while kI < 64 {
      zz[kI] = nat.get(_ZZ.get(kI))
      kI += 1
   }
   return zz
}

fn _ebk(list eb, list zz, int pdc, list dm, list am) int {
   def dc = zz.get(0)
   def dff = dc - pdc
   def nb = _mgb(dff)
   _epb(eb, dm.get(0).get(nb), dm.get(1).get(nb))
   if nb > 0 { _epb(eb, _apb(dff, nb), nb) }
   mut run = 0
   mut iI = 1
   while iI < 64 {
      def cV = zz.get(iI)
      if cV == 0 { run += 1 } else {
         while run >= 16 {
            _epb(eb, am.get(0).get(0xF0), am.get(1).get(0xF0))
            run -= 16
         }
         def an = _mgb(cV)
         def sym = (run << 4) | an
         _epb(eb, am.get(0).get(sym), am.get(1).get(sym))
         _epb(eb, _apb(cV, an), an)
         run = 0
      }
      iI += 1
   }
   if run > 0 { _epb(eb, am.get(0).get(0), am.get(1).get(0)) }
   return dc
}

fn _jpeg_append_bytes(list out, list bytes) list {
   def n = bytes.len
   mut i = 0
   while i < n {
      out = out.append(bytes.get(i))
      i += 1
   }
   out
}

fn _jpeg_scaled_quant_tables(int qual) list {
   mut q1Val = qual
   if q1Val < 1 { q1Val = 1 }
   if q1Val > 100 { q1Val = 100 }
   def sc = (q1Val < 50) ? (5000 / q1Val) : (200 - q1Val * 2)
   mut qyn, qcn = list(64), list(64)
   mut iI = 0
   while iI < 64 {
      mut v1, v2 = (_QY.get(iI) * sc + 50) / 100, (_QC.get(iI) * sc + 50) / 100
      if v1 < 1 { v1 = 1 }
      if v1 > 255 { v1 = 255 }
      if v2 < 1 { v2 = 1 }
      if v2 > 255 { v2 = 255 }
      qyn, qcn = qyn.append(v1), qcn.append(v2)
      iI += 1
   }
   mut qyz, qcz = list(64), list(64)
   mut jI = 0
   while jI < 64 {
      qyz, qcz = qyz.append(qyn.get(_ZZ.get(jI))), qcz.append(qcn.get(_ZZ.get(jI)))
      jI += 1
   }
   [qyn, qcn, qyz, qcz]
}

fn _jpeg_append_quant_table(list out, int table_id, list qz) list {
   out = _jpeg_append_bytes(out, [255, 219, 0, 67, table_id])
   mut kQ = 0
   while kQ < 64 {
      out = out.append(qz.get(kQ))
      kQ += 1
   }
   out
}

fn _jpeg_append_huffman_table(list out, int table_class_id, list counts, list vals, int val_count) list {
   def seg_len = 3 + 16 + val_count
   out = _jpeg_append_bytes(out, [255, 196, (seg_len >> 8) & 255, seg_len & 255, table_class_id])
   mut kD = 0
   while kD < 16 {
      out = out.append(counts.get(kD))
      kD += 1
   }
   kD = 0
   while kD < val_count {
      out = out.append(vals.get(kD))
      kD += 1
   }
   out
}

fn _jpeg_append_sof0(list out, int wVal, int hVal) list {
   _jpeg_append_bytes(out, [
         255, 192, 0, 17, 8,
         (hVal >> 8), (hVal & 255), (wVal >> 8), (wVal & 255),
         3,
         1, 17, 0,
         2, 17, 1,
         3, 17, 1
      ])
}

fn _jpeg_append_scan_header(list out) list {
   _jpeg_append_bytes(out, [255, 218, 0, 12, 3, 1, 0, 2, 17, 3, 17, 0, 63, 0])
}

fn _jpeg_append_baseline_headers(list out, int wVal, int hVal, list qyz, list qcz) list {
   out = _jpeg_append_bytes(out, [
         255, 216,
         255, 224, 0, 16, 74, 70, 73, 70, 0, 1, 1, 1, 0, 72, 0, 72, 0, 0
      ])
   out = _jpeg_append_quant_table(out, 0, qyz)
   out = _jpeg_append_quant_table(out, 1, qcz)
   out = _jpeg_append_sof0(out, wVal, hVal)
   out = _jpeg_append_huffman_table(out, 0, _DCL, _VDC, 12)
   out = _jpeg_append_huffman_table(out, 16, _ACL, _VAL, 162)
   out = _jpeg_append_huffman_table(out, 1, _DCC, _VDC, 12)
   out = _jpeg_append_huffman_table(out, 17, _ACC, _VAC, 162)
   out = _jpeg_append_scan_header(out)
   out
}

fn _jpeg_sample_ycc_blocks(any dataV, int wVal, int hVal, int chV, int bx, int by) list {
   mut bYData = list(64)
   mut bCbData = list(64)
   mut bCrData = list(64)
   mut yI = 0
   while yI < 8 {
      mut xI = 0
      while xI < 8 {
         def px, py = ((bx + xI) < wVal) ? (bx + xI) : (wVal - 1), ((by + yI) < hVal) ? (by + yI) : (hVal - 1)
         def po = (py * wVal + px) * chV
         def rR = load8(dataV, po)
         mut rV, gV = rR, rR
         mut bV = rR
         if chV >= 3 { gV, bV = load8(dataV, (po + 1)), load8(dataV, (po + 2)) }
         if chV == 4 {
            def aV_raw = load8(dataV, (po + 3))
            def ai, bi = aV_raw, 255 - ai
            rV, gV = (rV * ai + 255 * bi) / 255, (gV * ai + 255 * bi) / 255
            bV = (bV * ai + 255 * bi) / 255
         }
         def yV = (rV * 306 + gV * 601 + bV * 117) / 1024 - 128
         def cbV = (rV * -173 + gV * -339 + bV * 512) / 1024
         def crV = (rV * 512 + gV * -429 + bV * -83) / 1024
         bYData = bYData.append(yV)
         bCbData = bCbData.append(cbV)
         bCrData = bCrData.append(crV)
         xI += 1
      }
      yI += 1
   }
   [bYData, bCbData, bCrData]
}

fn _jpeg_append_entropy_payload(list out, list eb) list {
   _ebf(eb)
   def fb = eb.get(2)
   def fb_n = fb.len
   mut kI = 0
   while kI < fb_n {
      out = out.append(fb.get(kI))
      kI += 1
   }
   out = out.append(255)
   out = out.append(217)
   out
}

fn _jpeg_bytes_from_list(list out) any {
   def resL = out.len
   def res_raw = malloc(resL + 32)
   if !res_raw { return 0 }
   def resP = init_str(res_raw, resL)
   mut rI = 0
   while rI < resL {
      store8(resP, out.get(rI), rI)
      rI += 1
   }
   resP
}

fn encode(any img, int qual=90) any {
   "Encodes an image dictionary into a baseline JPEG byte string."
   def wVal, hVal = img.get("width"), img.get("height")
   def dataV = img.get("data")
   def chV = img.get("channels", 4)
   def qtabs = _jpeg_scaled_quant_tables(qual)
   def qyn, qcn = qtabs.get(0), qtabs.get(1)
   def qyz, qcz = qtabs.get(2), qtabs.get(3)
   def dmY, dmC = _m_hm(_DCL, _VDC), _m_hm(_DCC, _VDC)
   def amY, amC = _m_hm(_ACL, _VAL), _m_hm(_ACC, _VAC)
   mut out = list(4096)
   out = _jpeg_append_baseline_headers(out, wVal, hVal, qyz, qcz)
   def eb = _ebn()
   mut d1, d2 = 0, 0
   mut d3 = 0
   mut by = 0
   while by < hVal {
      mut bx = 0
      while bx < wVal {
         def blocks = _jpeg_sample_ycc_blocks(dataV, wVal, hVal, chV, bx, by)
         d1, d2 = _ebk(eb, _fdct(blocks.get(0), qyn), d1, dmY, amY), _ebk(eb, _fdct(blocks.get(1), qcn), d2, dmC, amC)
         d3 = _ebk(eb, _fdct(blocks.get(2), qcn), d3, dmC, amC)
         bx += 8
      }
      by += 8
   }
   out = _jpeg_append_entropy_payload(out, eb)
   _jpeg_bytes_from_list(out)
}

#main {
   def cmyk = decode(unwrap(file_read("etc/assets/images/tests/ui-jpeg-cmyk.jpg")))
   assert(cmyk && cmyk["width"] == 32 && cmyk["height"] == 24, "CMYK JPEG dimensions")
   def ycck = decode(unwrap(file_read("etc/assets/images/tests/ui-jpeg-ycck.jpg")))
   assert(ycck && ycck["width"] == 32 && ycck["height"] == 24, "YCCK JPEG dimensions")
   def progressive = decode(unwrap(file_read("etc/assets/images/tests/ui-jpeg-cmyk-progressive.jpg")))
   def expected = unwrap(file_read("etc/assets/images/tests/ui-jpeg-cmyk-progressive.rgba"))
   assert(progressive && progressive["width"] == 32 && progressive["height"] == 24, "progressive CMYK dimensions")
   def actual = progressive["data"]
   assert(actual.len == expected.len, "progressive CMYK output size")
   mut max_error = 0
   mut i = 0
   while i < expected.len {
      mut delta = load8(actual, i) - load8(expected, i)
      if delta < 0 { delta = 0 - delta }
      if delta > max_error { max_error = delta }
      i += 1
   }
   assert(max_error <= 3, "progressive CMYK maximum channel error")
   print("✓ core.math.parse.img.jpeg self-test passed")
}
