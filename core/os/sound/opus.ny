;; Keywords: opus ogg celt rfc6716 decode pcm
;; Ogg Opus decoder (RFC 6716 / RFC 7845) in Nytrix: Ogg demux, TOC and frame
;; packing (codes 0-3), the range decoder, and the CELT layer (band energies, bit
;; allocation, PVQ, stereo, IMDCT synthesis, comb postfilter, de-emphasis).
;; Output is 48 kHz 16-bit PCM. CELT-only packets (TOC configs 16-31 with 5, 10, or
;; 20 ms frames, mono or stereo, channel mapping family 0) decode natively and match
;; libopus float output to about 1e-6 on the reference streams. Packets that use the
;; SILK or hybrid layers, or 2.5 ms CELT frames (entropy parsing is not yet exact at
;; LM 0), set last_error() to an "unsupported: ..." reason and make open_bytes return 0
;; so callers may optionally fall back; malformed Ogg/CELT inputs fail closed without
;; fallback. Constant tables match RFC 6716 / libopus reference streams tested in
;; etc/labs/tests/code/probes/os/sound-ogg-opus-reference.nshape.
module core.os.sound.opus(open_bytes, read_range, decode_bytes, probe, last_error, is_unsupported)
use core
use core.tbuf
use core.math (sin, cos, exp, sqrt, pow)
use core.math.transform.mdct as mdct
use core.os.sound.source
use core.checksum as csum

mut _last_error = ""
mut _last_unsupported = false

fn last_error() str { _last_error }

fn is_unsupported() bool { _last_unsupported }

fn _fail(str msg) any {
   _last_error = msg
   _last_unsupported = false
   0
}

fn _fail_unsupported(str msg) any {
   _last_error = msg
   _last_unsupported = true
   0
}

;; ---------------------------------------------------------------------------
;; Constant tables

def list<int> celt_eband5ms = [
   0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 28,
   34, 40, 48, 60, 78, 100
]

def list<int> celt_band_alloc = [
   0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
   90, 80, 75, 69, 63, 56, 49, 40, 34, 29, 20, 18, 10, 0, 0, 0, 0, 0, 0, 0, 0,
   110, 100, 90, 84, 78, 71, 65, 58, 51, 45, 39, 32, 26, 20, 12, 0, 0, 0, 0, 0, 0,
   118, 110, 103, 93, 86, 80, 75, 70, 65, 59, 53, 47, 40, 31, 23, 15, 4, 0, 0, 0, 0,
   126, 119, 112, 104, 95, 89, 83, 78, 72, 66, 60, 54, 47, 39, 32, 25, 17, 12, 1, 0, 0,
   134, 127, 120, 114, 103, 97, 91, 85, 78, 72, 66, 60, 54, 47, 41, 35, 29, 23, 16, 10, 1,
   144, 137, 130, 124, 113, 107, 101, 95, 88, 82, 76, 70, 64, 57, 51, 45, 39, 33, 26, 15, 1,
   152, 145, 138, 132, 123, 117, 111, 105, 98, 92, 86, 80, 74, 67, 61, 55, 49, 43, 36, 20, 1,
   162, 155, 148, 142, 133, 127, 121, 115, 108, 102, 96, 90, 84, 77, 71, 65, 59, 53, 46, 30, 1,
   172, 165, 158, 152, 143, 137, 131, 125, 118, 112, 106, 100, 94, 87, 81, 75, 69, 63, 56, 45, 20,
   200, 200, 200, 200, 200, 200, 200, 200, 198, 193, 188, 183, 178, 173, 168, 163, 158, 153, 148, 129, 104
]

def list<int> celt_log2_frac = [
   0, 8, 13, 16, 19, 21, 23, 24, 26, 27, 28, 29, 30, 31, 32, 32, 33, 34, 34, 35, 36, 36, 37, 37
]

def list<int> celt_logn = [
   0, 0, 0, 0, 0, 0, 0, 0, 8, 8, 8, 8, 16, 16, 16, 21, 21, 24, 29, 34, 36
]

def list<int> celt_trim_icdf = [
   126, 124, 119, 109, 87, 41, 19, 9, 4, 2, 0
]

def list<int> celt_spread_icdf = [
   25, 23, 2, 0
]

def list<int> celt_tapset_icdf = [
   2, 1, 0
]

def list<int> celt_tf_select = [
   0, -1, 0, -1, 0, -1, 0, -1,
   0, -1, 0, -2, 1, 0, 1, -1,
   0, -2, 0, -3, 2, 0, 1, -1,
   0, -2, 0, -3, 3, 0, 1, -1
]

def list<int> celt_e_prob = [
   72, 127, 65, 129, 66, 128, 65, 128, 64, 128, 62, 128, 64, 128, 64, 128, 92, 78, 92, 79, 92, 78, 90, 79, 116, 41, 115, 40, 114, 40, 132, 26, 132, 26, 145, 17, 161, 12, 176, 10, 177, 11,
   24, 179, 48, 138, 54, 135, 54, 132, 53, 134, 56, 133, 55, 132, 55, 132, 61, 114, 70, 96, 74, 88, 75, 88, 87, 74, 89, 66, 91, 67, 100, 59, 108, 50, 120, 40, 122, 37, 97, 43, 78, 50,
   83, 78, 84, 81, 88, 75, 86, 74, 87, 71, 90, 73, 93, 74, 93, 74, 109, 40, 114, 36, 117, 34, 117, 34, 143, 17, 145, 18, 146, 19, 162, 12, 165, 10, 178, 7, 189, 6, 190, 8, 177, 9,
   23, 178, 54, 115, 63, 102, 66, 98, 69, 99, 74, 89, 71, 91, 73, 91, 78, 89, 86, 80, 92, 66, 93, 64, 102, 59, 103, 60, 104, 60, 117, 52, 123, 44, 138, 35, 133, 31, 97, 38, 77, 45,
   61, 90, 93, 60, 105, 42, 107, 41, 110, 45, 116, 38, 113, 38, 112, 38, 124, 26, 132, 27, 136, 19, 140, 20, 155, 14, 159, 16, 158, 18, 170, 13, 177, 10, 187, 8, 192, 6, 175, 9, 159, 10,
   21, 178, 59, 110, 71, 86, 75, 85, 84, 83, 91, 66, 88, 73, 87, 72, 92, 75, 98, 72, 105, 58, 107, 54, 115, 52, 114, 55, 112, 56, 129, 51, 132, 40, 150, 33, 140, 29, 98, 35, 77, 42,
   42, 121, 96, 66, 108, 43, 111, 40, 117, 44, 123, 32, 120, 36, 119, 33, 127, 33, 134, 34, 139, 21, 147, 23, 152, 20, 158, 25, 154, 26, 166, 21, 173, 16, 184, 13, 184, 10, 150, 13, 139, 15,
   22, 178, 63, 114, 74, 82, 84, 83, 92, 82, 103, 62, 96, 72, 96, 67, 101, 73, 107, 72, 113, 55, 118, 52, 125, 52, 118, 52, 117, 55, 135, 49, 137, 39, 157, 32, 145, 29, 97, 33, 77, 40
]

def list<int> celt_cache_index = [
   -1, -1, -1, -1, -1, -1, -1, -1, 0, 0, 0, 0, 41, 41, 41, 82, 82, 123, 164, 200, 222,
   0, 0, 0, 0, 0, 0, 0, 0, 41, 41, 41, 41, 123, 123, 123, 164, 164, 240, 266, 283, 295,
   41, 41, 41, 41, 41, 41, 41, 41, 123, 123, 123, 123, 240, 240, 240, 266, 266, 305, 318, 328, 336,
   123, 123, 123, 123, 123, 123, 123, 123, 240, 240, 240, 240, 305, 305, 305, 318, 318, 343, 351, 358, 364,
   240, 240, 240, 240, 240, 240, 240, 240, 305, 305, 305, 305, 343, 343, 343, 351, 351, 370, 376, 382, 387
]

def list<int> celt_cache_bits = [
   40, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
   7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 40, 15, 23, 28, 31, 34, 36, 38, 39, 41, 42, 43, 44, 45, 46,
   47, 47, 49, 50, 51, 52, 53, 54, 55, 55, 57, 58, 59, 60, 61, 62, 63, 63, 65, 66, 67, 68, 69, 70, 71, 71, 40, 20,
   33, 41, 48, 53, 57, 61, 64, 66, 69, 71, 73, 75, 76, 78, 80, 82, 85, 87, 89, 91, 92, 94, 96, 98, 101, 103, 105, 107,
   108, 110, 112, 114, 117, 119, 121, 123, 124, 126, 128, 40, 23, 39, 51, 60, 67, 73, 79, 83, 87, 91, 94, 97, 100, 102, 105, 107,
   111, 115, 118, 121, 124, 126, 129, 131, 135, 139, 142, 145, 148, 150, 153, 155, 159, 163, 166, 169, 172, 174, 177, 179, 35, 28, 49, 65,
   78, 89, 99, 107, 114, 120, 126, 132, 136, 141, 145, 149, 153, 159, 165, 171, 176, 180, 185, 189, 192, 199, 205, 211, 216, 220, 225, 229,
   232, 239, 245, 251, 21, 33, 58, 79, 97, 112, 125, 137, 148, 157, 166, 174, 182, 189, 195, 201, 207, 217, 227, 235, 243, 251, 17, 35,
   63, 86, 106, 123, 139, 152, 165, 177, 187, 197, 206, 214, 222, 230, 237, 250, 25, 31, 55, 75, 91, 105, 117, 128, 138, 146, 154, 161,
   168, 174, 180, 185, 190, 200, 208, 215, 222, 229, 235, 240, 245, 255, 16, 36, 65, 89, 110, 128, 144, 159, 173, 185, 196, 207, 217, 226,
   234, 242, 250, 11, 41, 74, 103, 128, 151, 172, 191, 209, 225, 241, 255, 9, 43, 79, 110, 138, 163, 186, 207, 227, 246, 12, 39, 71,
   99, 123, 144, 164, 182, 198, 214, 228, 241, 253, 9, 44, 81, 113, 142, 168, 192, 214, 235, 255, 7, 49, 90, 127, 160, 191, 220, 247,
   6, 51, 95, 134, 170, 203, 234, 7, 47, 87, 123, 155, 184, 212, 237, 6, 52, 97, 137, 174, 208, 240, 5, 57, 106, 151, 192, 231,
   5, 59, 111, 158, 202, 243, 5, 55, 103, 147, 187, 224, 5, 60, 113, 161, 206, 248, 4, 65, 122, 175, 224, 4, 67, 127, 182, 234
]

def list<int> celt_cache_caps = [
   224, 224, 224, 224, 224, 224, 224, 224, 160, 160, 160, 160, 185, 185, 185, 178, 178, 168, 134, 61, 37,
   224, 224, 224, 224, 224, 224, 224, 224, 240, 240, 240, 240, 207, 207, 207, 198, 198, 183, 144, 66, 40,
   160, 160, 160, 160, 160, 160, 160, 160, 185, 185, 185, 185, 193, 193, 193, 183, 183, 172, 138, 64, 38,
   240, 240, 240, 240, 240, 240, 240, 240, 207, 207, 207, 207, 204, 204, 204, 193, 193, 180, 143, 66, 40,
   185, 185, 185, 185, 185, 185, 185, 185, 193, 193, 193, 193, 193, 193, 193, 183, 183, 172, 138, 65, 39,
   207, 207, 207, 207, 207, 207, 207, 207, 204, 204, 204, 204, 201, 201, 201, 188, 188, 176, 141, 66, 40,
   193, 193, 193, 193, 193, 193, 193, 193, 193, 193, 193, 193, 194, 194, 194, 184, 184, 173, 139, 65, 39,
   204, 204, 204, 204, 204, 204, 204, 204, 201, 201, 201, 201, 198, 198, 198, 187, 187, 175, 140, 66, 40
]

def list<f64> celt_pred_coef = [
   0.8984375, 0.796875, 0.6484375, 0.5
]

def list<f64> celt_beta_coef = [
   0.9200134277, 0.6799926758, 0.3699951172, 0.200012207
]

def list<f64> celt_means = [
   6.4375, 6.25, 5.75, 5.3125, 5.0625,
   4.8125, 4.5, 4.375, 4.875, 4.6875,
   4.5625, 4.4375, 4.875, 4.625, 4.3125,
   4.5, 4.375, 4.625, 4.75, 4.4375,
   3.75, 3.75, 3.75, 3.75, 3.75
]

def list<f64> celt_window = [
   6.7287e-05, 0.0006055135, 0.001681597, 0.0032947962, 0.0054439944, 0.0081276922,
   0.0113440007, 0.0150906332, 0.019364886, 0.0241636354, 0.0294833146, 0.0353199057,
   0.0416689105, 0.0485253483, 0.0558837168, 0.0637379959, 0.072081618, 0.0809074268,
   0.0902077034, 0.0999741107, 0.1101976931, 0.1208688319, 0.1319772899, 0.1435121447,
   0.1554617733, 0.1678138971, 0.1805554926, 0.1936728954, 0.207151711, 0.2209768146,
   0.235132426, 0.2496020794, 0.2643685937, 0.2794141769, 0.2947204113, 0.3102681935,
   0.3260378838, 0.342009306, 0.3581617773, 0.3744740784, 0.3909246325, 0.4074914157,
   0.4241521358, 0.4408842325, 0.4576648474, 0.4744710326, 0.4912797809, 0.5080679655,
   0.5248126388, 0.5414907932, 0.5580797195, 0.5745570064, 0.5909004807, 0.607088387,
   0.6230995059, 0.6389130354, 0.6545089483, 0.669867754, 0.6849707961, 0.6998000741,
   0.7143387198, 0.7285705209, 0.7424804568, 0.7560542226, 0.7692789435, 0.7821425796,
   0.7946342826, 0.8067444563, 0.8184645772, 0.8297873139, 0.840706706, 0.8512178063,
   0.8613169789, 0.8710018396, 0.8802711368, 0.8891248107, 0.8975639939, 0.9055909514,
   0.9132090211, 0.9204226732, 0.9272373915, 0.9336595535, 0.9396965504, 0.9453567266,
   0.9506490827, 0.9555835128, 0.9601706862, 0.9644216895, 0.9683485031, 0.971963346,
   0.9752790332, 0.9783088565, 0.9810661674, 0.9835647941, 0.9858186841, 0.9878419042,
   0.9896485806, 0.9912527204, 0.9926685095, 0.9939097166, 0.9949900508, 0.9959229827,
   0.9967216253, 0.9973987341, 0.9979666471, 0.9984372854, 0.9988219738, 0.9991314411,
   0.9993760586, 0.9995652437, 0.9997079968, 0.9998124838, 0.9998861551, 0.999935627,
   0.999966979, 0.9999851584, 0.999994576, 0.9999985695, 0.9999998212, 1.0
]

def list<f64> celt_comb_gains = [
   0.306640625, 0.2170410156, 0.1296386719,
   0.4638671875, 0.2680664062, 0.0,
   0.7998046875, 0.1000976562, 0.0
]

def list<int> celt_bit_deinterleave = [
   0, 3, 12, 15, 48, 51, 60, 63, 192, 195, 204, 207, 240, 243, 252, 255
]

def list<int> celt_bit_interleave = [
   0, 1, 1, 1, 2, 3, 3, 3, 2, 3, 3, 3, 2, 3, 3, 3
]


;; ---------------------------------------------------------------------------
;; Range decoder (RFC 6716 section 4.1). State is an i64 tbuf: 0 rng, 1 val, 2 rem,
;; 3 offs, 4 end_offs, 5 end_window, 6 nend_bits, 7 nbits_total, 8 storage, 9 ext,
;; 10 base, 11 error.

fn ec_new() any { i64buf_new(16) }

fn _byte(int s, any buf) int {
   def offs = _g(s, 3)
   if offs < _g(s, 8) {
      _s(s, 3, offs + 1)
      return load8(buf, _g(s, 10) + offs)
   }
   0
}

fn _byte_end(int s, any buf) int {
   def e = _g(s, 4)
   if e < _g(s, 8) {
      _s(s, 4, e + 1)
      return load8(buf, _g(s, 10) + _g(s, 8) - e - 1)
   }
   0
}

fn _normalize(int s, any buf) {
   mut rng = _g(s, 0)
   while rng <= 0x800000 {
      _s(s, 7, _g(s, 7) + 8)
      rng = rng << 8
      def old = _g(s, 2)
      def nb = _byte(s, buf)
      _s(s, 2, nb)
      def sym = ((old << 8) | nb) >> 1
      _s(s, 1, ((_g(s, 1) << 8) + (255 - (sym & 255))) & 0x7fffffff)
   }
   _s(s, 0, rng)
}

fn ec_init(any st, any buf, int base, int len) {
   "Starts decoding `len` bytes of `buf` at byte offset `base`."
   def s = int(st)
   _s(s, 8, len)
   _s(s, 10, base)
   _s(s, 3, 0)
   _s(s, 4, 0)
   _s(s, 5, 0)
   _s(s, 6, 0)
   _s(s, 7, 9)
   _s(s, 9, 0)
   _s(s, 11, 0)
   _s(s, 0, 128)
   def r = _byte(s, buf)
   _s(s, 2, r)
   _s(s, 1, 127 - (r >> 1))
   _normalize(s, buf)
}

fn ec_tell(any st) int {
   def s = int(st)
   _g(s, 7) - _ilog(_g(s, 0))
}

fn ec_tell_frac(any st) int {
   def s = int(st)
   def nbits = _g(s, 7) << 3
   mut l = _ilog(_g(s, 0))
   def r = _g(s, 0) >> (l - 16)
   mut b = (r >> 12) - 8
   def c0 = 35733
   def corr = b == 0 ? 35733 : (b == 1 ? 38967 : (b == 2 ? 42495 : (b == 3 ? 46340 : (b == 4 ? 50535 : (b == 5 ? 55109 : (b == 6 ? 60097 : 65535))))))
   if r > corr { b += 1 }
   l = (l << 3) + b
   nbits - l
}

fn ec_decode(any st, int ft) int {
   def s = int(st)
   def ext = _g(s, 0) / ft
   _s(s, 9, ext)
   def q = _g(s, 1) / ext
   ft - (q + 1 < ft ? q + 1 : ft)
}

fn ec_decode_bin(any st, int bits) int {
   def s = int(st)
   def ext = _g(s, 0) >> bits
   _s(s, 9, ext)
   def q = _g(s, 1) / ext
   (1 << bits) - (q + 1 < (1 << bits) ? q + 1 : (1 << bits))
}

fn ec_update(any st, any buf, int fl, int fh, int ft) {
   def s = int(st)
   def ext = _g(s, 9)
   def sub = ext * (ft - fh)
   _s(s, 1, _g(s, 1) - sub)
   if fl > 0 { _s(s, 0, ext * (fh - fl)) } else { _s(s, 0, _g(s, 0) - sub) }
   _normalize(s, buf)
}

fn ec_bit_logp(any st, any buf, int logp) int {
   def s = int(st)
   def r = _g(s, 0)
   def d = _g(s, 1)
   def sp = r >> logp
   if d < sp {
      _s(s, 0, sp)
      _normalize(s, buf)
      return 1
   }
   _s(s, 1, d - sp)
   _s(s, 0, r - sp)
   _normalize(s, buf)
   0
}

;; icdf: i64 tbuf address of the inverse CDF, `off` entries in.
fn ec_icdf(any st, any buf, int icdf, int off, int ftb) int {
   def s = int(st)
   def d = _g(s, 1)
   def r = _g(s, 0) >> ftb
   mut sp = _g(s, 0)
   mut t = sp
   mut ret = -1
   while true {
      t = sp
      ret += 1
      sp = r * load64_i(icdf, (off + ret) * 8)
      if d >= sp { break }
   }
   _s(s, 1, d - sp)
   _s(s, 0, t - sp)
   _normalize(s, buf)
   ret
}

fn ec_bits(any st, any buf, int nbits) int {
   def s = int(st)
   mut window = _g(s, 5)
   mut avail = _g(s, 6)
   if avail < nbits {
      while true {
         window = window | (_byte_end(s, buf) << avail)
         avail += 8
         if avail > 24 { break }
      }
   }
   def ret = window & ((1 << nbits) - 1)
   _s(s, 5, window >> nbits)
   _s(s, 6, avail - nbits)
   _s(s, 7, _g(s, 7) + nbits)
   ret
}

fn ec_uint(any st, any buf, int ftin) int {
   mut ft = ftin - 1
   mut ftb = _ilog(ft)
   if ftb > 8 {
      ftb -= 8
      def ft1 = (ft >> ftb) + 1
      def sv = ec_decode(st, ft1)
      ec_update(st, buf, sv, sv + 1, ft1)
      def t = (sv << ftb) | ec_bits(st, buf, ftb)
      if t <= ft { return t }
      _s(int(st), 11, 1)
      return ft
   }
   ft += 1
   def sv = ec_decode(st, ft)
   ec_update(st, buf, sv, sv + 1, ft)
   sv
}

;; Laplace-distributed signed value (CELT coarse energy); fs0 and decay are Q15/Q14.
fn ec_laplace(any st, any buf, int fs0, int decay) int {
   mut fs = fs0
   mut val = 0
   def fm = ec_decode_bin(st, 15)
   mut fl = 0
   if fm >= fs {
      val += 1
      fl = fs
      def ft = 32768 - 32 - fs
      fs = ((ft * (16384 - decay)) >> 15) + 1
      while fs > 1 && fm >= fl + 2 * fs {
         fs = fs * 2
         fl += fs
         fs = (((fs - 2) * decay) >> 15) + 1
         val += 1
      }
      if fs <= 1 {
         def di = (fm - fl) >> 1
         val += di
         fl += 2 * di
      }
      if fm < fl + fs { val = -val } else { fl += fs }
   }
   def hi = fl + fs < 32768 ? fl + fs : 32768
   ec_update(st, buf, fl, hi, 32768)
   val
}

;; ---------------------------------------------------------------------------
;; CELT layer

def f64 _PI = 3.14159265358979323846
def _NB = 21
def _BUF = 2048
def _OVL = 120
def _BITRES = 3

@inline
fn _g(int p, int i) int { load64_i(p, i * 8) }

@inline
fn _s(int p, int i, int v) { store64_i(p, v, i * 8) }

@inline
fn _f(int p, int i) float { load64_f64(p, i * 8) }

@inline
fn _fw(int p, int i, float v) { store64_f64(p, v, i * 8) }

;; ---------------------------------------------------------------------------
;; Tables: converted once into raw tbufs, addressed through _tb().

mut _TB = 0
mut _KEEP = []

fn _ibuf(any l) int {
   def n = l.len
   def b = i64buf_new(n + 1)
   mut i = 0
   while i < n { i64buf_store(b, i, int(l[i])) i += 1 }
   _KEEP = _KEEP.append(b)
   int(b)
}

fn _fbuf(any l) int {
   def n = l.len
   def b = f64buf_new(n + 1)
   mut i = 0
   while i < n { f64buf_store(b, i, float(l[i])) i += 1 }
   _KEEP = _KEEP.append(b)
   int(b)
}

def _T_EBAND = 0
def _T_ALLOC = 1
def _T_LOG2F = 2
def _T_LOGN = 3
def _T_TRIM = 4
def _T_SPREAD = 5
def _T_TAPSET = 6
def _T_TFSEL = 7
def _T_EPROB = 8
def _T_CIDX = 9
def _T_CBITS = 10
def _T_CCAPS = 11
def _T_PRED = 12
def _T_BETA = 13
def _T_MEANS = 14
def _T_WIN = 15
def _T_GAINS = 16
def _T_BDE = 17
def _T_BIN = 18
def _T_ORDERY = 19
def _T_PVQU = 20
def _T_EXP2 = 21
def _T_SMALL = 22
def _PVQ_ROWS = 200
def _PVQ_COLS = 132

fn _tb(int i) int {
   if _TB == 0 {
      mut t = []
      t = t.append(_ibuf(celt_eband5ms))
      t = t.append(_ibuf(celt_band_alloc))
      t = t.append(_ibuf(celt_log2_frac))
      t = t.append(_ibuf(celt_logn))
      t = t.append(_ibuf(celt_trim_icdf))
      t = t.append(_ibuf(celt_spread_icdf))
      t = t.append(_ibuf(celt_tapset_icdf))
      t = t.append(_ibuf(celt_tf_select))
      t = t.append(_ibuf(celt_e_prob))
      t = t.append(_ibuf(celt_cache_index))
      t = t.append(_ibuf(celt_cache_bits))
      t = t.append(_ibuf(celt_cache_caps))
      t = t.append(_fbuf(celt_pred_coef))
      t = t.append(_fbuf(celt_beta_coef))
      t = t.append(_fbuf(celt_means))
      t = t.append(_fbuf(celt_window))
      t = t.append(_fbuf(celt_comb_gains))
      t = t.append(_ibuf(celt_bit_deinterleave))
      t = t.append(_ibuf(celt_bit_interleave))
      t = t.append(_ibuf([1, 0, 3, 0, 2, 1, 7, 0, 4, 3, 6, 1, 5, 2, 15, 0, 8, 7, 12, 3, 11, 4, 14, 1, 9, 6, 13, 2, 10, 5]))
      ;; U(n, k) = U(n-1, k) + U(n, k-1) + U(n-1, k-1), U(0, 0) = 1, U(n, 0) = 0
      def u = i64buf_new(_PVQ_ROWS * _PVQ_COLS)
      mut n = 0
      while n < _PVQ_ROWS {
         mut k = 0
         while k < _PVQ_COLS {
            mut v = 0
            if n == 0 { v = k == 0 ? 1 : 0 }
            elif k == 0 { v = 0 }
            else { v = load64_i(int(u), ((n - 1) * _PVQ_COLS + k) * 8) + load64_i(int(u), (n * _PVQ_COLS + k - 1) * 8) + load64_i(int(u), ((n - 1) * _PVQ_COLS + k - 1) * 8) }
            i64buf_store(u, n * _PVQ_COLS + k, v)
            k += 1
         }
         n += 1
      }
      _KEEP = _KEEP.append(u)
      t = t.append(int(u))
      t = t.append(_ibuf([16384, 17866, 19483, 21247, 23170, 25267, 27554, 30048]))
      t = t.append(_ibuf([2, 1, 0]))
      _TB = t
   }
   int(_TB[i])
}

;; ---------------------------------------------------------------------------
;; Small helpers

fn _lcg(int seed) int { (1664525 * seed + 1013904223) & 0xffffffff }

fn _udiv(int a, int b) int { a / b }

fn _exp2(float x) float { exp(x * 0.6931471805599453) }

fn _frac16(int a, int b) int { (16384 + a * b) >> 15 }

fn _ilog(int x) int {
   mut n = 0
   mut v = x
   while v > 0 { n += 1 v = v >> 1 }
   n
}

fn _isqrt(int n) int {
   mut r = int(sqrt(float(n)))
   while r * r > n { r -= 1 }
   while (r + 1) * (r + 1) <= n { r += 1 }
   r
}

fn _bitexact_cos(int x) int {
   def x2 = (4096 + x * x) >> 13
   def r = (32767 - x2) + _frac16(x2, -7651 + _frac16(x2, 8277 + _frac16(-626, x2)))
   1 + r
}

fn _bitexact_log2tan(int isin, int icos) int {
   def lc = _ilog(icos)
   def ls = _ilog(isin)
   def c = icos << (15 - lc)
   def sn = isin << (15 - ls)
   (ls - lc) * 2048 + _frac16(sn, _frac16(sn, -2597) + 7932) - _frac16(c, _frac16(c, -2597) + 7932)
}

fn _renorm(int x, int n, float gain) {
   mut e = 1e-15
   mut i = 0
   while i < n { def v = _f(x, i) e += v * v i += 1 }
   def g = gain / sqrt(e)
   i = 0
   while i < n { _fw(x, i, _f(x, i) * g) i += 1 }
}

;; ---------------------------------------------------------------------------
;; Energy

fn _unquant_coarse(any est, any eb, int old, int intra, int c, int lm, int start, int end) {
   def pe = _tb(_T_EPROB) + (lm * 2 + intra) * 42 * 8
   mut coef = 0.0
   mut beta = 0.0
   if intra != 0 { beta = 4915.0 / 32768.0 }
   else {
      beta = _f(_tb(_T_BETA), lm)
      coef = _f(_tb(_T_PRED), lm)
   }
   def prev = f64buf_new(2)
   _fw(int(prev), 0, 0.0)
   _fw(int(prev), 1, 0.0)
   def budget = ec_storage(est) * 8
   mut i = start
   while i < end {
      mut ch = 0
      while ch < c {
         def tell = ec_tell(est)
         mut qi = 0
         if budget - tell >= 15 {
            def pi = 2 * (i < 20 ? i : 20)
            qi = ec_laplace(est, eb, _g(pe, pi) << 7, _g(pe, pi + 1) << 6)
         } elif budget - tell >= 2 {
            qi = ec_icdf(est, eb, _tb(_T_SMALL), 0, 2)
            qi = (qi >> 1) ^ (0 - (qi & 1))
         } elif budget - tell >= 1 { qi = 0 - ec_bit_logp(est, eb, 1) }
         else { qi = -1 }
         def q = float(qi)
         mut o = _f(old, i + ch * _NB)
         if o < -9.0 { o = -9.0 }
         def pv = _f(int(prev), ch)
         _fw(old, i + ch * _NB, coef * o + pv + q)
         _fw(int(prev), ch, pv + q - beta * q)
         ch += 1
      }
      i += 1
   }
}

fn ec_storage(any est) int { _g(int(est), 8) }

fn _unquant_fine(any est, any eb, int old, int fine, int c, int start, int end) {
   mut i = start
   while i < end {
      def fq = _g(fine, i)
      if fq > 0 {
         mut ch = 0
         while ch < c {
            def q2 = ec_bits(est, eb, fq)
            def off = (float(q2) + 0.5) * float(1 << (14 - fq)) * (1.0 / 16384.0) - 0.5
            _fw(old, i + ch * _NB, _f(old, i + ch * _NB) + off)
            ch += 1
         }
      }
      i += 1
   }
}

fn _unquant_finalise(any est, any eb, int old, int fine, int prio, int bits_left, int c, int start, int end) {
   mut left = bits_left
   mut p = 0
   while p < 2 {
      mut i = start
      while i < end && left >= c {
         if _g(fine, i) < 8 && _g(prio, i) == p {
            mut ch = 0
            while ch < c {
               def q2 = ec_bits(est, eb, 1)
               def off = (float(q2) - 0.5) * float(1 << (14 - _g(fine, i) - 1)) * (1.0 / 16384.0)
               _fw(old, i + ch * _NB, _f(old, i + ch * _NB) + off)
               left -= 1
               ch += 1
            }
         }
         i += 1
      }
      p += 1
   }
}

;; ---------------------------------------------------------------------------
;; Bit allocation

fn _bits2pulses(int lm, int band, int bits) int {
   def cidx = _tb(_T_CIDX)
   def cb = _tb(_T_CBITS)
   def cache = cb + _g(cidx, (lm + 1) * _NB + band) * 8
   mut lo = 0
   mut hi = _g(cache, 0)
   def bb = bits - 1
   mut i = 0
   while i < 6 {
      def mid = (lo + hi + 1) >> 1
      if _g(cache, mid) >= bb { hi = mid } else { lo = mid }
      i += 1
   }
   def lov = lo == 0 ? -1 : _g(cache, lo)
   if bb - lov <= _g(cache, hi) - bb { return lo }
   hi
}

fn _pulses2bits(int lm, int band, int pulses) int {
   if pulses == 0 { return 0 }
   def cache = _tb(_T_CBITS) + _g(_tb(_T_CIDX), (lm + 1) * _NB + band) * 8
   _g(cache, pulses) + 1
}

fn _get_pulses(int i) int { i < 8 ? i : (8 + (i & 7)) << ((i >> 3) - 1) }

;; Returns coded bands; outputs intensity (slot 0) and dual_stereo (slot 1) and balance (slot 2) in `o`.
fn _alloc(any est, any eb, int start, int end, int offsets, int cap, int trim, int total_in, int pulses, int ebits, int prio, int c, int lm, int o, int scratch) int {
   def eband = _tb(_T_EBAND)
   def alloc = _tb(_T_ALLOC)
   def log2f = _tb(_T_LOG2F)
   def logn = _tb(_T_LOGN)
   mut total = total_in < 0 ? 0 : total_in
   mut skip_start = start
   def skip_rsv = total >= 8 ? 8 : 0
   total -= skip_rsv
   mut inten_rsv = 0
   mut dual_rsv = 0
   if c == 2 {
      inten_rsv = _g(log2f, end - start)
      if inten_rsv > total { inten_rsv = 0 }
      else {
         total -= inten_rsv
         dual_rsv = total >= 8 ? 8 : 0
         total -= dual_rsv
      }
   }
   def bits1 = scratch
   def bits2 = scratch + 8 * 24
   def thresh = scratch + 8 * 48
   def trimoff = scratch + 8 * 72
   def bits = scratch + 8 * 96
   mut j = start
   while j < end {
      def w = _g(eband, j + 1) - _g(eband, j)
      def t1 = c << _BITRES
      def t2 = (3 * w << lm << _BITRES) >> 4
      _s(thresh, j, t1 > t2 ? t1 : t2)
      _s(trimoff, j, (c * w * (trim - 5 - lm) * (end - j - 1) * (1 << (lm + _BITRES))) >> 6)
      j += 1
   }
   mut lo = 1
   mut hi = 10
   while lo <= hi {
      def mid = (lo + hi) >> 1
      mut psum = 0
      mut done = false
      j = end - 1
      while j >= start {
         def w = _g(eband, j + 1) - _g(eband, j)
         mut bj = c * w * _g(alloc, mid * _NB + j) << lm >> 2
         if bj > 0 { bj = bj + _g(trimoff, j) if bj < 0 { bj = 0 } }
         bj += _g(offsets, j)
         if bj >= _g(thresh, j) || done {
            done = true
            psum += bj < _g(cap, j) ? bj : _g(cap, j)
         } elif bj >= (c << _BITRES) { psum += c << _BITRES }
         j -= 1
      }
      if psum > total { hi = mid - 1 } else { lo = mid + 1 }
   }
   hi = lo
   lo -= 1
   j = start
   while j < end {
      def w = _g(eband, j + 1) - _g(eband, j)
      mut b1 = c * w * _g(alloc, lo * _NB + j) << lm >> 2
      mut b2 = hi >= 11 ? _g(cap, j) : (c * w * _g(alloc, hi * _NB + j) << lm >> 2)
      if b1 > 0 { b1 = b1 + _g(trimoff, j) if b1 < 0 { b1 = 0 } }
      if b2 > 0 { b2 = b2 + _g(trimoff, j) if b2 < 0 { b2 = 0 } }
      if lo > 0 { b1 += _g(offsets, j) }
      b2 += _g(offsets, j)
      if _g(offsets, j) > 0 { skip_start = j }
      b2 = b2 - b1
      if b2 < 0 { b2 = 0 }
      _s(bits1, j, b1)
      _s(bits2, j, b2)
      j += 1
   }
   ;; interp_bits2pulses
   def floor_b = c << _BITRES
   mut lo2 = 0
   mut hi2 = 64
   mut it = 0
   while it < 6 {
      def mid = (lo2 + hi2) >> 1
      mut psum = 0
      mut done = false
      j = end - 1
      while j >= start {
         def tmp = _g(bits1, j) + ((mid * _g(bits2, j)) >> 6)
         if tmp >= _g(thresh, j) || done {
            done = true
            psum += tmp < _g(cap, j) ? tmp : _g(cap, j)
         } elif tmp >= floor_b { psum += floor_b }
         j -= 1
      }
      if psum > total { hi2 = mid } else { lo2 = mid }
      it += 1
   }
   mut psum = 0
   mut done = false
   j = end - 1
   while j >= start {
      mut tmp = _g(bits1, j) + ((lo2 * _g(bits2, j)) >> 6)
      if tmp < _g(thresh, j) && !done {
         if tmp >= floor_b { tmp = floor_b } else { tmp = 0 }
      } else { done = true }
      if tmp > _g(cap, j) { tmp = _g(cap, j) }
      _s(bits, j, tmp)
      psum += tmp
      j -= 1
   }
   mut coded = end
   mut tot2 = total
   while true {
      j = coded - 1
      if j <= skip_start {
         tot2 += skip_rsv
         break
      }
      mut left = tot2 - psum
      def span = _g(eband, coded) - _g(eband, start)
      def percoeff = left / span
      left -= span * percoeff
      def rem = left - (_g(eband, j) - _g(eband, start))
      def band_w = _g(eband, coded) - _g(eband, j)
      mut band_bits = _g(bits, j) + percoeff * band_w + (rem > 0 ? rem : 0)
      def thr = _g(thresh, j) > floor_b + 8 ? _g(thresh, j) : floor_b + 8
      if band_bits >= thr {
         if ec_bit_logp(est, eb, 1) != 0 { break }
         psum += 8
         band_bits -= 8
      }
      psum -= _g(bits, j) + inten_rsv
      if inten_rsv > 0 { inten_rsv = _g(log2f, j - start) }
      psum += inten_rsv
      if band_bits >= floor_b {
         psum += floor_b
         _s(bits, j, floor_b)
      } else { _s(bits, j, 0) }
      coded -= 1
   }
   total = tot2
   mut intensity = 0
   if inten_rsv > 0 { intensity = start + ec_uint(est, eb, coded + 1 - start) }
   if intensity <= start {
      total += dual_rsv
      dual_rsv = 0
   }
   mut dual = 0
   if dual_rsv > 0 { dual = ec_bit_logp(est, eb, 1) }
   mut left = total - psum
   def span2 = _g(eband, coded) - _g(eband, start)
   def percoeff2 = left / span2
   left -= span2 * percoeff2
   j = start
   while j < coded { _s(bits, j, _g(bits, j) + percoeff2 * (_g(eband, j + 1) - _g(eband, j))) j += 1 }
   j = start
   while j < coded {
      def w = _g(eband, j + 1) - _g(eband, j)
      def tmp = left < w ? left : w
      _s(bits, j, _g(bits, j) + tmp)
      left -= tmp
      j += 1
   }
   mut balance = 0
   def stereo = c > 1 ? 1 : 0
   j = start
   while j < coded {
      def n0 = _g(eband, j + 1) - _g(eband, j)
      def n = n0 << lm
      def bit = _g(bits, j) + balance
      mut excess = 0
      if n > 1 {
         excess = bit - _g(cap, j)
         if excess < 0 { excess = 0 }
         _s(bits, j, bit - excess)
         def den = c * n + ((c == 2 && n > 2 && dual == 0 && j < intensity) ? 1 : 0)
         def nclogn = den * (_g(logn, j) + (lm << _BITRES))
         mut offset = (nclogn >> 1) - den * 21
         if n == 2 { offset += (den << _BITRES) >> 2 }
         if _g(bits, j) + offset < ((den * 2) << _BITRES) { offset += nclogn >> 2 }
         elif _g(bits, j) + offset < ((den * 3) << _BITRES) { offset += nclogn >> 3 }
         mut eb2 = _g(bits, j) + offset + (den << (_BITRES - 1))
         if eb2 < 0 { eb2 = 0 }
         eb2 = (eb2 / den) >> _BITRES
         if c * eb2 > (_g(bits, j) >> _BITRES) { eb2 = _g(bits, j) >> stereo >> _BITRES }
         if eb2 > 8 { eb2 = 8 }
         _s(ebits, j, eb2)
         _s(prio, j, (eb2 * (den << _BITRES)) >= _g(bits, j) + offset ? 1 : 0)
         _s(bits, j, _g(bits, j) - ((c * eb2) << _BITRES))
      } else {
         excess = bit - (c << _BITRES)
         if excess < 0 { excess = 0 }
         _s(bits, j, bit - excess)
         _s(ebits, j, 0)
         _s(prio, j, 1)
      }
      if excess > 0 {
         def room = 8 - _g(ebits, j)
         def want = excess >> (stereo + _BITRES)
         def extra_fine = want < room ? want : room
         _s(ebits, j, _g(ebits, j) + extra_fine)
         def extra_bits = (extra_fine * c) << _BITRES
         _s(prio, j, extra_bits >= excess - balance ? 1 : 0)
         excess -= extra_bits
      }
      balance = excess
      _s(pulses, j, _g(bits, j))
      j += 1
   }
   _s(o, 2, balance)
   while j < end {
      _s(ebits, j, _g(bits, j) >> stereo >> _BITRES)
      _s(pulses, j, 0)
      _s(prio, j, _g(ebits, j) < 1 ? 1 : 0)
      j += 1
   }
   _s(o, 0, intensity)
   _s(o, 1, dual)
   coded
}

;; ---------------------------------------------------------------------------
;; PVQ

fn _pvq_v(int n, int k) int {
   def u = _tb(_T_PVQU)
   _g(u, n * _PVQ_COLS + k) + _g(u, n * _PVQ_COLS + k + 1)
}

;; Decodes pulse vector y[0..n) from index i; returns sum of squares.
fn _cwrsi(int n0, int k0, int idx, int y) int {
   def u = _tb(_T_PVQU)
   mut n = n0
   mut k = k0
   mut i = idx
   mut yy = 0
   mut yp = 0
   while n > 2 {
      if k >= n {
         def row = n * _PVQ_COLS
         mut p = _g(u, row + k + 1)
         def s = i >= p ? -1 : 0
         i -= p & s
         def kk = k
         def q = _g(u, row + n)
         if q > i {
            k = n
            while true {
               k -= 1
               p = _g(u, k * _PVQ_COLS + n)
               if p <= i { break }
            }
         } else {
            p = _g(u, row + k)
            while p > i { k -= 1 p = _g(u, row + k) }
         }
         i -= p
         def val = (kk - k + s) ^ s
         _s(y, yp, val)
         yp += 1
         yy += val * val
      } else {
         mut p = _g(u, k * _PVQ_COLS + n)
         def q = _g(u, (k + 1) * _PVQ_COLS + n)
         if p <= i && i < q {
            i -= p
            _s(y, yp, 0)
            yp += 1
         } else {
            def s = i >= q ? -1 : 0
            i -= q & s
            def kk = k
            while true {
               k -= 1
               p = _g(u, k * _PVQ_COLS + n)
               if p <= i { break }
            }
            i -= p
            def val = (kk - k + s) ^ s
            _s(y, yp, val)
            yp += 1
            yy += val * val
         }
      }
      n -= 1
   }
   def p2 = 2 * k + 1
   def s2 = i >= p2 ? -1 : 0
   i -= p2 & s2
   def kk2 = k
   k = (i + 1) >> 1
   if k != 0 { i -= 2 * k - 1 }
   def val2 = (kk2 - k + s2) ^ s2
   _s(y, yp, val2)
   yp += 1
   yy += val2 * val2
   def s3 = 0 - i
   def val3 = (k + s3) ^ s3
   _s(y, yp, val3)
   yy += val3 * val3
   yy
}

fn _exp_rot1(int x, int len, int stride, float c, float s) {
   def ms = 0.0 - s
   mut i = 0
   while i < len - stride {
      def x1 = _f(x, i)
      def x2 = _f(x, i + stride)
      _fw(x, i + stride, c * x2 + s * x1)
      _fw(x, i, c * x1 + ms * x2)
      i += 1
   }
   i = len - 2 * stride - 1
   while i >= 0 {
      def x1 = _f(x, i)
      def x2 = _f(x, i + stride)
      _fw(x, i + stride, c * x2 + s * x1)
      _fw(x, i, c * x1 + ms * x2)
      i -= 1
   }
}

fn _exp_rotation(int x, int len, int dir, int stride, int k, int spread) {
   if 2 * k >= len || spread == 0 { return }
   def factor = spread == 1 ? 15 : (spread == 2 ? 10 : 5)
   def gain = float(len) / float(len + factor * k)
   def theta = 0.5 * gain * gain
   def c = cos(0.5 * _PI * theta)
   def s = cos(0.5 * _PI * (1.0 - theta))
   mut stride2 = 0
   if len >= 8 * stride {
      stride2 = 1
      while (stride2 * stride2 + stride2) * stride + (stride >> 2) < len { stride2 += 1 }
   }
   def l = len / stride
   mut i = 0
   while i < stride {
      if dir < 0 {
         if stride2 != 0 { _exp_rot1(x + i * l * 8, l, stride2, s, c) }
         _exp_rot1(x + i * l * 8, l, 1, c, s)
      } else {
         _exp_rot1(x + i * l * 8, l, 1, c, s)
         if stride2 != 0 { _exp_rot1(x + i * l * 8, l, stride2, s, c) }
      }
      i += 1
   }
}

fn _alg_unquant(any est, any eb, int x, int n, int k, int spread, int b, float gain, int scratch) int {
   def idx = ec_uint(est, eb, _pvq_v(n, k))
   def iy = scratch
   def ryy = _cwrsi(n, k, idx, iy)
   def g = gain / sqrt(float(ryy))
   mut i = 0
   while i < n { _fw(x, i, g * float(_g(iy, i))) i += 1 }
   _exp_rotation(x, n, -1, b, k, spread)
   if b <= 1 { return 1 }
   def n0 = n / b
   mut mask = 0
   i = 0
   while i < b {
      mut tmp = 0
      mut j = 0
      while j < n0 { tmp = tmp | _g(iy, i * n0 + j) j += 1 }
      if tmp != 0 { mask = mask | (1 << i) }
      i += 1
   }
   mask
}

;; ---------------------------------------------------------------------------
;; Band shape decoding

fn _haar1(int x, int n0, int stride) {
   def h = n0 >> 1
   mut i = 0
   while i < stride {
      mut j = 0
      while j < h {
         def t1 = 0.70710678 * _f(x, stride * 2 * j + i)
         def t2 = 0.70710678 * _f(x, stride * (2 * j + 1) + i)
         _fw(x, stride * 2 * j + i, t1 + t2)
         _fw(x, stride * (2 * j + 1) + i, t1 - t2)
         j += 1
      }
      i += 1
   }
}

fn _interleave_hadamard(int x, int n0, int stride, int hadamard, int tmp) {
   def n = n0 * stride
   def ord = _tb(_T_ORDERY) + (stride - 2) * 8
   mut i = 0
   while i < stride {
      mut j = 0
      while j < n0 {
         def dst = hadamard != 0 ? _g(ord, i) * n0 + j : i * n0 + j
         _fw(tmp, dst, _f(x, j * stride + i))
         j += 1
      }
      i += 1
   }
   i = 0
   while i < n { _fw(x, i, _f(tmp, i)) i += 1 }
}

fn _deinterleave_hadamard(int x, int n0, int stride, int hadamard, int tmp) {
   def n = n0 * stride
   def ord = _tb(_T_ORDERY) + (stride - 2) * 8
   mut i = 0
   while i < stride {
      mut j = 0
      while j < n0 {
         def src = hadamard != 0 ? _g(ord, i) * n0 + j : i * n0 + j
         _fw(tmp, j * stride + i, _f(x, src))
         j += 1
      }
      i += 1
   }
   i = 0
   while i < n { _fw(x, i, _f(tmp, i)) i += 1 }
}

;; Band context slots in q: 0 remaining_bits, 1 seed, 2 band index, 3 intensity,
;; 4 spread, 5 tf_change, 6 LM (frame), 7 disable_inv, 8 scratch address,
;; 9 scratch2 address, 10 pvq scratch, 11 theta out: imid, 12 iside, 13 delta,
;; 14 itheta, 15 qalloc, 16 inv.

fn _compute_qn(int n, int b, int offset, int pulse_cap, int stereo) int {
   def e2 = _tb(_T_EXP2)
   mut n2 = 2 * n - 1
   if stereo != 0 && n == 2 { n2 -= 1 }
   mut qb = (b + n2 * offset) / n2
   def l1 = b - pulse_cap - (4 << _BITRES)
   if l1 < qb { qb = l1 }
   if (8 << _BITRES) < qb { qb = 8 << _BITRES }
   if qb < ((1 << _BITRES) >> 1) { return 1 }
   def qn = _g(e2, qb & 7) >> (14 - (qb >> _BITRES))
   ((qn + 1) >> 1) << 1
}

;; Decodes theta; updates b through slot 17, fill through slot 18.
fn _compute_theta(any est, any eb, int q, int n, int bits, int bb, int b0, int lm, int stereo, int fill) int {
   def i = _g(q, 2)
   def intensity = _g(q, 3)
   def pulse_cap = _g(_tb(_T_LOGN), i) + lm * (1 << _BITRES)
   def offset = (pulse_cap >> 1) - ((stereo != 0 && n == 2) ? 16 : 4)
   mut qn = _compute_qn(n, bits, offset, pulse_cap, stereo)
   if stereo != 0 && i >= intensity { qn = 1 }
   def tell = ec_tell_frac(est)
   mut itheta = 0
   mut inv = 0
   if qn != 1 {
      if stereo != 0 && n > 2 {
         def p0 = 3
         def x0 = qn / 2
         def ft = p0 * (x0 + 1) + x0
         def fs = ec_decode(est, ft)
         mut x = 0
         if fs < (x0 + 1) * p0 { x = fs / p0 } else { x = x0 + 1 + (fs - (x0 + 1) * p0) }
         def fl = x <= x0 ? p0 * x : (x - 1 - x0) + (x0 + 1) * p0
         def fh = x <= x0 ? p0 * (x + 1) : (x - x0) + (x0 + 1) * p0
         ec_update(est, eb, fl, fh, ft)
         itheta = x
      } elif b0 > 1 || stereo != 0 {
         itheta = ec_uint(est, eb, qn + 1)
      } else {
         def half = qn >> 1
         def ft = (half + 1) * (half + 1)
         def fm = ec_decode(est, ft)
         mut fs = 0
         mut fl = 0
         if fm < (half * (half + 1)) >> 1 {
            itheta = (_isqrt(8 * fm + 1) - 1) >> 1
            fs = itheta + 1
            fl = (itheta * (itheta + 1)) >> 1
         } else {
            itheta = (2 * (qn + 1) - _isqrt(8 * (ft - fm - 1) + 1)) >> 1
            fs = qn + 1 - itheta
            fl = ft - (((qn + 1 - itheta) * (qn + 2 - itheta)) >> 1)
         }
         ec_update(est, eb, fl, fl + fs, ft)
      }
      itheta = (itheta * 16384) / qn
   } elif stereo != 0 {
      if bits > (2 << _BITRES) && _g(q, 0) > (2 << _BITRES) { inv = ec_bit_logp(est, eb, 2) }
      if _g(q, 7) != 0 { inv = 0 }
      itheta = 0
   }
   def qalloc = ec_tell_frac(est) - tell
   _s(q, 17, bits - qalloc)
   mut f = fill
   mut imid = 0
   mut iside = 0
   mut delta = 0
   if itheta == 0 {
      imid = 32767
      iside = 0
      f = f & ((1 << bb) - 1)
      delta = -16384
   } elif itheta == 16384 {
      imid = 0
      iside = 32767
      f = f & (((1 << bb) - 1) << bb)
      delta = 16384
   } else {
      imid = _bitexact_cos(itheta)
      iside = _bitexact_cos(16384 - itheta)
      delta = _frac16((n - 1) << 7, _bitexact_log2tan(iside, imid))
   }
   _s(q, 11, imid)
   _s(q, 12, iside)
   _s(q, 13, delta)
   _s(q, 14, itheta)
   _s(q, 15, qalloc)
   _s(q, 16, inv)
   _s(q, 18, f)
   f
}

fn _band_n1(any est, any eb, int q, int x, int y, int b, int lowband_out) int {
   mut c = 0
   mut xp = x
   mut bb = b
   while c < (y != 0 ? 2 : 1) {
      mut sign = 0
      if _g(q, 0) >= 8 {
         sign = ec_bits(est, eb, 1)
         _s(q, 0, _g(q, 0) - 8)
         bb -= 8
      }
      _fw(xp, 0, sign != 0 ? -1.0 : 1.0)
      xp = y
      c += 1
   }
   if lowband_out != 0 { _fw(lowband_out, 0, _f(x, 0)) }
   1
}

fn _quant_partition(any est, any eb, int q, int x, int n, int b, int bb, int lowband, int lm, float gain, int fill) int {
   def i = _g(q, 2)
   def cache = _tb(_T_CBITS) + _g(_tb(_T_CIDX), (lm + 1) * _NB + i) * 8
   def b0 = bb
   mut cm = 0
   if lm != -1 && b > _g(cache, _g(cache, 0)) + 12 && n > 2 {
      def nh = n >> 1
      def y = x + nh * 8
      mut f = fill
      mut blocks = bb
      if blocks == 1 { f = (f & 1) | (f << 1) }
      blocks = (blocks + 1) >> 1
      def lm2 = lm - 1
      _compute_theta(est, eb, q, nh, b, blocks, b0, lm2, 0, f)
      def imid = _g(q, 11)
      def iside = _g(q, 12)
      mut delta = _g(q, 13)
      def itheta = _g(q, 14)
      def qalloc = _g(q, 15)
      f = _g(q, 18)
      def bnew = _g(q, 17)
      def mid = float(imid) / 32768.0
      def side = float(iside) / 32768.0
      if b0 > 1 && (itheta & 0x3fff) != 0 {
         if itheta > 8192 { delta = delta - (delta >> (4 - lm2 - 1 + 1)) }
         else {
            def alt = delta + ((nh << _BITRES) >> (5 - lm2 - 1 + 1))
            delta = alt < 0 ? alt : 0
         }
      }
      mut mbits = (bnew - delta) / 2
      if mbits > bnew { mbits = bnew }
      if mbits < 0 { mbits = 0 }
      mut sbits = bnew - mbits
      _s(q, 0, _g(q, 0) - qalloc)
      def next_low = lowband != 0 ? lowband + nh * 8 : 0
      def rebalance0 = _g(q, 0)
      if mbits >= sbits {
         cm = _quant_partition(est, eb, q, x, nh, mbits, blocks, lowband, lm2, gain * mid, f)
         def rebalance = mbits - (rebalance0 - _g(q, 0))
         if rebalance > (3 << _BITRES) && itheta != 0 { sbits += rebalance - (3 << _BITRES) }
         cm = cm | (_quant_partition(est, eb, q, y, nh, sbits, blocks, next_low, lm2, gain * side, f >> blocks) << (b0 >> 1))
      } else {
         cm = _quant_partition(est, eb, q, y, nh, sbits, blocks, next_low, lm2, gain * side, f >> blocks) << (b0 >> 1)
         def rebalance = sbits - (rebalance0 - _g(q, 0))
         if rebalance > (3 << _BITRES) && itheta != 16384 { mbits += rebalance - (3 << _BITRES) }
         cm = cm | _quant_partition(est, eb, q, x, nh, mbits, blocks, lowband, lm2, gain * mid, f)
      }
   } else {
      mut qq = _bits2pulses(lm, i, b)
      mut curr = _pulses2bits(lm, i, qq)
      _s(q, 0, _g(q, 0) - curr)
      while _g(q, 0) < 0 && qq > 0 {
         _s(q, 0, _g(q, 0) + curr)
         qq -= 1
         curr = _pulses2bits(lm, i, qq)
         _s(q, 0, _g(q, 0) - curr)
      }
      if qq != 0 {
         cm = _alg_unquant(est, eb, x, n, _get_pulses(qq), _g(q, 4), bb, gain, _g(q, 10))
      } else {
         def cm_mask = (1 << bb) - 1
         def ff = fill & cm_mask
         if ff == 0 {
            mut j = 0
            while j < n { _fw(x, j, 0.0) j += 1 }
         } else {
            mut seed = _g(q, 1)
            if lowband == 0 {
               mut j = 0
               while j < n {
                  seed = _lcg(seed)
                  mut sv = seed
                  if sv >= 0x80000000 { sv -= 0x100000000 }
                  _fw(x, j, float(sv >> 20))
                  j += 1
               }
               cm = cm_mask
            } else {
               mut j = 0
               while j < n {
                  seed = _lcg(seed)
                  def tmp = (seed & 0x8000) != 0 ? (1.0 / 256.0) : (-1.0 / 256.0)
                  _fw(x, j, _f(lowband, j) + tmp)
                  j += 1
               }
               cm = ff
            }
            _s(q, 1, seed)
            _renorm(x, n, gain)
         }
      }
   }
   cm
}

fn _quant_band(any est, any eb, int q, int x, int n, int b, int bb, int lowband_in, int lm, int lowband_out, float gain, int scratch, int fill_in) int {
   def n0 = n
   mut nb = n
   mut blocks = bb
   def long_blocks = bb == 1
   mut fill = fill_in
   mut lowband = lowband_in
   mut tf = _g(q, 5)
   nb = nb / blocks
   if n == 1 { return _band_n1(est, eb, q, x, 0, b, lowband_out) }
   mut recombine = 0
   mut time_divide = 0
   if tf > 0 { recombine = tf }
   if scratch != 0 && lowband != 0 && (recombine != 0 || ((nb & 1) == 0 && tf < 0) || blocks > 1) {
      mut j = 0
      while j < n { _fw(scratch, j, _f(lowband, j)) j += 1 }
      lowband = scratch
   }
   def bi = _tb(_T_BIN)
   def bd = _tb(_T_BDE)
   mut k = 0
   while k < recombine {
      if lowband != 0 { _haar1(lowband, n >> k, 1 << k) }
      fill = _g(bi, fill & 15) | (_g(bi, fill >> 4) << 2)
      k += 1
   }
   blocks = blocks >> recombine
   nb = nb << recombine
   while (nb & 1) == 0 && tf < 0 {
      if lowband != 0 { _haar1(lowband, nb, blocks) }
      fill = fill | (fill << blocks)
      blocks = blocks << 1
      nb = nb >> 1
      time_divide += 1
      tf += 1
   }
   def b0b = blocks
   def nb0 = nb
   def tmp = _g(q, 9)
   if b0b > 1 && lowband != 0 { _interleave_hadamard(lowband, nb >> recombine, b0b << recombine, long_blocks ? 1 : 0, tmp) }
   mut cm = _quant_partition(est, eb, q, x, n, b, blocks, lowband, lm, gain, fill)
   if b0b > 1 { _deinterleave_hadamard(x, nb >> recombine, b0b << recombine, long_blocks ? 1 : 0, tmp) }
   nb = nb0
   blocks = b0b
   k = 0
   while k < time_divide {
      blocks = blocks >> 1
      nb = nb << 1
      cm = cm | (cm >> blocks)
      _haar1(x, nb, blocks)
      k += 1
   }
   k = 0
   while k < recombine {
      cm = _g(bd, cm)
      _haar1(x, n0 >> k, 1 << k)
      k += 1
   }
   blocks = blocks << recombine
   if lowband_out != 0 {
      def sn = sqrt(float(n0))
      mut j = 0
      while j < n0 { _fw(lowband_out, j, sn * _f(x, j)) j += 1 }
   }
   cm & ((1 << blocks) - 1)
}

fn _stereo_merge(int x, int y, float mid, int n) {
   mut xp = 0.0
   mut side = 0.0
   mut j = 0
   while j < n {
      xp += _f(y, j) * _f(x, j)
      side += _f(y, j) * _f(y, j)
      j += 1
   }
   xp = mid * xp
   def el = mid * mid + side - 2.0 * xp
   def er = mid * mid + side + 2.0 * xp
   if er < 6e-4 || el < 6e-4 {
      j = 0
      while j < n { _fw(y, j, _f(x, j)) j += 1 }
      return
   }
   def lgain = 1.0 / sqrt(el)
   def rgain = 1.0 / sqrt(er)
   j = 0
   while j < n {
      def l = mid * _f(x, j)
      def r = _f(y, j)
      _fw(x, j, lgain * (l - r))
      _fw(y, j, rgain * (l + r))
      j += 1
   }
}

fn _quant_band_stereo(any est, any eb, int q, int x, int y, int n, int b, int bb, int lowband, int lm, int lowband_out, int scratch, int fill) int {
   if n == 1 { return _band_n1(est, eb, q, x, y, b, lowband_out) }
   def orig_fill = fill
   _compute_theta(est, eb, q, n, b, bb, bb, lm, 1, fill)
   def imid = _g(q, 11)
   def iside = _g(q, 12)
   def delta = _g(q, 13)
   def itheta = _g(q, 14)
   def qalloc = _g(q, 15)
   def inv = _g(q, 16)
   def fill2 = _g(q, 18)
   def bnew = _g(q, 17)
   def mid = float(imid) / 32768.0
   def side = float(iside) / 32768.0
   mut cm = 0
   if n == 2 {
      mut mbits = bnew
      mut sbits = 0
      if itheta != 0 && itheta != 16384 { sbits = 1 << _BITRES }
      mbits -= sbits
      def c = itheta > 8192
      _s(q, 0, _g(q, 0) - (qalloc + sbits))
      def x2 = c ? y : x
      def y2 = c ? x : y
      mut sign = 0
      if sbits != 0 { sign = 1 - 2 * ec_bits(est, eb, 1) }
      cm = _quant_band(est, eb, q, x2, n, mbits, bb, lowband, lm, lowband_out, 1.0, scratch, orig_fill)
      _fw(y2, 0, float(0 - sign) * _f(x2, 1))
      _fw(y2, 1, float(sign) * _f(x2, 0))
      _fw(x, 0, mid * _f(x, 0))
      _fw(x, 1, mid * _f(x, 1))
      _fw(y, 0, side * _f(y, 0))
      _fw(y, 1, side * _f(y, 1))
      def t0 = _f(x, 0)
      _fw(x, 0, t0 - _f(y, 0))
      _fw(y, 0, t0 + _f(y, 0))
      def t1 = _f(x, 1)
      _fw(x, 1, t1 - _f(y, 1))
      _fw(y, 1, t1 + _f(y, 1))
   } else {
      mut mbits = (bnew - delta) / 2
      if mbits > bnew { mbits = bnew }
      if mbits < 0 { mbits = 0 }
      mut sbits = bnew - mbits
      _s(q, 0, _g(q, 0) - qalloc)
      def rebalance0 = _g(q, 0)
      if mbits >= sbits {
         cm = _quant_band(est, eb, q, x, n, mbits, bb, lowband, lm, lowband_out, 1.0, scratch, fill2)
         def rebalance = mbits - (rebalance0 - _g(q, 0))
         if rebalance > (3 << _BITRES) && itheta != 0 { sbits += rebalance - (3 << _BITRES) }
         cm = cm | _quant_band(est, eb, q, y, n, sbits, bb, 0, lm, 0, side, 0, fill2 >> bb)
      } else {
         cm = _quant_band(est, eb, q, y, n, sbits, bb, 0, lm, 0, side, 0, fill2 >> bb)
         def rebalance = sbits - (rebalance0 - _g(q, 0))
         if rebalance > (3 << _BITRES) && itheta != 16384 { mbits += rebalance - (3 << _BITRES) }
         cm = cm | _quant_band(est, eb, q, x, n, mbits, bb, lowband, lm, lowband_out, 1.0, scratch, fill2)
      }
      _stereo_merge(x, y, mid, n)
   }
   if inv != 0 {
      mut j = 0
      while j < n { _fw(y, j, 0.0 - _f(y, j)) j += 1 }
   }
   cm
}

;; ---------------------------------------------------------------------------
;; All bands

fn _quant_all_bands(any est, any eb, int q, int start, int end, int x, int y, int collapse, int pulses, int short_blocks, int spread, int dual0, int intensity, int tfres, int total_bits, int balance0, int lm, int coded, int c, int norm) {
   def eband = _tb(_T_EBAND)
   def m = 1 << lm
   def blocks = short_blocks != 0 ? m : 1
   def norm_offset = m * _g(eband, start)
   def norm2 = norm + (m * _g(eband, _NB - 1) - norm_offset) * 8
   def scratch = _g(q, 8)
   mut dual = dual0
   mut balance = balance0
   mut update_lowband = true
   mut lowband_offset = 0
   _s(q, 3, intensity)
   _s(q, 4, spread)
   mut i = start
   while i < end {
      _s(q, 2, i)
      def last = i == end - 1
      def xb = x + m * _g(eband, i) * 8
      def yb = y != 0 ? y + m * _g(eband, i) * 8 : 0
      def n = m * (_g(eband, i + 1) - _g(eband, i))
      def tell = ec_tell_frac(est)
      if i != start { balance -= tell }
      def remaining = total_bits - tell - 1
      _s(q, 0, remaining)
      mut b = 0
      if i <= coded - 1 {
         def left = coded - i
         def curr = balance / (left < 3 ? left : 3)
         b = remaining + 1
         def alt = _g(pulses, i) + curr
         if alt < b { b = alt }
         if b > 16383 { b = 16383 }
         if b < 0 { b = 0 }
      }
      if (m * _g(eband, i) - n >= m * _g(eband, start) || i == start + 1) && (update_lowband || lowband_offset == 0) { lowband_offset = i }
      def tf_change = _g(tfres, i)
      _s(q, 5, tf_change)
      mut effective = -1
      mut x_cm = 0
      mut y_cm = 0
      if lowband_offset != 0 && (spread != 3 || blocks > 1 || tf_change < 0) {
         effective = m * _g(eband, lowband_offset) - norm_offset - n
         if effective < 0 { effective = 0 }
         mut fold_start = lowband_offset - 1
         while m * _g(eband, fold_start) > effective + norm_offset { fold_start -= 1 }
         mut fold_end = lowband_offset
         while fold_end < i && m * _g(eband, fold_end) < effective + norm_offset + n { fold_end += 1 }
         mut fi = fold_start
         while fi < fold_end {
            x_cm = x_cm | _g(collapse, fi * c)
            y_cm = y_cm | _g(collapse, fi * c + c - 1)
            fi += 1
         }
      } else {
         x_cm = (1 << blocks) - 1
         y_cm = x_cm
      }
      if dual != 0 && i == intensity {
         dual = 0
         mut j = 0
         while j < m * _g(eband, i) - norm_offset {
            _fw(norm, j, 0.5 * (_f(norm, j) + _f(norm2, j)))
            j += 1
         }
      }
      def lb = effective != -1 ? norm + effective * 8 : 0
      def lb2 = effective != -1 ? norm2 + effective * 8 : 0
      def lo = last ? 0 : norm + (m * _g(eband, i) - norm_offset) * 8
      def lo2 = last ? 0 : norm2 + (m * _g(eband, i) - norm_offset) * 8
      if dual != 0 {
         x_cm = _quant_band(est, eb, q, xb, n, b / 2, blocks, lb, lm, lo, 1.0, scratch, x_cm)
         y_cm = _quant_band(est, eb, q, yb, n, b / 2, blocks, lb2, lm, lo2, 1.0, scratch, y_cm)
      } else {
         if yb != 0 { x_cm = _quant_band_stereo(est, eb, q, xb, yb, n, b, blocks, lb, lm, lo, scratch, x_cm | y_cm) }
         else { x_cm = _quant_band(est, eb, q, xb, n, b, blocks, lb, lm, lo, 1.0, scratch, x_cm | y_cm) }
         y_cm = x_cm
      }
      _s(collapse, i * c, x_cm)
      _s(collapse, i * c + c - 1, y_cm)
      balance += _g(pulses, i) + tell
      update_lowband = b > (n << _BITRES)
      i += 1
   }
}

fn _anti_collapse(int x, int collapse, int lm, int c, int size, int start, int end, int logE, int prev1, int prev2, int pulses, int seed0) {
   def eband = _tb(_T_EBAND)
   mut seed = seed0
   mut i = start
   while i < end {
      def n0 = _g(eband, i + 1) - _g(eband, i)
      def depth = ((1 + _g(pulses, i)) / n0) >> lm
      def thresh = 0.5 * _exp2(-0.125 * float(depth))
      def sqrt1 = 1.0 / sqrt(float(n0 << lm))
      mut ch = 0
      while ch < c {
         def xb = x + (ch * size + (_g(eband, i) << lm)) * 8
         mut p1 = _f(prev1, ch * _NB + i)
         mut p2 = _f(prev2, ch * _NB + i)
         if c == 1 {
            def a = _f(prev1, _NB + i)
            def bq = _f(prev2, _NB + i)
            if a > p1 { p1 = a }
            if bq > p2 { p2 = bq }
         }
         mut ediff = _f(logE, ch * _NB + i) - (p1 < p2 ? p1 : p2)
         if ediff < 0.0 { ediff = 0.0 }
         mut r = 2.0 * _exp2(0.0 - ediff)
         if lm == 3 { r = r * 1.41421356 }
         if thresh < r { r = thresh }
         r = r * sqrt1
         mut renorm = false
         mut k = 0
         while k < (1 << lm) {
            if (_g(collapse, i * c + ch) & (1 << k)) == 0 {
               mut j = 0
               while j < n0 {
                  seed = _lcg(seed)
                  _fw(xb, (j << lm) + k, (seed & 0x8000) != 0 ? r : 0.0 - r)
                  j += 1
               }
               renorm = true
            }
            k += 1
         }
         if renorm { _renorm(xb, n0 << lm, 1.0) }
         ch += 1
      }
      i += 1
   }
}

fn _denormalise(int x, int freq, int logE, int start, int end, int m, int n, int silence) {
   def eband = _tb(_T_EBAND)
   def means = _tb(_T_MEANS)
   mut i = 0
   while i < n { _fw(freq, i, 0.0) i += 1 }
   if silence != 0 { return }
   i = start
   while i < end {
      mut lg = _f(logE, i) + _f(means, i)
      if lg > 32.0 { lg = 32.0 }
      def g = _exp2(lg)
      mut j = m * _g(eband, i)
      def je = m * _g(eband, i + 1)
      while j < je { _fw(freq, j, _f(x, j) * g) j += 1 }
      i += 1
   }
}

;; ---------------------------------------------------------------------------
;; Synthesis, postfilter, de-emphasis

fn _comb(int y, int x, int t0in, int t1in, int n, float g0, float g1, int tap0, int tap1, int overlap_in) {
   if g0 == 0.0 && g1 == 0.0 { return }
   def gains = _tb(_T_GAINS)
   def win = _tb(_T_WIN)
   def t0 = t0in < 15 ? 15 : t0in
   def t1 = t1in < 15 ? 15 : t1in
   def g00 = g0 * _f(gains, tap0 * 3)
   def g01 = g0 * _f(gains, tap0 * 3 + 1)
   def g02 = g0 * _f(gains, tap0 * 3 + 2)
   def g10 = g1 * _f(gains, tap1 * 3)
   def g11 = g1 * _f(gains, tap1 * 3 + 1)
   def g12 = g1 * _f(gains, tap1 * 3 + 2)
   mut overlap = overlap_in
   if g0 == g1 && t0 == t1 && tap0 == tap1 { overlap = 0 }
   mut i = 0
   while i < overlap {
      def w = _f(win, i)
      def f = w * w
      def a = 1.0 - f
      def v = _f(x, i) + a * g00 * _f(x, i - t0) + a * g01 * (_f(x, i - t0 + 1) + _f(x, i - t0 - 1)) + a * g02 * (_f(x, i - t0 + 2) + _f(x, i - t0 - 2)) + f * g10 * _f(x, i - t1) + f * g11 * (_f(x, i - t1 + 1) + _f(x, i - t1 - 1)) + f * g12 * (_f(x, i - t1 + 2) + _f(x, i - t1 - 2))
      _fw(y, i, v)
      i += 1
   }
   if g1 == 0.0 { return }
   while i < n {
      _fw(y, i, _f(x, i) + g10 * _f(x, i - t1) + g11 * (_f(x, i - t1 + 1) + _f(x, i - t1 - 1)) + g12 * (_f(x, i - t1 + 2) + _f(x, i - t1 - 2)))
      i += 1
   }
}

;; Accumulates the windowed IMDCT of one block (n2 coefficients, stride-interleaved) into out[pos...].
fn _synth_block(any plan, int freq, int fstride, int foff, int n2, int out, int pos, int ybuf, int cbuf, float scale) {
   def win = _tb(_T_WIN)
   mut k = 0
   while k < n2 { _fw(cbuf, k, _f(freq, foff + k * fstride)) k += 1 }
   mdct.imdct(plan, cbuf, ybuf)
   def j0 = (n2 - _OVL) / 2
   mut i = 0
   while i < n2 + _OVL {
      mut w = 1.0
      if i < _OVL { w = _f(win, i) }
      elif i >= n2 { w = _f(win, n2 + _OVL - 1 - i) }
      _fw(out, pos + i, _f(out, pos + i) + _f(ybuf, j0 + i) * w * scale)
      i += 1
   }
}

fn celt_new(int channels) any {
   "Creates decoder state (an i64 tbuf of buffer addresses) for 1 or 2 output channels."
   def si = i64buf_new(16)
   def sf = f64buf_new(8)
   if !si || !sf { return 0 }
   mut i = 0
   while i < 16 { i64buf_store(si, i, 0) i += 1 }
   i = 0
   while i < 8 { f64buf_store(sf, i, 0.0) i += 1 }
   def old = f64buf_new(2 * _NB)
   def l1 = f64buf_new(2 * _NB)
   def l2 = f64buf_new(2 * _NB)
   def bg = f64buf_new(2 * _NB)
   if !old || !l1 || !l2 || !bg { return 0 }
   i = 0
   while i < 2 * _NB {
      f64buf_store(old, i, 0.0)
      f64buf_store(l1, i, -28.0)
      f64buf_store(l2, i, -28.0)
      f64buf_store(bg, i, -28.0)
      i += 1
   }
   def mem0 = f64buf_new(_BUF + _OVL + 16)
   def mem1 = f64buf_new(_BUF + _OVL + 16)
   if !mem0 || !mem1 { return 0 }
   i = 0
   while i < _BUF + _OVL + 16 { f64buf_store(mem0, i, 0.0) f64buf_store(mem1, i, 0.0) i += 1 }
   ;; scratch: x (2*960), freq (960), ybuf (1920), cbuf (960), norm (2*800), lowband scratch (1000), tmp (1000)
   def work = f64buf_new(2 * 960 + 960 + 1920 + 960 + 2 * 800 + 3000)
   def iw = i64buf_new(21 * 8 + 21 * 4 + 1024 + 2000)
   def q = i64buf_new(32)
   def st = i64buf_new(24)
   def ec = ec_new()
   def p0 = mdct.mdct_plan(240)
   def p1 = mdct.mdct_plan(480)
   def p2 = mdct.mdct_plan(960)
   def p3 = mdct.mdct_plan(1920)
   if !work || !iw || !q || !st || !ec || !p0 || !p1 || !p2 || !p3 { return 0 }
   i64buf_store(st, 0, int(si))
   i64buf_store(st, 1, int(sf))
   i64buf_store(st, 2, int(old))
   i64buf_store(st, 3, int(l1))
   i64buf_store(st, 4, int(l2))
   i64buf_store(st, 5, int(bg))
   i64buf_store(st, 6, int(mem0))
   i64buf_store(st, 7, int(mem1))
   i64buf_store(st, 8, int(p0))
   i64buf_store(st, 9, int(p1))
   i64buf_store(st, 10, int(p2))
   i64buf_store(st, 11, int(p3))
   i64buf_store(st, 12, int(work))
   i64buf_store(st, 13, int(iw))
   i64buf_store(st, 14, int(q))
   i64buf_store(st, 15, int(ec))
   i64buf_store(st, 16, channels)
   st
}

fn celt_reset(any st) {
   def sti = int(st)
   def si = _g(sti, 0)
   def sf = _g(sti, 1)
   mut i = 0
   while i < 16 { _s(si, i, 0) i += 1 }
   i = 0
   while i < 8 { _fw(sf, i, 0.0) i += 1 }
   i = 0
   while i < 2 * _NB {
      _fw(_g(sti, 2), i, 0.0)
      _fw(_g(sti, 3), i, -28.0)
      _fw(_g(sti, 4), i, -28.0)
      _fw(_g(sti, 5), i, -28.0)
      i += 1
   }
   i = 0
   while i < _BUF + _OVL + 16 { _fw(_g(sti, 6), i, 0.0) _fw(_g(sti, 7), i, 0.0) i += 1 }
}

;; Decodes one CELT frame. Returns frames written to `out` (interleaved, +/-1.0 scale)
;; at element offset `oo`, or -1.
fn celt_decode(any st, any buf, int base, int len, int lm, int c, int start, int end, any outv, int oo) int {
   def tbl = _tb(0)
   def sti = int(st)
   def si = _g(sti, 0)
   def sf = _g(sti, 1)
   def old = _g(sti, 2)
   def olog = _g(sti, 3)
   def olog2 = _g(sti, 4)
   def bgl = _g(sti, 5)
   def cc = _g(sti, 16)
   def work = _g(sti, 12)
   def iw = _g(sti, 13)
   def q = _g(sti, 14)
   def est = _g(sti, 15)
   def eband = _tb(_T_EBAND)
   def m = 1 << lm
   def n = m * 120
   def out = int(outv)
   if len < 2 || len > 1275 { return -1 }
   ec_init(est, buf, base, len)
   def total_bits0 = len * 8
   mut tell = ec_tell(est)
   mut silence = 0
   if tell >= total_bits0 { silence = 1 }
   elif tell == 1 { silence = ec_bit_logp(est, buf, 15) }
   if silence != 0 {
      tell = total_bits0
      def e = int(est)
      _s(e, 7, _g(e, 7) + total_bits0 - ec_tell(est))
   }
   mut pf_gain = 0.0
   mut pf_pitch = 0
   mut pf_tapset = 0
   if start == 0 && tell + 16 <= total_bits0 {
      if ec_bit_logp(est, buf, 1) != 0 {
         def octave = ec_uint(est, buf, 6)
         pf_pitch = (16 << octave) + ec_bits(est, buf, 4 + octave) - 1
         def qg = ec_bits(est, buf, 3)
         if ec_tell(est) + 2 <= total_bits0 { pf_tapset = ec_icdf(est, buf, _tb(_T_TAPSET), 0, 2) }
         pf_gain = 0.09375 * float(qg + 1)
      }
      tell = ec_tell(est)
   }
   mut transient = 0
   if lm > 0 && tell + 3 <= total_bits0 {
      transient = ec_bit_logp(est, buf, 3)
      tell = ec_tell(est)
   }
   def short_blocks = transient != 0 ? m : 0
   mut intra = 0
   if tell + 3 <= total_bits0 { intra = ec_bit_logp(est, buf, 3) }
   _unquant_coarse(est, buf, old, intra, c, lm, start, end)
   ;; tf decode
   def tfres = iw
   def offsets = iw + 8 * 24
   def cap = iw + 8 * 48
   def fine = iw + 8 * 72
   def pulses = iw + 8 * 96
   def prio = iw + 8 * 120
   def collapse = iw + 8 * 144
   def alloc_scratch = iw + 8 * 200
   def ymask = iw + 8 * 420
   def pvq = iw + 8 * 440
   mut budget = total_bits0
   tell = ec_tell(est)
   mut logp = transient != 0 ? 2 : 4
   def tf_rsv = (lm > 0 && tell + logp + 1 <= budget) ? 1 : 0
   budget -= tf_rsv
   mut tf_changed = 0
   mut curr = 0
   mut i = start
   while i < end {
      if tell + logp <= budget {
         curr = curr ^ ec_bit_logp(est, buf, logp)
         tell = ec_tell(est)
         tf_changed = tf_changed | curr
      }
      _s(tfres, i, curr)
      logp = transient != 0 ? 4 : 5
      i += 1
   }
   mut tf_select = 0
   def tfs = _tb(_T_TFSEL)
   if tf_rsv != 0 && _g(tfs, lm * 8 + 4 * transient + tf_changed) != _g(tfs, lm * 8 + 4 * transient + 2 + tf_changed) {
      tf_select = ec_bit_logp(est, buf, 1)
   }
   i = start
   while i < end {
      _s(tfres, i, _g(tfs, lm * 8 + 4 * transient + 2 * tf_select + _g(tfres, i)))
      i += 1
   }
   tell = ec_tell(est)
   mut spread = 2
   if tell + 4 <= total_bits0 { spread = ec_icdf(est, buf, _tb(_T_SPREAD), 0, 5) }
   ;; caps
   def ccaps = _tb(_T_CCAPS)
   i = 0
   while i < _NB {
      def w = (_g(eband, i + 1) - _g(eband, i)) << lm
      _s(cap, i, ((_g(ccaps, _NB * (2 * lm + c - 1) + i) + 64) * c * w) >> 2)
      i += 1
   }
   ;; dynamic allocation
   mut dyn_logp = 6
   mut total_bits = total_bits0 << _BITRES
   tell = ec_tell_frac(est)
   i = start
   while i < end {
      def width = (c * (_g(eband, i + 1) - _g(eband, i))) << lm
      def six = 6 << _BITRES
      def quanta_hi = width << _BITRES
      def quanta_lo = six > width ? six : width
      def quanta = quanta_hi < quanta_lo ? quanta_hi : quanta_lo
      mut loop_logp = dyn_logp
      mut boost = 0
      while tell + (loop_logp << _BITRES) < total_bits && boost < _g(cap, i) {
         def flag = ec_bit_logp(est, buf, loop_logp)
         tell = ec_tell_frac(est)
         if flag == 0 { break }
         boost += quanta
         total_bits -= quanta
         loop_logp = 1
      }
      _s(offsets, i, boost)
      if boost > 0 { dyn_logp = dyn_logp - 1 < 2 ? 2 : dyn_logp - 1 }
      i += 1
   }
   i = 0
   while i < _NB { if i < start || i >= end { _s(offsets, i, 0) } i += 1 }
   mut trim = 5
   if tell + (6 << _BITRES) <= total_bits { trim = ec_icdf(est, buf, _tb(_T_TRIM), 0, 7) }
   mut bits = ((len * 8) << _BITRES) - ec_tell_frac(est) - 1
   def ac_rsv = (transient != 0 && lm >= 2 && bits >= ((lm + 2) << _BITRES)) ? (1 << _BITRES) : 0
   bits -= ac_rsv
   def ao = q + 8 * 24
   def coded = _alloc(est, buf, start, end, offsets, cap, trim, bits, pulses, fine, prio, c, lm, ao, alloc_scratch)
   def intensity = _g(ao, 0)
   def dual = _g(ao, 1)
   def balance = _g(ao, 2)
   _unquant_fine(est, buf, old, fine, c, start, end)
   ;; spectrum
   def xs = work
   def ys = c == 2 ? work + 8 * 960 : 0
   def freq = work + 8 * 1920
   def ybuf = work + 8 * (1920 + 960)
   def cbuf = work + 8 * (1920 + 960 + 1920)
   def norm = work + 8 * (1920 + 960 + 1920 + 960)
   def lowscr = norm + 8 * 1600
   def tmpb = lowscr + 8 * 1000
   _s(q, 1, _g(si, 0))
   _s(q, 7, 0)
   _s(q, 8, lowscr)
   _s(q, 9, tmpb)
   _s(q, 10, pvq)
   i = 0
   while i < c * 960 { _fw(xs, i, 0.0) i += 1 }
   i = 0
   while i < 2 * _NB { _s(collapse, i, 0) i += 1 }
   _quant_all_bands(est, buf, q, start, end, xs, ys, collapse, pulses, short_blocks, spread, dual, intensity, tfres, (len * (8 << _BITRES)) - ac_rsv, balance, lm, coded, c, norm)
   mut ac_on = 0
   if ac_rsv > 0 { ac_on = ec_bits(est, buf, 1) }
   _unquant_finalise(est, buf, old, fine, prio, len * 8 - ec_tell(est), c, start, end)
   if ac_on != 0 { _anti_collapse(xs, collapse, lm, c, n, start, end, old, olog, olog2, pulses, _g(q, 1)) }
   if silence != 0 {
      i = 0
      while i < 2 * _NB { _fw(old, i, -28.0) i += 1 }
   }
   ;; synthesis
   def scale = 1.0
   def mem_a = _g(sti, 6)
   def mem_b = _g(sti, 7)
   mut ch = 0
   while ch < cc {
      def mem = ch == 0 ? mem_a : mem_b
      ;; history shift and tail clear
      mut k = 0
      while k < _BUF - n + _OVL {
         _fw(mem, k, _f(mem, k + n))
         k += 1
      }
      k = _BUF - n + _OVL
      while k < _BUF + _OVL { _fw(mem, k, 0.0) k += 1 }
      def srcch = (c == 2 && cc == 2) ? ch : 0
      def xsrc = srcch == 0 ? xs : ys
      def lsrc = old + srcch * _NB * 8
      _denormalise(xsrc, freq, lsrc, start, end, m, n, silence)
      if c == 2 && cc == 1 {
         def f2 = ybuf + 8 * 960
         _denormalise(ys, f2, old + _NB * 8, start, end, m, n, silence)
         k = 0
         while k < n { _fw(freq, k, 0.5 * _f(freq, k) + 0.5 * _f(f2, k)) k += 1 }
      }
      def outsyn = _BUF - n
      if transient != 0 {
         def plan = _g(sti, 8)
         mut b = 0
         while b < m {
            _synth_block(plan, freq, m, b, 120, mem, outsyn + b * 120, ybuf, cbuf, scale)
            b += 1
         }
      } else {
         def pi = lm
         _synth_block(_g(sti, 8 + pi), freq, 1, 0, n, mem, outsyn, ybuf, cbuf, scale)
      }
      ;; postfilter
      def po = _g(si, 1)
      def pp = _g(si, 2)
      def pt = _g(si, 3)
      def pto = _g(si, 4)
      def pg = _f(sf, 0)
      def pgo = _f(sf, 1)
      _comb(mem + 8 * outsyn, mem + 8 * outsyn, _g(si, 2), _g(si, 1), 120, _f(sf, 1), _f(sf, 0), _g(si, 4), _g(si, 3), _OVL)
      if lm != 0 {
         _comb(mem + 8 * (outsyn + 120), mem + 8 * (outsyn + 120), _g(si, 1), pf_pitch, n - 120, _f(sf, 0), pf_gain, _g(si, 3), pf_tapset, _OVL)
      }
      ;; de-emphasis
      mut dm = _f(sf, 2 + ch)
      k = 0
      while k < n {
         def tmp = _f(mem, outsyn + k) + dm + 1e-30
         dm = 0.85000610 * tmp
         _fw(out, oo + k * cc + ch, tmp * (1.0 / 32768.0))
         k += 1
      }
      _fw(sf, 2 + ch, dm)
      ch += 1
   }
   ;; postfilter state
   _s(si, 2, _g(si, 1))
   _fw(sf, 1, _f(sf, 0))
   _s(si, 4, _g(si, 3))
   _s(si, 1, pf_pitch)
   _fw(sf, 0, pf_gain)
   _s(si, 3, pf_tapset)
   if lm != 0 {
      _s(si, 2, _g(si, 1))
      _fw(sf, 1, _f(sf, 0))
      _s(si, 4, _g(si, 3))
   }
   if c == 1 {
      i = 0
      while i < _NB { _fw(old, _NB + i, _f(old, i)) i += 1 }
   }
   if transient == 0 {
      i = 0
      while i < 2 * _NB { _fw(olog2, i, _f(olog, i)) _fw(olog, i, _f(old, i)) i += 1 }
   } else {
      i = 0
      while i < 2 * _NB { if _f(old, i) < _f(olog, i) { _fw(olog, i, _f(old, i)) } i += 1 }
   }
   def inc = m == 0 ? 0.0 : float(m) * 0.001
   i = 0
   while i < 2 * _NB {
      def v = _f(bgl, i) + inc
      _fw(bgl, i, v < _f(old, i) ? v : _f(old, i))
      i += 1
   }
   mut cch = 0
   while cch < 2 {
      i = 0
      while i < start {
         _fw(old, cch * _NB + i, 0.0)
         _fw(olog, cch * _NB + i, -28.0)
         _fw(olog2, cch * _NB + i, -28.0)
         i += 1
      }
      i = end
      while i < _NB {
         _fw(old, cch * _NB + i, 0.0)
         _fw(olog, cch * _NB + i, -28.0)
         _fw(olog2, cch * _NB + i, -28.0)
         i += 1
      }
      cch += 1
   }
   _s(si, 0, _g(int(est), 0))
   _s(si, 5, _g(int(est), 0))
   n
}


;; ---------------------------------------------------------------------------
;; Ogg Opus container and packet framing

fn _otag(any d, int at, str s) bool {
   if at < 0 || s.len > d.len - at { return false }
   mut i = 0
   while i < s.len {
      if load8(d, at + i) != load8(s, i) { return false }
      i += 1
   }
   true
}

fn _ole(any d, int at, int n) int {
   mut v = 0
   mut i = n - 1
   while i >= 0 { v = (v << 8) | load8(d, at + i) i -= 1 }
   v
}

fn probe(any d) bool {
   "True when `d` starts an Ogg stream whose first packet is OpusHead."
   if d.len < 47 || !_otag(d, 0, "OggS") { return false }
   def n = load8(d, 26)
   27 + n + 19 <= d.len && _otag(d, 27 + n, "OpusHead")
}

fn _page_crc_ok(any d, int at, int end) bool {
   mut crc = csum.crc_msb_update(0, d, at, 22, 32, 0x04c11db7)
   crc = csum.crc_msb_zeros(crc, 4, 32, 0x04c11db7)
   crc = csum.crc_msb_update(crc, d, at + 26, end - at - 26, 32, 0x04c11db7)
   crc == _ole(d, at + 22, 4)
}

;; Returns {"data", "pstart", "plen", "count", "granule"} for the first Opus stream, or 0.
fn _demux(any d) any {
   mut at = 0
   mut segs = 0
   while at < d.len {
      if at + 27 > d.len || !_otag(d, at, "OggS") { return _fail("truncated or misaligned Ogg page") }
      if load8(d, at + 4) != 0 { return _fail("unsupported Ogg page version") }
      def n = load8(d, at + 26)
      if at + 27 + n > d.len { return _fail("truncated Ogg segment table") }
      mut size = 0
      mut i = 0
      while i < n { size += load8(d, at + 27 + i) i += 1 }
      if at + 27 + n + size > d.len { return _fail("truncated Ogg page") }
      if !_page_crc_ok(d, at, at + 27 + n + size) { return _fail("Ogg page CRC mismatch") }
      segs += n
      at += 27 + n + size
   }
   def out = bytes(d.len + 1)
   def pstart = i64buf_new(segs + 1)
   def plen = i64buf_new(segs + 1)
   if !out || !pstart || !plen { return _fail("out of memory demuxing Ogg Opus") }
   mut written = 0
   mut np = 0
   mut serial = -1
   mut sequence = 0
   mut ended = false
   mut cur_start = 0
   mut granule = -1
   at = 0
   while at < d.len {
      def n = load8(d, at + 26)
      mut size = 0
      mut i = 0
      while i < n { size += load8(d, at + 27 + i) i += 1 }
      def payload = at + 27 + n
      def flags = load8(d, at + 5)
      def page_serial = _ole(d, at + 14, 4)
      if serial == -1 && (flags & 2) != 0 && size >= 19 && _otag(d, payload, "OpusHead") {
         serial = page_serial
         sequence = _ole(d, at + 18, 4)
      }
      if page_serial == serial && !ended {
         if _ole(d, at + 18, 4) != sequence { return _fail("Ogg page sequence gap") }
         sequence = (sequence + 1) & 0xffffffff
         def open_packet = written > cur_start
         if ((flags & 1) != 0) != open_packet { return _fail("Ogg continued-packet flag mismatch") }
         if np > 0 && (flags & 2) != 0 { return _fail("Ogg BOS flag inside the stream") }
         if size > 0 { memcpy(ptr_add(out, written), ptr_add(d, payload), size) }
         mut pos = written
         i = 0
         while i < n {
            def lace = load8(d, at + 27 + i)
            pos += lace
            if lace < 255 {
               i64buf_store(pstart, np, cur_start)
               i64buf_store(plen, np, pos - cur_start)
               np += 1
               cur_start = pos
            }
            i += 1
         }
         written = pos
         def g = _ole(d, at + 6, 8)
         if g >= 0 { granule = g }
         if (flags & 4) != 0 {
            ended = true
            if written > cur_start { return _fail("Ogg stream ends inside a packet") }
         }
      }
      at = payload + size
   }
   if serial == -1 { return _fail("no Opus stream") }
   if written > cur_start { return _fail("truncated final Opus packet") }
   if np < 3 { return _fail("missing Opus header or audio packets") }
   {"data": out, "pstart": pstart, "plen": plen, "count": np, "granule": granule}
}

;; Splits one Opus packet into frames. Writes frame offsets/lengths (relative to the
;; shared data buffer) into fo/fl and returns the frame count, or -1 when malformed.
fn _frames(any d, int start, int len, int fo, int fl) int {
   if len < 1 { return -1 }
   def code = load8(d, start) & 3
   if code == 0 {
      _s(fo, 0, start + 1)
      _s(fl, 0, len - 1)
      return 1
   }
   if code == 1 {
      def body = len - 1
      if (body & 1) != 0 { return -1 }
      _s(fo, 0, start + 1)
      _s(fl, 0, body / 2)
      _s(fo, 1, start + 1 + body / 2)
      _s(fl, 1, body / 2)
      return 2
   }
   if code == 2 {
      if len < 2 { return -1 }
      def b1 = load8(d, start + 1)
      mut l1 = b1
      mut off = start + 2
      if b1 >= 252 {
         if len < 3 { return -1 }
         l1 = 4 * load8(d, start + 2) + b1
         off = start + 3
      }
      def rest = start + len - off
      if l1 > rest { return -1 }
      _s(fo, 0, off)
      _s(fl, 0, l1)
      _s(fo, 1, off + l1)
      _s(fl, 1, rest - l1)
      return 2
   }
   if len < 2 { return -1 }
   def fc = load8(d, start + 1)
   def m = fc & 63
   if m == 0 || m > 48 { return -1 }
   def vbr = (fc & 64) != 0
   mut off = start + 2
   mut pad = 0
   if (fc & 32) != 0 {
      while off < start + len {
         def pb = load8(d, off)
         off += 1
         if pb == 255 { pad += 254 } else { pad += pb break }
      }
   }
   def end = start + len - pad
   if end < off { return -1 }
   if vbr {
      mut i = 0
      mut used = 0
      while i < m - 1 {
         if off >= end { return -1 }
         def b1 = load8(d, off)
         off += 1
         mut l1 = b1
         if b1 >= 252 {
            if off >= end { return -1 }
            l1 = 4 * load8(d, off) + b1
            off += 1
         }
         _s(fl, i, l1)
         used += l1
         i += 1
      }
      if used > end - off { return -1 }
      _s(fl, m - 1, end - off - used)
   } else {
      def total = end - off
      if total % m != 0 { return -1 }
      mut i = 0
      while i < m { _s(fl, i, total / m) i += 1 }
   }
   mut i = 0
   mut p = off
   while i < m {
      _s(fo, i, p)
      p += _g(fl, i)
      i += 1
   }
   m
}

fn _pcm(float v) int {
   def x = v * 32768.0
   if x >= 32767.0 { return 32767 }
   if x <= -32768.0 { return -32768 }
   int(x + (x < 0.0 ? -0.5 : 0.5))
}

;; Decodes the whole stream. Returns {"pcm", "frames", "channels", "rate", "bits"} or 0.
fn open_bytes(any input) any {
   _last_error = ""
   _last_unsupported = false
   if !probe(input) { return _fail("not an Ogg Opus stream") }
   def dm = _demux(input)
   if !dm { return 0 }
   def d = dm.get("data")
   def ps = dm.get("pstart")
   def pl = dm.get("plen")
   def np = int(dm.get("count"))
   def head = _g(int(ps), 0)
   if _g(int(pl), 0) < 19 || !_otag(d, head, "OpusHead") { return _fail("invalid OpusHead packet") }
   if (load8(d, head + 8) >> 4) != 0 { return _fail("unsupported OpusHead version") }
   def tags = _g(int(ps), 1)
   if _g(int(pl), 1) < 8 || !_otag(d, tags, "OpusTags") { return _fail("invalid OpusTags packet") }
   def channels = load8(d, head + 9)
   def pre_skip = _ole(d, head + 10, 2)
   mut gain_q8 = _ole(d, head + 16, 2)
   if gain_q8 >= 32768 { gain_q8 -= 65536 }
   if channels == 0 { return _fail("invalid Opus channel count") }
   if (channels != 1 && channels != 2) || load8(d, head + 18) != 0 {
      return _fail_unsupported("unsupported: Opus channel mapping family or channel count > 2")
   }
   def gain = gain_q8 == 0 ? 1.0 : pow(10.0, float(gain_q8) / (20.0 * 256.0))
   def fo = i64buf_new(64)
   def fl = i64buf_new(64)
   if !fo || !fl { return _fail("out of memory allocating Opus frame tables") }
   ;; first pass: validate packets and count samples
   mut total = 0
   mut i = 2
   while i < np {
      def start = _g(int(ps), i)
      def len = _g(int(pl), i)
      if len < 1 { return _fail("empty Opus audio packet") }
      def toc = load8(d, start)
      def config = toc >> 3
      if config < 16 { return _fail_unsupported("unsupported: Opus SILK or hybrid TOC configuration") }
      if (config & 3) == 0 { return _fail_unsupported("unsupported: Opus 2.5 ms CELT frame") }
      def nf = _frames(d, start, len, int(fo), int(fl))
      if nf < 0 { return _fail("malformed Opus packet framing") }
      total += nf * (120 << (config & 3))
      if total > 268435456 { return _fail("Opus stream exceeds decoded frame budget") }
      i += 1
   }
   if total <= 0 { return _fail("Opus stream contains no audio samples") }
   def pcm = malloc(total * channels * 2 + 16)
   if !pcm { return _fail("out of memory allocating Opus PCM buffer") }
   def st = celt_new(channels)
   def buf = f64buf_new(5760 * 2 + 16)
   if !st || !buf {
      free(pcm)
      return _fail("out of memory allocating Opus CELT state")
   }
   mut produced = 0
   i = 2
   while i < np {
      def start = _g(int(ps), i)
      def len = _g(int(pl), i)
      def toc = load8(d, start)
      def config = toc >> 3
      def lm = config & 3
      def stereo = (toc >> 2) & 1
      def bw = (config >> 2) - 4
      def endb = bw == 0 ? 13 : (bw == 1 ? 17 : (bw == 2 ? 19 : 21))
      def nf = _frames(d, start, len, int(fo), int(fl))
      mut k = 0
      while k < nf {
         def n = 120 << lm
         def flen = _g(int(fl), k)
         mut got = n
         if flen >= 2 {
            got = celt_decode(st, d, _g(int(fo), k), flen, lm, stereo + 1, 0, endb, buf, 0)
            if got != n {
               free(pcm)
               return _fail("malformed Opus CELT frame")
            }
         }
         mut j = 0
         while j < n * channels {
            def v = flen >= 2 ? f64buf_load(buf, j) * gain : 0.0
            store16(pcm, _pcm(v), (produced * channels + j) * 2)
            j += 1
         }
         produced += n
         k += 1
      }
      i += 1
   }
   mut frames = produced - pre_skip
   def last = int(dm.get("granule"))
   if last > 0 && last - pre_skip < frames { frames = last - pre_skip }
   if frames <= 0 {
      free(pcm)
      return _fail("Opus pre-skip exceeds decoded frames")
   }
   if pre_skip > 0 {
      def moved = frames * channels
      def shift = pre_skip * channels
      mut w = 0
      while w < moved {
         store16(pcm, load16(pcm, (w + shift) * 2), w * 2)
         w += 1
      }
   }
   {"pcm": pcm, "frames": frames, "channels": channels, "rate": 48000, "bits": 16}
}

fn read_range(any ctx, int start, int count) any {
   if !is_dict(ctx) || start < 0 || count < 0 { return 0 }
   def total = int(ctx.get("frames"))
   if start > total { start = total }
   if count > total - start { count = total - start }
   def channels = int(ctx.get("channels"))
   def out = malloc(count * channels * 2 + 1)
   if !out { return 0 }
   def base = int(ctx.get("pcm"))
   memcpy(out, base + start * channels * 2, count * channels * 2)
   make_memory_source(out, count * channels * 2, channels, ctx.get("rate"), 16, SAMPLE_FMT_S16, 1)
}

fn decode_bytes(any d) any {
   def ctx = open_bytes(d)
   if !ctx { return 0 }
   def frames = int(ctx.get("frames"))
   def channels = int(ctx.get("channels"))
   make_memory_source(ctx.get("pcm"), frames * channels * 2, channels, ctx.get("rate"), 16, SAMPLE_FMT_S16, 1)
}
